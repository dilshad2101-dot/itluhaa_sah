class QuranLabPhonemeStreamSnapshot {
  QuranLabPhonemeStreamSnapshot({
    required this.revision,
    required this.generation,
    required this.fullTokenIds,
    required this.stableTokenIds,
    required this.matchTokenIds,
    required this.stableTokenCount,
    required this.committedTokenCount,
    required this.resetDetected,
  });

  final int revision;
  final int generation;
  final List<int> fullTokenIds;
  final List<int> stableTokenIds;
  final List<int> matchTokenIds;
  final int stableTokenCount;
  final int committedTokenCount;
  final bool resetDetected;

  bool get hasUncommittedStableTokens =>
      stableTokenCount > committedTokenCount;
}

/// Keeps the latest complete QuranLab token snapshot.
///
/// The matcher always receives a suffix of the latest stable prefix, never a
/// token delta between two snapshots. A short overlap is retained after each
/// successful match so that the next comparison can bridge word boundaries.
class QuranLabPhonemeStreamBuffer {
  QuranLabPhonemeStreamBuffer({
    this.safetyMargin = 4,
    this.overlapTokens = 8,
    this.minimumRestartEvidence = 12,
    this.restartCommonPrefixRatio = 0.55,
  }) : assert(safetyMargin >= 0),
       assert(overlapTokens >= 0),
       assert(minimumRestartEvidence >= 1),
       assert(restartCommonPrefixRatio > 0 &&
           restartCommonPrefixRatio < 1);

  final int safetyMargin;
  final int overlapTokens;
  final int minimumRestartEvidence;
  final double restartCommonPrefixRatio;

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
    // QuranLab blank and word-bar symbols are not phoneme evidence for TJ3.
    final current = rawTokenIds.where((id) => id > 1).toList(growable: false);

    // Empty/interim events must not erase the last complete snapshot.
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
      // If QuranLab revises an earlier token, roll the committed boundary
      // back to the common prefix. The next match replays that corrected tail.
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
  ///
  /// The snapshot may have been revised while TJ3/QVP was being awaited. In
  /// that case, only its unchanged stable prefix is committed.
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

  QuranLabPhonemeStreamSnapshot _buildSnapshot({
    required bool resetDetected,
  }) {
    final stable = _latestTokenIds
        .take(_stableTokenCount)
        .toList(growable: false);
    final matchStart = _committedTokenCount > overlapTokens
        ? _committedTokenCount - overlapTokens
        : 0;
    final matchIds = stable.skip(matchStart).toList(growable: false);

    return QuranLabPhonemeStreamSnapshot(
      revision: _revision,
      generation: _generation,
      fullTokenIds: List.unmodifiable(_latestTokenIds),
      stableTokenIds: List.unmodifiable(stable),
      matchTokenIds: List.unmodifiable(matchIds),
      stableTokenCount: _stableTokenCount,
      committedTokenCount: _committedTokenCount,
      resetDetected: resetDetected,
    );
  }
}
