import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';

class QuranTj3Match {
  const QuranTj3Match({
    required this.surah,
    required this.ayah,
    required this.ayaText,
    required this.wordIndex,
    required this.score,
    required this.matchedIds,
  });

  final int surah;
  final int ayah;
  final String ayaText;
  final int wordIndex;
  final double score;
  final List<int> matchedIds;

  String get wordKey => '$surah:$ayah:$wordIndex';

  Map<String, dynamic> _toMap() => {
    'surah': surah,
    'ayah': ayah,
    'ayaText': ayaText,
    'wordIndex': wordIndex,
    'score': score,
    'matchedIds': matchedIds,
  };

  factory QuranTj3Match._fromMap(Map<dynamic, dynamic> map) {
    return QuranTj3Match(
      surah: map['surah'] as int,
      ayah: map['ayah'] as int,
      ayaText: map['ayaText'] as String,
      wordIndex: map['wordIndex'] as int,
      score: (map['score'] as num).toDouble(),
      matchedIds: (map['matchedIds'] as List).cast<int>(),
    );
  }
}

/// يختار أسبق مرشح حسب ترتيب القرآن من المرشحين المتعادلين.
QuranTj3Match? selectTj3TieBreakCandidate(Iterable<QuranTj3Match> candidates) {
  final ordered = candidates.toList();
  if (ordered.isEmpty) return null;

  ordered.sort((a, b) {
    final surahOrder = a.surah.compareTo(b.surah);
    if (surahOrder != 0) return surahOrder;

    final ayahOrder = a.ayah.compareTo(b.ayah);
    if (ayahOrder != 0) return ayahOrder;

    return a.wordIndex.compareTo(b.wordIndex);
  });

  return ordered.first;
}

class _Tj3Ayah {
  const _Tj3Ayah({
    required this.surah,
    required this.ayah,
    required this.text,
    required this.ids,
    required this.wordIndexes,
  });

  final int surah;
  final int ayah;
  final String text;
  final List<int> ids;
  final List<int> wordIndexes;
}

class QuranTj3Retriever {
  QuranTj3Retriever._(
    this._commands,
    this._responses,
    this._isolate,
    this._subscription,
  );

  final SendPort _commands;
  final ReceivePort _responses;
  final Isolate _isolate;
  final StreamSubscription<dynamic> _subscription;
  final Map<int, Completer<QuranTj3Match?>> _pending = {};
  int _nextId = 0;
  bool _disposed = false;

  static const String assetPath =
      'assets/recitation/quran_phonemes/quran_lab_tj3/quran_tj3_reference.jsonl';

  static Future<QuranTj3Retriever> load() async {
    final source = await rootBundle.loadString(assetPath);
    final responses = ReceivePort();
    final ready = Completer<SendPort>();
    late QuranTj3Retriever retriever;

    final subscription = responses.listen((message) {
      if (message is! List || message.isEmpty) return;

      switch (message[0]) {
        case 'ready':
          if (!ready.isCompleted) {
            ready.complete(message[1] as SendPort);
          }
          return;

        case 'startupError':
          if (!ready.isCompleted) {
            ready.completeError(StateError(message[1].toString()));
          }
          return;

        case 'result':
          if (message.length < 3) return;
          final id = message[1] as int;
          final completer = retriever._pending.remove(id);
          if (completer == null || completer.isCompleted) return;
          final value = message[2];
          completer.complete(
            value == null
                ? null
                : QuranTj3Match._fromMap(value as Map<dynamic, dynamic>),
          );
          return;

        case 'matchError':
          if (message.length < 3) return;
          final id = message[1] as int;
          final completer = retriever._pending.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.completeError(StateError(message[2].toString()));
          }
          return;
      }
    });

