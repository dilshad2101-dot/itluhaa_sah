import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

import 'tilawi_ctc_decoder.dart';
import 'tilawi_onnx_runner.dart';

class TilawiRecognitionResult {
  final String text;
  final List<int> tokenIds;
  final List<int> wordTokenEnds;
  final List<String> rawTokens;

  const TilawiRecognitionResult({
    required this.text,
    required this.tokenIds,
    required this.wordTokenEnds,
    required this.rawTokens,
  });
}

class TilawiRecitationService {
  final AudioRecorder _recorder = AudioRecorder();
  final TilawiOnnxRunner _runner = TilawiOnnxRunner();
  final TilawiCtcDecoder _decoder = TilawiCtcDecoder();

  final void Function(TilawiRecognitionResult result) onResult;
  final void Function(String message)? onStatus;
  final void Function(Object error)? onError;

  StreamSubscription<Uint8List>? _subscription;

  // PCM16 mono at 16 kHz: two bytes per sample.
  final List<int> _audioBuffer = [];

  static const int _sampleRate = 16000;
  static const int _windowSamples = _sampleRate * 5;
  static const int _minimumLiveSamples = _sampleRate * 3;
  static const int _hopSamples = _sampleRate * 1;
  static const int _minimumFinalBytes = 9600;

  bool _initialized = false;
  bool _recording = false;
  bool _processing = false;

  int _lastProcessedSampleCount = 0;
  Future<void>? _liveTask;

  TilawiRecognitionResult? _lastResult;

  bool get isRecording => _recording;
  bool get isProcessing => _processing;
  bool get isRunning => _recording || _processing;

  TilawiRecitationService({
    required this.onResult,
    this.onStatus,
    this.onError,
  });

  Future<void> initialize() async {
    if (_initialized) return;

    onStatus?.call('تهيئة نموذج التلاوة المحلي...');

    await _decoder.initialize();
    await _runner.initialize();

    _initialized = true;
    onStatus?.call('نموذج Tilawi جاهز على الجهاز');
  }

  Future<void> start() async {
    if (_recording || _processing) return;

    try {
      await initialize();

      final permitted = await _recorder.hasPermission();
      if (!permitted) {
        throw StateError('لم يتم منح إذن استخدام الميكروفون');
      }

      _audioBuffer.clear();
      _lastProcessedSampleCount = 0;
      _lastResult = null;
      _liveTask = null;

      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: _sampleRate,
          numChannels: 1,
          autoGain: false,
          echoCancel: false,
          noiseSuppress: false,
        ),
      );

      _recording = true;

      _subscription = stream.listen(
        (data) {
          if (!_recording || data.isEmpty) return;

          _audioBuffer.addAll(data);
          _scheduleLiveInference();
        },
        onError: (Object error) {
          onError?.call(error);
        },
      );

      onStatus?.call('التسجيل يعمل — انتظار المقطع الأول للتعرف المحلي');
    } catch (error) {
      _recording = false;
      onError?.call(error);
      rethrow;
    }
  }

  void _scheduleLiveInference() {
    if (!_recording || _liveTask != null) return;

    final task = _processLiveAudio();
    _liveTask = task;

    task.then(
      (_) {
        if (identical(_liveTask, task)) {
          _liveTask = null;
        }

        // Reschedule only when another complete audio hop has arrived.
        final availableSamples = _audioBuffer.length ~/ 2;
        if (_recording &&
            availableSamples >= _minimumLiveSamples &&
            availableSamples - _lastProcessedSampleCount >= _hopSamples) {
          _scheduleLiveInference();
        }
      },
      onError: (Object error) {
        if (identical(_liveTask, task)) {
          _liveTask = null;
        }
        onError?.call(error);
      },
    );
  }

  Future<void> _processLiveAudio() async {
    if (_recording) {
      final availableSamples = _audioBuffer.length ~/ 2;

      if (availableSamples < _minimumLiveSamples) return;

      if (availableSamples - _lastProcessedSampleCount < _hopSamples) {
        return;
      }

      final endSample = availableSamples;
      final startSample = endSample > _windowSamples
          ? endSample - _windowSamples
          : 0;

      // Mark this endpoint before inference so a failed window
      // cannot cause an endless retry loop.
      _lastProcessedSampleCount = endSample;

      try {
        final result = await _recognizeRange(startSample, endSample);

        if (result != null && result.text.trim().isNotEmpty) {
          _lastResult = result;
          onResult(result);
          onStatus?.call('تم تحديث التعرف الصوتي أثناء التسجيل');
        }
      } catch (error) {
        onError?.call(error);
      }
    }
  }

  Future<TilawiRecognitionResult?> _recognizeRange(
    int startSample,
    int endSample,
  ) async {
    final startByte = startSample * 2;
    final endByte = endSample * 2;

    if (endByte > _audioBuffer.length || endByte <= startByte) {
      return null;
    }

    final bytes = Uint8List.fromList(_audioBuffer.sublist(startByte, endByte));

    final evenLength = bytes.lengthInBytes - (bytes.lengthInBytes % 2);

    if (evenLength < _minimumFinalBytes) return null;

    final data = ByteData.sublistView(bytes, 0, evenLength);
    final samples = Float32List(evenLength ~/ 2);

    for (var i = 0; i < samples.length; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }

    final inference = await _runner.run(samples);
    final decoded = _decoder.decode(inference);

    return TilawiRecognitionResult(
      text: decoded.text,
      tokenIds: decoded.tokenIds,
      wordTokenEnds: decoded.wordTokenEnds,
      rawTokens: decoded.rawTokens,
    );
  }

  Future<TilawiRecognitionResult?> stop() async {
    if (!_recording) return _lastResult;

    _recording = false;
    _processing = true;

    try {
      await _recorder.stop();
      await _subscription?.cancel();
      _subscription = null;

      final runningTask = _liveTask;
      if (runningTask != null) {
        await runningTask;
      }

      final availableSamples = _audioBuffer.length ~/ 2;
      final remainingBytes = (availableSamples - _lastProcessedSampleCount) * 2;

      if (remainingBytes >= _minimumFinalBytes) {
        final endSample = availableSamples;
        final startSample = endSample > _windowSamples
            ? endSample - _windowSamples
            : 0;

        onStatus?.call('معالجة الجزء الأخير من التلاوة...');

        final result = await _recognizeRange(startSample, endSample);

        if (result != null && result.text.trim().isNotEmpty) {
          _lastResult = result;
          onResult(result);
        }
      }

      onStatus?.call(
        _lastResult == null
            ? 'لم يتم التعرف على كلمات'
            : 'اكتملت معالجة التلاوة',
      );

      return _lastResult;
    } catch (error) {
      onError?.call(error);
      rethrow;
    } finally {
      _processing = false;
      _audioBuffer.clear();
      _lastProcessedSampleCount = 0;
    }
  }

  Future<void> dispose() async {
    try {
      if (_recording) {
        await _recorder.stop();
      }

      _recording = false;

      await _subscription?.cancel();
      _subscription = null;

      final runningTask = _liveTask;
      if (runningTask != null) {
        await runningTask;
      }

      _processing = false;
      _audioBuffer.clear();

      await _recorder.dispose();
      await _runner.close();

      _initialized = false;
    } catch (error) {
      onError?.call(error);
    }
  }
}