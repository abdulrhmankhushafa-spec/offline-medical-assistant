import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_medical_assistant/core/utils/rank_fusion.dart';
import 'package:offline_medical_assistant/data/models/models.dart';
import 'package:offline_medical_assistant/domain/services/answer_service.dart';
import 'package:offline_medical_assistant/domain/services/llm_service.dart';
import 'package:offline_medical_assistant/domain/services/query_understanding.dart';
import 'package:offline_medical_assistant/domain/services/vector_service.dart';

KnowledgeChunk chunk(String id, String content, {String source = 'مصدر'}) {
  return KnowledgeChunk(
    id: id,
    content: content,
    source: source,
    addedDate: DateTime(2026, 1, 1),
  );
}

void main() {
  group('QueryUnderstanding', () {
    test('normalizes Arabic diacritics and alef variants', () {
      final normalized =
          QueryUnderstanding.normalize('الأَدْوِيَة المُفَضَّلة');
      expect(normalized, isNot(contains('\u064B')));
      expect(normalized.startsWith('الادويه'), isTrue);
    });

    test('detects language of Arabic and English questions', () {
      expect(QueryUnderstanding.detectLanguage('ما هي أعراض الحمى'), 'ar');
      expect(QueryUnderstanding.detectLanguage('What is a fever?'), 'en');
      expect(QueryUnderstanding.detectLanguage('مرحبا hello'), 'ar');
    });

    test('extracts medical terms and drops stopwords', () {
      final terms = QueryUnderstanding.extractSearchTerms('ما هي أعراض الحمى؟');
      expect(terms, contains('اعراض'));
      expect(terms, contains(QueryUnderstanding.normalize('الحمى')));
      expect(terms, isNot(contains('ما')));
      expect(terms, isNot(contains('هي')));
    });

    test('classifies intent: greeting vs medical vs general', () {
      expect(
        QueryUnderstanding.analyze('مرحبا').kind,
        QueryKind.greeting,
      );
      expect(
        QueryUnderstanding.analyze('عندي صداع شديد').kind,
        QueryKind.medical,
      );
      expect(
        QueryUnderstanding.analyze('مرحبا عندي صداع').kind,
        QueryKind.medical,
        reason: 'medical intent must win over a greeting prefix',
      );
      expect(
        QueryUnderstanding.analyze('what is the boiling point of water').kind,
        QueryKind.general,
      );
    });
  });

  group('RankFusion', () {
    test('fuses overlapping ranked lists with RRF', () {
      final a = [chunk('1', 'a'), chunk('2', 'b'), chunk('3', 'c')];
      final b = [chunk('2', 'b'), chunk('4', 'd')];
      final fused = RankFusion.fuse([a, b], limit: 4);

      expect(fused, isNotEmpty);
      expect(fused.first.id, '2', reason: 'appears in both lists');
      expect(fused.map((c) => c.id).toSet().length, fused.length,
          reason: 'no duplicates in the fused result');
    });

    test('respects the limit and keeps ids unique', () {
      final a = [chunk('1', 'a'), chunk('2', 'b'), chunk('3', 'c')];
      final b = [chunk('3', 'c'), chunk('4', 'd'), chunk('5', 'e')];
      final fused = RankFusion.fuse([a, b], limit: 3);
      expect(fused.length, 3);
      expect(fused.map((c) => c.id).toSet().length, 3);
    });

    test('empty inputs produce an empty fusion', () {
      expect(RankFusion.fuse([[], []]), isEmpty);
    });
  });

  group('VectorService embeddings', () {
    test('is deterministic and L2-normalized', () {
      final v1 = VectorService.embed('التهاب الحلق والسعال');
      final v2 = VectorService.embed('التهاب الحلق والسعال');
      expect(v1.length, VectorService.dimensions);
      expect(v1, v2);

      double norm = 0;
      for (final x in v1) {
        norm += x * x;
      }
      expect(sqrt(norm), closeTo(1, 0.001));
    });

    test('similar texts score higher than unrelated ones', () {
      final query = VectorService.embed('علاج الحمى للأطفال');
      final related = VectorService.embed('التعامل مع الحمى عند الأطفال');
      final unrelated = VectorService.embed('history of roman architecture');

      final relatedScore = VectorService.cosineSimilarity(query, related);
      final unrelatedScore = VectorService.cosineSimilarity(query, unrelated);
      expect(relatedScore, greaterThan(unrelatedScore));
    });

    test('works for English questions too', () {
      final query = VectorService.embed('signs of dehydration in children');
      final related = VectorService.embed('dehydration symptoms children');
      final unrelated = VectorService.embed('cooking pasta recipes');
      expect(
        VectorService.cosineSimilarity(query, related),
        greaterThan(VectorService.cosineSimilarity(query, unrelated)),
      );
    });

    test('scoreBlobs matches inline scoring', () {
      final blobs = [
        VectorService.encodeVector(
          VectorService.embed('ارتفاع حرارة الجسم عند الحمى'),
        ),
        VectorService.encodeVector(VectorService.embed('كسر عظم')),
        VectorService.encodeVector(VectorService.embed('traffic laws')),
      ];
      final query = VectorService.embed('ارتفاع حرارة الجسم');
      final scores = VectorService.scoreBlobs(blobs, query);
      expect(scores.length, 3);
      expect(scores[0], greaterThan(scores[1]));
      expect(scores[0], greaterThan(scores[2]));
    });
  });

  group('AnswerService fallbacks (no model loaded)', () {
    final service = AnswerService(LocalLlmService());

    test('never returns an empty answer — with context', () async {
      final result = await service.answer(
        question: 'كيف أتعامل مع الحمى؟',
        context: [
          chunk('1', 'الحمى تبدأ فوق 38 درجة، اشرب سوائل واسترح.'),
        ],
      );
      expect(result.text.trim(), isNotEmpty);
      expect(result.usedModel, isFalse);
      expect(result.usedKnowledge, isTrue);
      expect(result.fallback, isTrue);
      expect(result.sources, contains('مصدر'));
      expect(result.text, contains('[1]'));
    });

    test('never returns an empty answer — without context', () async {
      final result = await service.answer(question: 'ما هي الدورة الدموية؟');
      expect(result.text.trim(), isNotEmpty);
      expect(result.usedKnowledge, isFalse);
      expect(result.fallback, isTrue);
    });

    test('greeting without model gets a friendly reply', () async {
      final result = await service.answer(question: 'مرحبا');
      expect(result.text.trim(), isNotEmpty);
      expect(result.text, contains('مرحباً'));
    });

    test('English questions fall back in English', () async {
      final result = await service.answer(question: 'how do I treat a burn?');
      expect(result.text.trim(), isNotEmpty);
      expect(RegExp(r'[A-Za-z]{4}').hasMatch(result.text), isTrue);
    });
  });
}