    Isolate isolate;
    try {
      isolate = await Isolate.spawn<List<dynamic>>(_tj3Worker, [
        responses.sendPort,
        source,
      ]);

      final commands = await ready.future;
      retriever = QuranTj3Retriever._(
        commands,
        responses,
        isolate,
        subscription,
      );
      return retriever;
    } catch (_) {
      await subscription.cancel();
      responses.close();
      rethrow;
    }
  }

  Future<QuranTj3Match?> match(
    List<int> rawIds, {
    String? afterWordKey,
    bool requireUnique = false,
  }) {
    if (_disposed) {
      return Future.error(StateError('TJ3 retriever is disposed'));
    }

    final id = ++_nextId;
    final completer = Completer<QuranTj3Match?>();
    _pending[id] = completer;
    _commands.send([id, rawIds, afterWordKey, requireUnique]);
    return completer.future;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;

    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('TJ3 retriever disposed'));
      }
    }
    _pending.clear();

    _isolate.kill(priority: Isolate.immediate);
    unawaited(_subscription.cancel());
    _responses.close();
  }
}

void _tj3Worker(List<dynamic> args) {
  final reply = args[0] as SendPort;
  final source = args[1] as String;

  try {
    final index = _Tj3Index.fromJsonl(source);
    final commands = ReceivePort();
    reply.send(['ready', commands.sendPort]);

    commands.listen((message) {
      if (message is! List || message.length < 2) return;
      final id = message[0] as int;
      final ids = (message[1] as List).cast<int>();
      final afterWordKey = message.length > 2 ? message[2] as String? : null;
      final requireUnique = message.length > 3 && message[3] == true;

      try {
        final result = index.match(
          ids,
          afterWordKey: afterWordKey,
          requireUnique: requireUnique,
        );
        reply.send(['result', id, result?._toMap()]);
      } catch (error) {
        reply.send(['matchError', id, error.toString()]);
      }
    });
  } catch (error) {
    reply.send(['startupError', error.toString()]);
  }
}

class _Tj3Sequence {
  const _Tj3Sequence({
    required this.ids,
    required this.ayahIndexes,
    required this.originalIndexes,
  });

  final List<int> ids;
  final List<int> ayahIndexes;
  final List<int> originalIndexes;
}

class _Tj3Index {
  _Tj3Index(this.ayat);

  final List<_Tj3Ayah> ayat;
  final List<_Tj3Sequence> sequences = [];
  final Map<String, int> _ayahOrder = {};
  final Map<String, List<(int, int)>> trigrams = {};
  final Map<String, List<(int, int)>> bigrams = {};

  static _Tj3Index fromJsonl(String source) {
    final ayat = <_Tj3Ayah>[];

    for (final line in const LineSplitter().convert(source)) {
      if (line.trim().isEmpty) continue;
      final row = jsonDecode(line) as Map<String, dynamic>;
      final ids = (row['ids'] as List).map((e) => (e as num).toInt()).toList();
      final words = (row['wordIndexes'] as List)
          .map((e) => (e as num).toInt())
          .toList();

      if (ids.length != words.length) {
        throw FormatException('TJ3 ids/wordIndexes mismatch');
      }

      ayat.add(
        _Tj3Ayah(
          surah: (row['surah'] as num).toInt(),
          ayah: (row['ayah'] as num).toInt(),
          text: row['text'] as String,
          ids: ids,
          wordIndexes: words,
        ),
      );
    }

    if (ayat.length != 6236) {
      throw FormatException('TJ3 expected 6236 ayat, found ${ayat.length}');
    }

    final index = _Tj3Index(ayat);
    index._build();
    return index;
  }

  void _build() {
    _ayahOrder.clear();
    for (var i = 0; i < ayat.length; i++) {
      final ayah = ayat[i];
      _ayahOrder['${ayah.surah}:${ayah.ayah}'] = i;
    }

    // Build one searchable sequence per surah. This allows a recognized
    // phoneme window to span any number of consecutive ayat without ever
    // joining the end of one surah to the beginning of another.
    var start = 0;
    while (start < ayat.length) {
      var end = start + 1;
      while (end < ayat.length && ayat[end].surah == ayat[start].surah) {
        end++;
      }
      _addSequence(
        List<int>.generate(end - start, (offset) => start + offset),
      );
      start = end;
    }
  }

