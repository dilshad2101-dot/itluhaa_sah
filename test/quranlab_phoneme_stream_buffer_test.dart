import 'package:flutter_test/flutter_test.dart';

import '../lib/features/recitation/data/quran_tj3_retriever.dart';
import '../lib/features/recitation/data/quranlab_phoneme_stream_buffer.dart';

List<int> _word(int seed) => [
  2 + (seed % 20),
  31 + (seed % 6),
  3 + (seed % 20),
  31 + ((seed + 2) % 6),
];

List<int> _stream(int count) {
  final ids = <int>[];
  for (var i = 0; i < count; i++) {
    ids
      ..addAll(_word(i))
      ..add(1);
  }
  return ids;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QuranLabPhonemeStreamBuffer', () {
    test('keeps complete snapshot and exposes only last three complete words', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final full = _stream(5);
      final snapshot = buffer.update(full, settledTokenCount: full.length);

      expect(snapshot.fullTokenIds, full);
      expect(snapshot.completeWordCount, 5);
      expect(snapshot.matchTokenIds, [
        ..._word(2), 1, ..._word(3), 1, ..._word(4),
      ]);
    });

    test('does not pass a partial trailing word to TJ3', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final full = [..._stream(4), ..._word(4)];
      final snapshot = buffer.update(full, settledTokenCount: full.length);

      expect(snapshot.completeWordCount, 4);
      expect(snapshot.matchTokenIds, [
        ..._word(1), 1, ..._word(2), 1, ..._word(3),
      ]);
    });

    test('slides the three-word window forward after snapshot growth', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final firstIds = _stream(3);
      final first = buffer.update(firstIds, settledTokenCount: firstIds.length);
      expect(buffer.commit(first), firstIds.length);

      final grownIds = _stream(4);
      final grown = buffer.update(grownIds, settledTokenCount: grownIds.length);

      expect(grown.matchTokenIds, [
        ..._word(1), 1, ..._word(2), 1, ..._word(3),
      ]);
      expect(grown.matchTokenIds.length, lessThanOrEqualTo(14));
    });

    test('refuses to match when SDK word-boundary tokens are absent', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final noBars = List<int>.generate(40, (i) => 2 + (i % 30));
      final snapshot = buffer.update(noBars, settledTokenCount: noBars.length);

      expect(snapshot.completeWordCount, 0);
      expect(snapshot.matchTokenIds, isEmpty);
    });

    test('excludes the unsettled tail and only counts complete stable words', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 2);
      final full = _stream(5);
      final snapshot = buffer.update(
        full,
        settledTokenCount: full.length,
      );

      expect(snapshot.stableTokenCount, full.length - 2);
      expect(snapshot.completeWordCount, 4);
      expect(snapshot.matchTokenIds, [
        ..._word(1), 1, ..._word(2), 1, ..._word(3),
      ]);
    });

    test('rolls back committed boundary when a stable token is corrected', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final original = _stream(4);
      final first = buffer.update(original, settledTokenCount: original.length);
      buffer.commit(first);

      final corrected = [...original];
      corrected[original.length - 3] = 37;
      final next = buffer.update(corrected, settledTokenCount: corrected.length);

      expect(next.committedTokenCount, lessThan(first.stableTokenCount));
    });

    test('detects a new stream after a pause/restart', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final firstIds = _stream(8);
      final first = buffer.update(firstIds, settledTokenCount: firstIds.length);
      buffer.commit(first);

      final restartedIds = List<int>.generate(40, (i) => 20 + (i % 15));
      final restarted = buffer.update(
        restartedIds,
        settledTokenCount: restartedIds.length,
      );

      expect(restarted.resetDetected, isTrue);
      expect(restarted.generation, first.generation + 1);
      expect(restarted.committedTokenCount, 0);
      expect(restarted.matchTokenIds, isEmpty);
    });

    test('detects a restarted audio clock even when the phrase repeats', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final ids = _stream(8);
      final first = buffer.update(ids, settledTokenCount: ids.length, lastMs: 5200);
      buffer.commit(first);

      final restarted = buffer.update(
        ids,
        settledTokenCount: ids.length,
        lastMs: 180,
      );

      expect(restarted.resetDetected, isTrue);
      expect(restarted.generation, first.generation + 1);
      expect(restarted.committedTokenCount, 0);
    });

    test('empty chunk does not erase the latest snapshot', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      final ids = _stream(4);
      final first = buffer.update(ids, settledTokenCount: ids.length);
      final empty = buffer.update(const []);

      expect(empty.fullTokenIds, first.fullTokenIds);
      expect(empty.matchTokenIds, first.matchTokenIds);
      expect(empty.revision, first.revision);
    });

    test('keeps TJ3 input bounded during long continuous recitation', () {
      final buffer = QuranLabPhonemeStreamBuffer(safetyMargin: 0);
      var latest = buffer.currentSnapshot;

      for (var count = 1; count <= 70; count++) {
        final ids = _stream(count);
        latest = buffer.update(ids, settledTokenCount: ids.length);
        expect(latest.matchTokenIds.length, lessThanOrEqualTo(14));
        expect(latest.completeWordCount, count);
      }

      expect(latest.fullTokenIds.length, 350);
      expect(latest.matchTokenIds, [
        ..._word(67), 1, ..._word(68), 1, ..._word(69),
      ]);
    });
  });

  test('real QuranLab raw excerpt from Surah Al-Jumu\\'ah resolves to 62:1:12', () async {
    final retriever = await QuranTj3Retriever.load();
    addTearDown(retriever.dispose);

    // Real phoneme IDs transcribed from the user's diagnostic sample.
    // This isolated retriever fixture tests TJ3, not SDK word-boundary parsing.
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
