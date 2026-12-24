# Track A — evaluation report

Clips: **949** (9 classes; idle state/combined (synthetic multi-fault mixes) excluded).  
Pseudo source groups: **610** (LTAS cosine threshold 0.02, largest 51, near-duplicates 51).  
Protocol: StratifiedGroupKFold(5) by pseudo source recording, seeds [0, 1, 2, 3, 4] → 25 scores, 95% t-distribution CI. Noise: colored, test at 5.0 dB SNR.

## Macro-F1 (mean ± 95% CI)

| Model | Clean | Noisy (5 dB) | Gap (pp) |
|---|---|---|---|
| `dummy_stratified` | 0.121 ± 0.012 | 0.121 ± 0.012 | 0.0 ± 0.0 |
| `dummy_stratified_state` | 0.340 ± 0.011 | 0.340 ± 0.011 | 0.0 ± 0.0 |
| `mfcc_logreg` | 0.515 ± 0.020 | 0.450 ± 0.020 | 6.5 ± 1.4 |
| `mfcc_logreg_state` | 0.718 ± 0.020 | 0.657 ± 0.021 | 6.1 ± 1.4 |
| `yamnet_head` | 0.711 ± 0.018 | 0.691 ± 0.016 | 2.0 ± 1.3 |
| `yamnet_head_state` | 0.829 ± 0.014 | 0.825 ± 0.012 | 0.4 ± 0.9 |

Paired difference YAMNet − MFCC baseline (same 25 splits): **0.196 ± 0.026** (95% CI [0.170, 0.221]).
Paired difference YAMNet − dummy baseline (same 25 splits): **0.590 ± 0.021** (95% CI [0.569, 0.610]).

`_state` rows restrict predictions to the classes of the recording state the user selected in the app (S3), which is how the model is used in production.

## Per-class F1 (mean ± 95% CI)

| Class | Dummy | MFCC Baseline | YAMNet head |
|---|---|---|---|
| normal_idle | 0.302 ± 0.009 | 0.734 ± 0.030 | 0.856 ± 0.022 |
| low_oil | 0.138 ± 0.025 | 0.508 ± 0.033 | 0.746 ± 0.035 |
| power_steering | 0.103 ± 0.010 | 0.532 ± 0.029 | 0.746 ± 0.026 |
| serpentine_belt | 0.130 ± 0.038 | 0.670 ± 0.031 | 0.822 ± 0.023 |
| normal_startup | 0.059 ± 0.023 | 0.260 ± 0.062 | 0.472 ± 0.058 |
| bad_ignition | 0.058 ± 0.029 | 0.454 ± 0.059 | 0.788 ± 0.044 |
| dead_battery | 0.091 ± 0.024 | 0.542 ± 0.046 | 0.611 ± 0.053 |
| normal_brakes | 0.083 ± 0.045 | 0.401 ± 0.053 | 0.650 ± 0.044 |
| worn_brakes | 0.126 ± 0.021 | 0.536 ± 0.056 | 0.708 ± 0.043 |

## Decision (P1 targets)

- p1_target_macro_f1: **0.7**
- yamnet_meets_target: **True**
- yamnet_above_baseline_ci: **True**
- paired_difference_positive: **True**
- noise_gap_within_10pp: **True**

![YAMNet confusion](confusion_yamnet_head.png)

