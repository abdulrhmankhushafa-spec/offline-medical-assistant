import 'dart:math';

import '../../core/utils/chunking.dart';
import '../../data/repositories/medical_repository.dart';

/// Chunks, deduplicates, batch-inserts and embeds knowledge text.
///
/// All heavy work happens on the sqflite background thread (batched
/// transaction) and pure-Dart compute paths — the UI only awaits futures, so
/// importing a large document never freezes the interface.
class KnowledgeIngestionService {
  final MedicalRepository repository;
  final SlidingWindowChunker chunker;

  /// Rows per transaction: big enough to be fast, small enough to keep the
  /// main thread responsive and transactions short.
  static const int batchSize = 100;

  KnowledgeIngestionService(
    this.repository, {
    this.chunker = const SlidingWindowChunker(),
  });

  /// Ingests [text] under [sourceName].
  ///
  /// Returns the number of *new* chunks actually stored (content-hash
  /// deduplication makes re-imports idempotent). [onProgress] reports
  /// (done, total) as batches commit.
  Future<int> ingestText(
    String text, {
    required String sourceName,
    void Function(int done, int total)? onProgress,
  }) async {
    final chunks = chunker.split(text);
    if (chunks.isEmpty) return 0;

    var inserted = 0;
    var done = 0;
    for (var i = 0; i < chunks.length; i += batchSize) {
      final slice = chunks.sublist(i, min(i + batchSize, chunks.length));
      inserted += await repository.addKnowledgeBatch(
        contents: slice,
        source: sourceName,
      );
      done = min(i + slice.length, chunks.length);
      onProgress?.call(done, chunks.length);
    }

    // Self-heals missing embeddings (fresh rows or interrupted imports).
    try {
      await repository.embedMissingChunks();
    } catch (_) {
      // Embeddings are an optimization; retrieval still works lexically.
    }
    return inserted;
  }

  /// Seeds the bundled reference text exactly once, guarded by a database
  /// flag so restarts never duplicate content. Returns true when the seed
  /// was ingested on this call.
  Future<bool> ensureSeeded(String seedText, {String sourceName = 'الدليل الطبي المدمج'}) async {
    try {
      final already = await repository.getFlag('seed_v1');
      if (already == '1') return false;
      await ingestText(seedText, sourceName: sourceName);
      await repository.setFlag('seed_v1', '1');
      return true;
    } catch (_) {
      // Never let seeding break startup; the next launch retries.
      return false;
    }
  }
}
