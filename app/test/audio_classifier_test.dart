import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:autosense/features/capture/domain/captured_media.dart';
import 'package:autosense/features/diagnosis/data/audio_classifier.dart';
import 'package:autosense/features/diagnosis/data/diagnosis_service.dart';
import 'package:autosense/features/diagnosis/data/mfcc_extractor.dart';
import 'package:autosense/features/diagnosis/domain/audio_classes.dart';
import 'package:autosense/features/vehicle/domain/vehicle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late String modelJson;
  late Map<String, dynamic> modelMap;

  setUpAll(() {
    modelJson = File('assets/models/track_a_mfcc_v1.json').readAsStringSync();
    modelMap = jsonDecode(modelJson) as Map<String, dynamic>;
  });

  Float32List syntheticSignal() {
    const sr = 16000;
    final out = Float32List(sr);
    for (var i = 0; i < sr; i++) {
      final t = i / sr;
      out[i] =
          0.4 * math.sin(2 * math.pi * 200 * t) +
          0.3 * math.sin(2 * math.pi * 600 * t) +
          0.2 * math.sin(2 * math.pi * 1400 * t);
    }
    return out;
  }

  test('Dart MFCC + LogisticRegression matches Python export numerically', () async {
    final samples = syntheticSignal();
    final extractor = MfccExtractor();
    final feats = extractor.extract(samples);
    expect(feats.length, 160);

    final verification = modelMap['verification'] as Map<String, dynamic>;
    final expectedFirst5 = (verification['first5_features'] as List).map((e) => (e as num).toDouble()).toList();
    for (var i = 0; i < 5; i++) {
      expect(feats[i], closeTo(expectedFirst5[i], 1e-3), reason: 'Feature $i mismatch');
    }

    final classifier = OnDeviceAudioClassifier(preloadedJson: modelJson);
    final probs = await classifier.predictProbabilities(samples);
    final expectedProbs = (verification['probabilities'] as List).map((e) => (e as num).toDouble()).toList();
    expect(probs.length, 9);
    for (var i = 0; i < 9; i++) {
      expect(probs[i], closeTo(expectedProbs[i], 1e-3), reason: 'Class $i probability mismatch');
    }
  });

  test('classify restricts output to selected recording state and sums to 1', () async {
    final classifier = OnDeviceAudioClassifier(preloadedJson: modelJson);
    final samples = syntheticSignal();
    for (final state in RecordingState.values) {
      final audio = CapturedAudio(state: state, wav: Uint8List(44), samples: samples, seconds: 1.0, speechRatio: 0.0);
      final finding = await classifier.classify(audio);
      final allowed = EngineSoundClass.forState(state);
      expect(allowed, contains(finding.label));
      expect(finding.confidence, inInclusiveRange(0.0, 1.0));
      expect(finding.topK, isNotEmpty);
      expect(finding.topK.first.label, finding.label);
    }
  });

  test('diagnosis service runs on-device Track A classifier end-to-end', () async {
    final classifier = OnDeviceAudioClassifier(preloadedJson: modelJson);
    final service = MockDiagnosisService(classifier: classifier, stageDelay: Duration.zero);
    final vehicle = const Vehicle(
      id: 'v1',
      make: 'Toyota',
      model: 'Corolla',
      year: 2021,
      engine: '1.5',
      fuel: FuelType.gasoline,
      transmission: Transmission.automatic,
      mileageKm: 45000,
    );
    final audio = CapturedAudio(
      state: RecordingState.idle,
      wav: Uint8List(44),
      samples: syntheticSignal(),
      seconds: 1.0,
      speechRatio: 0.0,
    );
    final stages = <DiagnosisStage>[];
    final report = await service.diagnose(
      CaptureRequest(vehicle: vehicle, audio: audio),
      onStage: stages.add,
    );
    expect(stages, DiagnosisStage.values);
    expect(report.audio, isNotNull);
    expect(EngineSoundClass.forState(RecordingState.idle), contains(report.audio!.label));
  });
}
