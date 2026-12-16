import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class HusaryDownloadProgress {
  final int completed;
  final int total;
  final int currentBytes;
  final int expectedBytes;
  final int currentSurah;

  const HusaryDownloadProgress({
    required this.completed,
    required this.total,
    required this.currentBytes,
    required this.expectedBytes,
    required this.currentSurah,
  });

  double get fraction {
    if (total == 0) return 0;
    return (completed + (expectedBytes > 0 ? currentBytes / expectedBytes : 0))
            .clamp(0.0, total.toDouble()) /
        total;
  }
}

class HusaryAudioService {
  HusaryAudioService._();

  static final instance = HusaryAudioService._();

  static const _channel = MethodChannel('com.itluha.sah/husary_storage');
  static const _api = 'https://www.mp3quran.net/api/v3/reciters?language=ar';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(minutes: 15),
      sendTimeout: const Duration(minutes: 2),
    ),
  );

  Future<String?> getFolder() async {
    return _channel.invokeMethod<String>('getFolder');
  }

  Future<String?> pickFolder() async {
    return _channel.invokeMethod<String>('pickFolder');
  }

  Future<File> get _manifest async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/husary_download_state.json');
  }

  Future<Map<String, dynamic>> _readManifest() async {
    final file = await _manifest;
    if (!await file.exists()) return <String, dynamic>{};

    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // A damaged manifest is treated as an empty download state.
    }
    return <String, dynamic>{};
  }

  Future<void> _saveManifest(Set<int> completed) async {
    final file = await _manifest;
    await file.writeAsString(
      jsonEncode({
        'completed': completed.toList()..sort(),
        'updatedAt': DateTime.now().toIso8601String(),
      }),
      flush: true,
    );
  }

  Future<bool> isSetupComplete() async {
    final folder = await getFolder();
    if (folder == null || folder.isEmpty) return false;

    final state = await _readManifest();
    final completed =
        (state['completed'] as List?)
            ?.whereType<num>()
            .map((value) => value.toInt())
            .toSet() ??
        <int>{};

    return List<int>.generate(114, (i) => i + 1).every(completed.contains);
  }

  String _normalize(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ـ', '')
        .trim();
  }

  Future<Map<String, dynamic>> _resolveHusary() async {
    final response = await _dio.get<dynamic>(_api);
    final data = response.data is String
        ? jsonDecode(response.data as String)
        : response.data;

    if (data is! Map || data['reciters'] is! List) {
      throw Exception('استجابة قائمة القراء غير صالحة');
    }

    final reciters = data['reciters'] as List;

    for (final item in reciters) {
      if (item is! Map) continue;

      final reciterName = _normalize('${item['name'] ?? ''}');
      if (!reciterName.contains('محمود') || !reciterName.contains('الحصري')) {
        continue;
      }

      final moshafList = item['moshaf'];
      if (moshafList is! List) continue;

      for (final moshaf in moshafList) {
        if (moshaf is! Map) continue;

        final name = _normalize('${moshaf['name'] ?? ''}');
        final server = '${moshaf['server'] ?? ''}'.trim();

        final hafs = name.contains('حفص');
        final murattal = name.contains('مرتل');

        if (!hafs || !murattal || server.isEmpty) continue;

        final rawSurahs = '${moshaf['surah_list'] ?? ''}';
        final surahs =
            rawSurahs
                .split(',')
                .map((value) => int.tryParse(value.trim()))
                .whereType<int>()
                .where((value) => value >= 1 && value <= 114)
                .toSet()
                .toList()
              ..sort();

        if (surahs.length != 114) {
          throw Exception(
            'وجدنا رواية الحصري حفص المرتّل، لكن تغطية السور ليست 114 سورة',
          );
        }

        return {
          'reciter': '${item['name']}',
          'moshaf': '${moshaf['name']}',
          'server': server.endsWith('/') ? server : '$server/',
          'surahs': surahs,
        };
      }
    }

    throw Exception(
      'لم نعثر في API على الحصري برواية حفص عن عاصم مرتّلاً مع 114 سورة. لم نستخدم رابطاً تخمينياً.',
    );
  }

  Future<void> downloadTestSurah({
    required void Function(HusaryDownloadProgress progress) onProgress,
  }) async {
    final folder = await getFolder();
    if (folder == null || folder.isEmpty) {
      throw Exception('اختر مجلد حفظ الصوت أولاً');
    }

    final source = await _resolveHusary();
    final server = source['server'] as String;
    final surahs = source['surahs'] as List<int>;

    if (!surahs.contains(1)) {
      throw Exception('المصدر لا يحتوي على سورة الفاتحة');
    }

    const fileName = '001-test.mp3';
    const sourceFileName = '001.mp3';

    final tempDirectory = await getTemporaryDirectory();
    final tempPath = '${tempDirectory.path}/husary_$fileName';
    final tempFile = File(tempPath);

    if (await tempFile.exists()) {
      await tempFile.delete();
    }

    onProgress(
      const HusaryDownloadProgress(
        completed: 0,
        total: 1,
        currentBytes: 0,
        expectedBytes: 0,
        currentSurah: 1,
      ),
    );

    try {
      await _dio.download(
        '$server$sourceFileName',
        tempPath,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          onProgress(
            HusaryDownloadProgress(
              completed: 0,
              total: 1,
              currentBytes: received,
              expectedBytes: total,
              currentSurah: 1,
            ),
          );
        },
      );

      if (!await tempFile.exists() || await tempFile.length() == 0) {
        throw Exception('ملف سورة الفاتحة فارغ أو لم يكتمل تنزيله');
      }

      final savedUri = await _channel.invokeMethod<String>('copyFile', {
        'name': fileName,
        'sourcePath': tempPath,
      });

      if (savedUri == null || savedUri.isEmpty) {
        throw Exception('تعذر حفظ ملف الاختبار في المجلد المختار');
      }

      onProgress(
        const HusaryDownloadProgress(
          completed: 1,
          total: 1,
          currentBytes: 0,
          expectedBytes: 0,
          currentSurah: 1,
        ),
      );
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  Future<void> downloadAll({
    required void Function(HusaryDownloadProgress progress) onProgress,
  }) async {
    final folder = await getFolder();
    if (folder == null || folder.isEmpty) {
      throw Exception('اختر مجلد حفظ الصوت أولاً');
    }

    final source = await _resolveHusary();
    final server = source['server'] as String;
    final surahs = source['surahs'] as List<int>;

    final state = await _readManifest();
    final completed =
        (state['completed'] as List?)
            ?.whereType<num>()
            .map((value) => value.toInt())
            .toSet() ??
        <int>{};

    final tempDirectory = await getTemporaryDirectory();

    for (final surah in surahs) {
      if (completed.contains(surah)) continue;

      final number = surah.toString().padLeft(3, '0');
      final fileName = '$number.mp3';
      final tempPath = '${tempDirectory.path}/husary_$fileName';
      final tempFile = File(tempPath);

      if (await tempFile.exists()) {
        await tempFile.delete();
      }

      onProgress(
        HusaryDownloadProgress(
          completed: completed.length,
          total: surahs.length,
          currentBytes: 0,
          expectedBytes: 0,
          currentSurah: surah,
        ),
      );

      try {
        await _dio.download(
          '$server$fileName',
          tempPath,
          deleteOnError: true,
          onReceiveProgress: (received, total) {
            onProgress(
              HusaryDownloadProgress(
                completed: completed.length,
                total: surahs.length,
                currentBytes: received,
                expectedBytes: total,
                currentSurah: surah,
              ),
            );
          },
        );

        if (!await tempFile.exists() || await tempFile.length() == 0) {
          throw Exception('ملف السورة $surah فارغ أو لم يكتمل تنزيله');
        }

        final savedUri = await _channel.invokeMethod<String>('copyFile', {
          'name': fileName,
          'sourcePath': tempPath,
        });

        if (savedUri == null || savedUri.isEmpty) {
          throw Exception('تعذر حفظ السورة $surah في المجلد المختار');
        }

        completed.add(surah);
        await _saveManifest(completed);
        await tempFile.delete();

        onProgress(
          HusaryDownloadProgress(
            completed: completed.length,
            total: surahs.length,
            currentBytes: 0,
            expectedBytes: 0,
            currentSurah: surah,
          ),
        );
      } catch (_) {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
        rethrow;
      }
    }
  }
}
