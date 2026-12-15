/// Query understanding: language detection, normalization, intent
/// classification and search-term extraction shared by retrieval and answer
/// generation. Pure Dart (no Flutter imports) so it stays unit-testable.
library;

enum QueryKind { greeting, medical, general }

class QueryInfo {
  final String language; // 'ar' | 'en'
  final String normalized;
  final List<String> searchTerms;
  final QueryKind kind;

  const QueryInfo({
    required this.language,
    required this.normalized,
    required this.searchTerms,
    required this.kind,
  });

  bool get isArabic => language == 'ar';
}

class QueryUnderstanding {
  QueryUnderstanding._();

  /// Stopwords are stored in *normalized* (folded) form because tokens are
  /// always compared after [normalize].
  static const Set<String> _arabicStopwords = {
    'ما', 'ماذا', 'من', 'متى', 'اين', 'كيف', 'لماذا', 'هل', 'ان',
    'على', 'الي', 'عن', 'مع', 'هذا', 'هذه', 'ذلك', 'تلك', 'هو', 'هي',
    'هم', 'نحن', 'انا', 'انت', 'لك', 'لها', 'له', 'لدي', 'كان', 'كانت',
    'يكون', 'تكون', 'يمكن', 'بعد', 'قبل', 'عند', 'بين', 'كل', 'بعض',
    'غير', 'ليس', 'او', 'ثم', 'بل', 'يا', 'اي', 'حيث', 'لان', 'حتى',
    'مثل', 'شي', 'شيء', 'مين', 'شو',
  };

  static const Set<String> _englishStopwords = {
    'the', 'a', 'an', 'is', 'are', 'was', 'were', 'be', 'been', 'of', 'to',
    'in', 'on', 'at', 'for', 'with', 'and', 'or', 'but', 'if', 'then',
    'this', 'that', 'these', 'those', 'it', 'its', 'as', 'by', 'from',
    'what', 'which', 'who', 'whom', 'how', 'when', 'where', 'why', 'do',
    'does', 'did', 'can', 'could', 'should', 'would', 'will', 'shall',
    'i', 'you', 'he', 'she', 'we', 'they', 'me', 'my', 'your', 'our',
    'their', 'about', 'into', 'than', 'there', 'here', 'please', 'tell',
    'give', 'get',
  };

  /// Core Arabic + English symptoms/topics used to classify intent. Entries
  /// are stored in normalized form (see [normalize]) so lookup against
  /// normalized tokens always succeeds.
  static const Set<String> _medicalTerms = {
    // Arabic (normalized)
    'الام', 'وجع', 'صداع', 'حمى', 'حمي', 'حراره', 'سعال',
    'زكام', 'اسهال', 'قيء', 'قيي', 'غثيان', 'نزيف', 'كسور', 'كسر',
    'رضه', 'طفح', 'حكه', 'دواء', 'ادويه', 'ادوي',
    'جرعه', 'علاج', 'اعراض', 'تشخيص', 'طبيب', 'طبيبه',
    'صيدليه', 'مستشفى', 'طواري', 'جراحه', 'حمل', 'رضاعه',
    'ضغط', 'سكر', 'سكري', 'قلب', 'تنفّس', 'تنفس', 'اختناق', 'تسمم',
    'حساسيه', 'التهاب', 'جرح', 'حرق', 'حروق', 'اغماء', 'تشنج',
    'دوار', 'عصاب', 'نفسي', 'اكتياب',
    // English
    'pain', 'fever', 'temperature', 'cough', 'cold', 'flu', 'diarrhea',
    'vomiting', 'nausea', 'bleeding', 'fracture', 'injury', 'rash',
    'itch', 'medicine', 'medication', 'dose', 'dosage', 'treatment',
    'symptom', 'symptoms', 'diagnosis', 'doctor', 'pharmacy', 'hospital',
    'emergency', 'surgery', 'pregnancy', 'breastfeeding', 'pressure',
    'diabetes', 'heart', 'breathing', 'breathless', 'poisoning', 'allergy',
    'infection', 'wound', 'burn', 'faint', 'seizure', 'dizzy', 'clinic',
    'headache', 'throat', 'stomach',
  };

  static final RegExp _arabicLetters = RegExp(r'[\u0621-\u064A]');
  static final RegExp _latinLetters = RegExp(r'[A-Za-z]');

