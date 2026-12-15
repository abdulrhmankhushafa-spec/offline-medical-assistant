import '../../data/models/models.dart';
import 'llm_service.dart';
import 'query_understanding.dart';

/// Turns a question plus retrieved context into a safe, cited answer.
///
/// Guarantees (checked by tests):
/// * the returned [AnswerResult.text] is never empty or blank;
/// * the answer language follows the question language (Arabic/English);
/// * when the local model is unavailable or fails, an extractive fallback is
///   built from the retrieved chunks — or a clear guidance message when there
///   is no context at all;
/// * sources are reported so the UI can display provenance.
class AnswerService {
  final LocalLlmService llm;

  /// Caps that keep prompts inside a small GGUF context window.
  static const int maxContextChunks = 6;
  static const int maxContextCharsPerChunk = 700;
  static const int maxQuestionChars = 4000;
  static const int maxHistoryTurns = 6;

  AnswerService(this.llm);

  Future<AnswerResult> answer({
    required String question,
    List<KnowledgeChunk> context = const [],
    List<Map<String, String>> history = const [],
    void Function(String delta)? onDelta,
  }) async {
    final info = QueryUnderstanding.analyze(question);
    final isArabic = info.isArabic;

    final trimmedQuestion = question.length > maxQuestionChars
        ? '${question.substring(0, maxQuestionChars)}…'
        : question;

    final usableContext = context
        .where((c) => c.content.trim().isNotEmpty)
        .take(maxContextChunks)
        .toList(growable: false);
    final sources = <String>[];
    for (final chunk in usableContext) {
      if (!sources.contains(chunk.source)) sources.add(chunk.source);
    }

    // Fast path: greeting with no context needs no model at all.
    if (info.kind == QueryKind.greeting && !llm.isReady) {
      return AnswerResult(
        text: _greetingReply(isArabic),
        sources: sources,
        fallback: true,
      );
    }

    if (llm.isReady) {
      try {
        final prompt = _buildPrompt(
          question: trimmedQuestion,
          language: info.language,
          context: usableContext,
          history: history,
        );
        final text = await llm.generate(prompt, onDelta: onDelta);
        if (text.trim().isNotEmpty) {
          return AnswerResult(
            text: text,
            sources: sources,
            usedModel: true,
            usedKnowledge: usableContext.isNotEmpty,
          );
        }
      } catch (_) {
        // Fall through to the extractive fallback below.
      }
    }

    return _fallback(
      question: trimmedQuestion,
      language: info.language,
      kind: info.kind,
      context: usableContext,
      sources: sources,
    );
  }

  String _buildPrompt({
    required String question,
    required String language,
    required List<KnowledgeChunk> context,
    required List<Map<String, String>> history,
  }) {
    final buffer = StringBuffer();
    if (language == 'ar') {
      buffer.writeln(
        'أنت مساعد طبي محلي يعمل دون إنترنت. أجب بلغة السؤال (العربية إذا '
        'كان السؤال عربياً). لا تُقدّم تشخيصاً مؤكداً ولا تستبدل الطبيب. '
        'استخدم السياق المرفق عند توفره واذكر المصادر بالترقيم [1] عند '
        'الاستشهاد بها. إذا لم يكن في السياق ما يجيب عن السؤال فاعتمد على '
        'معرفتك العامة ووضّح أنك تتحدث بمعيار عام. إذا كانت المعلومات '
        'غير كافية قل ذلك بصراحة بدل التخمين. أجب بإيجاز ووضوح، واختم '
        'بقول: هذه معلومات إرشادية ولا تغني عن استشارة طبيب مؤهل.',
      );
    } else {
      buffer.writeln(
        'You are an offline medical assistant. Answer in the language of the '
        'question (English if the question is English). Do not give a '
        'definitive diagnosis and never replace a doctor. Use the attached '
        'context when available and cite sources as [1], [2]. If the context '
        'does not cover the question, answer from general knowledge and say '
        'so explicitly. If information is insufficient, say so instead of '
        'guessing. Be concise and end with: This is general information and '
        'is not a substitute for a licensed physician.',
      );
    }

    if (context.isEmpty) {
      buffer.writeln(
        language == 'ar'
            ? 'السياق المحلي: (لا توجد نتائج في قاعدة المعرفة المحلية).'
            : 'Local context: (no results in the local knowledge base).',
      );
    } else {
      buffer.writeln(language == 'ar' ? 'السياق:' : 'Context:');
      for (var i = 0; i < context.length; i++) {
        var content = context[i].content;
        if (content.length > maxContextCharsPerChunk) {
          content = '${content.substring(0, maxContextCharsPerChunk)}…';
        }
        buffer.writeln('[${i + 1}] (${context[i].source}) $content');
      }
    }

    final recent = history.length > maxHistoryTurns
        ? history.sublist(history.length - maxHistoryTurns)
        : history;
    if (recent.isNotEmpty) {
      buffer.writeln(language == 'ar' ? 'المحادثة السابقة:' : 'Recent chat:');
      for (final turn in recent) {
        final role = turn['role'] ?? '';
        final content = (turn['content'] ?? '').trim();
        if (content.isEmpty) continue;
        final speaker = role == 'user'
            ? (language == 'ar' ? 'المستخدم' : 'User')
            : (language == 'ar' ? 'المساعد' : 'Assistant');
        final snippet = content.length > 300
            ? '${content.substring(0, 300)}…'
            : content;
        buffer.writeln('$speaker: $snippet');
      }
    }

    buffer.writeln(language == 'ar' ? 'السؤال:' : 'Question:');
    buffer.writeln(question);
    buffer.writeln(language == 'ar' ? 'الإجابة:' : 'Answer:');
    return buffer.toString();
  }

