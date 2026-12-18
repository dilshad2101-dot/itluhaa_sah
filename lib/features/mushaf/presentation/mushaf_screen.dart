import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../domain/quran_phrase_search.dart';
import 'package:qvp_flutter/qvp_flutter.dart';
import '../../recitation/data/quranlab_recitation_service.dart';
import '../../recitation/data/recitation_monitor.dart';
import '../../recitation/data/recitation_error_store.dart';
import '../../recitation/data/quran_phoneme_pipeline_manager.dart';
import '../../recitation/data/quranlab_phoneme_stream_buffer.dart';

class MushafScreen extends StatefulWidget {
  const MushafScreen({
    super.key,
    this.onRecitationStateChanged,
    this.onOpenErrors,
    this.errorCount = 0,
  });

  final VoidCallback? onRecitationStateChanged;
  final VoidCallback? onOpenErrors;
  final int errorCount;

  @override
  MushafScreenState createState() => MushafScreenState();
}

class MushafScreenState extends State<MushafScreen> {
  final RecitationMonitor _monitor = RecitationMonitor();
  final QuranPhonemePipelineManager _phonemePipelineManager =
      QuranPhonemePipelineManager();
  String _lastPipelinePreview = "";
  QvpEngine? _engine;
  QvpPage? _page;

  int _pageNumber = 1;
  bool _loading = false;
  String? _error;
  int _attachedWords = 0;

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  void focusSearch() {
    if (!mounted) return;
    _showSearchDialog();
  }

  Future<List<_QuranSearchWord>>? _indexFuture;
  List<_QuranSearchWord>? _orderedSearchWords;
  Map<String, int>? _searchIndexByKey;
  bool _acceptQuranLabChunks = false;
  bool _quranLabFinishing = false;
  bool _quranLabDraining = false;
  bool _quranLabFinalized = false;
  int _quranLabDiagnosticChunkNumber = 0;
  List<String> _quranLabPreviousWordSignatures = [];
  final QuranLabPhonemeStreamBuffer _quranLabPhonemeStreamBuffer =
      QuranLabPhonemeStreamBuffer();
  int _recitationGeneration = 0;

  // مطابقة TJ3 واحدة في كل مرة، مع حفظ جميع المقاطع حسب وصولها.
  bool _tj3MatchRunning = false;
  final List<_PendingTj3Match> _tj3PendingMatches = [];
  QuranPhraseSearch? _phraseSearch;
  List<QuranPhraseSearchResult> _searchResults = [];
  bool _searchLoading = false;
  String? _searchError;
  int? _searchHighlightHandle;
  int? _recitationHighlightHandle;
  int? _recitationAyahHighlightHandle;
  final List<int> _recitationCorrectHandles = [];
  final Set<String> _recitationCorrectKeys = <String>{};
  final Set<String> _recitationErrorKeys = <String>{};
  String? _lastRecitationWordKey;
  bool _manualRecitationStartPending = false;
  String? _pendingRecitationText;
  String? _lastRecognitionWindowText;

  final List<String> _autoAnchorTokens = [];
  final List<String> _matchTokens = [];
  bool _recitationQueueRunning = false;
  String _recitationQueuePendingText = '';
  int _recitationQueuePendingGeneration = -1;

  StreamSubscription<Map<String, dynamic>>? _quranLabEventSubscription;
  bool _quranLabReady = false;
  bool _micBusy = false;
  bool _micRunning = false;
  bool _diagnosticsVisible = false;
  bool _diagnosticsExpanded = true;
  final List<String> _diagnosticMessages = [];
  double _audioLevel = 0.0;
  String _recognizedText = '';
  String _recognizedTokens = '';

  bool _quranLabDiagnosing = false;
  String? _quranLabDiagnosticReport;

  Timer? _debounce;

