import 'dart:convert';

import 'package:flutter/services.dart';

import 'tilawi_onnx_runner.dart';

class TilawiCtcResult {
  final String text;
  final String rawPhonemes;
  final List<int> tokenIds;
  final List<String> rawTokens;
  final List<int> wordTokenEnds;

  const TilawiCtcResult({
    required this.text,
    required this.rawPhonemes,
    required this.tokenIds,
    required this.rawTokens,
    required this.wordTokenEnds,
  });
}

class TilawiCtcDecoder {
  static const int blankId = 1024;
  static const String wordPrefix = '▁';
  static const String vocabAsset = 'assets/recitation/tilawi/vocab.json';

  Map<int, String> _vocab = {};

  bool get isInitialized => _vocab.isNotEmpty;

  Future<void> initialize() async {
    if (isInitialized) return;

    final source = await rootBundle.loadString(vocabAsset);
    final decoded = jsonDecode(source);

    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('صيغة vocab.json غير صحيحة');
    }

    final parsed = <int, String>{};

    for (final entry in decoded.entries) {
      final id = int.tryParse(entry.key);
      final token = entry.value;

      if (id == null || token is! String) {
        throw FormatException('رمز غير صالح في vocab.json: ${entry.key}');
      }

      parsed[id] = token;
    }

    if (parsed.isEmpty || !parsed.containsKey(blankId)) {
      throw StateError('لم يتم العثور على blank ID 1024 في المفردات');
    }

    _vocab = parsed;
  }

  TilawiCtcResult decode(TilawiInferenceOutput output) {
    if (!isInitialized) {
      throw StateError('يجب تهيئة مفكك CTC أولاً');
    }

    final shape = output.shape;

    if (shape.length != 3 || shape[0] != 1) {
      throw FormatException('شكل مخرجات CTC غير متوقع: $shape');
    }

    final timeSteps = shape[1];
    final vocabSize = shape[2];

    if (timeSteps <= 0 || vocabSize <= blankId) {
      throw FormatException('أبعاد مخرجات CTC غير صالحة: $shape');
    }

    if (output.values.length != timeSteps * vocabSize) {
      throw FormatException('حجم بيانات CTC لا يطابق أبعاد المخرجات');
    }

    final tokenIds = <int>[];
    var previous = -1;

    for (var t = 0; t < timeSteps; t++) {
      final offset = t * vocabSize;
      var maxIndex = 0;
      var maxValue = output.values[offset];

      for (var v = 1; v < vocabSize; v++) {
        final value = output.values[offset + v];

        if (value > maxValue) {
          maxValue = value;
          maxIndex = v;
        }
      }

      if (maxIndex != previous && maxIndex != blankId) {
        tokenIds.add(maxIndex);
      }

      previous = maxIndex;
    }

    final rawTokens = tokenIds
        .map((id) => _vocab[id] ?? '')
        .where((token) => token.isNotEmpty && token != '<unk>')
        .toList();

    final joined = rawTokens
        .where((token) => token != '<blank>')
        .join()
        .replaceAll(wordPrefix, ' ');

    final text = normalizeArabic(joined).trim();

    return TilawiCtcResult(
      text: text,
      rawPhonemes: text,
      tokenIds: tokenIds,
      rawTokens: rawTokens,
      wordTokenEnds: _wordEnds(rawTokens),
    );
  }

  List<int> _wordEnds(List<String> tokens) {
    final ends = <int>[];
    var inWord = false;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];

      if (token == wordPrefix || token.startsWith(wordPrefix)) {
        if (inWord) ends.add(i);
        inWord = token != wordPrefix;
        continue;
      }

      inWord = true;
    }

    if (inWord) ends.add(tokens.length);

    final unique = <int>[];
    for (final end in ends) {
      if (unique.isEmpty || end > unique.last) {
        unique.add(end);
      }
    }

    return unique;
  }

  String normalizeArabic(String text) {
    var result = text.replaceAll('\uFEFF', '');

    result = result.replaceAll(
      RegExp('[\\u0610-\\u061A\\u064B-\\u065F\\u0670\\u06D6-\\u06ED\\u0640]'),
      '',
    );

    result = result
        .replaceAll(RegExp('[أإآٱ]'), 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي');

    return result.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}