/// Text chunking for the local knowledge base.
///
/// Splits documents into retrieval-friendly chunks while respecting paragraph
/// and sentence boundaries in Arabic and English, guarantees forward progress
/// (no infinite loops), never cuts mid-word when a boundary is available, and
/// keeps a configurable overlap between consecutive chunks so that answers
/// spanning a boundary are still retrievable.
class SlidingWindowChunker {
  final int maxCharacters;
  final int overlapCharacters;

  const SlidingWindowChunker({
    this.maxCharacters = 1200,
    this.overlapCharacters = 180,
  });

  /// Sentence-end punctuation in Arabic and English.
  static final RegExp _sentenceEnd = RegExp(r'[.!?؟۔]+');

  /// Weaker boundaries: Arabic/English commas, semicolons.
  static final RegExp _clauseEnd = RegExp(r'[،,;؛]+');

  /// Any whitespace run.
  static final RegExp _space = RegExp(r'\s+');

  List<String> split(String text) {
    if (text.trim().isEmpty) return const [];
    if (maxCharacters <= overlapCharacters) {
      throw ArgumentError(
        'maxCharacters must be greater than overlapCharacters',
      );
    }

    // Preserve paragraph breaks, collapse everything else.
    final normalized = text
        .replaceAll(RegExp(r'\r\n?'), '\n')
        .trim();
    final paragraphs = normalized
        .split(RegExp(r'\n{2,}'))
        .map((p) => p.replaceAll(_space, ' ').trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);

    final chunks = <String>[];
    for (final paragraph in paragraphs) {
      if (paragraph.length <= maxCharacters) {
        _add(chunks, paragraph);
      } else {
        for (final piece in _slidingWindow(paragraph)) {
          _add(chunks, piece);
        }
      }
    }
    return _mergeSmall(chunks);
  }

  /// Slides a window over a single (possibly very long) paragraph, preferring
  /// sentence boundaries, then clause boundaries, then whitespace, and only
  /// then a hard cut.
  List<String> _slidingWindow(String paragraph) {
    final result = <String>[];
    var start = 0;
    final len = paragraph.length;

    while (start < len) {
      var end = start + maxCharacters;
      if (end >= len) {
        end = len;
      } else {
        end = _boundaryBefore(paragraph, start, end) ?? end;
      }
      // Guarantees forward progress for pathological configurations.
      if (end <= start) end = start + 1;
      if (end > len) end = len;

      final chunk = paragraph.substring(start, end).trim();
      if (chunk.isNotEmpty) result.add(chunk);
      if (end >= len) break;

      var next = end - overlapCharacters;
      if (next <= start) next = end; // overlap larger than the window
      start = next;
    }
    return result;
  }

  /// Returns the best split position in [floor, hardEnd), scanning from the
  /// strongest boundary class to the weakest. Returns null when no suitable
  /// boundary exists (caller performs a hard cut).
  int? _boundaryBefore(String text, int start, int hardEnd) {
    final floor = start + (maxCharacters * 0.55).floor();
    if (hardEnd >= text.length) return null;
    for (final pattern in [_sentenceEnd, _clauseEnd, _space]) {
      int? best;
      for (final m in pattern.allMatches(text, start)) {
        if (m.end > hardEnd) break;
        if (m.end > floor) best = m.end;
      }
      if (best != null) return best;
    }
    return null;
  }

  void _add(List<String> chunks, String chunk) {
    final trimmed = chunk.trim();
    if (trimmed.isNotEmpty) chunks.add(trimmed);
  }

  /// Merges undersized tail fragments into their predecessor so downstream
  /// embedding/retrieval never operates on slivers.
  List<String> _mergeSmall(List<String> chunks) {
    final threshold = maxCharacters ~/ 4;
    if (threshold <= 0 || chunks.length < 2) return chunks;
    final merged = <String>[];
    for (final chunk in chunks) {
      final last = merged.isEmpty ? null : merged.last;
      if (last != null &&
          chunk.length < threshold &&
          last.length + chunk.length + 1 <= maxCharacters + overlapCharacters) {
        merged[merged.length - 1] = '$last $chunk';
      } else {
        merged.add(chunk);
      }
    }
    return merged;
  }
}
