import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class RecitationError {
  const RecitationError({
    required this.id,
    required this.wrongText,
    required this.correctText,
    required this.surahNumber,
    required this.surahName,
    required this.ayahNumber,
    required this.wordNumber,
    required this.pageNumber,
    required this.createdAt,
    this.userAudioPath,
    this.husaryAudioPath,
    this.reviewed = false,
  });

  final String id;
  final String wrongText;
  final String correctText;
  final int surahNumber;
  final String surahName;
  final int ayahNumber;
  final int wordNumber;
  final int pageNumber;
  final DateTime createdAt;
  final String? userAudioPath;
  final String? husaryAudioPath;
  final bool reviewed;

  factory RecitationError.fromJson(Map<String, dynamic> json) {
    return RecitationError(
      id: json['id'] as String,
      wrongText: json['wrongText'] as String,
      correctText: json['correctText'] as String,
      surahNumber: json['surahNumber'] as int,
      surahName: json['surahName'] as String,
      ayahNumber: json['ayahNumber'] as int,
      wordNumber: json['wordNumber'] as int,
      pageNumber: json['pageNumber'] as int,
      createdAt: DateTime.parse(json['createdAt'] as String),
      userAudioPath: json['userAudioPath'] as String?,
      husaryAudioPath: json['husaryAudioPath'] as String?,
      reviewed: json['reviewed'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'wrongText': wrongText,
    'correctText': correctText,
    'surahNumber': surahNumber,
    'surahName': surahName,
    'ayahNumber': ayahNumber,
    'wordNumber': wordNumber,
    'pageNumber': pageNumber,
    'createdAt': createdAt.toIso8601String(),
    'userAudioPath': userAudioPath,
    'husaryAudioPath': husaryAudioPath,
    'reviewed': reviewed,
  };

  RecitationError copyWith({bool? reviewed}) {
    return RecitationError(
      id: id,
      wrongText: wrongText,
      correctText: correctText,
      surahNumber: surahNumber,
      surahName: surahName,
      ayahNumber: ayahNumber,
      wordNumber: wordNumber,
      pageNumber: pageNumber,
      createdAt: createdAt,
      userAudioPath: userAudioPath,
      husaryAudioPath: husaryAudioPath,
      reviewed: reviewed ?? this.reviewed,
    );
  }
}

class RecitationErrorStore {
  RecitationErrorStore._();

  static final RecitationErrorStore instance = RecitationErrorStore._();

  Future<File> _getFile() async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/recitation_errors.json');
  }

  Future<void> _recoverBackup(File file) async {
    final backup = File('${file.path}.bak');
    if (!await backup.exists()) return;

    if (!await file.exists()) {
      // استعادة آخر نسخة سليمة إذا انقطع التطبيق بعد نقل الأصل.
      await backup.rename(file.path);
      return;
    }

    // وجود الأصل يعني أن تثبيت الملف الجديد اكتمل؛ هذه نسخة احتياطية قديمة.
    await backup.delete();
  }

  Future<List<RecitationError>> loadAll() async {
    final file = await _getFile();
    await _recoverBackup(file);
    if (!await file.exists()) return [];

      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        throw const FormatException(
          'ملف سجل أخطاء التلاوة موجود لكنه فارغ؛ أُوقف التحميل لمنع الكتابة فوق بيانات محتملة.',
        );
      }

      final decoded = jsonDecode(content);
      if (decoded is! List) {
        throw const FormatException(
          'تنسيق ملف سجل أخطاء التلاوة غير صالح؛ لم يتم تحميل سجل فارغ.',
        );
      }

      final errors = decoded.map((item) {
        if (item is! Map) {
          throw const FormatException(
            'يوجد سجل غير صالح داخل ملف أخطاء التلاوة.',
          );
        }
        return RecitationError.fromJson(Map<String, dynamic>.from(item));
      }).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return errors;
  }

  Future<void> saveAll(List<RecitationError> errors) async {
    final file = await _getFile();
    final temporary = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');

    await _recoverBackup(file);

    // نكتب ونغلق الملف المؤقت أولاً، ولا نمس الملف الحالي في هذه المرحلة.
    await temporary.writeAsString(
      jsonEncode(errors.map((error) => error.toJson()).toList()),
      flush: true,
    );

    var originalMoved = false;
    try {
      if (await file.exists()) {
        await file.rename(backup.path);
        originalMoved = true;
      }

      // Dart File.rename لا يقدم ضماناً ذرياً لاستبدال ملف موجود.
      await temporary.rename(file.path);

      if (originalMoved && await backup.exists()) {
        await backup.delete();
      }
    } catch (error) {
      // إذا فشل تثبيت الجديد، أعد الأصل من النسخة الاحتياطية.
      if (originalMoved && await backup.exists()) {
        if (await file.exists()) {
          await file.delete();
        }
        await backup.rename(file.path);
      }
      rethrow;
    }
  }

  Future<void> add(RecitationError error) async {
    final errors = await loadAll();
    errors.removeWhere((item) => item.id == error.id);
    errors.insert(0, error);
    await saveAll(errors);
  }

  Future<void> markReviewed(String id, bool reviewed) async {
    final errors = await loadAll();
    final index = errors.indexWhere((item) => item.id == id);
    if (index < 0) return;

    errors[index] = errors[index].copyWith(reviewed: reviewed);
    await saveAll(errors);
  }

  Future<void> delete(String id) async {
    final errors = await loadAll();
    errors.removeWhere((item) => item.id == id);
    await saveAll(errors);
  }

  Future<int> count() async => (await loadAll()).length;
}
