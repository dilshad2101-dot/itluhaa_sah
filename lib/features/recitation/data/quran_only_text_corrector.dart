class QuranLexiconEntry {
  const QuranLexiconEntry({
    required this.key,
    required this.text,
    String? searchText,
  }) : searchText = searchText ?? text;

  final String key;
  final String text;
  final String searchText;
}

enum QuranCorrectionStatus { exact, corrected, ambiguous, rejected }

class QuranCorrectionCandidate {
  const QuranCorrectionCandidate({
    required this.entry,
    required this.confidence,
  });

  final QuranLexiconEntry entry;
  final double confidence;
}

class QuranTokenCorrection {
  const QuranTokenCorrection({
    required this.input,
    required this.normalizedInput,
    required this.status,
    this.entry,
    this.candidates = const [],
  });

  final String input;
  final String normalizedInput;
  final QuranCorrectionStatus status;
  final QuranLexiconEntry? entry;
  final List<QuranCorrectionCandidate> candidates;

  bool get accepted =>
      status == QuranCorrectionStatus.exact ||
      status == QuranCorrectionStatus.corrected;

  String? get canonicalText => accepted ? entry?.text : null;
}

class QuranTextCorrection {
  const QuranTextCorrection({
    required this.tokens,
    required this.canonicalText,
  });

  final List<QuranTokenCorrection> tokens;

  /// لا يكون موجوداً إلا إذا قُبلت جميع الكلمات.
  final String? canonicalText;

  bool get isFullyQuran => canonicalText != null && tokens.isNotEmpty;
}

class QuranOnlyTextCorrector {
  QuranOnlyTextCorrector(Iterable<QuranLexiconEntry> source) {
    final unique = <String, QuranLexiconEntry>{};

    for (final entry in source) {
      final normalized = normalize(entry.searchText);
      if (normalized.isNotEmpty) {
        unique.putIfAbsent(normalized, () => entry);
      }
    }

    _byNormalized = Map.unmodifiable(unique);

    final buckets = <int, List<QuranLexiconEntry>>{};
    for (final entry in _byNormalized.values) {
      final length = normalize(entry.searchText).runes.length;
      buckets.putIfAbsent(length, () => []).add(entry);
    }

    _byLength = {
      for (final item in buckets.entries)
        item.key: List.unmodifiable(item.value),
    };
  }

  late final Map<String, QuranLexiconEntry> _byNormalized;
  late final Map<int, List<QuranLexiconEntry>> _byLength;

  int get vocabularySize => _byNormalized.length;

  static final RegExp _diacritics = RegExp(
    r'[\u064B-\u065F\u0670\u06D6-\u06ED]',
  );

  static final RegExp _nonArabicLetters = RegExp(r'[^\u0621-\u064A]');

  static String normalize(String input) {
    return input
        .replaceAll(_diacritics, '')
        .replaceAll('ـ', '')
        .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll(_nonArabicLetters, '');
  }

  QuranTokenCorrection correctToken(
    String input, {
    double minimumConfidence = 0.80,
    double minimumMargin = 0.10,
  }) {
    final normalized = normalize(input);

    if (normalized.isEmpty) {
      return QuranTokenCorrection(
        input: input,
        normalizedInput: normalized,
        status: QuranCorrectionStatus.rejected,
      );
    }

    final exact = _byNormalized[normalized];
    if (exact != null) {
      return QuranTokenCorrection(
        input: input,
        normalizedInput: normalized,
        status: QuranCorrectionStatus.exact,
        entry: exact,
      );
    }

    final inputRunes = normalized.runes.toList(growable: false);
    final inputLength = inputRunes.length;

    // لا نخمن في الكلمات القصيرة؛ المطابقة الدقيقة متاحة لها فقط.
    if (inputLength <= 4) {
      return QuranTokenCorrection(
        input: input,
        normalizedInput: normalized,
        status: QuranCorrectionStatus.rejected,
      );
    }

    final maximumDistance = inputLength <= 5 ? 1 : 2;
    final matches = <QuranCorrectionCandidate>[];

    for (
      var length = inputLength - maximumDistance;
      length <= inputLength + maximumDistance;
      length++
    ) {
      for (final entry in _byLength[length] ?? const []) {
        final candidate = normalize(entry.searchText);
        final candidateRunes = candidate.runes.toList(growable: false);
        final distance = _editDistance(
          inputRunes,
          candidateRunes,
          maximumDistance,
        );

        if (distance > maximumDistance) continue;

        final denominator = inputLength > candidateRunes.length
            ? inputLength
            : candidateRunes.length;

        final confidence = 1.0 - (distance / denominator);

        matches.add(
          QuranCorrectionCandidate(entry: entry, confidence: confidence),
        );
      }
    }

    matches.sort((a, b) {
      final byScore = b.confidence.compareTo(a.confidence);
      if (byScore != 0) return byScore;
      return a.entry.text.compareTo(b.entry.text);
    });

    final suggestions = List<QuranCorrectionCandidate>.unmodifiable(
      matches.take(5),
    );

    if (matches.isEmpty || matches.first.confidence < minimumConfidence) {
      return QuranTokenCorrection(
        input: input,
        normalizedInput: normalized,
        status: QuranCorrectionStatus.rejected,
        candidates: suggestions,
      );
    }

    if (matches.length > 1 &&
        matches[0].confidence - matches[1].confidence < minimumMargin) {
      return QuranTokenCorrection(
        input: input,
        normalizedInput: normalized,
        status: QuranCorrectionStatus.ambiguous,
        candidates: suggestions,
      );
    }

    return QuranTokenCorrection(
      input: input,
      normalizedInput: normalized,
      status: QuranCorrectionStatus.corrected,
      entry: matches.first.entry,
      candidates: suggestions,
    );
  }

  QuranTextCorrection correctText(String input) {
    final rawTokens = input
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);

    final corrections = rawTokens.map(correctToken).toList(growable: false);

    final allAccepted =
        corrections.isNotEmpty && corrections.every((token) => token.accepted);

    return QuranTextCorrection(
      tokens: corrections,
      canonicalText: allAccepted
          ? corrections.map((token) => token.canonicalText!).join(' ')
          : null,
    );
  }

  static int _editDistance(List<int> a, List<int> b, int cutoff) {
    if ((a.length - b.length).abs() > cutoff) {
      return cutoff + 1;
    }

    var previous = List<int>.generate(b.length + 1, (index) => index);

    for (var i = 1; i <= a.length; i++) {
      final current = List<int>.filled(b.length + 1, 0);
      current[0] = i;
      var rowMinimum = current[0];

      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;

        final deletion = previous[j] + 1;
        final insertion = current[j - 1] + 1;
        final substitution = previous[j - 1] + cost;

        var value = deletion;
        if (insertion < value) value = insertion;
        if (substitution < value) value = substitution;

        current[j] = value;
        if (value < rowMinimum) rowMinimum = value;
      }

      if (rowMinimum > cutoff) return cutoff + 1;
      previous = current;
    }

    return previous[b.length];
  }
}