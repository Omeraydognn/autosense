import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../capture/domain/captured_media.dart';
import '../domain/audio_classes.dart';
import '../domain/report.dart';
import 'mfcc_extractor.dart';

/// On-device Track A audio classifier interface.
abstract interface class AudioClassifier {
  Future<AudioFinding> classify(CapturedAudio audio);
}

/// Real on-device Track A classifier running in pure Dart.
///
/// Loads the trained StandardScaler + LogisticRegression weights exported by
/// `ml/autosense_ml/export_app_model.py` (`assets/models/track_a_mfcc_v1.json`)
/// and classifies 16 kHz mono engine audio on-device with state-aware masking.
class OnDeviceAudioClassifier implements AudioClassifier {
  OnDeviceAudioClassifier({this.assetPath = 'assets/models/track_a_mfcc_v1.json', this.preloadedJson});

  final String assetPath;
  final String? preloadedJson;

  _LinearModel? _model;
  MfccExtractor? _extractor;

  Future<_LinearModel> _load() async {
    if (_model != null) return _model!;
    final raw = preloadedJson ?? await rootBundle.loadString(assetPath);
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final model = _LinearModel.fromJson(map);
    _extractor = MfccExtractor(
      sampleRate: model.sampleRate,
      nFft: model.nFft,
      hopLength: model.hopLength,
      nMels: model.nMels,
      nMfcc: model.nMfcc,
      deltaWidth: model.deltaWidth,
    );
    _model = model;
    return model;
  }

  /// Returns full 9-class softmax probabilities for [samples] (used in tests
  /// to verify numerical parity with Python training).
  Future<List<double>> predictProbabilities(Float32List samples) async {
    final model = await _load();
    final features = _extractor!.extract(samples);
    return model.predictProba(features);
  }

  @override
  Future<AudioFinding> classify(CapturedAudio audio) async {
    final model = await _load();
    final features = _extractor!.extract(audio.samples);
    final allProbs = model.predictProba(features);

    // State-aware masking: restrict to the recording state chosen on S3,
    // matching `yamnet_head_state` / `mfcc_logreg_state` evaluation protocol.
    final eligible = EngineSoundClass.forState(audio.state);
    var sum = 0.0;
    final stateScores = <ClassScore>[];
    for (final cls in eligible) {
      final idx = model.labels.indexOf(cls.id);
      final p = idx >= 0 ? allProbs[idx] : 0.0;
      sum += p;
      stateScores.add(ClassScore(cls, p));
    }

    final normalized =
        stateScores.map((s) => ClassScore(s.label, sum > 0 ? s.score / sum : 1.0 / stateScores.length)).toList()
          ..sort((a, b) => b.score.compareTo(a.score));

    final best = normalized.first;
    return AudioFinding(
      state: audio.state,
      label: best.label,
      confidence: best.score,
      topK: normalized.take(3).toList(),
    );
  }
}

class _LinearModel {
  const _LinearModel({
    required this.sampleRate,
    required this.nFft,
    required this.hopLength,
    required this.nMels,
    required this.nMfcc,
    required this.deltaWidth,
    required this.labels,
    required this.scalerMean,
    required this.scalerScale,
    required this.coef,
    required this.intercept,
  });

  final int sampleRate;
  final int nFft;
  final int hopLength;
  final int nMels;
  final int nMfcc;
  final int deltaWidth;
  final List<String> labels;
  final List<double> scalerMean;
  final List<double> scalerScale;
  final List<List<double>> coef;
  final List<double> intercept;

  factory _LinearModel.fromJson(Map<String, dynamic> j) => _LinearModel(
    sampleRate: j['sample_rate'] as int,
    nFft: j['n_fft'] as int,
    hopLength: j['hop_length'] as int,
    nMels: j['n_mels'] as int,
    nMfcc: j['n_mfcc'] as int,
    deltaWidth: j['delta_width'] as int,
    labels: (j['labels'] as List).cast<String>(),
    scalerMean: (j['scaler_mean'] as List).map((e) => (e as num).toDouble()).toList(),
    scalerScale: (j['scaler_scale'] as List).map((e) => (e as num).toDouble()).toList(),
    coef: (j['coef'] as List).map((row) => (row as List).map((e) => (e as num).toDouble()).toList()).toList(),
    intercept: (j['intercept'] as List).map((e) => (e as num).toDouble()).toList(),
  );

  List<double> predictProba(Float64List features) {
    final dim = features.length;
    final z = Float64List(dim);
    for (var i = 0; i < dim; i++) {
      final s = scalerScale[i];
      z[i] = s == 0 ? 0.0 : (features[i] - scalerMean[i]) / s;
    }

    final nClasses = labels.length;
    final logits = Float64List(nClasses);
    var maxLogit = double.negativeInfinity;
    for (var c = 0; c < nClasses; c++) {
      final w = coef[c];
      var acc = intercept[c];
      for (var i = 0; i < dim; i++) {
        acc += w[i] * z[i];
      }
      logits[c] = acc;
      if (acc > maxLogit) maxLogit = acc;
    }

    var expSum = 0.0;
    final probs = List<double>.filled(nClasses, 0.0);
    for (var c = 0; c < nClasses; c++) {
      final e = math.exp(logits[c] - maxLogit);
      probs[c] = e;
      expSum += e;
    }
    for (var c = 0; c < nClasses; c++) {
      probs[c] /= expSum;
    }
    return probs;
  }
}
