import 'package:flutter/services.dart';

class QuranLabRecitationService {
  QuranLabRecitationService._();

  static final QuranLabRecitationService instance =
      QuranLabRecitationService._();

  static const MethodChannel _methods =
      MethodChannel('com.itluha.sah/quranlab');

  static const EventChannel _eventChannel =
      EventChannel('com.itluha.sah/quranlab/events');

  static Map<String, dynamic> _decodeEvent(dynamic event) {
    if (event is! Map) {
      throw const FormatException(
        'Invalid QuranLab event: expected a Map.',
      );
    }

    final result = <String, dynamic>{};

    event.forEach((key, value) {
      if (key is String) {
        result[key] = value;
      }
    });

    return result;
  }

  Stream<Map<String, dynamic>> get events {
    return _eventChannel
        .receiveBroadcastStream()
        .map(_decodeEvent);
  }

  Future<Map<String, dynamic>> initialize() async {
    final result =
        await _methods.invokeMapMethod<String, dynamic>('initialize');
    return result ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> start() async {
    final result =
        await _methods.invokeMapMethod<String, dynamic>('start');
    return result ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> stop() async {
    final result =
        await _methods.invokeMapMethod<String, dynamic>('stop');
    return result ?? <String, dynamic>{};
  }

  Future<String> diagnose() async {
    return await _methods.invokeMethod<String>('diagnose') ?? '{}';
  }
}
