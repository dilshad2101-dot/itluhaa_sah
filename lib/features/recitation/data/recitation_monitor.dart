import 'dart:collection';

class RecitationMonitor {
  final Stopwatch _clock = Stopwatch();
  final Map<String, int> _counts = {};
  final Map<String, int> _metrics = {};
  final Map<String, int> _stageTotalsMs = {};
  final Map<String, int> _stageMaxMs = {};
  final Map<String, int> _stageCounts = {};
  final ListQueue<String> _errors = ListQueue<String>();
  final ListQueue<String> _phonemeSamples = ListQueue<String>();
  final Map<String, int> _pipelineCounts = {};
  final Map<String, String> _pipelineFiles = {};
  final Map<String, String> _pipelineStatuses = {};
  final Map<int, _RecitationTrace> _traces = {};
  int _nextTraceId = 0;

  int? _lastEventUs;
  int _maxEventGapMs = 0;
  int _eventGaps = 0;
  bool _running = false;
  String _finishReason = 'لم تنته الجلسة';

  bool get isRunning => _running;
  int get errorCount => _errors.length;

  void startSession() {
    _counts.clear();
    _metrics.clear();
    _stageTotalsMs.clear();
    _stageMaxMs.clear();
    _stageCounts.clear();
    _errors.clear();
    _phonemeSamples.clear();
    _pipelineCounts.clear();
    _pipelineFiles.clear();
    _pipelineStatuses.clear();
    _traces.clear();
    _nextTraceId = 0;
    _maxEventGapMs = 0;
    _eventGaps = 0;
    _lastEventUs = null;
    _finishReason = 'الجلسة مستمرة';
    _clock
      ..reset()
      ..start();
    _running = true;
    recordEvent('session_started');
  }

  void finishSession({String reason = 'unknown'}) {
    if (!_running) return;
    _finishReason = reason;
    recordEvent('session_finished', details: reason);
    _clock.stop();
    _running = false;
  }

  void recordEvent(String type, {String details = ''}) {
    if (!_running) return;

    _counts.update(type, (v) => v + 1, ifAbsent: () => 1);

    final nowUs = _clock.elapsedMicroseconds;
    final previousUs = _lastEventUs;
    if (previousUs != null) {
      final gapMs = (nowUs - previousUs) ~/ 1000;
      _eventGaps++;
      if (gapMs > _maxEventGapMs) _maxEventGapMs = gapMs;
    }
    _lastEventUs = nowUs;

    if (_isError(type)) {
      if (_errors.length >= 20) _errors.removeFirst();
      final suffix = details.trim().isEmpty
          ? ''
          : ' | ${_shorten(details.trim(), 180)}';
      _errors.addLast('+${nowUs ~/ 1000} ms | $type$suffix');
    }
  }

  void recordPhonemeSample(String sample) {
    if (!_running) return;
    final value = sample.trim();
    if (value.isEmpty) return;
    if (_phonemeSamples.length >= 6) _phonemeSamples.removeFirst();
    _phonemeSamples.addLast(_shorten(value, 240));
  }

  void recordChunk({
    int wordCount = 0,
    int tokenCount = 0,
    int settled = 0,
    bool isFinal = false,
    bool speech = false,
    int arabicWordCount = 0,
    String text = '',
  }) {
    if (!_running) return;

    _addMetric('chunks', 1);
    _addMetric('words', wordCount);
    _addMetric('tokens', tokenCount);
    _addMetric('settledTokens', settled);
    _addMetric('arabicWords', arabicWordCount);

    if (speech) _addMetric('speechChunks', 1);
    if (isFinal) _addMetric('finalChunks', 1);
    if (wordCount == 0) _addMetric('emptyWordChunks', 1);
    if (tokenCount == 0) _addMetric('emptyTokenChunks', 1);
    if (text.trim().isNotEmpty) _addMetric('textChunks', 1);

    recordEvent(
      'chunk_received',
      details:
          'words=$wordCount tokens=$tokenCount settled=$settled '
          'speech=$speech final=$isFinal arabic=$arabicWordCount',
    );
  }

  void recordPipelineStep({
    required String stage,
    required String file,
    required String status,
  }) {
    if (!_running) return;
    _pipelineCounts.update(stage, (value) => value + 1, ifAbsent: () => 1);
    _pipelineFiles[stage] = file;
    _pipelineStatuses[stage] = status;
  }

  int beginTrace({String source = 'audio_chunk'}) {
    if (!_running) return -1;
    final id = ++_nextTraceId;
    _traces[id] = _RecitationTrace(id: id, source: source, startedMs: _clock.elapsedMilliseconds);
    while (_traces.length > 30) {
      _traces.remove(_traces.keys.first);
    }
    recordEvent('trace_started', details: 'trace=$id source=$source');
    return id;
  }

