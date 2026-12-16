class QuranPhraseSearchWord {
  const QuranPhraseSearchWord({
    required this.key,
    required this.page,
    required this.search,
    required this.text,
  });

  final String key;
  final int page;
  final String search;
  final String text;
}

class QuranPhraseSearchResult {
  const QuranPhraseSearchResult({
    required this.surahNumber,
    required this.surahName,
    required this.ayahNumber,
    required this.page,
    required this.ayahText,
    required this.highlightKey,
  });

  final int surahNumber;
  final String surahName;
  final int ayahNumber;
  final int page;
  final String ayahText;
  final String highlightKey;
}

class QuranPhraseSearch {
  QuranPhraseSearch(Iterable<QuranPhraseSearchWord> words) {
    final groups = <String, List<_SearchWord>>{};

    for (final word in words) {
      final parts = word.key.split(':');
      if (parts.length != 3) continue;

      final surah = int.tryParse(parts[0]);
      final ayah = int.tryParse(parts[1]);
      final position = int.tryParse(parts[2]);

      if (surah == null ||
          ayah == null ||
          position == null ||
          surah < 1 ||
          surah > 114 ||
          ayah < 1 ||
          position < 1) {
        continue;
      }

      final normalized = normalize(word.search);
      if (normalized.isEmpty || word.text.trim().isEmpty) continue;

      final groupKey = '$surah:$ayah';
      groups.putIfAbsent(groupKey, () => []);
      groups[groupKey]!.add(
        _SearchWord(
          key: word.key,
          page: word.page,
          position: position,
          search: normalized,
          text: word.text.trim(),
        ),
      );
    }

    for (final entry in groups.entries) {
      final parts = entry.key.split(':');
      final surah = int.parse(parts[0]);
      final ayah = int.parse(parts[1]);
      final group = entry.value
        ..sort((a, b) => a.position.compareTo(b.position));

      final display = <String>[];
      final searchable = <int>[];
      final keys = <String>[];
      final pages = <int>[];

      for (final word in group) {
        display.add(word.text);
        for (final rune in word.search.runes) {
          searchable.add(rune);
          keys.add(word.key);
          pages.add(word.page);
        }
      }

      if (searchable.isEmpty) continue;

      _ayahs.add(
        _SearchAyah(
          surah: surah,
          ayah: ayah,
          page: group.first.page,
          text: display.join(' '),
          characters: searchable,
          characterKeys: keys,
          characterPages: pages,
        ),
      );
    }

    _ayahs.sort((a, b) {
      final bySurah = a.surah.compareTo(b.surah);
      return bySurah != 0 ? bySurah : a.ayah.compareTo(b.ayah);
    });
  }

  static const List<String> surahNames = [
    'الفاتحة',
    'البقرة',
    'آل عمران',
    'النساء',
    'المائدة',
    'الأنعام',
    'الأعراف',
    'الأنفال',
    'التوبة',
    'يونس',
    'هود',
    'يوسف',
    'الرعد',
    'إبراهيم',
    'الحجر',
    'النحل',
    'الإسراء',
    'الكهف',
    'مريم',
    'طه',
    'الأنبياء',
    'الحج',
    'المؤمنون',
    'النور',
    'الفرقان',
    'الشعراء',
    'النمل',
    'القصص',
    'العنكبوت',
    'الروم',
    'لقمان',
    'السجدة',
    'الأحزاب',
    'سبأ',
    'فاطر',
    'يس',
    'الصافات',
    'ص',
    'الزمر',
    'غافر',
    'فصلت',
    'الشورى',
    'الزخرف',
    'الدخان',
    'الجاثية',
    'الأحقاف',
    'محمد',
    'الفتح',
    'الحجرات',
    'ق',
    'الذاريات',
    'الطور',
    'النجم',
    'القمر',
    'الرحمن',
    'الواقعة',
    'الحديد',
    'المجادلة',
    'الحشر',
    'الممتحنة',
    'الصف',
    'الجمعة',
    'المنافقون',
    'التغابن',
    'الطلاق',
    'التحريم',
    'الملك',
    'القلم',
    'الحاقة',
    'المعارج',
    'نوح',
    'الجن',
    'المزمل',
    'المدثر',
    'القيامة',
    'الإنسان',
    'المرسلات',
    'النبأ',
    'النازعات',
    'عبس',
    'التكوير',
    'الانفطار',
    'المطففين',
    'الانشقاق',
    'البروج',
    'الطارق',
    'الأعلى',
    'الغاشية',
    'الفجر',
    'البلد',
    'الشمس',
    'الليل',
    'الضحى',
    'الشرح',
    'التين',
    'العلق',
    'القدر',
    'البينة',
    'الزلزلة',
    'العاديات',
    'القارعة',
    'التكاثر',
    'العصر',
    'الهمزة',
    'الفيل',
    'قريش',
    'الماعون',
    'الكوثر',
    'الكافرون',
    'النصر',
    'المسد',
    'الإخلاص',
    'الفلق',
    'الناس',
  ];

  final List<_SearchAyah> _ayahs = [];

  static String normalize(String value) {
    return value
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u06D6-\u06ED]'), '')
        .replaceAll('ـ', '')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp('[إأآٱ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll(RegExp(r'[^ء-ي]'), '');
  }

