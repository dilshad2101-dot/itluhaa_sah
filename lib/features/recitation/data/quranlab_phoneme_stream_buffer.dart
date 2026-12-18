class QuranLabPhonemeStreamSnapshot {
  QuranLabPhonemeStreamSnapshot({
    required this.revision,
    required this.generation,
    required this.fullTokenIds,
    required this.stableTokenIds,
    required this.matchTokenIds,
    required this.stableTokenCount,
    required this.committedTokenCount,
    required this.completeWordCount,
    required this.resetDetected,
  });

  final int revision;
  final int generation;
  final List<int> fullTokenIds;
  final List<int> stableTokenIds;
  final List<int> matchTokenIds;
  final int stableTokenCount;
  final int committedTokenCount;
  final int completeWordCount;
  final bool resetDetected;

  bool get hasUncommittedStableTokens =>
      stableTokenCount > committedTokenCount;
}

/// Keeps the latest complete QuranLab token snapshot, including word bars.
/// TJ3 receives only the last three complete, SDK-delimited words.
class QuranLabPhonemeStreamBuffer {
  QuranLabPhonemeStreamBuffer({
    this.safetyMargin = 4,
    this.minimumRestartEvidence = 12,
    this.restartCommonPrefixRatio = 0.55,
    this.matchWordCount = 3,
  }) : assert(safetyMargin >= 0),
       assert(minimumRestartEvidence >= 1),
       assert(restartCommonPrefixRatio > 0 &&
           restartCommonPrefixRatio < 1),
       assert(matchWordCount >= 1);

  final int safetyMargin;
  final int minimumRestartEvidence;
  final double restartCommonPrefixRatio;
  final int matchWordCount;

  List<int> _latestTokenIds = const [];
  int _stableTokenCount = 0;
  int _committedTokenCount = 0;
  int _revision = 0;
  int _generation = 0;
  int? _latestEndMs;

  QuranLabPhonemeStreamSnapshot get currentSnapshot => _buildSnapshot(
    resetDetected: false,
  );

  void reset() {
    _latestTokenIds = const [];
    _stableTokenCount = 0;
    _committedTokenCount = 0;
    _revision++;
    _generation++;
    _latestEndMs = null;
  }

  QuranLabPhonemeStreamSnapshot update(
    List<int> rawTokenIds, {
    int? settledTokenCount,
    int? lastMs,
  }) {
    // Keep word-bar ID 1: it is the only trusted word-boundary evidence.
    // Drop only blank ID 0. Keep settledTokenCount in the same raw-ID space.
    final current = rawTokenIds.where((id) => id > 0).toList(growable: false);
    if (current.isEmpty) return currentSnapshot;

    final previousStable = _latestTokenIds
        .take(_stableTokenCount)
        .toList(growable: false);
    final resetDetected = _isNewStream(current, lastMs: lastMs);

    if (resetDetected) {
      _generation++;
      _committedTokenCount = 0;
    }

    _latestTokenIds = List.unmodifiable(current);
    _latestEndMs = lastMs ?? _latestEndMs;

    final reportedStable = settledTokenCount == null
        ? current.length
        : settledTokenCount.clamp(0, current.length).toInt();
    _stableTokenCount = (reportedStable - safetyMargin)
        .clamp(0, current.length)
        .toInt();

    final currentStable = _latestTokenIds
        .take(_stableTokenCount)
        .toList(growable: false);

    if (!resetDetected) {
      final commonStable = _commonPrefixLength(previousStable, currentStable);
      if (commonStable < _committedTokenCount) {
        _committedTokenCount = commonStable;
      }
      if (_committedTokenCount > _stableTokenCount) {
        _committedTokenCount = _stableTokenCount;
      }
    }

    _revision++;
    return _buildSnapshot(resetDetected: resetDetected);
  }

  /// Commits only the prefix that is still identical in the latest snapshot.
  int commit(QuranLabPhonemeStreamSnapshot snapshot) {
    if (snapshot.generation != _generation) return _committedTokenCount;

    final currentStable = _latestTokenIds
        .take(_stableTokenCount)
        .toList(growable: false);
    final common = _commonPrefixLength(snapshot.stableTokenIds, currentStable);
    _committedTokenCount = common.clamp(0, _stableTokenCount).toInt();
    return _committedTokenCount;
  }

  bool _isNewStream(List<int> current, {int? lastMs}) {
    if (_latestTokenIds.length < minimumRestartEvidence ||
        current.length < minimumRestartEvidence) {
      return false;
    }

    final previousEndMs = _latestEndMs;
    if (lastMs != null &&
        previousEndMs != null &&
        lastMs + 500 < previousEndMs) {
      return true;
    }

    final common = _commonPrefixLength(_latestTokenIds, current);
    final significantShrink = current.length + 8 < _latestTokenIds.length;
    if (significantShrink && common == current.length) return true;

    final comparedLength = _latestTokenIds.length < current.length
        ? _latestTokenIds.length
        : current.length;
    final requiredCommon = (comparedLength * restartCommonPrefixRatio).ceil();
    return common < requiredCommon;
  }

  int _commonPrefixLength(List<int> a, List<int> b) {
    final limit = a.length < b.length ? a.length : b.length;
    var index = 0;
    while (index < limit && a[index] == b[index]) {
      index++;
    }
    return index;
  }

  List<List<int>> _completeWords(List<int> stable) {
    final words = <List<int>>[];
    var current = <int>[];

    for (final id in stable) {
      if (id == 1) {
        if (current.isNotEmpty) {
          words.add(List<int>.unmodifiable(current));
          current = <int>[];
        }
      } else if (id > 1) {
        current.add(id);
      }
    }

    // An unterminated tail is deliberately excluded: only SDK word bars
    // prove that a word is complete.
    return words;
  }

  QuranLabPhonemeStreamSnapshot _buildSnapshot({
    required bool resetDetected,
  }) {
    final stable = _latestTokenIds
        .take(_stableTokenCount)
        .toList(growable: false);
    final words = _completeWords(stable);
    final selectedWords = words.length <= matchWordCount
        ? words
        : words.skip(words.length - matchWordCount).toList(growable: false);
    final matchIds = <int>[];
    for (final word in selectedWords) {
      if (matchIds.isNotEmpty) matchIds.add(1);
      matchIds.addAll(word);
    }

    return QuranLabPhonemeStreamSnapshot(
      revision: _revision,
      generation: _generation,
      fullTokenIds: List.unmodifiable(_latestTokenIds),
      stableTokenIds: List.unmodifiable(stable),
      matchTokenIds: List.unmodifiable(matchIds),
      stableTokenCount: _stableTokenCount,
      committedTokenCount: _committedTokenCount,
      completeWordCount: words.length,
      resetDetected: resetDetected,
    );
  }
}
