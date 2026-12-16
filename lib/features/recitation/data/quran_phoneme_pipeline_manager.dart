import 'quran_phoneme_matcher.dart';
import 'quranlab_phoneme_converter.dart';
import 'quran_tj3_retriever.dart';

class QuranPhonemePipelineResult {
  const QuranPhonemePipelineResult({
    required this.conversion,
    required this.status,
    this.match,
    this.tj3Match,
  });

  final QuranLabPhonemeConversion conversion;
  final String status;
  final QuranPhonemeMatch? match;
  final QuranTj3Match? tj3Match;

  bool get hasCandidates => conversion.words.isNotEmpty;
  bool get hasMatch => match != null || tj3Match != null;
}

class QuranPhonemePipelineManager {
  QuranPhonemePipelineManager({QuranLabPhonemeConverter? converter})
    : _converter = converter ?? QuranLabPhonemeConverter();

  final QuranLabPhonemeConverter _converter;

  Future<QuranPhonemeMatcher>? _matcherFuture;
  Future<QuranTj3Retriever>? _tj3Future;

  Future<QuranPhonemeMatcher> _loadMatcher() {
    return _matcherFuture ??= QuranPhonemeMatcher.load();
  }

  Future<QuranTj3Retriever> _loadTj3() {
    return _tj3Future ??= QuranTj3Retriever.load();
  }

  QuranPhonemePipelineResult processWordGroups(List<dynamic> rawWords) {
    final conversion = _converter.convertWordGroups(rawWords);
    final status = conversion.words.isEmpty
        ? 'لم تصل مجموعات فونيمات قابلة للتحويل'
        : conversion.unknownTokens.isNotEmpty
        ? 'وصلت رموز غير معروفة وتحتاج إلى معالجة'
        : 'تم تحويل الرموز؛ بانتظار الاسترجاع القرآني من مرجع TJ3';

    return QuranPhonemePipelineResult(conversion: conversion, status: status);
  }

  Future<QuranPhonemePipelineResult> matchTj3(
    QuranPhonemePipelineResult result, {
    String? afterWordKey,
  }) async {
    // لا نمرر رموزاً مجهولة إلى مرجع TJ3؛ فقد تحمل أرقاماً خارج
    // قاموس QuranLab وتنتج تطابقاً زائفاً رغم أن التحويل غير مكتمل.
    if (!result.conversion.isComplete) {
      return QuranPhonemePipelineResult(
        conversion: result.conversion,
        status:
            'أُوقف استرجاع TJ3 لوجود رموز غير معروفة: '
            '${result.conversion.unknownTokens.join(', ')}',
      );
    }

    final ids = <int>[];

    for (final word in result.conversion.words) {
      for (final token in word.tokens) {
        final id = token.id;
        if (id != null && id > 0) ids.add(id);
      }
      ids.add(1);
    }

    if (ids.isEmpty) {
      return QuranPhonemePipelineResult(
        conversion: result.conversion,
        status: 'لا توجد أرقام فونيمات صالحة للمطابقة',
      );
    }

    final retriever = await _loadTj3();
    final found = await retriever.match(
      ids,
      afterWordKey: afterWordKey,
      requireUnique: afterWordKey == null,
    );

    return QuranPhonemePipelineResult(
      conversion: result.conversion,
      status: found == null
          ? 'لم يُثبت تطابق فونيـمي فريد في مرجع TJ3'
          : 'تم استرجاع ${found.wordKey} من مرجع TJ3',
      tj3Match: found,
    );
  }

  Future<QuranPhonemePipelineResult> matchNormalizedPhonemes(
    QuranPhonemePipelineResult result,
    String normalizedReferencePhonemes,
  ) async {
    final matcher = await _loadMatcher();
    final found = matcher.match(normalizedReferencePhonemes);

    return QuranPhonemePipelineResult(
      conversion: result.conversion,
      status: found == null
          ? 'لم يظهر تطابق في المطابقة القديمة'
          : 'تم العثور على تطابق نصي قديم',
      match: found,
    );
  }
}
