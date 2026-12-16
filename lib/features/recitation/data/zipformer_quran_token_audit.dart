import 'dart:convert';

import 'package:flutter/services.dart';

class QuranTokenAuditReport {
  const QuranTokenAuditReport({
    required this.totalWords,
    required this.uniqueWords,
    required this.segmentableWords,
    required this.uniqueSegmentations,
    required this.ambiguousSegmentations,
    required this.unsegmentableWords,
  });

  final int totalWords;
  final int uniqueWords;
  final int segmentableWords;
  final int uniqueSegmentations;
  final int ambiguousSegmentations;
  final int unsegmentableWords;

  String get summary => [
    'إجمالي الكلمات المرجعية: $totalWords',
    'الكلمات الفريدة: $uniqueWords',
    'القابلة للتقسيم: $segmentableWords',
    'تقسيم وحيد: $uniqueSegmentations',
    'تقسيمات ملتبسة: $ambiguousSegmentations',
    'غير قابلة للتقسيم: $unsegmentableWords',
  ].join('\n');
}

class _TrieNode {
  final Map<int, _TrieNode> children = {};
  bool terminal = false;
}

class ZipformerQuranTokenAudit {
  ZipformerQuranTokenAudit._(this._root);

  final _TrieNode _root;

  static const _phonemeAsset =
      'assets/recitation/quran_phonemes/ordered_quran_phonemes.json';
  static const _tokensAsset = 'assets/recitation/zipformer/tokens.txt';

  static Future<ZipformerQuranTokenAudit> load() async {
    final tokenSource = await rootBundle.loadString(_tokensAsset);
    final root = _TrieNode();

    for (final line in const LineSplitter().convert(tokenSource)) {
      if (line.trim().isEmpty) continue;

      final separator = line.lastIndexOf(' ');
      if (separator <= 0 || separator == line.length - 1) continue;

      final token = line.substring(0, separator);
      final id = int.tryParse(line.substring(separator + 1).trim());

      if (id == null || token.isEmpty || token == '<blank>') continue;

      var node = root;
      for (final rune in token.runes) {
        node = node.children.putIfAbsent(rune, _TrieNode.new);
      }
      node.terminal = true;
    }

    if (root.children.isEmpty) {
      throw StateError('تعذر تحميل مفردات tokens.txt');
    }

    return ZipformerQuranTokenAudit._(root);
  }

  int _segmentationCount(List<int> runes) {
    final counts = List<int>.filled(runes.length + 1, 0);
    counts[runes.length] = 1;

    for (var start = runes.length - 1; start >= 0; start--) {
      var node = _root;
      for (var end = start; end < runes.length; end++) {
        node = node.children[runes[end]] ?? _TrieNode();
        if (node.children.isEmpty && !node.terminal) break;

        if (node.terminal) {
          counts[start] += counts[end + 1];
          if (counts[start] >= 2) {
            counts[start] = 2;
            break;
          }
        }
      }
    }

    return counts[0];
  }

  Future<QuranTokenAuditReport> audit() async {
    final source = await rootBundle.loadString(_phonemeAsset);
    final data = jsonDecode(source) as Map<String, dynamic>;
    final unique = <String>{};
    var total = 0;

    for (final recordValue in data.values) {
      final record = recordValue as Map<String, dynamic>;
      final phonemes = record['aya_phonemes_list'] as List?;
      if (phonemes == null) continue;

      for (final value in phonemes) {
        if (value is! String || value.isEmpty) continue;
        total++;
        unique.add(value);
      }
    }

    var segmentable = 0;
    var uniqueCount = 0;
    var ambiguous = 0;
    var unsegmentable = 0;

    for (final word in unique) {
      final count = _segmentationCount(word.runes.toList(growable: false));
      if (count == 1) {
        segmentable++;
        uniqueCount++;
      } else if (count > 1) {
        segmentable++;
        ambiguous++;
      } else {
        unsegmentable++;
      }
    }

    return QuranTokenAuditReport(
      totalWords: total,
      uniqueWords: unique.length,
      segmentableWords: segmentable,
      uniqueSegmentations: uniqueCount,
      ambiguousSegmentations: ambiguous,
      unsegmentableWords: unsegmentable,
    );
  }
}