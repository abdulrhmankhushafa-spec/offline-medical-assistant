import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/database/database_helper.dart';
import '../../data/models/models.dart';
import '../../data/repositories/medical_repository.dart';
import '../../domain/services/answer_service.dart';
import '../../domain/services/knowledge_ingestion_service.dart';
import '../../domain/services/llm_service.dart';
import '../../domain/services/safety_service.dart';

final databaseProvider = Provider((ref) => DatabaseHelper.instance);
final medicalRepositoryProvider =
    Provider((ref) => MedicalRepository(ref.watch(databaseProvider)));
final safetyProvider = Provider((ref) => MedicalSafetyService());
final llmProvider = Provider((ref) => LocalLlmService());
final answerServiceProvider =
    Provider((ref) => AnswerService(ref.watch(llmProvider)));
final ingestionServiceProvider = Provider(
  (ref) => KnowledgeIngestionService(ref.watch(medicalRepositoryProvider)),
);

class ChatState {
  final List<Map<String, String>> messages;
  final bool busy;
  final String? error;
  final String? conversationId;

  /// True while assistant text is streaming in (partial bubble shown).
  final bool streaming;
  final bool modelReady;
  final int knowledgeCount;

  const ChatState({
    this.messages = const [],
    this.busy = false,
    this.error,
    this.conversationId,
    this.streaming = false,
    this.modelReady = false,
    this.knowledgeCount = 0,
  });

  ChatState copyWith({
    List<Map<String, String>>? messages,
    bool? busy,
    String? error,
    bool clearError = false,
    String? conversationId,
    bool? streaming,
    bool? modelReady,
    int? knowledgeCount,
  }) {
    return ChatState(
      messages: messages ?? this.messages,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
      conversationId: conversationId ?? this.conversationId,
      streaming: streaming ?? this.streaming,
      modelReady: modelReady ?? this.modelReady,
      knowledgeCount: knowledgeCount ?? this.knowledgeCount,
    );
  }
}

final chatControllerProvider =
    NotifierProvider<ChatController, ChatState>(ChatController.new);

class ChatController extends Notifier<ChatState> {
  late final MedicalRepository repo;
  late final MedicalSafetyService safety;
  late final LocalLlmService llm;
  late final AnswerService answers;
  late final KnowledgeIngestionService ingestion;

  bool _initialized = false;
  int _lastStreamFlushMs = 0;
  final StringBuffer _streamBuffer = StringBuffer();

  @override
  ChatState build() {
    repo = ref.watch(medicalRepositoryProvider);
    safety = ref.watch(safetyProvider);
    llm = ref.watch(llmProvider);
    answers = ref.watch(answerServiceProvider);
    ingestion = ref.watch(ingestionServiceProvider);
    return const ChatState();
  }

