# ADR 0005: Grouped cross-validation with stratified dummy baseline and noise augmentation

## Context
P2 requires a draft evaluation for Track A comparing a dummy baseline and our trained model under group cross-validation, reported as mean with a 95% confidence interval. Our dataset (`malakragaie/car-diagnostics-dataset`, 949 single-label clips across 9 classes) has no vehicle ID, so segments cut from the same recording can leak across random train/test splits.

## AI Prompt
> "Extend `ml/autosense_ml/run.py` and `report.py` to include a dummy baseline alongside `mfcc_logreg` and `yamnet_head` on the exact same 5-fold x 5-seed `StratifiedGroupKFold` splits, report mean +/- 95% CI and paired differences, and improve noise robustness of the exported portable model."

## AI Result & Resulting Diff
The assistant added `dummy_stratified` and `dummy_stratified_state` to `run.py` on the exact 25 grouped splits (610 LTAS pseudo-source groups from 949 clips), computed paired differences (`yamnet_minus_dummy`, `yamnet_minus_baseline`), fixed `np.bool_` JSON serialization in `results["decision"]`, updated `report.py` to render the full comparison table, and trained the portable exported model with 2x colored-noise augmentation (0-20 dB SNR).

Key diff summary (see commit on `main` tagged `p2`):
```diff
~ ml/autosense_ml/run.py            # Added DummyClassifier(strategy="stratified") + state-aware dummy + bool() cast
~ ml/autosense_ml/report.py         # Added Dummy column and YAMNet - dummy paired 95% CI to Markdown report
+ ml/reports/track_a_report.md      # Full 25-split grouped CV results
+ ml/reports/track_a_results.json   # Machine-readable metrics & decision flags
+ ml/reports/confusion_*.png        # Row-normalised confusion matrices
```

## Rejected AI Suggestion
- **Suggestion:** Use `DummyClassifier(strategy="most_frequent")` as the sole baseline and run a standard `StratifiedKFold` (random split) on the portable model to speed up iteration.
- **Reason for rejection:** (1) Random `StratifiedKFold` splits near-duplicate segments of the same recording (51 detected near-duplicates) across train and test, causing data leakage and inflated F1 scores. (2) `most_frequent` predicts a single class (~0.02-0.03 macro-F1), which is artificially weak for 9-class macro-F1; `strategy="stratified"` (and its state-aware counterpart matching S3's recording-state selector) gives an honest chance-level baseline (`0.121 ± 0.012` full, `0.340 ± 0.011` state-aware).

## Decision
- Evaluate `dummy_stratified`, `mfcc_logreg`, and `yamnet_head` (plus `_state` variants) on identical `StratifiedGroupKFold(5)` x 5 seeds = 25 grouped splits, reporting mean +/- 95% t-distribution CI.
- Train the exported on-device model with 2x colored-noise augmentation (raising state-aware portable MFCC macro-F1 to `0.737 ± 0.019`).
- Plan for P3: download ESC-50 for realistic background noise and `unknown` negative training, tune the LTAS grouping threshold, and deploy YAMNet TFLite (`0.829 ± 0.014` state-aware macro-F1, `0.4 pp` noise gap).

## Verification
- `pytest` in `ml/` passes all 9 unit tests (including group-leakage and label-sync checks).
- Full 25-split run completed: `dummy_stratified_state` `0.340 ± 0.011` vs `portable_mfcc_state` `0.737 ± 0.019` vs `yamnet_head_state` `0.829 ± 0.014`; all four P1/P2 target gates passed (`True`).
