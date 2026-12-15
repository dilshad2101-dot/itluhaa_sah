import 'package:flutter/material.dart';

import 'package:itluhaa_sah/features/recitation/data/husary_audio_service.dart';

class HusarySetupScreen extends StatefulWidget {
  final VoidCallback onComplete;
  final VoidCallback onSkip;

  const HusarySetupScreen({
    super.key,
    required this.onComplete,
    required this.onSkip,
  });

  @override
  State<HusarySetupScreen> createState() => _HusarySetupScreenState();
}

class _HusarySetupScreenState extends State<HusarySetupScreen> {
  final _service = HusaryAudioService.instance;

  String? _folder;
  String? _error;
  bool _loading = true;
  bool _downloading = false;
  bool _testReady = false;
  HusaryDownloadProgress? _progress;

  @override
  void initState() {
    super.initState();
    _loadFolder();
  }

  Future<void> _loadFolder() async {
    try {
      final folder = await _service.getFolder();
      if (!mounted) return;
      setState(() {
        _folder = folder;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذر قراءة مجلد الحفظ: $e';
        _loading = false;
      });
    }
  }

  Future<void> _chooseFolder() async {
    setState(() => _error = null);
    try {
      final folder = await _service.pickFolder();
      if (!mounted) return;
      if (folder == null) return;
      setState(() => _folder = folder);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'تعذر اختيار المجلد: $e');
    }
  }

  Future<void> _startDownload() async {
    setState(() {
      _downloading = true;
      _error = null;
      _progress = null;
    });

    try {
      await _service.downloadAll(
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );

      if (!mounted) return;
      widget.onComplete();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'توقف التنزيل: $e');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _startTestDownload() async {
    setState(() {
      _downloading = true;
      _error = null;
      _progress = null;
      _testReady = false;
    });

    try {
      await _service.downloadTestSurah(
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );

      if (!mounted) return;
      setState(() => _testReady = true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'فشل اختبار تنزيل سورة الفاتحة: $e');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    final fraction = progress?.fraction ?? 0;

    return Scaffold(
      backgroundColor: const Color(0xFFF7F8F5),
      appBar: AppBar(
        title: const Text('إعداد صوت الحصري'),
        centerTitle: true,
        backgroundColor: const Color(0xFFF7F8F5),
        elevation: 0,
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: _downloading ? null : widget.onSkip,
            child: const Text('لاحقاً'),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const Icon(
                    Icons.menu_book_rounded,
                    size: 62,
                    color: Color(0xFF087D6B),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'صوت الشيخ محمود خليل الحصري',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'رواية حفص عن عاصم – مرتّل\n'
                    'تنزيل السور للاستخدام دون اتصال بالإنترنت.',
                    textAlign: TextAlign.center,
                    style: TextStyle(height: 1.7, color: Colors.black87),
                  ),
                  const SizedBox(height: 26),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'مجلد حفظ الملفات',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _folder == null
                                ? 'لم يتم اختيار مجلد بعد'
                                : 'تم اختيار مجلد لحفظ الملفات',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _downloading ? null : _chooseFolder,
                            icon: const Icon(Icons.folder_open),
                            label: const Text('اختيار مجلد الحفظ'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          Text(
                            'محتوى التنزيل',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          SizedBox(height: 8),
                          Text('114 سورة – ملفات MP3'),
                          Text(
                            'يتم التحقق من بيانات القارئ والرواية من مصدر بيانات التلاوات.',
                          ),
                          Text('يمكن استئناف التنزيل من آخر سورة مكتملة.'),
                        ],
                      ),
                    ),
                  ),
                  if (progress != null) ...[
                    const SizedBox(height: 20),
                    Text(
                      'اكتمل ${progress.completed} من ${progress.total} سورة',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(value: fraction),
                    const SizedBox(height: 8),
                    Text(
                      'جارٍ تنزيل السورة رقم ${progress.currentSurah}',
                      textAlign: TextAlign.center,
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ],
                  const SizedBox(height: 24),
                  OutlinedButton.icon(
                    onPressed: _downloading || _folder == null
                        ? null
                        : _startTestDownload,
                    icon: const Icon(Icons.audio_file),
                    label: const Text('اختبار تنزيل سورة الفاتحة فقط'),
                  ),
                  if (_testReady) ...[
                    const SizedBox(height: 10),
                    const Text(
                      'تم حفظ ملف الاختبار: 001-test.mp3',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Color(0xFF087D6B),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Text(
                      'افتح الملف من مجلد الحفظ واختبر تشغيله بعد فصل الإنترنت.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _downloading || _folder == null
                        ? null
                        : _startDownload,
                    icon: _downloading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download),
                    label: Text(
                      _downloading
                          ? 'جارٍ التنزيل...'
                          : 'تأكيد تنزيل السور الـ114',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF087D6B),
                      padding: const EdgeInsets.symmetric(vertical: 15),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'لن يبدأ تنزيل أي ملف قبل الضغط على زر التأكيد.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                ],
              ),
      ),
    );
  }
}
