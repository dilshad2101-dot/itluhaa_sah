import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

class TilawiInferenceOutput {
  final List<double> values;
  final List<int> shape;

  const TilawiInferenceOutput({required this.values, required this.shape});
}

class TilawiOnnxRunner {
  static const String modelAsset =
      'assets/recitation/tilawi/fastconformer_full_mixed.onnx';

  final OnnxRuntime _runtime = OnnxRuntime();

  OrtSession? _session;
  bool _running = false;
  bool get isInitialized => _session != null;
  bool get isRunning => _running;

  Future<void> initialize() async {
    if (_session != null) return;

    final session = await _runtime.createSessionFromAsset(modelAsset);

    if (!session.inputNames.contains('audio_signal') ||
        !session.inputNames.contains('length')) {
      await session.close();
      throw StateError(
        'واجهة نموذج Tilawi غير متوافقة. '
        'المدخلات الموجودة: ${session.inputNames}',
      );
    }

    if (session.outputNames.isEmpty) {
      await session.close();
      throw StateError('نموذج Tilawi لا يحتوي على مخرجات');
    }

    _session = session;
  }

  Future<TilawiInferenceOutput> run(Float32List audio) async {
    final session = _session;
    if (session == null) {
      throw StateError('يجب تهيئة نموذج Tilawi أولاً');
    }
    if (_running) {
      throw StateError('عملية استدلال أخرى قيد التنفيذ');
    }
    if (audio.isEmpty) {
      throw ArgumentError('المقطع الصوتي فارغ');
    }

    _running = true;

    OrtValue? audioTensor;
    OrtValue? lengthTensor;
    Map<String, OrtValue>? outputs;

    try {
      audioTensor = await OrtValue.fromList(audio, [1, audio.length]);

      lengthTensor = await OrtValue.fromList(
        Int64List.fromList([audio.length]),
        [1],
      );

      outputs = await session.run({
        'audio_signal': audioTensor,
        'length': lengthTensor,
      });

      final outputName = session.outputNames.first;
      final output = outputs[outputName];

      if (output == null) {
        throw StateError('لم يُرجع النموذج المخرج $outputName');
      }

      final raw = await output.asFlattenedList();

      return TilawiInferenceOutput(
        values: raw.map((value) => (value as num).toDouble()).toList(),
        shape: List<int>.from(output.shape),
      );
    } finally {
      if (outputs != null) {
        for (final tensor in outputs.values) {
          await tensor.dispose();
        }
      }
      if (audioTensor != null) await audioTensor.dispose();
      if (lengthTensor != null) await lengthTensor.dispose();
      _running = false;
    }
  }

  Future<void> close() async {
    final session = _session;
    _session = null;
    if (session != null) {
      await session.close();
    }
  }
}
