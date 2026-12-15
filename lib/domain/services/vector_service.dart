import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

/// Vector helpers for the hybrid retriever.
///
/// In addition to cosine similarity and (de)serialization, this service
/// provides a deterministic feature-hashing embedding over word tokens and
/// character n-grams. It needs no model download, works for Arabic and
/// English alike, and produces stable vectors that can be persisted in SQLite
/// and compared across runs — which makes the "semantic" leg of the hybrid
/// search genuinely usable fully offline.
class VectorService {
  VectorService._();

  /// Dimensionality of the local embedding space.
  static const int dimensions = 128;

  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.isEmpty || b.isEmpty || a.length != b.length) return 0;
    double dot = 0, normA = 0, normB = 0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    final denom = sqrt(normA) * sqrt(normB);
    return denom == 0 ? 0 : dot / denom;
  }

  static List<double> decodeVector(List<int> bytes) {
    try {
      final text = utf8.decode(bytes);
      final values = (jsonDecode(text) as List).cast<num>();
      return values.map((e) => e.toDouble()).toList();
    } catch (_) {
      return [];
    }
  }

  static List<int> encodeVector(List<double> vector) =>
      utf8.encode(jsonEncode(vector));

  /// Strips Arabic diacritics/tatweel, folds alef/ya/ta-marbuta variants and
  /// lowercases Latin so queries and documents match regardless of
  /// orthographic variation.
  static String normalizeForEmbedding(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[\u064B-\u0652\u0670\u0640]'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll(RegExp(r'[^0-9\u0621-\u064A a-z]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Deterministic, model-free embedding (feature hashing of word tokens and
  /// character 3-grams), L2-normalized so cosine reduces to a dot product.
  static List<double> embed(String text) {
    final vector = List<double>.filled(dimensions, 0);
    final normalized = normalizeForEmbedding(text);
    if (normalized.isEmpty) return vector;

    for (final token in normalized.split(' ')) {
      if (token.isEmpty) continue;
      _accumulate(vector, 'w:$token', 1.0);
      if (token.length > 3) {
        for (var i = 0; i + 3 <= token.length; i++) {
          _accumulate(vector, 'g:${token.substring(i, i + 3)}', 0.4);
        }
      } else if (token.length == 3) {
        _accumulate(vector, 'g:$token', 0.6);
      }
    }

    double norm = 0;
    for (final value in vector) {
      norm += value * value;
    }
    norm = sqrt(norm);
    if (norm > 0) {
      for (var i = 0; i < vector.length; i++) {
        vector[i] /= norm;
      }
    }
    return vector;
  }

  static void _accumulate(List<double> vector, String feature, double weight) {
    final h = _fnv1a32(feature);
    final index = h % vector.length;
    final sign = ((h >> 16) & 1) == 0 ? 1.0 : -1.0;
    vector[index] += sign * weight;
  }

  /// 32-bit FNV-1a — identical output on every run and platform.
  static int _fnv1a32(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  /// Scores a whole embedding table against [query] and returns the raw
  /// similarity scores (index-aligned with [blobs]). Runs as a top-level
  /// function so callers can move it into a background isolate with
  /// [Isolate.run] and keep the UI responsive on large corpora.
  static List<double> scoreBlobs(List<List<int>> blobs, List<double> query) {
    final scores = List<double>.filled(blobs.length, 0);
    for (var i = 0; i < blobs.length; i++) {
      final vector = decodeVector(blobs[i]);
      scores[i] = cosineSimilarity(query, vector);
    }
    return scores;
  }

  /// Convenience wrapper: runs [scoreBlobs] in a background isolate.
  static Future<List<double>> scoreBlobsInBackground(
    List<List<int>> blobs,
    List<double> query,
  ) {
    if (blobs.length < 48) {
      // Tiny corpora are faster inline than the isolate round-trip.
      return Future.value(scoreBlobs(blobs, query));
    }
    return Isolate.run(() => scoreBlobs(blobs, query));
  }
}