  /// One-shot startup: seeds the bundled knowledge base and loads a local
  /// GGUF model if present. Safe to call multiple times; every failure is
  /// swallowed so the chat always comes up.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      final seed = await rootBundle.loadString('assets/knowledge/seed_medical.md');
      await ingestion.ensureSeeded(seed);
    } catch (_) {
      // Missing/failed seed must not block the UI.
    }

    await loadDefaultModel();
    await refreshKnowledgeCount();
  }

  Future<void> refreshKnowledgeCount() async {
    try {
      final count = await repo.countKnowledge();
      state = state.copyWith(knowledgeCount: count);
    } catch (_) {
      // Count is informational only.
    }
  }

  /// Loads the first `*.gguf` found in `<documents>/models` (creating the
  /// folder so the user knows where to drop the file).
  Future<void> loadDefaultModel() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final modelsDir = Directory('${dir.path}/models');
      if (!await modelsDir.exists()) {
        await modelsDir.create(recursive: true);
        return;
      }
      final candidates = <File>[];
      await for (final entity in modelsDir.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.gguf')) {
          candidates.add(entity);
        }
      }
      if (candidates.isEmpty) return;
      candidates.sort((a, b) => a.path.compareTo(b.path));
      await llm.load(candidates.first.path);
      state = state.copyWith(modelReady: true);
    } catch (_) {
      // Model is optional; retrieval keeps working without it.
    }
  }

  Future<void> send(String question) async {
    final text = question.trim();
    if (text.isEmpty || state.busy) return;

    state = state.copyWith(busy: true, clearError: true);

    // 1) Persist the user turn (best effort — DB trouble never blocks chat).
    String convId;
    try {
      convId = state.conversationId ??
          await repo.createConversation(
            text.length > 40 ? '${text.substring(0, 40)}…' : text,
          );
    } catch (_) {
      convId = state.conversationId ?? 'local';
    }
    try {
      await repo.addMessage(
        conversationId: convId,
        content: text,
        senderType: 'user',
      );
    } catch (_) {
      // Persistence is best effort.
    }
    var current = [...state.messages, {'role': 'user', 'content': text}];
    state = state.copyWith(
      messages: current,
      conversationId: convId,
      streaming: false,
    );

    // 2) Safety gate (Arabic + English emergencies).
    final check = safety.check(text);
    if (check.emergency) {
      final response = safety.emergencyMessage(language: check.language);
      await _appendAssistant(
        conversationId: convId,
        content: response,
        senderType: 'system',
      );
      state = state.copyWith(busy: false, streaming: false);
      return;
    }

    // 3) Retrieval (hybrid, isolate-accelerated, cached, timeout-guarded).
    var context = const <KnowledgeChunk>[];
    try {
      context = await repo.hybridSearch(text, limit: 6);
    } catch (_) {
      context = const [];
    }

    // 4) Answer pipeline with token streaming into the UI.
    _streamBuffer.clear();
    _lastStreamFlushMs = 0;
    state = state.copyWith(streaming: true);

    try {
      // Previous turns only — the current question is passed separately.
      final history = current.length > 1
          ? current.sublist(0, current.length - 1)
          : const <Map<String, String>>[];
      final result = await answers.answer(
        question: text,
        context: context,
        history: history.length > 6
            ? history.sublist(history.length - 6)
            : history,
        onDelta: _onStreamDelta,
      );
      await _appendAssistant(
        conversationId: convId,
        content: result.text,
        sources: result.sources,
      );
      state = state.copyWith(
        busy: false,
        streaming: false,
        modelReady: llm.isReady,
      );
    } catch (e) {
      // Absolute last resort: the user still gets a coherent reply.
      final isArabic = _looksArabic(text);
      final fallback = isArabic
          ? 'حدث خطأ غير متوقع أثناء المعالجة، لكن يمكنك إعادة المحاولة. '
              'إن استمرت المشكلة فجرّب سؤالاً أقصر أو أعد تشغيل التطبيق. '
              'هذه معلومات إرشادية ولا تغني عن استشارة طبيب مؤهل.'
          : 'An unexpected error occurred while processing your question — '
              'please try again. If it persists, try a shorter question or '
              'restart the app. This is general information and is not a '
              'substitute for a licensed physician.';
      await _appendAssistant(
        conversationId: convId,
        content: fallback,
      );
      state = state.copyWith(
        busy: false,
        streaming: false,
        error: 'تعذر إكمال المعالجة المحلية: $e',
      );
    }
  }

  /// Throttled partial-result flush (~every 60 ms) so token streaming stays
  /// smooth without rebuilding the list on every single delta.
  void _onStreamDelta(String delta) {
    _streamBuffer.write(delta);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastStreamFlushMs < 60) return;
    _lastStreamFlushMs = now;
    _flushStream();
  }

  void _flushStream() {
    if (_streamBuffer.isEmpty) return;
    final delta = _streamBuffer.toString();
    _streamBuffer.clear();
    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last['role'] == 'assistant') {
      messages[messages.length - 1] = {
        ...messages.last,
        'content': '${messages.last['content'] ?? ''}$delta',
      };
    } else {
      messages.add({'role': 'assistant', 'content': delta});
    }
    state = state.copyWith(messages: messages);
  }

  Future<void> _appendAssistant({
    required String conversationId,
    required String content,
    List<String> sources = const [],
    String senderType = 'ai',
  }) async {
    _flushStream();
    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last['role'] == 'assistant') {
      // Replace the streamed partial bubble with the final verified text.
      messages[messages.length - 1] = {
        'role': 'assistant',
        'content': content,
        if (sources.isNotEmpty) 'sources': sources.join('\n'),
      };
    } else {
      messages.add({
        'role': senderType == 'system' ? 'system' : 'assistant',
        'content': content,
        if (sources.isNotEmpty) 'sources': sources.join('\n'),
      });
    }
    state = state.copyWith(messages: messages);
    try {
      await repo.addMessage(
        conversationId: conversationId,
        content: content,
        senderType: senderType,
      );
    } catch (_) {
      // Persistence is best effort.
    }
  }

  /// Imports user-provided knowledge (paste dialog) and returns the number
  /// of newly stored chunks.
  Future<int> importKnowledge(String text, String source) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    final inserted = await ingestion.ingestText(
      trimmed,
      sourceName: source.trim().isEmpty ? 'معرفة يدوية' : source.trim(),
    );
    await refreshKnowledgeCount();
    return inserted;
  }

  void dismissError() {
    state = state.copyWith(clearError: true);
  }

  /// Starts a fresh conversation while keeping the on-screen history.
  Future<void> startNewConversation() async {
    if (state.busy) return;
    state = state.copyWith(
      conversationId: null,
      messages: const [],
      clearError: true,
      streaming: false,
      busy: false,
    );
  }

  static bool _looksArabic(String text) {
    final arabic = RegExp(r'[\u0621-\u064A]').allMatches(text).length;
    final latin = RegExp(r'[A-Za-z]').allMatches(text).length;
    return arabic >= latin;
  }
}