  /// Removes Arabic diacritics and tatweel, folds alef/ya/ta-marbuta and
  /// hamza-carrying letters, lowercases Latin text, and strips punctuation.
  static String normalize(String input) {
    var text = input
        .replaceAll(RegExp(r'[\u064B-\u0652\u0670\u0640]'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .toLowerCase();
    // Keep Arabic letters, Arabic-Indic digits, Latin letters and digits.
    text = text.replaceAll(
      RegExp(r'[^\u0621-\u064A\u0660-\u0669a-z0-9\s]'),
      ' ',
    );
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String detectLanguage(String input) {
    final arabic = _arabicLetters.allMatches(input).length;
    final latin = _latinLetters.allMatches(input).length;
    if (arabic == 0 && latin == 0) return 'ar';
    return arabic >= latin ? 'ar' : 'en';
  }

  /// Extracts meaningful search terms: normalized tokens minus stopwords,
  /// medical terms first (they carry the intent), capped at [maxTerms].
  static List<String> extractSearchTerms(String input, {int maxTerms = 10}) {
    final normalized = normalize(input);
    if (normalized.isEmpty) return const [];
    final medical = <String>[];
    final others = <String>[];
    final seen = <String>{};
    for (final token in normalized.split(' ')) {
      if (token.length < 2 || !seen.add(token)) continue;
      if (_arabicStopwords.contains(token) ||
          _englishStopwords.contains(token)) {
        continue;
      }
      if (_medicalTerms.contains(token)) {
        medical.add(token);
      } else {
        others.add(token);
      }
    }
    final merged = [...medical, ...others];
    return merged.length > maxTerms
        ? merged.sublist(0, maxTerms)
        : merged;
  }

  /// Original-orthography tokens for corpora stored without folding (e.g.
  /// "الحمى" stays "الحمى" in the document). Stopword filtering still runs
  /// against each token's folded form. This lets FTS match both the writer's
  /// spelling and the normalized variant.
  static List<String> extractRawTerms(String input, {int maxTerms = 10}) {
    final cleaned = input.replaceAll(
      RegExp(r'[^\u0621-\u064A\u0660-\u0669A-Za-z0-9\s]'),
      ' ',
    );
    final result = <String>[];
    final seen = <String>{};
    for (final token in cleaned.split(RegExp(r'\s+'))) {
      if (token.length < 2) continue;
      final folded = normalize(token);
      if (folded.isEmpty ||
          _arabicStopwords.contains(folded) ||
          _englishStopwords.contains(folded)) {
        continue;
      }
      if (!seen.add(folded)) continue;
      result.add(token);
      if (result.length >= maxTerms) break;
    }
    return result;
  }

  static QueryInfo analyze(String input) {
    final language = detectLanguage(input);
    final normalized = normalize(input);
    final searchTerms = extractSearchTerms(input);
    return QueryInfo(
      language: language,
      normalized: normalized,
      searchTerms: searchTerms,
      kind: classifyKind(normalized, searchTerms),
    );
  }

  static const Set<String> _greetings = {
    'مرحبا', 'سلام', 'السلام عليكم', 'اهلا', 'صباح الخير', 'مساء الخير',
    'هلا', 'hi', 'hello', 'hey', 'salam', 'salaam', 'good morning',
    'good evening', 'greetings', 'how are you',
  };

  static const Set<String> _medicalFragments = {
    'صداع', 'حمي', 'سعال', 'نزيف', 'دواء', 'ادوي', 'علاج', 'اعراض',
    'طبيب', 'ضغط', 'حمل', 'حرق', 'جرح', 'اسهال', 'غثيان', 'اختناق',
    'تسمم', 'حساس', 'التهاب', 'pressure', 'fever', 'pain', 'cough',
    'bleeding', 'medicine', 'treatment', 'symptom', 'doctor', 'emergency',
  };

  static QueryKind classifyKind(String normalized, List<String> searchTerms) {
    // Medical intent wins over a greeting prefix: "مرحبا عندي صداع" is a
    // medical question, not a salutation.
    for (final term in searchTerms) {
      if (_medicalTerms.contains(term)) return QueryKind.medical;
    }
    for (final fragment in _medicalFragments) {
      if (normalized.contains(fragment)) return QueryKind.medical;
    }
    for (final greeting in _greetings) {
      if (normalized == greeting || normalized.startsWith('$greeting ')) {
        return QueryKind.greeting;
      }
    }
    return QueryKind.general;
  }
}
