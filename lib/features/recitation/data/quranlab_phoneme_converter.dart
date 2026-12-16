class QuranLabPhonemeToken {
  const QuranLabPhonemeToken({
    required this.id,
    required this.name,
    required this.firstMs,
    required this.lastMs,
    required this.confidence,
  });

  final int? id;
  final String name;
  final int? firstMs;
  final int? lastMs;
  final double? confidence;
}

class QuranLabPhonemeWord {
  const QuranLabPhonemeWord({
    required this.tokens,
    required this.candidateArabic,
    required this.unknownTokens,
    this.sourceIndex,
    this.firstMs,
    this.lastMs,
    this.confidence,
  });

  final List<QuranLabPhonemeToken> tokens;
  final String? candidateArabic;
  final List<String> unknownTokens;
  final int? sourceIndex;
  final int? firstMs;
  final int? lastMs;
  final double? confidence;

  String get phonemeText => tokens.map((token) => token.name).join(' ');
}

class QuranLabPhonemeConversion {
  const QuranLabPhonemeConversion({
    required this.words,
    required this.unknownTokens,
    required this.tokenCount,
    required this.rawPhonemeText,
  });

  final List<QuranLabPhonemeWord> words;
  final List<String> unknownTokens;
  final int tokenCount;
  final String rawPhonemeText;

  String get phonemeText => words.map((word) => word.phonemeText).join(' | ');
  bool get isComplete => unknownTokens.isEmpty;
  bool get hasWords => words.isNotEmpty;

  // مرشحات فقط، وليست كلمات قرآنية معتمدة.
  List<String> get candidateArabicWords => words
      .map((word) => word.candidateArabic)
      .whereType<String>()
      .toList(growable: false);
}

class QuranLabPhonemeConverter {
  static const Map<int, String> _tokenNames = {
    0: "<blk>",
    1: "|",
    2: "ء",
    3: "ب",
    4: "ت",
    5: "ث",
    6: "ج",
    7: "ح",
    8: "خ",
    9: "د",
    10: "ذ",
    11: "ر",
    12: "ز",
    13: "س",
    14: "ش",
    15: "ص",
    16: "ض",
    17: "ط",
    18: "ظ",
    19: "ع",
    20: "غ",
    21: "ف",
    22: "ق",
    23: "ك",
    24: "ل",
    25: "م",
    26: "ن",
    27: "ه",
    28: "و",
    29: "ي",
    30: "ں",
    31: "a",
    32: "i",
    33: "u",
    34: "aa",
    35: "ii",
    36: "uu",
    37: "<foreign>",
  };

  QuranLabPhonemeConversion convertWordGroups(List<dynamic> rawWords) {
    final flattened = <dynamic>[];
    final malformedTokens = <String>{};

    for (final rawWord in rawWords) {
      if (rawWord is! Map) {
        malformedTokens.add('<invalid-word-group>');
        continue;
      }

      final ids = rawWord["tokenIds"];
      if (ids is! List) {
        malformedTokens.add('<missing-tokenIds>');
        continue;
      }
      if (ids.isEmpty) {
        malformedTokens.add('<empty-tokenIds>');
        continue;
      }

      for (final rawId in ids) {
        if (rawId is! num || !rawId.isFinite || rawId != rawId.toInt()) {
          malformedTokens.add('<invalid-token-id>');
          continue;
        }

        final id = rawId.toInt();
        if (id == 0) continue;
        flattened.add({
          "id": id,
          "name": _tokenNames[id] ?? "<unknown:$id>",
        });
      }

      flattened.add({
        "id": 1,
        "name": "|",
        "sourceIndex": rawWord["index"],
        "firstMs": rawWord["firstMs"],
        "lastMs": rawWord["lastMs"],
        "confidence": rawWord["confidence"],
      });
    }

    final converted = convert(flattened);
    if (malformedTokens.isEmpty) return converted;

    return QuranLabPhonemeConversion(
      words: converted.words,
      unknownTokens: List.unmodifiable({
        ...converted.unknownTokens,
        ...malformedTokens,
      }),
      tokenCount: converted.tokenCount,
      rawPhonemeText: converted.rawPhonemeText,
    );
  }

  static const Map<String, String> _candidateVowels = {
    'a': '\u064e',
    'i': '\u0650',
    'u': '\u064f',
    'aa': '\u064e\u0627',
    'ii': '\u0650\u064a',
    'uu': '\u064f\u0648',
  };

  static final RegExp _arabicToken = RegExp(
    r'^[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]+$',
  );

  QuranLabPhonemeConversion convert(List<dynamic> rawTokens) {
    final words = <QuranLabPhonemeWord>[];
    final allUnknown = <String>{};
    final currentTokens = <QuranLabPhonemeToken>[];
    final rawNames = <String>[];
    var count = 0;
    int? currentSourceIndex;
    int? currentFirstMs;
    int? currentLastMs;
    double? currentConfidence;

    void finishWord() {
      if (currentTokens.isEmpty) {
        currentSourceIndex = null;
        currentFirstMs = null;
        currentLastMs = null;
        currentConfidence = null;
        return;
      }

      final candidate = StringBuffer();
      final unknown = <String>{};
      var valid = true;

      for (final token in currentTokens) {
        final mapped =
            _candidateVowels[token.name] ??
            (_arabicToken.hasMatch(token.name) ? token.name : null);

        if (mapped == null) {
          valid = false;
          unknown.add(token.name);
          allUnknown.add(token.name);
        } else {
          candidate.write(mapped);
        }
      }

      words.add(
        QuranLabPhonemeWord(
          tokens: List.unmodifiable(currentTokens),
          candidateArabic: valid ? candidate.toString() : null,
          unknownTokens: List.unmodifiable(unknown),
          sourceIndex: currentSourceIndex,
          firstMs: currentFirstMs,
          lastMs: currentLastMs,
          confidence: currentConfidence,
        ),
      );
      currentTokens.clear();
      currentSourceIndex = null;
      currentFirstMs = null;
      currentLastMs = null;
      currentConfidence = null;
    }

    for (final raw in rawTokens) {
      if (raw is! Map) continue;

      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;

      final id = raw['id'] is num ? (raw['id'] as num).toInt() : null;

      if (id == 0 || name == '<blk>') continue;

      if (id == 1 || name == '|') {
        rawNames.add('|');
        currentSourceIndex = raw['sourceIndex'] is num
            ? (raw['sourceIndex'] as num).toInt()
            : null;
        currentFirstMs = raw['firstMs'] is num
            ? (raw['firstMs'] as num).toInt()
            : null;
        currentLastMs = raw['lastMs'] is num
            ? (raw['lastMs'] as num).toInt()
            : null;
        currentConfidence = raw['confidence'] is num
            ? (raw['confidence'] as num).toDouble()
            : null;
        finishWord();
        continue;
      }

      count++;
      rawNames.add(name);

      currentTokens.add(
        QuranLabPhonemeToken(
          id: id,
          name: name,
          firstMs: raw['firstMs'] is num
              ? (raw['firstMs'] as num).toInt()
              : null,
          lastMs: raw['lastMs'] is num ? (raw['lastMs'] as num).toInt() : null,
          confidence: raw['confidence'] is num
              ? (raw['confidence'] as num).toDouble()
              : null,
        ),
      );
    }

    finishWord();

    return QuranLabPhonemeConversion(
      words: List.unmodifiable(words),
      unknownTokens: List.unmodifiable(allUnknown),
      tokenCount: count,
      rawPhonemeText: rawNames.join(' '),
    );
  }
}
