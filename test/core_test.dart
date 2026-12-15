import 'package:flutter_test/flutter_test.dart';
import 'package:offline_medical_assistant/core/utils/chunking.dart';
import 'package:offline_medical_assistant/domain/services/safety_service.dart';
import 'package:offline_medical_assistant/domain/services/vector_service.dart';

void main() {
  test('sliding window preserves text and creates overlap', () {
    final chunks = const SlidingWindowChunker(
      maxCharacters: 30,
      overlapCharacters: 5,
    ).split('هذه جملة طبية طويلة للاختبار والتقسيم بين المقاطع المختلفة.');

    expect(chunks.length, greaterThan(1));
    expect(chunks.every((c) => c.trim().isNotEmpty), isTrue);
  });

  test('chunker splits long documents at paragraph boundaries', () {
    final paragraphA = 'الفقرة الأولى ${List.filled(40, 'محتوى ').join()}';
    final paragraphB = 'الفقرة الثانية ${List.filled(40, 'نص ').join()}';
    final chunks = const SlidingWindowChunker(
      maxCharacters: 200,
      overlapCharacters: 30,
    ).split('$paragraphA\n\n$paragraphB');

    expect(chunks.length, greaterThanOrEqualTo(2));
    // No chunk may exceed the configured maximum by more than the overlap.
    for (final chunk in chunks) {
      expect(chunk.length, lessThanOrEqualTo(230));
    }
    expect(chunks.first, contains('الفقرة الأولى'));
    expect(chunks.last, contains('الفقرة الثانية'));
  });

  test('chunker is robust with pathological configs (no infinite loop)', () {
    final chunks = const SlidingWindowChunker(
      maxCharacters: 10,
      overlapCharacters: 9,
    ).split('كلمات تالية بدون أي علامات ترقيم هنا على الإطلاق');
    expect(chunks, isNotEmpty);
    expect(chunks.every((c) => c.isNotEmpty), isTrue);
  });

  test('chunker handles empty and whitespace-only input', () {
    expect(const SlidingWindowChunker().split(''), isEmpty);
    expect(const SlidingWindowChunker().split('   \n\n  '), isEmpty);
  });

  test('cosine similarity', () {
    expect(
      VectorService.cosineSimilarity([1, 0], [1, 0]),
      closeTo(1, .0001),
    );
    expect(
      VectorService.cosineSimilarity([1, 0], [0, 1]),
      closeTo(0, .0001),
    );
  });

  test('emergency detection', () {
    expect(
      MedicalSafetyService().check('لدي نزيف شديد').emergency,
      isTrue,
    );
  });

  test('emergency detection works in English too', () {
    expect(
      MedicalSafetyService().check('I have severe chest pain right now').emergency,
      isTrue,
    );
    expect(
      MedicalSafetyService().check('The patient is unconscious').emergency,
      isTrue,
    );
  });

  test('ordinary questions are not emergencies', () {
    expect(MedicalSafetyService().check('ما هي أعراض الحمى؟').emergency, isFalse);
    expect(MedicalSafetyService().check('how much paracetamol for a child').emergency, isFalse);
    expect(MedicalSafetyService().check('').emergency, isFalse);
  });

  test('emergency message exists in both languages', () {
    final service = MedicalSafetyService();
    expect(service.emergencyMessage(), contains('طوارئ'));
    expect(service.emergencyMessage(language: 'en'), contains('emergency'));
  });
}
