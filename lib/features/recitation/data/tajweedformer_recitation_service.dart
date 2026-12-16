import 'dart:async';
import 'package:flutter/services.dart';


class TajweedFormerResult {
  final String text;
  final List<String> tokens;
  final List<double> timestamps;
  final List<double> confidences;
  final int settled;
  final bool isFinal;
  final bool speech;

  const TajweedFormerResult({
    required this.text,
    required this.tokens,
    required this.timestamps,
    required this.confidences,
    required this.settled,
    required this.isFinal,
    required this.speech,
  });
}

class TajweedFormerRecitationService {
  static const MethodChannel _methods =
      MethodChannel('com.itluha.sah/quranlab');
  static const EventChannel _events =
      EventChannel('com.itluha.sah/quranlab/events');

  final void Function(String) onStatus;
  final void Function(TajweedFormerResult) onResult;
  final void Function(Object) onError;

  StreamSubscription<dynamic>? _subscription;
  bool _running = false;
  bool _starting = false;
  bool _disposed = false;

  bool get isRunning => _running;
  bool get isStarting => _starting;

  TajweedFormerRecitationService({
    required this.onStatus,
    required this.onResult,
    required this.onError,
  });

  Future<void> _listenToEvents() async {
    if (_subscription != null) return;

    _subscription = _events.receiveBroadcastStream().listen(
      (dynamic raw) {
        if (raw is! Map) return;
        final event = Map<dynamic, dynamic>.from(raw);
        final type = event['type']?.toString() ?? '';

        switch (type) {
          case 'ready':
            onStatus('محرك TajweedFormer V4 جاهز');
            break;
          case 'downloadProgress':
            onStatus('تهيئة نموذج V4: ${event['progress'] ?? ''}');
            break;
          case 'listening':
            _running = true;
            onStatus('محرك V4 يستمع إلى التلاوة');
            break;
          case 'speechStarted':
            onStatus('تم اكتشاف بداية التلاوة');
            break;
          case 'speechEnded':
            onStatus('انتهى مقطع التلاوة');
            break;
          case 'chunk':
            final rawTokens = event['tokens'];
            final tokens = <String>[];
            final timestamps = <double>[];
            final confidences = <double>[];

            if (rawTokens is List) {
              for (final item in rawTokens) {
                if (item is! Map) continue;
                final token = Map<dynamic, dynamic>.from(item);
                final name = token['name']?.toString() ?? '';
                if (name.isEmpty) continue;

                tokens.add(name);
                final peak = token['peakMs'];
                timestamps.add(
                  peak is num ? peak.toDouble() / 1000.0 : 0.0,
                );
                final confidence = token['confidence'];
                confidences.add(
                  confidence is num ? confidence.toDouble() : 0.0,
                );
              }
            }

            final settledValue = event['settled'];
            onResult(
              TajweedFormerResult(
                text: event['text']?.toString() ?? '',
                tokens: List.unmodifiable(tokens),
                timestamps: List.unmodifiable(timestamps),
                confidences: List.unmodifiable(confidences),
                settled: settledValue is num ? settledValue.toInt() : 0,
                isFinal: event['isFinal'] == true,
                speech: event['speech'] == true,
              ),
            );
            break;
          case 'timeout':
            _running = false;
            onStatus('توقف الاستماع بعد انتهاء مهلة الصمت');
            break;
          case 'streamComplete':
          case 'ended':
          case 'stopped':
            _running = false;
            onStatus('انتهت جلسة التلاوة');
            break;
          case 'error':
            _running = false;
            onError(event['message']?.toString() ?? 'خطأ في محرك V4');
            break;
          default:
            if (event['message'] != null) {
              onStatus(event['message'].toString());
            }
        }
      },
      onError: (Object error) {
        _running = false;
        onError(error);
      },
      onDone: () {
        _running = false;
      },
    );
  }

  Future<void> start() async {
    if (_disposed) throw StateError('خدمة V4 تم التخلص منها');
    if (_running || _starting) return;

    _starting = true;
    try {
      await _listenToEvents();

      onStatus('تهيئة محرك TajweedFormer V4');
      await _methods.invokeMethod<dynamic>('initialize');

      onStatus('بدء جلسة التلاوة عبر V4');
      await _methods.invokeMethod<dynamic>('start');
      _running = true;
    } catch (error) {
      _running = false;
      onError(error);
      rethrow;
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    if (!_running && !_starting) return;
    try {
      await _methods.invokeMethod<dynamic>('stop');
    } catch (error) {
      onError(error);
      rethrow;
    } finally {
      _running = false;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    try {
      await stop();
    } catch (_) {
      // لا نمنع تحرير موارد Flutter إذا كانت جلسة Android قد انتهت مسبقاً.
    }
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
  }
}
