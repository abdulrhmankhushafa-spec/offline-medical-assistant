import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/database_helper.dart';
import '../../core/security/password_hasher.dart';
import '../../core/utils/rank_fusion.dart';
import '../../data/models/models.dart';
import '../../domain/services/query_understanding.dart';
import '../../domain/services/vector_service.dart';

/// Data access layer: conversations, messages, knowledge, embeddings, search
/// and local accounts.
///
/// Retrieval highlights:
/// * lexical leg: FTS5 with prefix queries (Arabic-aware), LIKE fallbacks;
/// * semantic leg: deterministic local embeddings scored in a background
///   isolate for corpora above a small threshold;
/// * fusion: Reciprocal Rank Fusion (see [RankFusion]);
/// * a small in-memory cache absorbs repeated queries from the UI.
class MedicalRepository {
  final DatabaseHelper dbHelper;
  final Uuid _uuid = const Uuid();

  /// Cached hybrid results, cleared whenever knowledge changes.
  static const int _cacheLimit = 64;
  final Map<String, List<KnowledgeChunk>> _searchCache = {};

  MedicalRepository(this.dbHelper);

  // --------------------------------------------------------------------------
  // Conversations & messages
  // --------------------------------------------------------------------------

  Future<String> createConversation(String title) async {
    final db = await dbHelper.database;
    final now = DateTime.now().toIso8601String();
    final id = _uuid.v4();
    await db.insert('conversations', {
      'id': id,
      'title': title.trim().isEmpty ? 'محادثة جديدة' : title.trim(),
      'created_at': now,
      'last_updated': now,
    });
    return id;
  }