  void recordTraceStage(int traceId, {required String stage, required String status, String details = ''}) {
    if (!_running || traceId < 0) return;
    final trace = _traces[traceId];
    if (trace == null || trace.finished) return;
    trace.stages[stage] = status;
    trace.lastStage = stage;
    trace.updatedMs = _clock.elapsedMilliseconds;
    if (details.trim().isNotEmpty) trace.details = _shorten(details.trim(), 180);
    recordEvent('trace_stage', details: 'trace=$traceId stage=$stage status=$status');
  }

  void finishTrace(int traceId, {required bool reachedCursor, String reason = ''}) {
    if (!_running || traceId < 0) return;
    final trace = _traces[traceId];
    if (trace == null || trace.finished) return;
    trace.finished = true;
    trace.reachedCursor = reachedCursor;
    trace.reason = _shorten(reason.trim(), 180);
    trace.updatedMs = _clock.elapsedMilliseconds;
    trace.lastStage = reachedCursor ? 'cursor' : (trace.lastStage ?? 'unknown');
    trace.stages['cursor'] = reachedCursor ? 'وصل المؤشر' : 'لم يصل المؤشر';
    recordEvent(reachedCursor ? 'trace_cursor_reached' : 'trace_stopped',
      details: 'trace=$traceId reason=${reason}');
  }

  void recordMetric(String name, int value) {
    if (!_running || value <= 0) return;
    _addMetric(name, value);
  }

  void recordMaxMetric(String name, int value) {
    if (!_running || value < 0) return;
    if (value > (_metrics[name] ?? 0)) {
      _metrics[name] = value;
    }
  }

  void _addMetric(String name, int value) {
    _metrics.update(name, (old) => old + value, ifAbsent: () => value);
  }

  bool _isError(String type) {
    final value = type.toLowerCase();
    return value.contains('error') ||
        value.contains('failed') ||
        value.contains('failure') ||
        value.contains('timeout') ||
        value.contains('exception');
  }

  String _shorten(String value, int maxLength) {
    if (value.length <= maxLength) return value;
    return '${value.substring(0, maxLength)}...';
  }

  Stopwatch startStage(String name) => Stopwatch()..start();

  void finishStage(String name, Stopwatch watch) {
    watch.stop();
    if (!_running) return;

    final elapsed = watch.elapsedMilliseconds;
    _stageTotalsMs.update(name, (v) => v + elapsed, ifAbsent: () => elapsed);
    _stageCounts.update(name, (v) => v + 1, ifAbsent: () => 1);
    if (elapsed > (_stageMaxMs[name] ?? 0)) {
      _stageMaxMs[name] = elapsed;
    }
  }

  String _diagnosis() {
    final hasTimeoutEvent = _counts.keys.any(
      (type) => type.toLowerCase().contains('timeout'),
    );
    if (hasTimeoutEvent) {
      return 'انتهت مهلة الجلسة؛ افحص وصول الصوت وحالة الاستماع.';
    }
    if (_errors.isNotEmpty) {
      return 'حدث خطأ في استقبال الصوت أو تشغيل محرك التلاوة؛ راجع تفاصيل آخر الأخطاء.';
    }
    if ((_metrics['chunks'] ?? 0) == 0) {
      return 'لم يصل أي مقطع صوتي إلى معالج الأحداث.';
    }
    if ((_metrics['tokens'] ?? 0) == 0) {
      return 'وصلت المقاطع دون رموز صوتية؛ افحص خرج النموذج.';
    }
    final convertedWords = _metrics['convertedPhonemeWords'] ?? 0;
    final tj3Attempts = _metrics['tj3Attempts'] ?? 0;
    final tj3Matches = _metrics['tj3Matches'] ?? 0;
    if ((_metrics['arabicWords'] ?? 0) == 0 && convertedWords > 0) {
      if (tj3Attempts > 0 && tj3Matches == 0) {
        return 'خرج المحرك فونيمات وتم تحويلها إلى $convertedWords مجموعة؛ '
            'لكن مرجع TJ3 لم يثبت موضعاً قرآنياً. افحص طول النافذة وتفرد المرشح ونقطة البداية.';
      }
      return 'خرج المحرك فونيمات وتم تحويلها إلى $convertedWords مجموعة؛ '
          'هذا المسار لا يعتمد على نص عربي من المحرك، بل ينتظر مطابقة TJ3.';
    }
    if ((_metrics['arabicWords'] ?? 0) == 0) {
      return 'وصلت الرموز الصوتية دون كلمات عربية من المحرك أو مجموعات فونيمات محولة.';
    }
    return 'وصلت بيانات صوتية؛ افحص مرحلة المطابقة مع QVP.';
  }

