import 'package:flutter_test/flutter_test.dart';

import '../lib/features/recitation/data/quran_tj3_retriever.dart';
import '../lib/features/recitation/data/quranlab_phoneme_stream_buffer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QuranLabPhonemeStreamBuffer', () {
    test('keeps the latest complete snapshot and excludes its unstable tail', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );

      final snapshot = buffer.update(
        List<int>.generate(12, (index) => index + 2),
        settledTokenCount: 12,
      );

      expect(snapshot.fullTokenIds, List<int>.generate(12, (i) => i + 2));
      expect(snapshot.stableTokenIds, List<int>.generate(10, (i) => i + 2));
      expect(snapshot.matchTokenIds, snapshot.stableTokenIds);
      expect(snapshot.hasUncommittedStableTokens, isTrue);
    });

    test('re-matches the committed boundary with overlap after snapshot growth', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );

      final first = buffer.update(
        List<int>.generate(12, (index) => index + 2),
        settledTokenCount: 12,
      );
      expect(buffer.commit(first), 10);

      final grown = buffer.update(
        List<int>.generate(14, (index) => index + 2),
        settledTokenCount: 14,
      );

      expect(grown.stableTokenCount, 12);
      expect(grown.committedTokenCount, 10);
      expect(grown.matchTokenIds, [9, 10, 11, 12, 13]);
    });

    test('rolls back the committed boundary when a stable token is corrected', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );

      final first = buffer.update(
        [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        settledTokenCount: 14,
      );
      expect(buffer.commit(first), 12);

      final corrected = buffer.update(
        [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 37, 13, 14, 15],
        settledTokenCount: 14,
      );

      expect(corrected.committedTokenCount, 10);
      expect(corrected.matchTokenIds, [9, 10, 11, 37, 13]);
    });

    test('detects a new snapshot after a pause/restart and clears old offset', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );

      final first = buffer.update(
        List<int>.generate(16, (index) => index + 2),
        settledTokenCount: 16,
      );
      buffer.commit(first);
      final previousGeneration = first.generation;

      final restarted = buffer.update(
        List<int>.generate(16, (index) => index + 20),
        settledTokenCount: 16,
      );

      expect(restarted.resetDetected, isTrue);
      expect(restarted.generation, previousGeneration + 1);
      expect(restarted.committedTokenCount, 0);
      expect(restarted.matchTokenIds, restarted.stableTokenIds);
    });

    test('detects a large snapshot contraction instead of retaining a stale offset', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );
      final first = buffer.update(
        List<int>.generate(24, (index) => index + 2),
        settledTokenCount: 24,
      );
      buffer.commit(first);

      final contracted = buffer.update(
        List<int>.generate(12, (index) => index + 2),
        settledTokenCount: 12,
      );

      expect(contracted.resetDetected, isTrue);
      expect(contracted.committedTokenCount, 0);
      expect(contracted.matchTokenIds, contracted.stableTokenIds);
    });

    test('detects a restarted audio clock even when the new phrase begins identically', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 2,
        overlapTokens: 3,
      );
      final tokens = List<int>.generate(18, (index) => index + 2);
      final first = buffer.update(
        tokens,
        settledTokenCount: 18,
        lastMs: 5200,
      );
      buffer.commit(first);

      final restarted = buffer.update(
        tokens,
        settledTokenCount: 18,
        lastMs: 180,
      );

      expect(restarted.resetDetected, isTrue);
      expect(restarted.generation, first.generation + 1);
      expect(restarted.committedTokenCount, 0);
    });

    test('an empty chunk does not erase the last complete snapshot', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 2);
      final first = buffer.update(
        List<int>.generate(16, (index) => index + 2),
        settledTokenCount: 16,
      );

      final afterEmpty = buffer.update(const []);

      expect(afterEmpty.fullTokenIds, first.fullTokenIds);
      expect(afterEmpty.stableTokenIds, first.stableTokenIds);
      expect(afterEmpty.revision, first.revision);
    });

    test('supports a rolling snapshot longer than one minute without a fixed cap', () {
      final buffer = QuranLabPhonemeStreamBuffer(
        safetyMargin: 4,
        overlapTokens: 8,
      );
      final growing = <int>[];

      QuranLabPhonemeStreamSnapshot? latest;
      for (var second = 0; second < 70; second++) {
        for (var token = 0; token < 3; token++) {
          growing.add(2 + ((second * 3 + token) % 36));
        }
        latest = buffer.update(
          growing,
          settledTokenCount: growing.length,
        );
        if (latest.hasUncommittedStableTokens &&
            latest.matchTokenIds.length >= 12) {
          buffer.commit(latest);
        }
      }

      expect(latest, isNotNull);
      final finalSnapshot = latest!;
      expect(finalSnapshot.fullTokenIds.length, 210);
      expect(finalSnapshot.stableTokenCount, 206);
      expect(finalSnapshot.generation, 0);
    });
  });

  test('real QuranLab raw excerpt from Surah Al-Jumu\'ah resolves to 62:1:12', () async {
    final retriever = await QuranTj3Retriever.load();
    addTearDown(retriever.dispose);

    // Token IDs transcribed from the actual QuranLab raw sample in the
    // user's diagnostic report: "يسبح لله ما في السماوات وما في الأرض
    // الملك القدوس العزيز الحكيم". No word boundaries are assumed.
    const rawIds = <int>[
      29, 33, 13, 31, 3, 32, 7, 33, 24, 32, 24, 34, 27, 32, 25, 34,
      21, 32, 13, 31, 25, 34, 28, 34, 4, 32, 28, 31, 25, 34, 21, 32,
      24, 2, 31, 11, 16, 32, 24, 25, 31, 24, 32, 23, 32, 24, 22, 33,
      9, 36, 13, 32, 24, 19, 31, 12, 35, 12, 32, 24, 7, 31, 23, 35, 25,
    ];

    final match = await retriever.match(rawIds);

    expect(match, isNotNull);
    expect(match!.wordKey, '62:1:12');
    expect(match.score, greaterThanOrEqualTo(0.78));
  });
}
