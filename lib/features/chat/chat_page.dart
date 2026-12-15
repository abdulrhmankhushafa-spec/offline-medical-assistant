import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat_controller.dart';

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _inputIsLtr = false;

  static final RegExp _latin = RegExp(r'^\s*[A-Za-z]');
  static final RegExp _arabic = RegExp(r'[\u0621-\u064A]');

  @override
  void initState() {
    super.initState();
    // Kick off seeding + model loading without blocking the first frame.
    Future.microtask(() => ref.read(chatControllerProvider.notifier).initialize());
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _submit() async {
    final value = _controller.text.trim();
    if (value.isEmpty) return;

    _controller.clear();
    setState(() => _inputIsLtr = false);
    await ref.read(chatControllerProvider.notifier).send(value);
    if (!mounted) return;
    _scrollToBottom();
  }

  Future<void> _askSuggestion(String question) async {
    if (question.trim().isEmpty) return;
    await ref.read(chatControllerProvider.notifier).send(question);
    if (!mounted) return;
    _scrollToBottom();
  }

  Future<void> _importKnowledge() async {
    final titleController = TextEditingController(text: 'معرفة يدوية');
    final bodyController = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text(
          'إضافة معرفة إلى القاعدة المحلية',
          textDirection: TextDirection.rtl,
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                textDirection: TextDirection.rtl,
                decoration: const InputDecoration(
                  labelText: 'المصدر (اسم الكتاب/الملاحظة)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: bodyController,
                textDirection: TextDirection.rtl,
                minLines: 5,
                maxLines: 12,
                decoration: const InputDecoration(
                  labelText: 'النص الطبي (يُقطَّع تلقائياً)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      titleController.dispose();
      bodyController.dispose();
      return;
    }
    final sourceTitle = titleController.text;
    final sourceBody = bodyController.text;
    titleController.dispose();
    bodyController.dispose();
    try {
      final count = await ref
          .read(chatControllerProvider.notifier)
          .importKnowledge(sourceBody, sourceTitle);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            count > 0
                ? 'تمت إضافة $count مقطعاً جديداً إلى قاعدة المعرفة.'
                : 'لا نص جديد (المحتوى مكرر أو فارغ).',
            textDirection: TextDirection.rtl,
          ),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'تعذرت إضافة المعرفة حالياً، حاول مجدداً.',
            textDirection: TextDirection.rtl,
          ),
        ),
      );
    }
  }

  TextDirection _directionFor(String text) {
    if (_arabic.hasMatch(text)) return TextDirection.rtl;
    if (_latin.hasMatch(text)) return TextDirection.ltr;
    return TextDirection.rtl;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final colorScheme = Theme.of(context).colorScheme;

    // Keep the newest content (streaming included) in view.
    if (state.streaming || state.busy) _scrollToBottom();

    return Scaffold(
      appBar: AppBar(
        title: const Text('المساعد الطبي المحلي'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'محادثة جديدة',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: state.busy
                ? null
                : () =>
                    ref.read(chatControllerProvider.notifier).startNewConversation(),
          ),
          IconButton(
            tooltip: 'إضافة معرفة',
            icon: const Icon(Icons.library_add_outlined),
            onPressed: state.busy ? null : _importKnowledge,
          ),
        ],
      ),
      body: Column(
        children: [
          // Status strip: integration feedback for every layer of the app.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            child: Text(
              'المعرفة: ${state.knowledgeCount} مقطع'
              ' • '
              'النموذج الذكي: ${state.modelReady ? 'جاهز' : 'غير محمّل'}',
              textDirection: TextDirection.rtl,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Expanded(
            child: state.messages.isEmpty
                ? _buildEmptyState(colorScheme)
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: state.messages.length,
                    itemBuilder: (context, index) {
                      final message = state.messages[index];
                      final role = message['role'] ?? 'assistant';
                      final content = message['content'] ?? '';
                      final sources = message['sources'];
                      final isUser = role == 'user';
                      final isSystem = role == 'system';
                      final isStreamingLast = state.streaming &&
                          index == state.messages.length - 1 &&
                          !isUser;

                      return Align(
                        alignment: isUser
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(14),
                          constraints: const BoxConstraints(maxWidth: 340),
                          decoration: BoxDecoration(
                            color: isUser
                                ? colorScheme.primaryContainer
                                : isSystem
                                    ? colorScheme.errorContainer
                                    : colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                content.isEmpty && isStreamingLast
                                    ? '…'
                                    : content,
                                textDirection: _directionFor(content),
                              ),
                              if (isStreamingLast && content.isNotEmpty)
                                Text(
                                  '▌',
                                  style: TextStyle(
                                    color: colorScheme.primary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              if (sources != null && sources.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Divider(height: 1, color: colorScheme.outlineVariant),
                                const SizedBox(height: 6),
                                Text(
                                  'المصادر:\n$sources',
                                  textDirection: TextDirection.rtl,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: colorScheme.primary),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (state.busy)
            const LinearProgressIndicator(minHeight: 2),
          if (state.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      state.error!,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(color: colorScheme.error),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إخفاء',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () =>
                        ref.read(chatControllerProvider.notifier).dismissError(),
                  ),
                ],
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      textDirection:
                          _inputIsLtr ? TextDirection.ltr : TextDirection.rtl,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.newline,
                      onChanged: (value) {
                        final ltr = _latin.hasMatch(value) &&
                            !_arabic.hasMatch(value);
                        if (ltr != _inputIsLtr) {
                          setState(() => _inputIsLtr = ltr);
                        }
                      },
                      decoration: const InputDecoration(
                        hintText: 'اكتب سؤالك الطبي...',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: state.busy ? null : _submit,
                    icon: const Icon(Icons.send),
                    tooltip: 'إرسال',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme colorScheme) {
    const suggestions = [
      'ما هي أعراض الحمى وكيف أتعامل معها؟',
      'ماذا أفعل عند حدوث نزيف شديد؟',
      'What are the signs of dehydration?',
    ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.local_hospital_outlined,
                size: 70, color: colorScheme.primary),
            const SizedBox(height: 16),
            const Text(
              'مساعد طبي يعمل محلياً',
              textDirection: TextDirection.rtl,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'يمكن البحث في قاعدة المعرفة وتشغيل نموذج GGUF محلياً دون إرسال '
              'المحادثة إلى خادم خارجي.',
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final suggestion in suggestions)
                  ActionChip(
                    label: Text(
                      suggestion,
                      textDirection: _directionFor(suggestion),
                    ),
                    onPressed: () => _askSuggestion(suggestion),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