  void _addSequence(List<int> ayahIds) {
    final ids = <int>[];
    final ayahIndexes = <int>[];
    final originalIndexes = <int>[];

    for (final ayahIndex in ayahIds) {
      final ayah = ayat[ayahIndex];
      for (var p = 0; p < ayah.ids.length; p++) {
        final id = ayah.ids[p];
        if (id == 0 || id == 1) continue;
        ids.add(id);
        ayahIndexes.add(ayahIndex);
        originalIndexes.add(p);
      }
    }

    if (ids.isEmpty) return;
    final sequenceIndex = sequences.length;
    sequences.add(
      _Tj3Sequence(
        ids: ids,
        ayahIndexes: ayahIndexes,
        originalIndexes: originalIndexes,
      ),
    );

    for (var p = 0; p + 1 < ids.length; p++) {
      bigrams.putIfAbsent(_key(ids, p, 2), () => []).add((sequenceIndex, p));
    }
    for (var p = 0; p + 2 < ids.length; p++) {
      trigrams.putIfAbsent(_key(ids, p, 3), () => []).add((sequenceIndex, p));
    }
  }

  String _key(List<int> ids, int start, int count) =>
      ids.skip(start).take(count).join(',');

  int _threshold(int length) {
    if (length <= 3) return 1;
    if (length == 4) return 2;
    if (length == 5) return 3;
    return 4;
  }

  bool _isCandidateStartNearCursor(
    _Tj3Sequence sequence,
    int start,
    String? cursorKey,
  ) {
    if (cursorKey == null || cursorKey.trim().isEmpty) return true;
    if (start < 0 || start >= sequence.ayahIndexes.length) return false;

    final cursor = cursorKey.split(':');
    if (cursor.length != 3) return false;

    final cursorSurah = int.tryParse(cursor[0]);
    final cursorAyah = int.tryParse(cursor[1]);
    if (cursorSurah == null || cursorAyah == null) return false;

    final cursorOrder = _ayahOrder['$cursorSurah:$cursorAyah'];
    if (cursorOrder == null) return false;

    final ayahIndex = sequence.ayahIndexes[start];
    if (ayahIndex < 0 || ayahIndex >= ayat.length) return false;

    final candidateAyah = ayat[ayahIndex];
    final candidateOrder =
        _ayahOrder['${candidateAyah.surah}:${candidateAyah.ayah}'];
    if (candidateOrder == null) return false;

    return candidateOrder >= cursorOrder && candidateOrder <= cursorOrder + 1;
  }

  bool _isAfterCursor(String key, String? cursorKey) {
    if (cursorKey == null || cursorKey.trim().isEmpty) return true;

    final current = key.split(':');
    final cursor = cursorKey.split(':');
    if (current.length != 3 || cursor.length != 3) return false;

    final currentSurah = int.tryParse(current[0]);
    final currentAyah = int.tryParse(current[1]);
    final currentWord = int.tryParse(current[2]);
    final cursorSurah = int.tryParse(cursor[0]);
    final cursorAyah = int.tryParse(cursor[1]);
    final cursorWord = int.tryParse(cursor[2]);

    if (currentSurah == null ||
        currentAyah == null ||
        currentWord == null ||
        cursorSurah == null ||
        cursorAyah == null ||
        cursorWord == null) {
      return false;
    }

    final currentOrder = _ayahOrder['$currentSurah:$currentAyah'];
    final cursorOrder = _ayahOrder['$cursorSurah:$cursorAyah'];
    if (currentOrder == null || cursorOrder == null) return false;

    final distance = currentOrder - cursorOrder;
    if (distance < 0) return false;

    // The match may finish several ayat after the cursor when the audio
    // window spans them. Its start is still constrained separately to the
    // current or immediately following ayah by _isCandidateStartNearCursor.
    if (distance == 0) return currentWord > cursorWord;
    return true;
  }

