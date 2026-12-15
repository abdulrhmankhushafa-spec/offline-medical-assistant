/// Reciprocal Rank Fusion (RRF) for combining ranked retrieval lists.
///
/// RRF is parameter-free and robust: it does not require the lexical (FTS/BM25)
/// and semantic (vector) scores to be calibrated against each other, which
/// makes the hybrid retriever stable across corpora of different sizes.
library;

import '../../data/models/models.dart';

class RankFusion {
  RankFusion._();

  /// Standard smoothing constant from the RRF literature.
  static const int defaultRankSmoothing = 60;

  /// Fuses several ranked lists ([rankedLists], best result first) into a
  /// single ranking. Duplicates across lists are merged and contribute once
  /// per list. Ties are broken deterministically by chunk id.
  static List<KnowledgeChunk> fuse(
    List<List<KnowledgeChunk>> rankedLists, {
    int limit = 8,
    int rankSmoothing = defaultRankSmoothing,
  }) {
    final scores = <String, double>{};
    final items = <String, KnowledgeChunk>{};

    for (final list in rankedLists) {
      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        items[item.id] = item;
        scores[item.id] =
            (scores[item.id] ?? 0) + 1.0 / (rankSmoothing + i + 1);
      }
    }

    final ids = scores.keys.toList()
      ..sort((a, b) {
        final diff = (scores[b] ?? 0) - (scores[a] ?? 0);
        if (diff != 0) return diff > 0 ? 1 : -1;
        return a.compareTo(b);
      });

    return ids.take(limit).map((id) {
      final base = items[id]!;
      return KnowledgeChunk(
        id: base.id,
        content: base.content,
        source: base.source,
        addedDate: base.addedDate,
        score: scores[id] ?? 0,
      );
    }).toList(growable: false);
  }
}