  Future<void> _showSearchDialog() async {
    var requestedFocus = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, updateDialog) {
            if (!requestedFocus) {
              requestedFocus = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (dialogContext.mounted) {
                  _searchFocusNode.requestFocus();
                }
              });
            }

            return AlertDialog(
              title: const Text('البحث في القرآن الكريم'),
              content: SizedBox(
                width: double.maxFinite,
                height: 430,
                child: Column(
                  children: [
                    TextField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      textInputAction: TextInputAction.search,
                      onChanged: (value) {
                        _debounce?.cancel();
                        _debounce = Timer(
                          const Duration(milliseconds: 450),
                          () async {
                            await _search(value);
                            if (dialogContext.mounted) {
                              updateDialog(() {});
                            }
                          },
                        );
                      },
                      onSubmitted: (value) async {
                        _debounce?.cancel();
                        await _search(value);
                        if (dialogContext.mounted) {
                          updateDialog(() {});
                        }
                      },
                      decoration: InputDecoration(
                        hintText: 'ابحث عن كلمة أو عبارة أو آية',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          tooltip: 'مسح البحث',
                          onPressed: () async {
                            _debounce?.cancel();
                            _searchController.clear();
                            await _search('');
                            if (dialogContext.mounted) {
                              updateDialog(() {});
                            }
                          },
                          icon: const Icon(Icons.close),
                        ),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    if (_searchLoading) const LinearProgressIndicator(),
                    if (_searchError != null)
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(_searchError!, textAlign: TextAlign.center),
                      ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: _searchResults.isEmpty
                          ? Center(
                              child: Text(
                                _searchController.text.trim().isEmpty
                                    ? 'اكتب كلمة أو عبارة من القرآن'
                                    : 'لا توجد نتائج',
                              ),
                            )
                          : ListView.separated(
                              itemCount: _searchResults.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final result = _searchResults[index];
                                return ListTile(
                                  dense: true,
                                  title: Text(
                                    '${result.surahName} - الآية ${result.ayahNumber}',
                                  ),
                                  subtitle: Text(
                                    result.ayahText,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: IconButton(
                                    tooltip: 'اجعلها بداية التسميع',
                                    icon: const Icon(Icons.flag_outlined),
                                    onPressed: () {
                                      Navigator.pop(dialogContext);
                                      WidgetsBinding.instance
                                          .addPostFrameCallback((_) {
                                            if (mounted) {
                                              _setRecitationStart(result);
                                            }
                                          });
                                    },
                                  ),
                                  onTap: () {
                                    Navigator.pop(dialogContext);
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            _openSearchResult(result);
                                          }
                                        });
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('إغلاق'),
                ),
              ],
            );
          },
        );
      },
    );

    _debounce?.cancel();
  }

  Future<void> _showSurahPicker() async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return SafeArea(
          child: SizedBox(
            height: 520,
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'اختر السورة',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: QuranPhraseSearch.surahNames.length,
                    itemBuilder: (context, index) {
                      return ListTile(
                        title: Text(
                          '${index + 1}. ${QuranPhraseSearch.surahNames[index]}',
                          textDirection: TextDirection.rtl,
                        ),
                        onTap: () => Navigator.pop(sheetContext, index + 1),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (selected != null && mounted) {
      await _selectSurah(selected);
    }
  }

  Future<void> _selectSurah(int surahNumber) async {
    try {
      _indexFuture ??= _buildSearchIndex();
      final words = await _indexFuture!;
      final firstWord = words.firstWhere(
        (word) => word.key == '$surahNumber:1:1',
        orElse: () =>
            words.firstWhere((word) => word.key.startsWith('$surahNumber:')),
      );
      if (!mounted) return;
      await _loadPage(firstWord.page);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر فتح السورة: $error')));
    }
  }

  static const QvpHighlightStyle _grayAyahStyle = QvpHighlightStyle(
    mode: 'band',
    band: 0x77777766,
    padX: 1.8,
    padY: 0.4,
    layer: QvpLayer.theme,
  );

  static const QvpHighlightStyle _yellowStyle = QvpHighlightStyle(
    mode: 'band',
    band: 0xFFFFD54F,
    padX: 1.2,
    layer: QvpLayer.highlight,
  );

  static const QvpHighlightStyle _greenStyle = QvpHighlightStyle(
    mode: 'band',
    band: 0x36C85366,
    padX: 1.2,
    layer: QvpLayer.highlight,
  );

  static const QvpHighlightStyle _redStyle = QvpHighlightStyle(
    mode: 'band',
    band: 0xFFFF3333,
    padX: 1.2,
    layer: QvpLayer.highlight,
  );

  void _restoreRecitationCorrectHighlights() {
    final page = _page;
    final ordered = _orderedSearchWords;
    final indexByKey = _searchIndexByKey;
    if (page == null || ordered == null || indexByKey == null) return;

    for (final handle in _recitationCorrectHandles) {
      page.removeHighlight(handle);
    }
    _recitationCorrectHandles.clear();

    for (final key in _recitationCorrectKeys) {
      final index = indexByKey[key];
      if (index == null || index < 0 || index >= ordered.length) continue;
      if (ordered[index].page != _pageNumber) continue;
      _recitationCorrectHandles.add(page.highlight(key, _greenStyle));
    }
  }

  @override
  void initState() {
    super.initState();
    _loadPage(1);
  }

  Future<Uint8List> _assetBytes(String path) async {
    final data = await rootBundle.load(path);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<bool> _loadPage(int number) async {
    if (number < 1 || number > 604) return false;
    if (_loading) return false;

    if (_page != null && number == _pageNumber) {
      return true;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    QvpPage? loadedPage;

    try {
      final engine = _engine ??= QvpEngine.open();
      final prefix = number.toString().padLeft(3, '0');

      final pageBytes = await _assetBytes('data/qvp/runtime/$prefix.qvp');
      final wordsBytes = await _assetBytes(
        'data/qvp/runtime/$prefix.words.json',
      );

      loadedPage = engine.loadPage(pageBytes);

      final attached = loadedPage.attachWords(wordsBytes);
      if (attached <= 0) {
        throw StateError('لم يتم إرفاق بيانات كلمات الصفحة $number');
      }

      if (!mounted) {
        loadedPage.dispose();
        return false;
      }

      final previousPage = _page;

      setState(() {
        _page = loadedPage;
        _pageNumber = number;
        _attachedWords = attached;
        _loading = false;
        _searchHighlightHandle = null;
        _recitationHighlightHandle = null;
        _recitationAyahHighlightHandle = null;
        _recitationCorrectHandles.clear();
      });

      _restoreRecitationCorrectHighlights();
      loadedPage = null;

      if (previousPage != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          previousPage.dispose();
        });
      }

      final pending = _pendingRecitationText;
      if (pending != null && pending.isNotEmpty) {
        _pendingRecitationText = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _highlightRecitationSequence(pending);
        });
      }

      return true;
    } catch (e) {
      loadedPage?.dispose();

      if (!mounted) return false;

      setState(() {
        _loading = false;
        _error = e.toString();
      });

      return false;
    }
  }

  String _normalizeArabic(String value) {
    return value
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u06D6-\u06ED]'), '')
        .replaceAll('ـ', '')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp('[إأآٱ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .trim();
  }

  int _compareSearchWords(_QuranSearchWord a, _QuranSearchWord b) {
    final x = a.key.split(':');
    final y = b.key.split(':');

    for (var i = 0; i < 3; i++) {
      final left = i < x.length ? int.tryParse(x[i]) ?? 0 : 0;
      final right = i < y.length ? int.tryParse(y[i]) ?? 0 : 0;
      final result = left.compareTo(right);
      if (result != 0) return result;
    }

    return 0;
  }

  Future<List<_QuranSearchWord>> _buildSearchIndex() async {
    final words = <_QuranSearchWord>[];
    final seen = <String>{};

    for (var start = 1; start <= 604; start += 32) {
      final end = (start + 31).clamp(1, 604);
      final batch = <Future<String>>[];

      for (var page = start; page <= end; page++) {
        final prefix = page.toString().padLeft(3, '0');
        batch.add(rootBundle.loadString('data/qvp/runtime/$prefix.words.json'));
      }

      final contents = await Future.wait(batch);

      for (var offset = 0; offset < contents.length; offset++) {
        final pageNumber = start + offset;
        final decoded = jsonDecode(contents[offset]);
        _collectSearchWords(decoded, pageNumber, words, seen);
      }
    }

    if (words.isEmpty) {
      throw StateError('لم يتم العثور على كلمات قابلة للفهرسة في ملفات المصحف');
    }

    words.sort(_compareSearchWords);
    _orderedSearchWords = List<_QuranSearchWord>.unmodifiable(words);
    _searchIndexByKey = {
      for (var i = 0; i < words.length; i++) words[i].key: i,    };

    _phraseSearch = QuranPhraseSearch(
      words.map(
        (word) => QuranPhraseSearchWord(
          key: word.key,
          page: word.page,
          search: word.search,
          text: word.text,
        ),
      ),
    );

    return words;
  }

  void _collectSearchWords(
    Object? node,
    int pageNumber,
    List<_QuranSearchWord> output,
    Set<String> seen,
  ) {
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key.toString();
        final value = entry.value;

        if (RegExp(r'^\d+:\d+:\d+$').hasMatch(key) && value is Map) {
          _addSearchWord(key, value, pageNumber, output, seen);
        } else if (value is Map || value is List) {
          _collectSearchWords(value, pageNumber, output, seen);
        }
      }

      final possibleKey =
          node['word_key'] ?? node['wordKey'] ?? node['key'] ?? node['id'];

      if (possibleKey != null &&
          RegExp(r'^\d+:\d+:\d+$').hasMatch(possibleKey.toString())) {
        _addSearchWord(possibleKey.toString(), node, pageNumber, output, seen);
      }
    } else if (node is List) {
      for (final item in node) {
        _collectSearchWords(item, pageNumber, output, seen);
      }
    }
  }

  void _addSearchWord(
    String key,
    Map data,
    int pageNumber,
    List<_QuranSearchWord> output,
    Set<String> seen,
  ) {
    if (!seen.add('$pageNumber:$key')) return;

    final searchValue = data['search'];
    final textValue =
        data['rasm_uthmani'] ??
        data['rasm_imlai'] ??
        data['qpc'] ??
        data['rasm'] ??
        data['text'];

    final searchText = searchValue?.toString() ?? textValue?.toString() ?? '';
    final displayText = textValue?.toString() ?? searchText;

    if (searchText.trim().isEmpty) return;

    output.add(
      _QuranSearchWord(
        key: key,
        page: pageNumber,
        search: _normalizeArabic(searchText),
        text: displayText,
      ),
    );
  }

  Future<void> _search(String value) async {
    if (value.trim().isEmpty) {
      if (!mounted) return;
      setState(() {
        _searchResults = [];
        _searchLoading = false;
        _searchError = null;
      });
      return;
    }

    setState(() {
      _searchLoading = true;
      _searchError = null;
      _searchResults = [];
    });

    try {
      _indexFuture ??= _buildSearchIndex();
      await _indexFuture!;

      if (!mounted || _searchController.text != value) return;

      final engine = _phraseSearch;
      if (engine == null) {
        throw StateError('لم يكتمل إعداد محرك البحث القرآني');
      }

      final results = engine.search(value);
      if (!mounted || _searchController.text != value) return;

      setState(() {
        _searchResults = results;
        _searchLoading = false;
        _searchError = results.isEmpty
            ? 'لم يتم العثور على آية مطابقة في القرآن الكريم'
            : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searchLoading = false;
        _searchError = e.toString();
        _searchResults = [];
      });
    }
  }

  Future<String?> _nextRecitationWordKey(String? currentKey) async {
    if (currentKey == null || currentKey.isEmpty) return null;

    _indexFuture ??= _buildSearchIndex();
    await _indexFuture!;

    final ordered = _orderedSearchWords;
    final indexByKey = _searchIndexByKey;

    if (ordered == null || indexByKey == null) return null;

    final currentIndex = indexByKey[currentKey];

    if (currentIndex == null || currentIndex + 1 >= ordered.length) {
      return null;
    }

    return ordered[currentIndex + 1].key;
  }

  Future<void> _setRecitationStart(QuranPhraseSearchResult result) async {
    if (_loading) return;

    final parts = result.highlightKey.split(':');
    if (parts.length != 3) return;

    final surah = int.tryParse(parts[0]) ?? 0;
    final ayah = int.tryParse(parts[1]) ?? 0;
    final word = int.tryParse(parts[2]) ?? 0;

    if (surah < 1 || surah > 114 || ayah < 1 || word < 1) return;

    final loaded = await _loadPage(result.page);
    if (!loaded || !mounted || _page == null) return;

    try {
      for (final handle in _recitationCorrectHandles) {
        _page!.removeHighlight(handle);
      }
      _recitationCorrectHandles.clear();
      _recitationCorrectKeys.clear();
      if (_recitationAyahHighlightHandle != null) {
        _page!.removeHighlight(_recitationAyahHighlightHandle!);
      }
      if (_recitationHighlightHandle != null) {
        _page!.removeHighlight(_recitationHighlightHandle!);
      }

      final ayahHandle = _page!.highlight(T.ayah(surah, ayah), _grayAyahStyle);
      final wordHandle = _page!.highlight(result.highlightKey, _yellowStyle);

      if (!mounted) return;

      setState(() {
        _recitationAyahHighlightHandle = ayahHandle;
        _recitationHighlightHandle = wordHandle;
        _lastRecitationWordKey = result.highlightKey;
        _manualRecitationStartPending = true;
        _autoAnchorTokens.clear();
        _matchTokens.clear();
        _quranLabPhonemeStreamBuffer.reset();
        _lastRecognitionWindowText = null;
        _pendingRecitationText = null;
        _searchResults = [];
        _searchError = null;
        _recognizedText = '';
        _recognizedTokens = '';
      });

      _addRecitationDiagnostic('تم تحديد بداية التسميع عند $surah:$ayah:$word');
    } catch (e) {
      _addRecitationDiagnostic('تعذر تحديد بداية التسميع: $e');
    }
  }

  bool _isArabicRecitationText(String value) {
    final words = value.trim().split(RegExp(r'\s+'));
    if (words.isEmpty) return false;

    final arabicWord = RegExp(
      r'^[\u0621-\u064A\u066E-\u06D3\u06FA-\u06FC\u064B-\u065F\u0670\u06D6-\u06ED]+$',
    );

    if (!words.every(arabicWord.hasMatch)) return false;

    return words.any((word) {
      final letters = word.replaceAll(
        RegExp(r'[\u064B-\u065F\u0670\u06D6-\u06ED]'),
        '',
      );
      return letters.length >= 2;
    });
  }

  String _extractNewRecitationText(String recognizedText) {
    final currentWords = recognizedText
        .trim()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();

    if (currentWords.isEmpty) return '';

    final previousText = _lastRecognitionWindowText;
    _lastRecognitionWindowText = currentWords.join(' ');

    if (previousText == null || previousText.trim().isEmpty) {
      return currentWords.join(' ');
    }

    final previousWords = previousText
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();

    final maxOverlap = previousWords.length < currentWords.length
        ? previousWords.length
        : currentWords.length;

    var overlap = 0;

    for (var size = maxOverlap; size >= 1; size--) {
      var matches = true;

      for (var i = 0; i < size; i++) {
        if (previousWords[previousWords.length - size + i] != currentWords[i]) {
          matches = false;
          break;
        }
      }

      if (matches) {
        overlap = size;
        break;
      }
    }

    return currentWords.skip(overlap).join(' ');
  }

  Future<void> _highlightRecitationSequence(String recognizedText) {
    final input = recognizedText.trim();
    if (input.isEmpty) return Future<void>.value();

    final generation = _recitationGeneration;

    if (_recitationQueuePendingGeneration != generation) {
      _recitationQueuePendingText = '';
      _recitationQueuePendingGeneration = generation;
    }

    _recitationQueuePendingText = _recitationQueuePendingText.isEmpty
        ? input
        : '$_recitationQueuePendingText $input';

    if (!_recitationQueueRunning) {
      unawaited(_drainRecitationQueue());
    }

    return Future<void>.value();
  }

  Future<void> _drainRecitationQueue() async {
    if (_recitationQueueRunning) return;

    _recitationQueueRunning = true;

    try {
      while (mounted && _recitationQueuePendingText.isNotEmpty) {
        final batch = _recitationQueuePendingText;
        final generation = _recitationQueuePendingGeneration;
        _recitationQueuePendingText = '';

        if (!_acceptQuranLabChunks || generation != _recitationGeneration) {
          continue;
        }

        await _processRecitationSequence(batch);
      }
    } finally {
      _recitationQueueRunning = false;

      if (mounted &&
          _acceptQuranLabChunks &&
          _recitationQueuePendingText.isNotEmpty &&
          _recitationQueuePendingGeneration == _recitationGeneration) {
        unawaited(_drainRecitationQueue());
      }
    }
  }

  Future<bool> _tryAutoAnchor(String recognizedText) async {
    if (_lastRecitationWordKey != null) return false;

    final generation = _recitationGeneration;
    _indexFuture ??= _buildSearchIndex();
    await _indexFuture!;

    if (!mounted ||
        generation != _recitationGeneration ||
        _phraseSearch == null) {
      return false;
    }

    final ordered = _orderedSearchWords!;
    for (final rawToken in recognizedText.split(RegExp(r'\s+'))) {
      final token = QuranPhraseSearch.normalize(rawToken);
      if (token.isEmpty) continue;

      _autoAnchorTokens.add(token);
      if (_autoAnchorTokens.length > 12) {
        _autoAnchorTokens.removeAt(0);
      }
    }

    // نطابق الكلمات كوحدات مستقلة على كامل ترتيب المصحف، لا داخل الصفحة
    // أو الآية الحالية فقط؛ وهذا يسمح بعبور حدود الآيات والصفحات.
    final maximumWindow = _autoAnchorTokens.length < 8
        ? _autoAnchorTokens.length
        : 8;

    for (var size = maximumWindow; size >= 3; size--) {
      final phraseTokens = _autoAnchorTokens
          .skip(_autoAnchorTokens.length - size)
          .toList(growable: false);
      final matches = <int>[];

      for (var start = 0; start + size <= ordered.length; start++) {
        var exact = true;
        for (var offset = 0; offset < size; offset++) {
          if (ordered[start + offset].search != phraseTokens[offset]) {
            exact = false;
            break;
          }
        }
        if (exact) matches.add(start);
        if (matches.length > 1) break;
      }

      // لا نثبت المؤشر عند عبارة مكررة؛ ننتظر نافذة أطول وأكثر تميّزاً.
      if (matches.length != 1) continue;

      final endIndex = matches.single + size - 1;
      final target = ordered[endIndex];
      final parts = target.key.split(':');
      if (parts.length != 3) continue;

      final surah = int.tryParse(parts[0]);
      final ayah = int.tryParse(parts[1]);
      if (surah == null || ayah == null) continue;

      final loaded = await _loadPage(target.page);
      if (!loaded ||
          !mounted ||
          _page == null ||
          generation != _recitationGeneration ||
          _lastRecitationWordKey != null) {
        return false;
      }

      try {
        if (_recitationAyahHighlightHandle != null) {
          _page!.removeHighlight(_recitationAyahHighlightHandle!);
        }
        if (_recitationHighlightHandle != null) {
          _page!.removeHighlight(_recitationHighlightHandle!);
        }

        final ayahHandle = _page!.highlight(
          T.ayah(surah, ayah),
          _grayAyahStyle,
        );
        final wordHandle = _page!.highlight(target.key, _yellowStyle);

        if (!mounted || generation != _recitationGeneration) return false;

        setState(() {
          _recitationAyahHighlightHandle = ayahHandle;
          _recitationHighlightHandle = wordHandle;
          _lastRecitationWordKey = target.key;
          _pendingRecitationText = null;
        });

        _autoAnchorTokens.clear();
        _matchTokens.clear();
        _addRecitationDiagnostic(
          'تم تحديد بداية التلاوة تلقائياً عند ${target.key}',
        );
        return true;
      } catch (error) {
        _addRecitationDiagnostic('تعذر تثبيت البداية الصوتية: $error');
        return false;
      }
    }

    _addRecitationDiagnostic(
      'لم يظهر تطابق قرآني فريد من 3 إلى 8 كلمات بعد؛ يستمر استقبال التلاوة',
    );
    return false;
  }

  Future<void> _processRecitationSequence(String recognizedText) async {
    final input = recognizedText.trim();
    if (input.isEmpty) return;

    if (_loading) {
      _pendingRecitationText = input;
      return;
    }

    try {
      _indexFuture ??= _buildSearchIndex();
      await _indexFuture!;

      if (!mounted || _phraseSearch == null) return;

      final ordered = _orderedSearchWords;
      final indexByKey = _searchIndexByKey;
      if (ordered == null || indexByKey == null) return;

      final cursorIndex = indexByKey[_lastRecitationWordKey];

      if (cursorIndex == null) {
        await _tryAutoAnchor(input);
        return;
      }

      _matchTokens.addAll(input
          .split(RegExp(r'\s+'))
          .map(QuranPhraseSearch.normalize)
          .where((token) => token.isNotEmpty));
      if (_matchTokens.length > 8) {
        _matchTokens.removeRange(0, _matchTokens.length - 8);
      }
      final tokens = List<String>.of(_matchTokens);
      if (tokens.length < 3) return;

      int? bestStartIndex;
      int? bestEndIndex;
      int bestCount = 0;

      // نبحث عن 4 كلمات أولاً، ثم 3، مع السماح بتجاهل كلمة منطوقة واحدة.
      // بداية المطابقة لا تتجاوز الكلمة التالية أو التي بعدها في المصحف.
      for (final matchCount in [4, 3]) {
        if (tokens.length < matchCount) continue;

        for (
          var windowLength = matchCount;
          windowLength <= matchCount + 1 && windowLength <= tokens.length;
          windowLength++
        ) {
          for (
            var windowStart = 0;
            windowStart + windowLength <= tokens.length;
            windowStart++
          ) {
            final skipOptions = windowLength == matchCount
                ? <int>[-1]
                : List<int>.generate(windowLength, (index) => index);

            for (final skipIndex in skipOptions) {
              final phraseTokens = <String>[];

              for (var i = 0; i < windowLength; i++) {
                if (i != skipIndex) {
                  phraseTokens.add(tokens[windowStart + i]);
                }
              }

              if (phraseTokens.length != matchCount) continue;

              final phrase = phraseTokens.join();              final matches = _phraseSearch!.searchExact(phrase);

              for (final match in matches) {
                final firstIndex = indexByKey[match.highlightKey];

                if (firstIndex == null) continue;
                final lastIndex = firstIndex + matchCount - 1;
                if (firstIndex > cursorIndex + 2 ||
                    lastIndex <= cursorIndex) {
                  continue;
                }
                if (lastIndex >= ordered.length) continue;

                // تحقق ثانٍ من أن الكلمات متتابعة حرفياً في فهرس المصحف.
                var sequenceIsExact = true;

                for (var i = 0; i < matchCount; i++) {
                  if (QuranPhraseSearch.normalize(ordered[firstIndex + i].search) !=
                      phraseTokens[i]) {
                    sequenceIsExact = false;
                    break;
                  }
                }

                if (!sequenceIsExact) continue;

                if (matchCount > bestCount ||
                    (matchCount == bestCount &&
                        (bestStartIndex == null ||
                            firstIndex > bestStartIndex))) {
                  bestCount = matchCount;
                  bestStartIndex = firstIndex;
                  bestEndIndex = lastIndex;
                }
              }
            }
          }
        }

        if (bestCount == 4) break;
      }

      if (bestStartIndex == null || bestEndIndex == null) {
        _addRecitationDiagnostic(
          'لم تثبت مطابقة 3 كلمات متتابعة بعد المؤشر؛ لم يتحرك المؤشر',
        );
        return;
      }

      final matchedWords = ordered.sublist(bestStartIndex, bestEndIndex + 1);

      final selected = matchedWords.last;
      final selectedKey = selected.key;
      final parts = selectedKey.split(':');

      if (parts.length != 3) return;

      final surah = int.tryParse(parts[0]) ?? 0;
      final ayah = int.tryParse(parts[1]) ?? 0;

      if (surah < 1 || ayah < 1) return;

      final loaded = await _loadPage(selected.page);
      if (!loaded || !mounted || _page == null) return;

      // قد تصل نافذة صوتية أخرى أثناء تحميل الصفحة؛ لا نسمح لنتيجة
      // أقدم بإرجاع المؤشر إلى موضع سبق تجاوزه.
      final latestCursorIndex = indexByKey[_lastRecitationWordKey];
      if (latestCursorIndex != null && bestEndIndex <= latestCursorIndex) {
        _addRecitationDiagnostic(
          'تجاهل نتيجة نصية قديمة بعد تقدم المؤشر؛ لم تتم إعادته للخلف',
        );
        return;
      }

      // احفظ مراجعة الأخطاء أولاً، لكن لا تغيّر ألوان الكلمات أو المؤشر
      // قبل التأكد مجدداً أن هذه النتيجة ما زالت الأحدث بعد كل await.
      final wordsToReview = matchedWords
          .where((word) => _recitationErrorKeys.contains(word.key))
          .toList(growable: false);

      for (final word in wordsToReview) {
        try {
          await RecitationErrorStore.instance.markReviewed(
            'quran-word-${word.key}',
            true,
          );
        } catch (error) {
          debugPrint('Could not mark reviewed ${word.key}: $error');
        }

        final cursorAfterReviewIndex = indexByKey[_lastRecitationWordKey];
        if (!mounted ||
            cursorAfterReviewIndex != null &&
                bestEndIndex <= cursorAfterReviewIndex) {
          _addRecitationDiagnostic(
            'تجاهل نتيجة نصية أصبحت قديمة أثناء حفظ المراجعة؛ لم يُرجع المؤشر',
          );
          return;
        }
      }

      // لا نلوّن الكلمات إلا بعد انتهاء جميع عمليات الحفظ والتحقق من حداثة النتيجة.
      if (_lastRecitationWordKey != null) {
        _recitationCorrectKeys.add(_lastRecitationWordKey!);
      }
      for (final word in matchedWords) {
        if (word.key != selectedKey) {
          _recitationCorrectKeys.add(word.key);
        }
        _recitationErrorKeys.remove(word.key);
      }

      if (_recitationAyahHighlightHandle != null) {
        _page!.removeHighlight(_recitationAyahHighlightHandle!);
      }

      if (_recitationHighlightHandle != null) {
        _page!.removeHighlight(_recitationHighlightHandle!);
      }

      _restoreRecitationCorrectHighlights();

      final ayahHandle = _page!.highlight(T.ayah(surah, ayah), _grayAyahStyle);

      final wordHandle = _page!.highlight(
        selectedKey,
        _recitationErrorKeys.contains(selectedKey) ? _redStyle : _yellowStyle,
      );

      if (!mounted) return;

      setState(() {
        _recitationAyahHighlightHandle = ayahHandle;
        _recitationHighlightHandle = wordHandle;
        _lastRecitationWordKey = selectedKey;
        _pendingRecitationText = null;
      });

      _addRecitationDiagnostic(
        'تأكدت $bestCount كلمات قرآنية متتابعة؛ تحرك المؤشر إلى $selectedKey',
      );
    } catch (error) {
      debugPrint('Quran sequence matching error: $error');
      _addRecitationDiagnostic('تعذر تحديث مؤشر التلاوة: $error');
    }
  }

  Future<void> highlightRecitedText(String recognizedText) async {
    final input = recognizedText.trim();
    if (input.isEmpty) return;

    if (_loading) {
      _pendingRecitationText = input;
      return;
    }

    try {
      _indexFuture ??= _buildSearchIndex();
      await _indexFuture!;

      if (!mounted || _phraseSearch == null) return;

      final exactMatches = _phraseSearch!.searchExact(input);
      final matches = exactMatches.isNotEmpty
          ? exactMatches
          : _phraseSearch!.search(input);

      if (matches.isEmpty) return;

      QuranPhraseSearchResult? selected;

      for (final item in matches) {
        final parts = item.highlightKey.split(':');
        if (parts.length != 3) continue;

        final s = int.tryParse(parts[0]) ?? 0;
        final a = int.tryParse(parts[1]) ?? 0;
        final w = int.tryParse(parts[2]) ?? 0;

        final previous = (_lastRecitationWordKey ?? '0:0:0').split(':');
        final ps = int.tryParse(previous[0]) ?? 0;
        final pa = int.tryParse(previous[1]) ?? 0;
        final pw = int.tryParse(previous[2]) ?? 0;

        if (s > ps || (s == ps && a > pa) || (s == ps && a == pa && w > pw)) {
          selected = item;
          break;
        }
      }

      final expectedKey = await _nextRecitationWordKey(_lastRecitationWordKey);

      if (expectedKey == null) {
        _addRecitationDiagnostic(
          'المؤشر ثابت: حدد بداية التسميع أولاً أو تعذر تحديد الكلمة التالية',
        );
        return;
      }

      selected = null;

      for (final item in matches) {
        if (item.highlightKey == expectedKey) {
          selected = item;
          break;
        }
      }

      if (selected == null) {
        _addRecitationDiagnostic(
          'لم تطابق النتيجة الكلمة القرآنية التالية؛ لم يتحرك المؤشر',
        );
        return;
      }

      final parts = selected.highlightKey.split(':');
      if (parts.length != 3) return;

      final surah = int.tryParse(parts[0]) ?? 0;
      final ayah = int.tryParse(parts[1]) ?? 0;

      if (surah < 1 || ayah < 1) return;

      final loaded = await _loadPage(selected.page);
      if (!loaded || !mounted || _page == null) return;

      if (_recitationAyahHighlightHandle != null) {
        _page!.removeHighlight(_recitationAyahHighlightHandle!);
      }
      if (_recitationHighlightHandle != null) {
        _page!.removeHighlight(_recitationHighlightHandle!);
      }

      final ayahHandle = _page!.highlight(T.ayah(surah, ayah), _grayAyahStyle);
      final wordHandle = _page!.highlight(selected.highlightKey, _yellowStyle);

      if (!mounted) return;

      setState(() {
        _recitationAyahHighlightHandle = ayahHandle;
        _recitationHighlightHandle = wordHandle;
        _lastRecitationWordKey = selected!.highlightKey;
        _pendingRecitationText = null;
      });
    } catch (e) {
      debugPrint('Recitation cursor error: $e');
    }
  }

  Future<void> _openSearchResult(QuranPhraseSearchResult result) async {
    if (_loading) return;

    final loaded = await _loadPage(result.page);
    if (!loaded || !mounted || _page == null) return;

    try {
      if (_searchHighlightHandle != null) {
        _page!.removeHighlight(_searchHighlightHandle!);
      }

      final handle = _page!.highlight(result.highlightKey, _yellowStyle);
      if (!mounted) return;

      setState(() {
        _searchHighlightHandle = handle;
        _searchResults = [];
        _searchError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searchError = 'تعذر تحديد موضع النتيجة: $e';
      });
    }
  }

  void _addRecitationDiagnostic(String message, {String level = 'INFO'}) {
    if (!mounted) return;

    final time = DateTime.now().toLocal().toString().substring(11, 19);

    setState(() {
      _diagnosticMessages.add('[$time] [$level] $message');

      if (_diagnosticMessages.length > 120) {
        _diagnosticMessages.removeAt(0);
      }
    });
  }

  Future<void> _copyRecitationDiagnostics() async {
    final text =
        '${_diagnosticMessages.join('\n')}\n\n${_monitor.buildReport()}';

    if (text.isEmpty) return;

    await Clipboard.setData(ClipboardData(text: text));

    if (!mounted) return;

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تم نسخ سجل التشخيص')));
  }

  void _clearTj3PendingMatches(String reason) {
    final pendingCount = _tj3PendingMatches.length;
    if (pendingCount > 0) {
      _monitor.recordMetric('tj3QueuePendingAtClear', pendingCount);
      _monitor.recordEvent(
        'tj3_queue_cleared',
        details: 'reason=$reason pending=$pendingCount',
      );
      for (final pending in _tj3PendingMatches) {
        _monitor.finishTrace(
          pending.traceId,
          reachedCursor: false,
          reason: 'أُلغي المقطع قبل المطابقة: $reason',
        );
      }
    }
    _tj3PendingMatches.clear();
  }

  void _enqueueTj3Match(int generation, int traceId) {
    if (!mounted ||
        !_acceptQuranLabChunks ||
        generation != _recitationGeneration) {
      _monitor.finishTrace(
        traceId,
        reachedCursor: false,
        reason: 'تم رفض اللقطة قبل إدخالها لطابور TJ3',
      );
      return;
    }

    // Coalesce queued snapshots. The buffer retains the latest complete
    // snapshot, so obsolete intermediate copies add no matching evidence.
    for (final pending in _tj3PendingMatches) {
      _monitor.finishTrace(
        pending.traceId,
        reachedCursor: false,
        reason: 'استُبدلت بلقطة فونيمية أحدث قبل المطابقة',
      );
    }
    _tj3PendingMatches.clear();

    _tj3PendingMatches.add(
      _PendingTj3Match(
        generation: generation,
        traceId: traceId,
      ),
    );
    _monitor.recordMetric('tj3QueueEnqueued', 1);
    _monitor.recordMaxMetric('tj3QueueMaxPending', _tj3PendingMatches.length);

    if (!_tj3MatchRunning) {
      unawaited(_drainTj3MatchQueue());
    }
  }

  Future<void> _drainTj3MatchQueue() async {
    if (_tj3MatchRunning) return;
    _tj3MatchRunning = true;

    try {
      while (mounted && _tj3PendingMatches.isNotEmpty) {
        final pendingEntry = _tj3PendingMatches.removeAt(0);
        final generation = pendingEntry.generation;

        if (!_acceptQuranLabChunks || generation != _recitationGeneration) {
          _monitor.recordMetric('tj3QueueSkipped', 1);
          _monitor.finishTrace(pendingEntry.traceId, reachedCursor: false, reason: 'تغيرت جلسة التلاوة قبل معالجة الطابور');
          continue;
        }

        // Re-read the latest complete snapshot at processing time. It may
        // have grown or been corrected while a previous TJ3 request was active.
        final snapshot = _quranLabPhonemeStreamBuffer.currentSnapshot;
        if (!snapshot.hasUncommittedStableTokens ||
            snapshot.matchTokenIds.length < 12) {
          _monitor.finishTrace(
            pendingEntry.traceId,
            reachedCursor: false,
            reason: 'لم تعد اللقطة تحتوي جزءًا مستقراً جديداً كافياً للمطابقة',
          );
          continue;
        }

        final pipelineResult = _phonemePipelineManager.processWordGroups([
          {
            'index': snapshot.revision,
            'tokenIds': snapshot.matchTokenIds,
          },
        ]);
        await _matchAndApplyTj3(
          pipelineResult,
          generation,
          afterWordKey: _lastRecitationWordKey,
          traceId: pendingEntry.traceId,
          snapshot: snapshot,
        );
        _monitor.recordMetric('tj3QueueProcessed', 1);
      }
    } finally {
      _tj3MatchRunning = false;

      if (mounted && _acceptQuranLabChunks && _tj3PendingMatches.isNotEmpty) {
        unawaited(_drainTj3MatchQueue());
      }
    }
  }

  Future<void> _matchAndApplyTj3(
    dynamic pipelineResult,
    int generation, {
    required String? afterWordKey,
    required int traceId,
    required QuranLabPhonemeStreamSnapshot snapshot,
  }) async {
    try {
      final tj3Watch = _monitor.startStage('tj3_match');
      late final dynamic matched;
      try {
        matched = await _phonemePipelineManager.matchTj3(
          pipelineResult,
          afterWordKey: afterWordKey,
        );
      } finally {
        _monitor.finishStage('tj3_match', tj3Watch);
      }
      final result = matched.tj3Match;
      _monitor.recordTraceStage(
        traceId,
        stage: 'TJ3',
        status: result == null ? 'لم يحدث تطابق' : 'تطابق ${result.wordKey}',
        details: matched.status.toString(),
      );
      _monitor.recordMetric('tj3Attempts', 1);
      if (result != null) {
        _monitor.recordMetric('tj3Matches', 1);
      } else {
        _monitor.recordMetric('tj3NoMatch', 1);
      }
      _monitor.recordPipelineStep(
        stage: 'إدارة المطابقة',
        file: 'lib/features/recitation/data/quran_phoneme_pipeline_manager.dart',
        status: matched.status,
      );
      _monitor.recordPipelineStep(
        stage: 'البحث في مرجع TJ3',
        file: 'lib/features/recitation/data/quran_tj3_retriever.dart',
        status: result == null
            ? 'لم يُعثر على تطابق فريد لهذه النافذة'
            : 'تم العثور على ${result.wordKey}',
      );
      debugPrint(
        "[YELLOW-TRACE] result=${result?.wordKey ?? 'null'} status=${matched.status} mounted=$mounted generation=$generation current=$_recitationGeneration accept=$_acceptQuranLabChunks",
      );

      if (result == null ||
          !mounted ||
          generation != _recitationGeneration ||
          !_acceptQuranLabChunks) {
        _monitor.finishTrace(
          traceId,
          reachedCursor: false,
          reason: result == null ? matched.status.toString() : 'تغيرت جلسة التلاوة قبل تطبيق النتيجة',
        );
        if (mounted && result == null) {
          _addRecitationDiagnostic(matched.status);
        }
        return;
      }

      _indexFuture ??= _buildSearchIndex();
      await _indexFuture!;
      if (!mounted || generation != _recitationGeneration) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'تغيرت الجلسة أثناء بناء فهرس QVP');
        return;
      }

      final ordered = _orderedSearchWords!;
      final indexByKey = _searchIndexByKey!;
      final targetIndex = indexByKey[result.wordKey];
      debugPrint(
        "[YELLOW-TRACE] QVP key=${result.wordKey} targetIndex=$targetIndex words=${ordered.length}",
      );

      if (targetIndex == null) {
        _monitor.recordTraceStage(traceId, stage: 'QVP', status: 'لم يوجد مفتاح الكلمة في الفهرس');
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'QVP key missing: ${result.wordKey}');
        _monitor.recordPipelineStep(
          stage: 'ربط مفتاح TJ3 بفهرس المصحف',
          file: 'lib/features/mushaf/presentation/mushaf_screen.dart',
          status: 'المفتاح غير موجود في فهرس QVP: ${result.wordKey}',
        );
        _addRecitationDiagnostic(
          'مفتاح TJ3 غير موجود في فهرس QVP: ${result.wordKey}',
        );
        return;
      }

      final cursorKeyBeforePageLoad = _lastRecitationWordKey;
      final cursorIndex = indexByKey[cursorKeyBeforePageLoad];
      if (cursorIndex != null && targetIndex <= cursorIndex) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'تطابق مكرر أو أقدم من المؤشر الحالي');
        _addRecitationDiagnostic(
          'تجاهل تطابق TJ3 المكرر أو الأقدم: ${result.wordKey}',
        );
        return;
      }

      _monitor.recordTraceStage(traceId, stage: 'QVP', status: 'تم تحديد موضع الكلمة: ${result.wordKey}');
      final selected = ordered[targetIndex];
      final parts = result.wordKey.split(':');
      if (parts.length != 3) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'صيغة مفتاح QVP غير صحيحة');
        return;
      }

      final surah = int.tryParse(parts[0]);
      final ayah = int.tryParse(parts[1]);
      if (surah == null || ayah == null) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'تعذر تحليل رقم السورة أو الآية من المفتاح');
        return;
      }

      final loaded = await _loadPage(selected.page);
      debugPrint(
        "[YELLOW-TRACE] pageLoad loaded=$loaded page=${selected.page} key=${result.wordKey}",
      );
      if (!loaded ||
          !mounted ||
          _page == null ||
          generation != _recitationGeneration) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'فشل تحميل صفحة QVP أو تغيرت الجلسة');
        return;
      }

      // قد يتقدم مسار النص العربي أثناء انتظار تحميل صفحة نتيجة TJ3.
      // أعد فحص المؤشر بعد await لمنع تطبيق نتيجة أصبحت أقدم.
      final previousCursorKey = _lastRecitationWordKey;
      final latestCursorIndex = indexByKey[previousCursorKey];
      if (latestCursorIndex != null && targetIndex <= latestCursorIndex) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'أصبحت نتيجة TJ3 أقدم أثناء تحميل الصفحة');
        _addRecitationDiagnostic(
          'تجاهل نتيجة TJ3 أصبحت أقدم أثناء تحميل الصفحة: ${result.wordKey}',
        );
        return;
      }

      if (previousCursorKey != null) {
        _recitationCorrectKeys.add(previousCursorKey);
      }
      _restoreRecitationCorrectHighlights();

      if (_recitationAyahHighlightHandle != null) {
        _page!.removeHighlight(_recitationAyahHighlightHandle!);
      }
      if (_recitationHighlightHandle != null) {
        _page!.removeHighlight(_recitationHighlightHandle!);
      }

      final ayahHandle = _page!.highlight(T.ayah(surah, ayah), _grayAyahStyle);
      final wordHandle = _page!.highlight(result.wordKey, _yellowStyle);
      debugPrint(
        "[YELLOW-TRACE] yellow highlight created key=${result.wordKey} handle=$wordHandle",
      );

      if (!mounted || generation != _recitationGeneration) {
        _monitor.finishTrace(traceId, reachedCursor: false, reason: 'تغيرت الجلسة قبل تحديث المؤشر');
        return;
      }

      setState(() {
        _recitationAyahHighlightHandle = ayahHandle;
        _recitationHighlightHandle = wordHandle;
        _lastRecitationWordKey = result.wordKey;
        _pendingRecitationText = null;
      });
      _monitor.recordTraceStage(traceId, stage: 'cursor', status: 'تم تحديث موضع المؤشر', details: result.wordKey);
      final committedTokens = _quranLabPhonemeStreamBuffer.commit(snapshot);
      _monitor.recordMaxMetric('phonemeCommittedTokenHighWatermark', committedTokens);
      _monitor.finishTrace(traceId, reachedCursor: true, reason: result.wordKey);
      _monitor.recordPipelineStep(
        stage: 'تطبيق المؤشر الأصفر على كلمة المصحف',
        file: 'lib/features/mushaf/presentation/mushaf_screen.dart',
        status: 'تم تظليل ${result.wordKey} في QVP',
      );

      _addRecitationDiagnostic(
        'استرجاع TJ3: ${result.wordKey} | الثقة ${result.score.toStringAsFixed(2)}',
      );
    } catch (error) {
      _monitor.finishTrace(traceId, reachedCursor: false, reason: 'exception: $error');
      if (mounted) {
        _addRecitationDiagnostic('تعذر استرجاع الكلمة من مرجع TJ3: $error');
      }
    }
  }

  List<int> _extractQuranLabSnapshotTokenIds(
    Map<String, dynamic> event,
    List<Map> eventWordList,
  ) {
    // The SDK currently emits one word record containing the full rolling
    // phoneme snapshot. Prefer it over word.index, which is not a stream ID.
    if (eventWordList.length == 1) {
      final ids = eventWordList.single['tokenIds'];
      if (ids is List) {
        final parsed = ids
            .whereType<num>()
            .map((value) => value.toInt())
            .where((id) => id > 0)
            .toList(growable: false);
        if (parsed.isNotEmpty) return parsed;
      }
    }

    // If the SDK starts emitting multiple word records, use the complete
    // decoded token list rather than assuming word.index is stream-global.
    final rawTokens = event['tokens'];
    if (rawTokens is List) {
      final parsed = rawTokens
          .whereType<Map>()
          .map((token) => token['id'])
          .whereType<num>()
          .map((value) => value.toInt())
          .where((id) => id > 0)
          .toList(growable: false);
      if (parsed.isNotEmpty) return parsed;
    }

    final flattened = <int>[];
    for (final word in eventWordList) {
      final ids = word['tokenIds'];
      if (ids is! List) continue;
      for (final value in ids) {
        if (value is num && value.toInt() > 0) {
          flattened.add(value.toInt());
        }
      }
    }
    return flattened;
  }

  void _handleQuranLabEvent(Map<String, dynamic> event) {
    if (!mounted) return;

    final type = event['type']?.toString() ?? 'unknown';
    final eventWords = event['words'];

    final eventWordList = eventWords is List
        ? eventWords.whereType<Map>().toList(growable: false)
        : <Map>[];

    final eventDetails = type == 'chunk' ? 'chunk' : '';

    _monitor.recordEvent(type, details: eventDetails);

    if (type == 'vocabDiagnostic') {
      final names = event['runtimeNames'];
      final renderedNames = names is List
          ? names.map((value) => value.toString()).join(' | ')
          : names?.toString() ?? 'غير متاح';
      _addRecitationDiagnostic(
        'قاموس QuranLab الفعلي: count=${event['runtimeCount']}, '
        'blank=${event['runtimeBlank']}, wordBar=${event['runtimeWordBar']}',
      );
      _addRecitationDiagnostic('ترتيب الرموز: $renderedNames');
      return;
    }

    if (type == 'chunk') {
      if (!_acceptQuranLabChunks) return;
      _monitor.recordPipelineStep(
        stage: 'استقبال المقاطع من محرك Android',
        file: 'android/app/src/main/kotlin/com/itluha/sah/MainActivity.kt',
        status: 'وصل مقطع صوتي إلى التطبيق',
      );
      _monitor.recordPipelineStep(
        stage: 'تمرير أحداث المحرك إلى Flutter',
        file: 'lib/features/recitation/data/quranlab_recitation_service.dart',
        status: 'وصل حدث chunk إلى شاشة المصحف',
      );

      _quranLabDiagnosticChunkNumber++;

      final currentSignatures = eventWordList.map((word) {
        return '${word['index']}:'
            '${word['text']}:'
            '${(word['tokenIds'] as List?)?.join(',') ?? ''}';
      }).toList(growable: false);

      final previousSet = _quranLabPreviousWordSignatures.toSet();
      final repeatedCount = currentSignatures
          .where(previousSet.contains)
          .length;
      final isFinalChunk = event['isFinal'] == true;
      final text = event['text']?.toString() ?? '';
      final hasArabicWordText = eventWordList.any((word) {
        final value = (word['text'] ?? '').toString().trim();
        return value.isNotEmpty && _isArabicRecitationText(value);
      });
      final isPhonemeRoute =
          !_isArabicRecitationText(text) && !hasArabicWordText;
      final rawTokens = event['tokens'];
      var tokens = '';

      if (rawTokens is List) {
        tokens = rawTokens
            .map((token) {
              if (token is Map) {
                return token['name']?.toString() ?? '';
              }
              return token.toString();
            })
            .where((value) => value.isNotEmpty)
            .join(' ');
      }

      QuranLabPhonemeStreamSnapshot? phonemeSnapshot;
      if (isPhonemeRoute) {
        final snapshotIds = _extractQuranLabSnapshotTokenIds(
          event,
          eventWordList,
        );
        final settled = event['settled'];
        final lastWordTime = eventWordList.isNotEmpty
            ? eventWordList.last['lastMs']
            : null;
        final lastTokenTime = rawTokens is List && rawTokens.isNotEmpty
            ? (rawTokens.last is Map ? rawTokens.last['lastMs'] : null)
            : null;
        final snapshotLastMs = lastWordTime is num
            ? lastWordTime.toInt()
            : lastTokenTime is num
            ? lastTokenTime.toInt()
            : null;
        phonemeSnapshot = _quranLabPhonemeStreamBuffer.update(
          snapshotIds,
          settledTokenCount: settled is num ? settled.toInt() : null,
          lastMs: snapshotLastMs,
        );
      }

      _quranLabPreviousWordSignatures = currentSignatures;

      debugPrint(
        '[QuranLabChunks] '
        'chunk=$_quranLabDiagnosticChunkNumber '
        'words=${eventWordList.length} '
        'settled=${event['settled']} '
        'final=$isFinalChunk '
        'repeated=$repeatedCount '
        'snapshot=${phonemeSnapshot?.fullTokenIds.length ?? 0} '
        'stable=${phonemeSnapshot?.stableTokenCount ?? 0} '
        'match=${phonemeSnapshot?.matchTokenIds.length ?? 0} '
        'completeWords=${phonemeSnapshot?.completeWordCount ?? 0} '
        'wordBars=${phonemeSnapshot?.stableTokenIds.where((id) => id == 1).length ?? 0} '
        'generation=${phonemeSnapshot?.generation ?? 0} '
        'reset=${phonemeSnapshot?.resetDetected ?? false} '
        'indexes=${eventWordList.map((w) => w['index']).join(',')} '
        'times=${eventWordList.map((w) => '${w['firstMs']}-${w['lastMs']}').join(',')}',
      );

      final conversionWatch = _monitor.startStage('phoneme_conversion');
      final conversionWords = isPhonemeRoute && phonemeSnapshot != null
          ? <Map<String, dynamic>>[
              {
                'index': 0,
                'tokenIds': phonemeSnapshot.stableTokenIds,
              },
            ]
          : eventWordList;
      final pipelineResult = _phonemePipelineManager.processWordGroups(
        conversionWords,
      );
      _monitor.finishStage('phoneme_conversion', conversionWatch);
      if (phonemeSnapshot != null) {
        _monitor.recordMaxMetric(
          'phonemeSnapshotMaxTokens',
          phonemeSnapshot.fullTokenIds.length,
        );
        _monitor.recordMaxMetric(
          'phonemeStableMaxTokens',
          phonemeSnapshot.stableTokenCount,
        );
        _monitor.recordMaxMetric(
          'phonemeUncommittedMaxTokens',
          phonemeSnapshot.stableTokenCount -
              phonemeSnapshot.committedTokenCount,
        );
        _monitor.recordMetric('phonemeSnapshotUpdates', 1);
        if (phonemeSnapshot.resetDetected) {
          _monitor.recordMetric('phonemeSnapshotResets', 1);
        }
      }
      _monitor.recordPipelineStep(
        stage: 'تحويل tokenIds إلى مجموعات فونيمات',
        file: 'lib/features/recitation/data/quranlab_phoneme_converter.dart',
        status: 'words=${pipelineResult.conversion.words.length}, '
            'tokens=${pipelineResult.conversion.tokenCount}, '
            'unknown=${pipelineResult.conversion.unknownTokens.length}',
      );
      _monitor.recordPipelineStep(
        stage: 'تنسيق مسار التحويل',
        file: 'lib/features/recitation/data/quran_phoneme_pipeline_manager.dart',
        status: pipelineResult.status,
      );
      final phonemeConversion = pipelineResult.conversion;
      _monitor.recordMetric(
        'convertedPhonemeWords',
        phonemeConversion.words.length,
      );
      _monitor.recordMetric(
        'phonemeCandidateArabicWords',
        phonemeConversion.candidateArabicWords.length,
      );
      _monitor.recordMetric(
        'phonemeUnknownTokens',
        phonemeConversion.unknownTokens.length,
      );
      if (isPhonemeRoute && phonemeSnapshot != null) {
        final traceId = _monitor.beginTrace(
          source: 'QuranLab chunk #$_quranLabDiagnosticChunkNumber',
        );
        _monitor.recordTraceStage(
          traceId,
          stage: 'QuranLab',
          status: 'وصلت لقطة الفونيمات الكاملة',
          details: 'words=${eventWordList.length} tokens=${phonemeSnapshot.fullTokenIds.length}',
        );
        _monitor.recordTraceStage(
          traceId,
          stage: 'phoneme_snapshot',
          status: 'full=${phonemeSnapshot.fullTokenIds.length} stable=${phonemeSnapshot.stableTokenCount} match=${phonemeSnapshot.matchTokenIds.length}',
          details: 'revision=${phonemeSnapshot.revision} generation=${phonemeSnapshot.generation} reset=${phonemeSnapshot.resetDetected}',
        );
        _monitor.recordTraceStage(
          traceId,
          stage: 'phoneme_conversion',
          status: pipelineResult.conversion.isComplete
              ? 'اكتمل تحويل الجزء المستقر'
              : 'تحويل غير مكتمل',
          details: pipelineResult.status.toString(),
        );

        if (!phonemeSnapshot.hasUncommittedStableTokens) {
          _monitor.finishTrace(
            traceId,
            reachedCursor: false,
            reason: 'لا توجد فونيمات مستقرة جديدة؛ احتُفظ باللقطة الكاملة',
          );
        } else if (phonemeSnapshot.matchTokenIds.length < 12) {
          _monitor.finishTrace(
            traceId,
            reachedCursor: false,
            reason: 'الجزء المستقر أقصر من 12 فونيمًا؛ ننتظر مزيدًا من الصوت',
          );
        } else {
          _enqueueTj3Match(_recitationGeneration, traceId);
        }
      }

      final candidates = phonemeConversion.candidateArabicWords;
      final start = candidates.length > 8 ? candidates.length - 8 : 0;
      final preview = candidates.skip(start).join(" | ");
      if (preview.isNotEmpty && preview != _lastPipelinePreview) {
        _lastPipelinePreview = preview;
        debugPrint(
          "[QuranLabPipeline] words=${phonemeConversion.words.length} candidates=${candidates.length} unknown=${phonemeConversion.unknownTokens.length} sample=$preview",
        );
      }

      _monitor.recordEvent(
        'phoneme_conversion',
        details:
            'tokens=${phonemeConversion.tokenCount} words=${phonemeConversion.words.length} unknown=${phonemeConversion.unknownTokens.length} candidates=${phonemeConversion.candidateArabicWords.length}',
      );

      _monitor.recordPhonemeSample(phonemeConversion.rawPhonemeText);

      final arabicWordCount = eventWordList
          .where(
            (word) => _isArabicRecitationText((word['text'] ?? '').toString()),
          )
          .length;

      _monitor.recordChunk(
        wordCount: eventWordList.length,
        tokenCount: rawTokens is List ? rawTokens.length : 0,
        settled: event['settled'] is num
            ? (event['settled'] as num).toInt()
            : 0,
        isFinal: event['isFinal'] == true,
        speech: event['speech'] == true,
        arabicWordCount: arabicWordCount,
        text: text,
      );

      setState(() {
        _recognizedText = text;
        _recognizedTokens = tokens;
      });

      if (text.trim().isNotEmpty) {
        if (_isArabicRecitationText(text)) {
          final newText = _extractNewRecitationText(text);

          if (newText.isNotEmpty) {
            _addRecitationDiagnostic('QuranLab: $newText');
            _highlightRecitationSequence(newText);
          }
        } else {
          _monitor.recordEvent(
            'phonetic_text_ignored',
            details: 'textChars=${text.length}',
          );
        }
      }

      // Use Arabic words returned by TajweedFormer when text is phonetic.
      if (!_isArabicRecitationText(text)) {
        final wordTexts = eventWordList
            .map((word) => (word['text'] ?? '').toString().trim())
            .where((word) => word.isNotEmpty && _isArabicRecitationText(word))
            .toList();

        if (wordTexts.isNotEmpty) {
          final wordsText = wordTexts.join(' ');
          final newWordsText = _extractNewRecitationText(wordsText);

          if (newWordsText.isNotEmpty) {
            _addRecitationDiagnostic('QuranLab words: $newWordsText');
            _highlightRecitationSequence(newWordsText);
          }
        }
      }

      return;
    }

    if (type == 'error') {
      _monitor.recordEvent('quranlab_error');

      _addRecitationDiagnostic(
        'خطأ QuranLab: ${event['message'] ?? event['error'] ?? event}',
        level: 'ERROR',
      );

      // لا نغلق الجيل قبل تصريف نتائج TJ3 المعلقة.
      unawaited(_finishQuranLabStream());
      return;
    }

    if (type == 'ended' || type == 'timeout' || type == 'stopped') {
      _addRecitationDiagnostic(
        'وصل إشعار انتهاء QuranLab ($type)، ننتظر اكتمال المقاطع والطابور',
      );
      return;
    }

    if (type == 'streamComplete') {
      unawaited(_finishQuranLabStream());
      return;
    }

    if (type == 'listening' || type == 'ready' || type == 'downloadProgress') {
      _addRecitationDiagnostic('QuranLab: $type');
    }
  }

  Future<void> _finishQuranLabStream() async {
    if (_quranLabFinishing || _quranLabFinalized) return;

    _quranLabFinishing = true;
    _quranLabDraining = true;
    _quranLabFinalized = true;

    try {
      if (mounted) {
        setState(() {
          _micRunning = false;
          _audioLevel = 0;
        });
        widget.onRecitationStateChanged?.call();
      }

      final drainWatch = Stopwatch()..start();

      while (mounted) {
        final hasPendingTj3 = _tj3MatchRunning || _tj3PendingMatches.isNotEmpty;

        final hasPendingText =
            _recitationQueueRunning || _recitationQueuePendingText.isNotEmpty;

        if (!hasPendingTj3 && !hasPendingText) break;

        if (!_tj3MatchRunning && _tj3PendingMatches.isNotEmpty) {
          unawaited(_drainTj3MatchQueue());
        }

        if (!_recitationQueueRunning &&
            _recitationQueuePendingText.isNotEmpty &&
            _acceptQuranLabChunks) {
          unawaited(_drainRecitationQueue());
        }

        if (drainWatch.elapsed > const Duration(seconds: 45)) {
          _addRecitationDiagnostic(
            'انتهت مهلة تصريف الطوابير؛ '
            'المتبقي TJ3=${_tj3PendingMatches.length}',
            level: 'WARNING',
          );

          _clearTj3PendingMatches('drain_timeout');
          _recitationQueuePendingText = '';
          break;
        }

        await Future.delayed(const Duration(milliseconds: 20));
      }

      _acceptQuranLabChunks = false;
      _recitationGeneration++;

      _monitor.finishSession(reason: 'quranlab_stream_complete');

      if (!mounted) return;

      setState(() {
        _micRunning = false;
        _audioLevel = 0;
      });

      _quranLabDraining = false;

      _addRecitationDiagnostic(
        'اكتمل تصريف كلمات التلاوة ونتائج TJ3؛ '
        'أُغلقت الجلسة دون إلغاء النتائج المنجزة',
      );

      widget.onRecitationStateChanged?.call();
    } finally {
      _quranLabDraining = false;
      _quranLabFinishing = false;
    }
  }

  Future<void> _toggleRecitation() async {
    if (_micBusy || !mounted) return;
    if (_quranLabDraining || _quranLabFinishing) {
      _addRecitationDiagnostic(
        'انتظر اكتمال معالجة نتائج الجلسة السابقة قبل البدء',
      );
      return;
    }

    setState(() {
      _micBusy = true;
      _diagnosticsVisible = true;
    });

    widget.onRecitationStateChanged?.call();

    final service = QuranLabRecitationService.instance;

    try {
      _quranLabEventSubscription ??= service.events.listen(
        _handleQuranLabEvent,
        onError: (Object error) {
          _addRecitationDiagnostic(
            'تعذر استقبال أحداث QuranLab: $error',
            level: 'ERROR',
          );
        },
      );

      if (_micRunning) {
        _addRecitationDiagnostic(
          'إيقاف QuranLab يدوياً؛ ننتظر المقطع النهائي وتصريف طابور TJ3',
        );

        await service.stop();
        _quranLabDraining = true;
        if (mounted) {
          setState(() {
            _micRunning = false;
            _audioLevel = 0;
          });
        }
        widget.onRecitationStateChanged?.call();
        _addRecitationDiagnostic('توقف الميكروفون؛ تستمر معالجة طابور TJ3');
      } else {
        _quranLabFinalized = false;
        _quranLabDiagnosticChunkNumber = 0;
        _quranLabPreviousWordSignatures = [];
        _quranLabPhonemeStreamBuffer.reset();
        _quranLabDraining = false;
        _monitor.startSession();
        _clearTj3PendingMatches('new_session');

        final keepManualStart = _manualRecitationStartPending;
        if (_page != null) {
          for (final handle in _recitationCorrectHandles) {
            _page!.removeHighlight(handle);
          }
          _recitationCorrectHandles.clear();
          if (!keepManualStart) {
            if (_recitationAyahHighlightHandle != null) {
              _page!.removeHighlight(_recitationAyahHighlightHandle!);
            }
            if (_recitationHighlightHandle != null) {
              _page!.removeHighlight(_recitationHighlightHandle!);
            }
            _recitationAyahHighlightHandle = null;
            _recitationHighlightHandle = null;
            _lastRecitationWordKey = null;
          }
        }
        _recitationCorrectKeys.clear();
        _manualRecitationStartPending = false;
        _autoAnchorTokens.clear();
        _matchTokens.clear();
        _pendingRecitationText = null;
        _recitationQueuePendingText = '';

        _monitor.recordEvent('start_requested');

        _lastRecognitionWindowText = null;
        _recognizedText = '';
        _recognizedTokens = '';

        if (!_quranLabReady) {
          _addRecitationDiagnostic('تهيئة QuranLab عبر الإنترنت...');

          final initialized = await service.initialize();

          if (initialized['ready'] != true) {
            throw Exception('لم يؤكد QuranLab جاهزية النموذج: $initialized');
          }

          _quranLabReady = true;
          _addRecitationDiagnostic('نموذج QuranLab جاهز');
        }

        _addRecitationDiagnostic('بدء تسجيل التلاوة عبر QuranLab');

        // فعّل استقبال المقاطع قبل بدء التسجيل حتى لا تضيع البداية.
        final generation = ++_recitationGeneration;
        _acceptQuranLabChunks = true;

        final started = await service.start();
        _monitor.recordPipelineStep(
          stage: 'بدء محرك الصوت والجسر الأصلي',
          file: 'android/app/src/main/kotlin/com/itluha/sah/MainActivity.kt',
          status: started['started'] == true
              ? 'بدأت جلسة QuranLab'
              : 'لم يبدأ المحرك',
        );
        _monitor.recordPipelineStep(
          stage: 'قناة أحداث QuranLab',
          file: 'lib/features/recitation/data/quranlab_recitation_service.dart',
          status: 'تم طلب بدء بث الأحداث',
        );

        if (!mounted || generation != _recitationGeneration) return;

        if (started['started'] != true) {
          throw Exception('لم يبدأ QuranLab الجلسة: $started');
        }

        if (mounted) {
          setState(() => _micRunning = true);
        }

        _addRecitationDiagnostic('QuranLab يستقبل التلاوة');
      }

      widget.onRecitationStateChanged?.call();
    } catch (error) {
      _monitor.recordEvent('toggle_error');

      _addRecitationDiagnostic(
        'تعذر تشغيل أو إيقاف QuranLab: $error',
        level: 'ERROR',
      );

      if (_micRunning) {
        // فشل الإيقاف لا يعني أن التسجيل انتهى.
        // نُبقي استقبال المقاطع والطابور فعالين.
        _addRecitationDiagnostic(
          'التسجيل ما زال في حالة تشغيل؛ يمكن إعادة طلب الإيقاف',
        );
      } else {
        // عند فشل البدء نصرف أي نتائج وصلت قبل إغلاق الجلسة.
        unawaited(_finishQuranLabStream());
      }

      if (mounted) {
        setState(() {
          if (!_micRunning) _micRunning = false;
          _audioLevel = 0;
        });
      }

      widget.onRecitationStateChanged?.call();
    } finally {
      if (mounted) {
        setState(() => _micBusy = false);
        widget.onRecitationStateChanged?.call();
      }
    }
  }

  bool get isRecitationRunning => _micRunning;
  bool get isRecitationBusy => _micBusy;

  Future<void> toggleRecitationFromNavigation() => _toggleRecitation();

  @override
  void dispose() {
    _debounce?.cancel();
    _acceptQuranLabChunks = false;
    _recitationGeneration++;
    _clearTj3PendingMatches('screen_disposed');

    final subscription = _quranLabEventSubscription;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }

    _searchFocusNode.dispose();
    _searchController.dispose();
    _page?.dispose();
    _engine?.dispose();

    super.dispose();
  }

  Future<void> _runQuranLabDiagnostic() async {
    if (_micRunning || _micBusy || _quranLabDiagnosing) return;

    setState(() {
      _quranLabDiagnosing = true;
      _quranLabDiagnosticReport = null;
    });

    try {
      final report = await QuranLabRecitationService.instance.diagnose();

      if (!mounted) return;

      final safeReport = report.replaceAll(
        RegExp(r'qlk_v1_[A-Za-z0-9._-]+'),
        '[مفتاح مخفي]',
      );

      setState(() {
        _quranLabDiagnosticReport = safeReport;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;

      final message = (e.message ?? e.code).replaceAll(
        RegExp(r'qlk_v1_[A-Za-z0-9._-]+'),
        '[مفتاح مخفي]',
      );

      setState(() {
        _quranLabDiagnosticReport = 'تعذر تنفيذ التشخيص\n${e.code}\n$message';
      });
    } catch (e) {
      if (!mounted) return;

      final message = e.toString().replaceAll(
        RegExp(r'qlk_v1_[A-Za-z0-9._-]+'),
        '[مفتاح مخفي]',
      );

      setState(() {
        _quranLabDiagnosticReport = 'خطأ أثناء التشخيص\n$message';
      });
    } finally {
      if (mounted) {
        setState(() {
          _quranLabDiagnosing = false;
        });
      }
    }
  }

  Widget _buildRecitationDiagnosticsPanel() {
    final messages = _diagnosticMessages.reversed.toList(growable: false);

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
      left: 10,
      right: 10,
      bottom: 8,
      height: _diagnosticsExpanded ? 300 : 52,
      child: Material(
        elevation: 8,
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            SizedBox(
              height: 52,
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  const Icon(Icons.monitor_heart_outlined),
                  const SizedBox(width: 8),
                  const Text('تشخيص التسميع'),
                  const Spacer(),                  IconButton(
                    tooltip: 'نسخ سجل التشخيص',
                    onPressed: _copyRecitationDiagnostics,
                    icon: const Icon(Icons.copy),
                  ),
                  IconButton(
                    tooltip: _diagnosticsExpanded
                        ? 'تصغير اللوحة'
                        : 'فتح اللوحة',
                    onPressed: () {
                      setState(() {
                        _diagnosticsExpanded = !_diagnosticsExpanded;
                      });
                    },
                    icon: Icon(
                      _diagnosticsExpanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_up,
                    ),
                  ),
                ],
              ),
            ),
            if (_diagnosticsExpanded)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextButton.icon(
                        onPressed:
                            (_micRunning || _micBusy || _quranLabDiagnosing)
                            ? null
                            : _runQuranLabDiagnostic,
                        icon: _quranLabDiagnosing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.fact_check_outlined),
                        label: Text(
                          _quranLabDiagnosing
                              ? 'جارٍ تشخيص Quran Lab...'
                              : 'تشخيص Quran Lab',
                        ),
                      ),
                      if (_quranLabDiagnosticReport != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 90),
                          child: SingleChildScrollView(
                            child: SelectableText(
                              _quranLabDiagnosticReport!,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          Icon(
                            _micRunning ? Icons.mic : Icons.mic_off,
                            color: _micRunning ? Colors.green : null,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _micRunning
                                ? 'الميكروفون يعمل'
                                : 'الميكروفون متوقف',
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: LinearProgressIndicator(
                              value: (_audioLevel * 10).clamp(0.0, 1.0),
                              minHeight: 6,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text('نص QuranLab الصوتي'),
                      SelectableText(
                        _recognizedText.isEmpty
                            ? 'بانتظار النص...'
                            : _recognizedText,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 6),
                      const Text('رموز QuranLab'),
                      SelectableText(
                        _recognizedTokens.isEmpty
                            ? 'بانتظار الرموز...'
                            : _recognizedTokens,
                        textDirection: TextDirection.ltr,
                      ),
                      const SizedBox(height: 8),
                      const Text('تقرير المهندس المباشر'),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 82),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            _monitor.buildReport(),
                            textDirection: TextDirection.rtl,
                            style: const TextStyle(fontSize: 10),
                          ),
                        ),
                      ),
                      const Divider(height: 16),
                      const Text('سجل الرسائل'),
                      const SizedBox(height: 4),
                      Expanded(
                        child: messages.isEmpty
                            ? const Text('لم تصل رسائل بعد')
                            : ListView.builder(
                                itemCount: messages.length,
                                itemBuilder: (context, index) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 3,
                                    ),
                                    child: SelectableText(
                                      messages[index],
                                      textDirection: TextDirection.rtl,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          centerTitle: true,
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('المصحف الشريف'),
              IconButton(
                tooltip: 'اختيار السورة',
                onPressed: _showSurahPicker,
                icon: const Icon(
                  Icons.arrow_drop_down,
                  color: Colors.red,
                  size: 30,
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'أخطائي في التلاوة',
              onPressed: widget.onOpenErrors,
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.record_voice_over_outlined, size: 26),
                  if (widget.errorCount > 0)
                    Positioned(
                      top: -9,
                      right: -9,
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: const BoxDecoration(
                          color: Color(0xFFD32F2F),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          widget.errorCount > 99
                              ? '99+'
                              : '${widget.errorCount}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsetsDirectional.only(end: 12),
              child: Icon(Icons.menu_book_outlined),
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: 'الصفحة السابقة',
                    onPressed: !_loading && _pageNumber > 1
                        ? () => _loadPage(_pageNumber - 1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                  Column(
                    children: [
                      Text(
                        'صفحة $_pageNumber من 604',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (_page != null)
                        Text(
                          'تم ربط $_attachedWords كلمة',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                  IconButton(
                    tooltip: 'الصفحة التالية',
                    onPressed: !_loading && _pageNumber < 604
                        ? () => _loadPage(_pageNumber + 1)
                        : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Stack(
                children: [
                  if (_page != null)
                    Positioned.fill(
                      child: QvpPageView(
                        page: _page!,
                        layout: const QvpViewLayout(
                          padTop: 12,
                          padBottom: 12,
                          padSide: 8,
                          fillHeight: true,
                          surahFrames: true,
                        ),
                      ),
                    )
                  else if (!_loading && _error != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.error_outline,
                              size: 42,
                              color: Colors.red,
                            ),
                            const SizedBox(height: 12),
                            const Text('تعذر تحميل صفحة المصحف'),
                            const SizedBox(height: 8),
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              textDirection: TextDirection.ltr,
                            ),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: () => _loadPage(_pageNumber),
                              child: const Text('إعادة المحاولة'),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_page == null && _loading)
                    const Center(child: CircularProgressIndicator()),
                  if (_loading && _page != null)
                    const Align(
                      alignment: Alignment.topCenter,
                      child: LinearProgressIndicator(),
                    ),
                  if (_error != null && _page != null)
                    Align(
                      alignment: Alignment.topCenter,
                      child: Material(
                        color: Colors.red.shade100,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                            'تعذر تحميل الصفحة المطلوبة: $_error',
                            textDirection: TextDirection.ltr,
                          ),
                        ),
                      ),
                    ),
                  if (_diagnosticsVisible) _buildRecitationDiagnosticsPanel(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PendingTj3Match {
  const _PendingTj3Match({
    required this.generation,
    required this.traceId,
  });

  final int generation;
  final int traceId;
}

class _QuranSearchWord {
  const _QuranSearchWord({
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