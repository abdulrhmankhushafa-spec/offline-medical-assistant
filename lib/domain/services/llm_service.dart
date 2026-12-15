import 'dart:async';

import 'package:lib_llama_cpp/lib_llama_cpp.dart';

/// Thrown when the local model finished but produced no usable text — callers
/// switch to their fallback path instead of showing an empty bubble.
class LlmEmptyResponseException implements Exception {
  final String message;
  LlmEmptyResponseException([this.message = 'النموذج أرجع نصاً فارغاً.']);
  @override
  String toString() => message;
}

/// Local GGUF inference facade with streaming generation, idle timeouts and
/// a non-streaming fallback — the UI never freezes and never receives an
/// empty answer.
class LocalLlmService {
  LlamaOpenAIClient? _client;
  String? _modelPath;

  bool get isReady => _client != null;
  String? get modelPath => _modelPath;

  Future<void> load(String modelPath) async {
    if (_client != null && _modelPath == modelPath) return;
    _client = LlamaOpenAIClient(models: {
      'local': LlamaModelConfig(modelPath: modelPath),
    });
    _modelPath = modelPath;
  }

  /// Generates a reply for [prompt].
  ///
  /// * Streams deltas to [onDelta] when the engine supports it, otherwise
  ///   falls back to a single-shot request.
  /// * [firstTokenTimeout] covers cold model load; [idleTimeout] covers a
  ///   stalled stream between tokens.
  /// * Never resolves with an empty/blank string.
  Future<String> generate(
    String prompt, {
    void Function(String delta)? onDelta,
    Duration firstTokenTimeout = const Duration(seconds: 180),
    Duration idleTimeout = const Duration(seconds: 60),
    int? maxOutputTokens,
    double temperature = 0.25,
  }) async {
    final client = _client;
    if (client == null) {
      throw StateError('النموذج المحلي غير محمل.');
    }

    String text;
    try {
      text = await _generateStreaming(
        client,
        prompt,
        onDelta,
        firstTokenTimeout,
        idleTimeout,
        maxOutputTokens,
        temperature,
      );
    } on TimeoutException {
      rethrow;
    } catch (_) {
      // Streaming unavailable or failed mid-way: single-shot retry.
      text = await _generateOnce(
        client,
        prompt,
        maxOutputTokens,
        temperature,
      ).timeout(firstTokenTimeout);
    }

    final trimmed = _clean(text);
    if (trimmed.isEmpty) throw LlmEmptyResponseException();
    return trimmed;
  }

  Future<String> _generateStreaming(
    LlamaOpenAIClient client,
    String prompt,
    void Function(String delta)? onDelta,
    Duration firstTokenTimeout,
    Duration idleTimeout,
    int? maxOutputTokens,
    double temperature,
  ) async {
    final buffer = StringBuffer();
    final iterator = StreamIterator<LlamaResponseStreamEvent>(
      client.responses.stream(
        model: 'local',
        input: prompt,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
      ),
    );
    var idle = firstTokenTimeout;
    try {
      while (true) {
        final hasEvent = await iterator.moveNext().timeout(idle);
        if (!hasEvent) break;
        idle = idleTimeout;
        final event = iterator.current;
        switch (event) {
          case LlamaResponseOutputTextDelta(:final delta):
            if (delta.isNotEmpty) {
              buffer.write(delta);
              onDelta?.call(delta);
            }
          case LlamaResponseOutputTextDone(:final text):
            if (text.isNotEmpty && buffer.isEmpty) buffer.write(text);
          case LlamaResponseCompleted(:final response):
            if (buffer.isEmpty && response.outputText.isNotEmpty) {
              buffer.write(response.outputText);
            }
          case LlamaResponseFailed(:final error):
            if (buffer.isEmpty) {
              throw StateError(error.message);
            }
          default:
            break;
        }
      }
    } finally {
      await iterator.cancel();
    }
    return buffer.toString();
  }

  Future<String> _generateOnce(
    LlamaOpenAIClient client,
    String prompt,
    int? maxOutputTokens,
    double temperature,
  ) async {
    final response = await client.responses.create(
      model: 'local',
      input: prompt,
      maxOutputTokens: maxOutputTokens,
      temperature: temperature,
    );
    return response.outputText;
  }

  /// Strips wrapping quotes/artifacts some chat templates add, and collapses
  /// runs of blank lines.
  static String _clean(String text) {
    var result = text.trim();
    if (result.length >= 2) {
      final first = result[0];
      final last = result[result.length - 1];
      if ((first == '"' && last == '"') ||
          (first == '“' && last == '”') ||
          (first == '«' && last == '»') ||
          (first == "'" && last == "'")) {
        result = result.substring(1, result.length - 1).trim();
      }
    }
    result = result.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return result;
  }

  void dispose() {
    _client = null;
    _modelPath = null;
  }
}