  List<QuranPhraseSearchResult> search(String input) {
    final query = normalize(input);
    if (query.length < 2) return const [];

    final queryRunes = query.runes.toList(growable: false);
    final results = <QuranPhraseSearchResult>[];

    for (final ayah in _ayahs) {
      final match = _findMatch(ayah.characters, queryRunes);
      if (match == null) continue;

      final keyIndex = match.clamp(0, ayah.characterKeys.length - 1);
      results.add(
        QuranPhraseSearchResult(
          surahNumber: ayah.surah,
          surahName: surahNames[ayah.surah - 1],
          ayahNumber: ayah.ayah,
          page: ayah.characterPages[keyIndex],
          ayahText: ayah.text,
          highlightKey: ayah.characterKeys[keyIndex],
        ),
      );
    }

    return List.unmodifiable(results);
  }

  List<QuranPhraseSearchResult> searchExact(String input) {
    final query = normalize(input);
    if (query.isEmpty) return const [];

    final queryRunes = query.runes.toList(growable: false);
    final results = <QuranPhraseSearchResult>[];

    for (final ayah in _ayahs) {
      if (queryRunes.length > ayah.characters.length) continue;

      for (
        var start = 0;
        start <= ayah.characters.length - queryRunes.length;
        start++
      ) {
        var exact = true;

        for (var i = 0; i < queryRunes.length; i++) {
          if (ayah.characters[start + i] != queryRunes[i]) {
            exact = false;
            break;
          }
        }

        if (!exact) continue;

        final last = start + queryRunes.length - 1;

        if (start > 0 &&
            ayah.characterKeys[start - 1] == ayah.characterKeys[start]) {
          continue;
        }

        if (last + 1 < ayah.characterKeys.length &&
            ayah.characterKeys[last + 1] == ayah.characterKeys[last]) {
          continue;
        }

        results.add(
          QuranPhraseSearchResult(
            surahNumber: ayah.surah,
            surahName: surahNames[ayah.surah - 1],
            ayahNumber: ayah.ayah,
            page: ayah.characterPages[start],
            ayahText: ayah.text,
            highlightKey: ayah.characterKeys[start],
          ),
        );
      }
    }

    return List.unmodifiable(results);
  }

  int? _findMatch(List<int> text, List<int> query) {
    if (query.isEmpty || text.isEmpty) return null;

    if (query.length > text.length) {
      // لا نسمح بتصحيح عبارة أطول من نص الآية.
      return null;
    }

    for (var start = 0; start <= text.length - query.length; start++) {
      var exact = true;
      for (var i = 0; i < query.length; i++) {
        if (text[start + i] != query[i]) {
          exact = false;
          break;
        }
      }
      if (exact) return start;
    }

    // التصحيح التقريبي محافظ، ولا يخمّن في الاستعلامات القصيرة.
    if (query.length < 5) return null;

    final cutoff = query.length <= 8 ? 1 : (query.length <= 24 ? 2 : 3);
    var bestDistance = cutoff + 1;
    int? bestStart;

    final minimumLength = query.length - cutoff;
    final maximumLength = query.length + cutoff;

    for (var start = 0; start < text.length; start++) {
      final available = text.length - start;
      if (available < minimumLength) break;

      final upper = available < maximumLength ? available : maximumLength;

      for (var length = minimumLength; length <= upper; length++) {
        final distance = _distance(
          query,
          text,
          start,
          length,
          bestDistance - 1,
        );

        if (distance < bestDistance) {
          bestDistance = distance;
          bestStart = start;
          if (distance == 0) return start;
        }
      }
    }

    return bestDistance <= cutoff ? bestStart : null;
  }

  int _distance(List<int> a, List<int> b, int start, int length, int cutoff) {
    if ((a.length - length).abs() > cutoff) return cutoff + 1;

    var previous = List<int>.generate(length + 1, (i) => i);

    for (var i = 1; i <= a.length; i++) {
      final current = List<int>.filled(length + 1, 0);
      current[0] = i;
      var rowMinimum = current[0];

      for (var j = 1; j <= length; j++) {
        final cost = a[i - 1] == b[start + j - 1] ? 0 : 1;

        var value = previous[j] + 1;
        final insertion = current[j - 1] + 1;
        final substitution = previous[j - 1] + cost;

        if (insertion < value) value = insertion;
        if (substitution < value) value = substitution;

        current[j] = value;
        if (value < rowMinimum) rowMinimum = value;
      }

      if (rowMinimum > cutoff) return cutoff + 1;
      previous = current;
    }

    return previous[length];
  }
}

class _SearchWord {
  const _SearchWord({
    required this.key,
    required this.page,
    required this.position,
    required this.search,
    required this.text,
  });

  final String key;
  final int page;
  final int position;
  final String search;
  final String text;
}

class _SearchAyah {
  const _SearchAyah({
    required this.surah,
    required this.ayah,
    required this.page,
    required this.text,
    required this.characters,
    required this.characterKeys,
    required this.characterPages,
  });

  final int surah;
  final int ayah;
  final int page;
  final String text;
  final List<int> characters;
  final List<String> characterKeys;
  final List<int> characterPages;
}