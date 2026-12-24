# ADR 0004: On-device Track A audio inference in pure Dart (`track_a_mfcc_v1.json`)

## Context
For P2, Track A (engine-sound classification) must run live inside the Flutter app rather than only in a notebook. The repository's GitHub Actions CI runs `flutter analyze` and `flutter test` on headless `ubuntu-latest`, and developers test across Android, Windows, and web. We needed a real, trained Track A inference engine inside `DiagnosisService` that works reliably on Android release builds and passes all automated tests without native FFI breakage.

## AI Prompt
> "How should we export and integrate our trained Track A engine-sound classifier from `ml/autosense_ml/` into the Flutter app's `DiagnosisService` so that real on-device inference replaces `MockDiagnosisService._audioFor`, works in a signed Android release APK, and stays green in GitHub Actions `flutter test`?"

## AI Result & Resulting Diff
The assistant proposed exporting a portable 40-MFCC + delta (160-d) feature extractor and trained `StandardScaler + LogisticRegression` model (`ml/autosense_ml/export_app_model.py` -> `app/assets/models/track_a_mfcc_v1.json`, 30.5 KB) with an identical pure-Dart DSP + softmax implementation (`MfccExtractor` and `OnDeviceAudioClassifier`), wired into `MockDiagnosisService` via `audioClassifierProvider`, plus a cross-language parity test (`app/test/audio_classifier_test.dart`).

Key diff summary (see commit on `main` tagged `p2`):
```diff
+ ml/autosense_ml/export_app_model.py              # Trains on 949 clips + 2x noise aug, exports JSON + parity fixture
+ app/assets/models/track_a_mfcc_v1.json           # 30.5 KB trained weights (CV state-aware macro-F1: 0.737 +/- 0.019)
+ app/lib/features/diagnosis/data/mfcc_extractor.dart
+ app/lib/features/diagnosis/data/audio_classifier.dart
~ app/lib/features/diagnosis/data/diagnosis_service.dart  # Replaces random _audioFor() with OnDeviceAudioClassifier.classify()
~ app/lib/features/diagnosis/presentation/report_screen.dart # Labels output honestly as "Track A (MFCC) · cihaz üzerinde"
+ app/test/audio_classifier_test.dart              # Verifies Python <-> Dart parity (< 1e-3) and end-to-end diagnosis
```

## Rejected AI Suggestion
- **Suggestion:** Ship the TFHub `yamnet/1` waveform model via `tflite_flutter` with TensorFlow Select Ops (`SELECT_TF_OPS` Flex delegate) directly in P2.
- **Reason for rejection:** TFHub's raw-waveform YAMNet graph relies on `tf.signal.stft`, which pulls in the Flex delegate (~20-25 MB APK bloat) and requires platform-specific native `.so`/`.dll` libraries that fail to load during headless Linux `flutter test` in CI and on web/desktop builds. Shipping the 30.5 KB pure-Dart MFCC + LogisticRegression model (`0.737 ± 0.019` state-aware macro-F1) guarantees zero-dependency on-device execution everywhere for P2, while quantized spectrogram-input YAMNet TFLite (`0.829 ± 0.014` macro-F1) is planned as the P3 upgrade.

## Decision
- Export the trained Track A MFCC + StandardScaler + LogisticRegression weights to `app/assets/models/track_a_mfcc_v1.json`.
- Run 16 kHz STFT -> 64-band HTK Mel -> 40 MFCC + delta -> StandardScaler -> state-masked softmax entirely on-device in Dart (`OnDeviceAudioClassifier`).
- Defer YAMNet TFLite deployment to P3 once a builtin-ops-only quantized spectrogram model is packaged.

## Verification
- `flutter test` passes all 50 tests, including `audio_classifier_test.dart` which confirms Python <-> Dart numerical parity within `1e-3` across both MFCC features and all 9 class probabilities.
- Verified end-to-end on real dataset clips inside S4 (`ReportScreen`), producing real per-class confidence bars and urgency mapping.
