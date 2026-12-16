import 'dart:convert';

import 'package:flutter/services.dart';

class QuranPhonemeMatch {
  const QuranPhonemeMatch({
    required this.reference,
    required this.ayaText,
    required this.matchedPhoneme,
    required this.wordIndex,
  });

  /// مرجع الآية بصيغة السورة:الآية.
  final String reference;
  final String ayaText;
  final String matchedPhoneme;

  /// رقم الكلمة داخل الآية، يبدأ من 1.
  final int wordIndex;

  String get surah => reference.split(':').first;
  String get ayah => reference.split(':').last;

  /// مفتاح الكلمة بصيغة السورة:الآية:الكلمة.
  String get wordKey => '$reference:$wordIndex';
}

class _AyahReference {
  const _AyahReference({
    required this.reference,
    required this.text,
    required this.wordIndex,
  });

  final String reference;
  final String text;
  final int wordIndex;
}

class QuranPhonemeMatcher {
  QuranPhonemeMatcher._(this._words);

  final Map<String, List<_AyahReference>> _words;

  static String _normalize(String value) =>
      value.replaceAll(RegExp(r'\\s+'), '');

  static Future<QuranPhonemeMatcher> load() async {
    const asset =
        'assets/recitation/quran_phonemes/ordered_quran_phonemes.json';

    final source = await rootBundle.loadString(asset);
    final data = jsonDecode(source) as Map<String, dynamic>;

    final words = <String, List<_AyahReference>>{};

    for (final entry in data.entries) {
      final record = entry.value as Map<String, dynamic>;
      final ayaText = record['aya_text'] as String?;
      final rawPhonemes = record['aya_phonemes_list'] as List?;

      if (ayaText == null || rawPhonemes == null) {
        throw FormatException('سجل قرآني ناقص: ${entry.key}');
      }

      for (var index = 0; index < rawPhonemes.length; index++) {
        final rawWord = rawPhonemes[index];
        if (rawWord is! String) {
          throw FormatException(
            'فونيم غير نصي في ${entry.key} عند الكلمة ${index + 1}',
          );
        }

        final word = _normalize(rawWord);
        if (word.runes.length < 4) continue;

        final references = words.putIfAbsent(word, () => <_AyahReference>[]);

        if (!references.any(
          (item) => item.reference == entry.key && item.wordIndex == index + 1,
        )) {
          references.add(
            _AyahReference(
              reference: entry.key,
              text: ayaText,
              wordIndex: index + 1,
            ),
          );
        }
      }
    }

    if (words.isEmpty) {
      throw StateError('لم يتم تحميل مرجع الفونيمات القرآني');
    }

    return QuranPhonemeMatcher._(words);
  }

  QuranPhonemeMatch? match(String phonemes) {
    final input = _normalize(phonemes);
    final runes = input.runes.toList(growable: false);

    if (runes.length < 4) return null;

    for (var length = 32; length >= 4; length--) {
      if (length > runes.length) continue;

      final hits = <String, QuranPhonemeMatch>{};

      for (var start = 0; start + length <= runes.length; start++) {
        final candidate = String.fromCharCodes(runes.skip(start).take(length));

        final references = _words[candidate];
        if (references == null || references.isEmpty) continue;

        for (final item in references) {
          final match = QuranPhonemeMatch(
            reference: item.reference,
            ayaText: item.text,
            matchedPhoneme: candidate,
            wordIndex: item.wordIndex,
          );

          hits[match.wordKey] = match;
        }
      }

      if (hits.isNotEmpty) {
        // لا نخمن إذا كان المقطع يقود إلى أكثر من كلمة.
        if (hits.length != 1) return null;
        return hits.values.first;
      }
    }

    return null;
  }
}