  AnswerResult _fallback({
    required String question,
    required String language,
    required QueryKind kind,
    required List<KnowledgeChunk> context,
    required List<String> sources,
  }) {
    final isArabic = language == 'ar';

    if (context.isNotEmpty) {
      // Extractive fallback: quote the best retrieved chunks with sources —
      // the knowledge base still answers even without a loaded model.
      final buffer = StringBuffer();
      buffer.writeln(
        isArabic
            ? 'لم يتوفر توليد ذكي محلي حالياً، وهذه أقرب المقتطفات من قاعدة '
                  'المعرفة المحلية:'
            : 'The local smart generator is unavailable right now. Here are '
                  'the closest excerpts from the local knowledge base:',
      );
      final take = context.length > 3 ? 3 : context.length;
      for (var i = 0; i < take; i++) {
        final chunk = context[i];
        var content = chunk.content;
        if (content.length > maxContextCharsPerChunk) {
          content = '${content.substring(0, maxContextCharsPerChunk)}…';
        }
        buffer.writeln('\n[${i + 1}] (${chunk.source})\n$content');
      }
      buffer.writeln(
        isArabic
            ? '\nهذه معلومات إرشادية ولا تغني عن استشارة طبيب مؤهل.'
            : '\nThis is general information and is not a substitute for a '
                  'licensed physician.',
      );
      return AnswerResult(
        text: buffer.toString().trim(),
        sources: sources,
        usedModel: false,
        usedKnowledge: true,
        fallback: true,
      );
    }

    if (kind == QueryKind.greeting) {
      return AnswerResult(
        text: _greetingReply(isArabic),
        fallback: true,
      );
    }

    return AnswerResult(
      text: isArabic
          ? 'تعذر إنشاء إجابة كاملة حالياً. يمكنك إعادة المحاولة، أو إضافة '
              'معرفة إلى قاعدة البيانات المحلية، أو تحميل نموذج GGUF من '
              'مجلد النماذج لتفعيل التوليد الذكي. هذه معلومات إرشادية '
              'ولا تغني عن استشارة طبيب مؤهل.'
          : 'A complete answer could not be generated right now. Try again, '
              'add knowledge to the local database, or place a GGUF model in '
              'the models folder to enable smart generation. This is general '
              'information and is not a substitute for a licensed physician.',
      fallback: true,
    );
  }

  String _greetingReply(bool isArabic) {
    return isArabic
        ? 'مرحباً! أنا المساعد الطبي المحلي. اسأل سؤالك الطبي أو العام '
            'بالعربية أو الإنجليزية وسأحاول الإجابة اعتماداً على قاعدة '
            'المعرفة المحلية. تذكّر: إجاباتي إرشادية ولا تغني عن استشارة '
            'طبيب مؤهل.'
        : 'Hello! I am the offline medical assistant. Ask your medical or '
            'general question in Arabic or English and I will answer using '
            'the local knowledge base. Remember: my replies are informational '
            'and do not replace a licensed physician.';
  }
}