  Future<void> addMessage({
    required String conversationId,
    required String content,
    required String senderType,
  }) async {
    final db = await dbHelper.database;
    await db.insert('messages', {
      'id': _uuid.v4(),
      'conversation_id': conversationId,
      'content': content,
      'sender_type': senderType,
      'timestamp': DateTime.now().toIso8601String(),
    });
    await db.update(
      'conversations',
      {'last_updated': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [conversationId],
    );
  }

  Future<List<Message>> messages(String conversationId) async {
    final db = await dbHelper.database;
    final rows = await db.query(
      'messages',
      where: 'conversation_id = ?',
      whereArgs: [conversationId],
      orderBy: 'timestamp ASC',
    );
    return rows
        .map(
          (r) => Message(
            id: r['id'] as String,
            conversationId: r['conversation_id'] as String,
            content: r['content'] as String,
            senderType: r['sender_type'] as String,
            timestamp: DateTime.parse(r['timestamp'] as String),
          ),
        )
        .toList();
  }

  // --------------------------------------------------------------------------
  // Knowledge & embeddings
  // --------------------------------------------------------------------------

  /// Inserts many chunks in one transaction. Chunk ids are content hashes so
  /// re-importing the same document is a no-op. Returns the number of newly
  /// inserted rows.
  Future<int> addKnowledgeBatch({
    required List<String> contents,
    required String source,
  }) async {
    if (contents.isEmpty) return 0;
    final db = await dbHelper.database;
    final now = DateTime.now().toIso8601String();
    final batch = db.batch();
    for (final content in contents) {
      final id = _chunkId(source, content);
      batch.insert(
        'medical_knowledge',
        {
          'id': id,
          'content_chunk': content,
          'source_name': source,
          'added_date': now,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    final results = await batch.commit(noResult: false);
    _searchCache.clear();
    var inserted = 0;
    for (final row in results) {
      if (row is int && row > 0) inserted++;
    }
    return inserted;
  }

  Future<void> addKnowledge({required String content, required String source}) =>
      addKnowledgeBatch(contents: [content], source: source);

  static String _chunkId(String source, String content) =>
      sha256.convert(utf8.encode('$source\u0000$content')).toString();

  Future<void> addEmbedding({
    required String chunkId,
    required List<double> vector,
  }) async {
    final db = await dbHelper.database;
    await db.insert('embeddings', {
      'id': _uuid.v4(),
      'chunk_id': chunkId,
      'vector_data': VectorService.encodeVector(vector),
      'dimensions': vector.length,
    });
  }

  /// Computes and stores embeddings for every chunk that does not have one.
  /// Returns the number of embeddings created.
  Future<int> embedMissingChunks() async {
    final db = await dbHelper.database;
    final rows = await db.rawQuery('''
      SELECT k.id, k.content_chunk
      FROM medical_knowledge k
      LEFT JOIN embeddings e ON e.chunk_id = k.id
      WHERE e.chunk_id IS NULL
    ''');
    if (rows.isEmpty) return 0;
    final batch = db.batch();
    for (final row in rows) {
      final content = row['content_chunk'] as String? ?? '';
      if (content.isEmpty) continue;
      final vector = VectorService.embed(content);
      batch.insert('embeddings', {
        'id': _uuid.v4(),
        'chunk_id': row['id'] as String,
        'vector_data': VectorService.encodeVector(vector),
        'dimensions': vector.length,
      });
    }
    await batch.commit(noResult: true);
    _searchCache.clear();
    return rows.length;
  }

  Future<int> countKnowledge() async {
    final db = await dbHelper.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM medical_knowledge',
    );
    return (result.first['c'] as num?)?.toInt() ?? 0;
  }

  // --------------------------------------------------------------------------
  // Search
  // --------------------------------------------------------------------------

  /// Builds a safe FTS5 MATCH expression: quoted prefix tokens joined with
  /// OR, limited to the most informative terms. Returns null when the query
  /// carries no usable token (caller switches to LIKE).
  static String? buildFtsQuery(String input) {
    // Match both the normalized spelling and the raw spelling so Arabic
    // hamza/alef/ya variants hit the corpus either way.
    final terms = <String>{
      ...QueryUnderstanding.extractSearchTerms(input, maxTerms: 8),
      ...QueryUnderstanding.extractRawTerms(input, maxTerms: 8),
    }.where((t) => t.length > 1).toList(growable: false);
    if (terms.isEmpty) return null;
    final tokens = terms
        .map((t) => '"${t.replaceAll('"', '')}"*')
        .join(' OR ');
    return tokens;
  }

  Future<List<KnowledgeChunk>> searchFts(String query, {int limit = 8}) async {
    final db = await dbHelper.database;
    final normalized = QueryUnderstanding.normalize(query);

    // 1) FTS5 prefix search when available.
    if (await dbHelper.isFts5Available()) {
      final matchQuery = buildFtsQuery(query);
      if (matchQuery != null) {
        try {
          final rows = await db.rawQuery(
            '''
            SELECT k.id, k.content_chunk, k.source_name, k.added_date,
                   bm25(medical_knowledge_fts) AS score
            FROM medical_knowledge_fts f
            JOIN medical_knowledge k ON k.rowid = f.rowid
            WHERE medical_knowledge_fts MATCH ?
            ORDER BY bm25(medical_knowledge_fts)
            LIMIT ?
          ''',
            [matchQuery, limit],
          );
          final chunks = _rowsToChunks(rows, withScore: true);
          if (chunks.isNotEmpty) return chunks;
        } catch (_) {
          // Malformed MATCH on exotic inputs — fall through to LIKE.
        }
      }
    }

    // 2) LIKE on the normalized phrase.
    if (normalized.isNotEmpty) {
      final rows = await db.query(
        'medical_knowledge',
        where: 'content_chunk LIKE ?',
        whereArgs: ['%$normalized%'],
        limit: limit,
      );
      final chunks = _rowsToChunks(rows);
      if (chunks.isNotEmpty) return chunks;
    }

    // 3) Conjunctive LIKE over individual terms (better precision).
    final terms = QueryUnderstanding.extractSearchTerms(query, maxTerms: 5);
    if (terms.isNotEmpty) {
      final where = List.filled(terms.length, 'content_chunk LIKE ?').join(' AND ');
      final args = terms.map((t) => '%$t%').toList();
      try {
        final rows = await db.query(
          'medical_knowledge',
          where: where,
          whereArgs: args,
          limit: limit,
        );
        return _rowsToChunks(rows);
      } catch (_) {
        return const [];
      }
    }
    return const [];
  }

  List<KnowledgeChunk> _rowsToChunks(
    List<Map<String, Object?>> rows, {
    bool withScore = false,
  }) {
    final chunks = <KnowledgeChunk>[];
    for (final r in rows) {
      final addedRaw = r['added_date'] as String?;
      chunks.add(
        KnowledgeChunk(
          id: r['id'] as String,
          content: r['content_chunk'] as String,
          source: r['source_name'] as String,
          addedDate: addedRaw == null ? DateTime.now() : DateTime.parse(addedRaw),
          score: withScore ? ((r['score'] as num?)?.toDouble() ?? 0) : 0,
        ),
      );
    }
    return chunks;
  }

  Future<List<KnowledgeChunk>> semanticSearch(
    List<double> queryVector, {
    int limit = 8,
  }) async {
    if (queryVector.isEmpty) return const [];
    final db = await dbHelper.database;
    final rows = await db.rawQuery('''
      SELECT e.chunk_id, e.vector_data, k.content_chunk, k.source_name, k.added_date
      FROM embeddings e
      JOIN medical_knowledge k ON k.id = e.chunk_id
    ''');
    if (rows.isEmpty) return const [];

    final blobs = <List<int>>[];
    final meta = <(String, String, String)>[];
    for (final r in rows) {
      final blob = r['vector_data'];
      if (blob is! List<int>) continue;
      blobs.add(blob);
      meta.add((
        r['chunk_id'] as String,
        r['content_chunk'] as String,
        r['source_name'] as String,
      ));
    }
    if (blobs.isEmpty) return const [];

    // Heavy decode + scoring runs off the UI thread for real corpora.
    final scores = await VectorService.scoreBlobsInBackground(blobs, queryVector);

    final ranked = <(int, double)>[];
    for (var i = 0; i < scores.length; i++) {
      ranked.add((i, scores[i]));
    }
    ranked.sort((a, b) => b.$2.compareTo(a.$2));

    final now = DateTime.now();
    final top = <KnowledgeChunk>[];
    for (final (index, score) in ranked.take(limit)) {
      final (id, content, source) = meta[index];
      top.add(
        KnowledgeChunk(
          id: id,
          content: content,
          source: source,
          addedDate: now,
          score: score,
        ),
      );
    }
    return top;
  }

  /// Hybrid retrieval: lexical (FTS5/LIKE) + semantic (local embeddings),
  /// fused with Reciprocal Rank Fusion. Never throws; a failing leg simply
  /// contributes nothing.
  Future<List<KnowledgeChunk>> hybridSearch(
    String query, {
    List<double>? queryVector,
    int limit = 8,
  }) async {
    final cacheKey = '$query\u0000$limit';
    final cached = _searchCache[cacheKey];
    if (cached != null) return cached;

    final vector = queryVector ?? VectorService.embed(query);
    final results = await Future.wait([
      _guard(() => searchFts(query, limit: limit * 2)),
      _guard(() => semanticSearch(vector, limit: limit * 2)),
    ]);
    final fused = RankFusion.fuse(results, limit: limit);

    if (_searchCache.length >= _cacheLimit) _searchCache.clear();
    _searchCache[cacheKey] = fused;
    return fused;
  }

  Future<List<KnowledgeChunk>> _guard(
    Future<List<KnowledgeChunk>> Function() run,
  ) async {
    try {
      return await run().timeout(const Duration(seconds: 6));
    } catch (_) {
      return const [];
    }
  }

  // --------------------------------------------------------------------------
  // Flags (seeding, FTS detection markers)
  // --------------------------------------------------------------------------

  Future<String?> getFlag(String key) => dbHelper.getFlag(key);
  Future<void> setFlag(String key, String value) => dbHelper.setFlag(key, value);

  // --------------------------------------------------------------------------
  // Local accounts (encryption/security layer integration)
  // --------------------------------------------------------------------------

  /// Creates a local user with a PBKDF2-hashed password. Returns the new
  /// user id, or null when the username already exists.
  Future<String?> createUser({
    required String username,
    required String password,
    String roleId = 'user',
  }) async {
    final name = username.trim();
    if (name.isEmpty || password.isEmpty) return null;
    final db = await dbHelper.database;
    final existing = await db.query(
      'users',
      columns: ['id'],
      where: 'username = ?',
      whereArgs: [name],
      limit: 1,
    );
    if (existing.isNotEmpty) return null;

    final salt = PasswordHasher.createSalt();
    final hash = PasswordHasher.hash(password, salt);
    final id = _uuid.v4();
    await db.insert('users', {
      'id': id,
      'username': name,
      'password_hash': hash,
      'password_salt': salt,
      'is_active': 1,
      'created_at': DateTime.now().toIso8601String(),
    });
    await db.insert(
      'user_roles',
      {'user_id': id, 'role_id': roleId},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return id;
  }

  /// Verifies credentials in constant time. Unknown users still burn a hash
  /// computation to keep timing uniform.
  Future<bool> verifyUser({
    required String username,
    required String password,
  }) async {
    final db = await dbHelper.database;
    final rows = await db.query(
      'users',
      where: 'username = ? AND is_active = 1',
      whereArgs: [username.trim()],
      limit: 1,
    );
    if (rows.isEmpty) {
      final salt = PasswordHasher.createSalt();
      PasswordHasher.hash(password, salt);
      return false;
    }
    final row = rows.first;
    return PasswordHasher.verify(
      password,
      row['password_salt'] as String,
      row['password_hash'] as String,
    );
  }
}
