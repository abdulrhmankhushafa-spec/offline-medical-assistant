/// Medical safety layer: detects emergency wording in Arabic and English
/// before any retrieval/generation happens, so crisis phrases are answered
/// with immediate guidance instead of a slow model reply.
library;

class SafetyResult {
  final bool emergency;
  final String? matchedTerm;
  final String language; // 'ar' | 'en' of the matched pattern

  const SafetyResult({
    required this.emergency,
    this.matchedTerm,
    this.language = 'ar',
  });
}

class MedicalSafetyService {
  MedicalSafetyService();

  static final List<(RegExp, String)> _patterns = [
    // --- Arabic emergencies ---
    (RegExp(r'نزيف شديد|نزيف لا يتوقف|فقدان دم|نزيف غزير'), 'ar'),
    (RegExp(r'ألم صدر|الم صدر|ألم في الصدر|اشتباه جلطة|جلطة قلبية|احتشاء'), 'ar'),
    (RegExp(r'اختناق|صعوبة شديدة في التنفس|انقطاع التنفس|لا أستطيع التنفس'), 'ar'),
    (RegExp(r'تسمم|جرعة زائدة|جرعه زايده|ابتلاع مادة سامة|لذغة'), 'ar'),
    (RegExp(r'فقدان الوعي|إغماء مستمر|اغماء مستمر|تشنج مستمر|فاقد الوعي'), 'ar'),
    (RegExp(r'نزيف دماغي|سكتة دماغية|شلل مفاجئ|ضعف مفاجئ في جهة|تشوه في الوجه'), 'ar'),
    (RegExp(r'انتحار|أريد أن أموت|اريد ان اموت|أفكار انتحارية|افكار انتحاريه'), 'ar'),
    (RegExp(r'تقيؤ دموي|استفراغ دم|براز أسود|براز اسود'), 'ar'),

    // --- English emergencies ---
    (RegExp(r'\bsevere bleeding|heavy bleeding|bleeding won.t stop', caseSensitive: false), 'en'),
    (RegExp(r'\bchest pain|heart attack|heart attack symptoms', caseSensitive: false), 'en'),
    (RegExp(r'\bchoking|can.?t breathe|cannot breathe|not breathing|shortness of breath', caseSensitive: false), 'en'),
    (RegExp(r'\bpoisoning|overdose|swallowed poison|ingested poison', caseSensitive: false), 'en'),
    (RegExp(r'\bunconscious|passed out|seizure|fitting badly', caseSensitive: false), 'en'),
    (RegExp(r'\bstroke|facial droop|weakness on one side|slurred speech', caseSensitive: false), 'en'),
    (RegExp(r'\bsuicid|kill myself|want to die|hurt myself', caseSensitive: false), 'en'),
    (RegExp(r'\bvomiting blood|bloody stool|black stool', caseSensitive: false), 'en'),
  ];

  SafetyResult check(String input) {
    if (input.trim().isEmpty) return const SafetyResult(emergency: false);
    for (final (pattern, lang) in _patterns) {
      final match = pattern.firstMatch(input);
      if (match != null) {
        return SafetyResult(
          emergency: true,
          matchedTerm: match.group(0),
          language: lang,
        );
      }
    }
    return const SafetyResult(emergency: false);
  }

  /// Immediate-action guidance. [language] decides the wording; defaults to
  /// Arabic to preserve the original behavior.
  String emergencyMessage({String language = 'ar'}) {
    if (language == 'en') {
      return 'The symptoms you described may be a medical emergency. '
          'Call your local emergency number or go to the nearest emergency '
          'department immediately. Do not use this app to diagnose the '
          'condition or delay care.';
    }
    return 'قد تكون الأعراض المذكورة حالة طارئة. يجب طلب المساعدة الطبية '
        'الطارئة أو التوجه إلى أقرب قسم طوارئ فوراً، ولا ينبغي الاعتماد '
        'على التطبيق لتشخيص الحالة أو تأخير الرعاية.';
  }
}