  QuranTj3Match? match(
    List<int> rawIds, {
    String? afterWordKey,
    bool requireUnique = false,
  }) {
    final input = rawIds.where((id) => id > 1).toList(growable: false);
    if (input.length < 3 || (requireUnique && input.length < 12)) return null;

    final votes = <String, int>{};
    final positions = <String, (int, int)>{};

    void collect(Map<String, List<(int, int)>> source, int size) {
      for (var i = 0; i + size <= input.length; i++) {
        final hits = source[_key(input, i, size)];
        if (hits == null) continue;

        for (final hit in hits) {
          final start = hit.$2 - i;
          if (start < 0) continue;
          final sequence = sequences[hit.$1];
          if (!_isCandidateStartNearCursor(sequence, start, afterWordKey)) {
            continue;
          }
          final key = '${hit.$1}:$start';
          positions[key] = (hit.$1, start);
          votes.update(key, (v) => v + 1, ifAbsent: () => 1);
        }
      }
    }

    collect(trigrams, 3);
    var threshold = _threshold(input.length);
    var candidates = votes.entries
        .where((entry) => entry.value >= threshold)
        .map((entry) => positions[entry.key]!)
        .toList();

    if (candidates.isEmpty) {
      votes.clear();
      positions.clear();
      collect(bigrams, 2);
      threshold = input.length <= 3 ? 1 : 2;
      candidates = votes.entries
          .where((entry) => entry.value >= threshold)
          .map((entry) => positions[entry.key]!)
          .toList();
    }

    final bestCandidates = <QuranTj3Match>[];
    var bestScore = 0.0;
    final tolerance = input.length ~/ 4;

    for (final candidate in candidates) {
      final sequence = sequences[candidate.$1];
      final start = candidate.$2;
      if (start >= sequence.ids.length) continue;

      final minLength = (input.length - tolerance).clamp(
        3,
        sequence.ids.length,
      );
      final maxLength = (input.length + tolerance).clamp(
        3,
        sequence.ids.length,
      );

      for (var length = minLength; length <= maxLength; length++) {
        final end = start + length;
        if (end > sequence.ids.length) continue;

        final window = sequence.ids.sublist(start, end);
        final distance = _distance(input, window);
        final score =
            1.0 - distance / (input.length > length ? input.length : length);
        if (score < 0.78) continue;

        final mapped = end - 1;
        final ayahIndex = sequence.ayahIndexes[mapped];
        final ayah = ayat[ayahIndex];
        final original = sequence.originalIndexes[mapped];

        var word = ayah.wordIndexes[original];
        if (word == 0) {
          for (var p = original - 1; p >= 0; p--) {
            if (ayah.wordIndexes[p] > 0) {
              word = ayah.wordIndexes[p];
              break;
            }
          }
        }
        if (word <= 0) continue;

        final key = '${ayah.surah}:${ayah.ayah}:$word';
        if (!_isAfterCursor(key, afterWordKey)) continue;

        if (score > bestScore + 0.0001) {
          bestScore = score;
          bestCandidates.clear();
          bestCandidates.add(
            QuranTj3Match(
              surah: ayah.surah,
              ayah: ayah.ayah,
              ayaText: ayah.text,
              wordIndex: word,
              score: score,
              matchedIds: List.unmodifiable(input),
            ),
          );
        } else if ((score - bestScore).abs() <= 0.0001) {
          if (!bestCandidates.any((item) => item.wordKey == key)) {
            bestCandidates.add(
              QuranTj3Match(
                surah: ayah.surah,
                ayah: ayah.ayah,
                ayaText: ayah.text,
                wordIndex: word,
                score: score,
                matchedIds: List.unmodifiable(input),
              ),
            );
          }
        }
      }
    }

    // قبل تثبيت نقطة البداية لا نختار أسبق نتيجة عند التعادل؛ ننتظر
    // نافذة أطول حتى يكون موضع البداية مدعوماً بمرشح فريد.
    if (requireUnique && bestCandidates.length != 1) return null;
    return selectTj3TieBreakCandidate(bestCandidates);
  }

  int _distance(List<int> a, List<int> b) {
    var previous = List<int>.generate(b.length + 1, (i) => i);

    for (var i = 1; i <= a.length; i++) {
      final current = List<int>.filled(b.length + 1, 0);
      current[0] = i;

      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        final deletion = previous[j] + 1;
        final insertion = current[j - 1] + 1;
        final substitution = previous[j - 1] + cost;

        current[j] = deletion < insertion
            ? (deletion < substitution ? deletion : substitution)
            : (insertion < substitution ? insertion : substitution);
      }
      previous = current;
    }
    return previous[b.length];
  }
}