  String buildReport() {
    final durationMs = _clock.elapsedMilliseconds;
    final totalEvents = _counts.values.fold<int>(
      0,
      (sum, value) => sum + value,
    );

    final buffer = StringBuffer()
      ..writeln('تقرير مساعد المهندس')
      ..writeln('الحالة: ${_running ? 'الجلسة مستمرة' : 'الجلسة متوقفة'}')
      ..writeln('سبب الانتهاء: $_finishReason')
      ..writeln('المدة: ${durationMs}ms')
      ..writeln('إجمالي الأحداث: $totalEvents')
      ..writeln('أكبر فجوة أحداث: ${_maxEventGapMs}ms')
      ..writeln('عدد الفجوات: $_eventGaps')
      ..writeln('الأخطاء المحفوظة: ${_errors.length}')
      ..writeln('\nتشخيص المرحلة:')
      ..writeln(_diagnosis());

    buffer.writeln('\nتتبع ربط ملفات المعالجة:');
    if (_pipelineCounts.isEmpty) {
      buffer.writeln('لم تُسجل مراحل ربط الملفات في هذه الجلسة.');
    } else {
      for (final stage in _pipelineCounts.keys) {
        buffer.writeln(
          '$stage | الملف: ${_pipelineFiles[stage]} | '
          'المرات: ${_pipelineCounts[stage]} | '
          'آخر حالة: ${_pipelineStatuses[stage]}',
        );
      }
    }
    buffer.writeln(
      'ملاحظة: الملفات البرمجية لا تُحوَّل إلى بعضها؛ '
      'الذي ينتقل بينها هو بيانات التلاوة بالتتابع.',
    );

    buffer.writeln('\\nتتبع رحلة المقاطع الصوتية (آخر 30 مقطعاً):');
    if (_traces.isEmpty) {
      buffer.writeln('لا توجد مقاطع متتبعة في هذه الجلسة.');
    } else {
      for (final trace in _traces.values) {
        final elapsed = trace.updatedMs - trace.startedMs;
        final result = trace.finished
            ? (trace.reachedCursor == true ? 'وصل إلى المؤشر' : 'توقف قبل المؤشر')
            : 'قيد المعالجة';
        buffer.writeln('#${trace.id} | المصدر: ${trace.source} | الحالة: $result | المرحلة: ${trace.lastStage ?? 'لم تبدأ'} | الزمن: ${elapsed}ms');
        if (trace.stages.isNotEmpty) {
          buffer.writeln('  المراحل: ${trace.stages.entries.map((e) => '${e.key}=${e.value}').join(' ← ')}');
        }
        if (trace.reason.isNotEmpty || trace.details.isNotEmpty) {
          buffer.writeln('  التفاصيل: ${trace.reason.isNotEmpty ? trace.reason : trace.details}');
        }
      }
    }

    if (_metrics.isNotEmpty) {
      buffer.writeln('\nقياسات الصوت والتحويل:');
      for (final entry in _metrics.entries) {
        buffer.writeln('${entry.key}: ${entry.value}');
      }
      final tokens = _metrics['tokens'] ?? 0;
      final settled = _metrics['settledTokens'] ?? 0;
      if (tokens > 0) {
        buffer.writeln(
          'نسبة الاستقرار: ${(settled * 100 / tokens).toStringAsFixed(1)}%',
        );
      }
    }

    if (_counts.isNotEmpty) {
      buffer.writeln('\nعدادات الأحداث:');
      for (final entry in _counts.entries) {
        buffer.writeln('${entry.key}: ${entry.value}');
      }
    }

    if (_stageTotalsMs.isNotEmpty) {
      buffer.writeln('\nقياسات المراحل:');
      for (final name in _stageTotalsMs.keys) {
        buffer.writeln(
          '$name: مرات=${_stageCounts[name]} '
          'مجموع=${_stageTotalsMs[name]}ms أقصى=${_stageMaxMs[name]}ms',
        );
      }
    }

    buffer.writeln('\nآخر الأخطاء:');
    if (_errors.isEmpty) {
      buffer.writeln('لا توجد أخطاء مسجلة.');
    } else {
      for (final error in _errors) {
        buffer.writeln(error);
      }
    }
    if (_phonemeSamples.isNotEmpty) {
      buffer.writeln("\nعينات الفونيمات الخام:");
      for (final sample in _phonemeSamples) {
        buffer.writeln(sample);
      }
    }

    return buffer.toString();
  }
}

class _RecitationTrace {
  _RecitationTrace({required this.id, required this.source, required this.startedMs})
      : updatedMs = startedMs;

  final int id;
  final String source;
  final int startedMs;
  final Map<String, String> stages = {};
  int updatedMs;
  String? lastStage;
  String details = '';
  String reason = '';
  bool finished = false;
  bool? reachedCursor;
}
