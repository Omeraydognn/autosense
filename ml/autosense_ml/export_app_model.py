"""Export a portable on-device Track A audio classifier for the Flutter app.

Usage:
    python -m autosense_ml.export_app_model

Outputs:
    app/assets/models/track_a_mfcc_v1.json

The feature extractor uses an explicit, self-contained STFT -> 64-band HTK
triangular Mel filterbank -> log energy -> orthonormal DCT-II (40 MFCCs) ->
delta (linear regression width=9) -> mean/std (160-d) pipeline that is
mirrored 1:1 in Dart (`app/lib/features/diagnosis/data/mfcc_extractor.dart`).
"""

from __future__ import annotations

import json
import math
from pathlib import Path

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

from . import data
from .audio import SR, load, mix_at_snr
from .evaluation import SEEDS, mean_ci, run_protocol
from .grouping import group_by_source, ltas
from .labels import LABELS, classes_for_state
from .noise import NoiseBank

N_FFT = 1024
HOP_LENGTH = 320
N_MELS = 64
N_MFCC = 40
DELTA_WIDTH = 9
FMIN = 0.0
FMAX = SR / 2.0


def _hz_to_mel(hz: float) -> float:
    return 2595.0 * math.log10(1.0 + hz / 700.0)


def _mel_to_hz(mel: float) -> float:
    return 700.0 * (10.0 ** (mel / 2595.0) - 1.0)


def build_mel_filterbank(
    sr: int = SR,
    n_fft: int = N_FFT,
    n_mels: int = N_MELS,
    fmin: float = FMIN,
    fmax: float = FMAX,
) -> np.ndarray:
    """Standard HTK triangular Mel filterbank, shape (n_mels, n_fft // 2 + 1)."""
    n_bins = n_fft // 2 + 1
    mel_min = _hz_to_mel(fmin)
    mel_max = _hz_to_mel(fmax)
    mel_pts = np.linspace(mel_min, mel_max, n_mels + 2)
    hz_pts = np.array([_mel_to_hz(m) for m in mel_pts], dtype=np.float64)
    bin_freqs = np.linspace(0.0, sr / 2.0, n_bins, dtype=np.float64)

    fb = np.zeros((n_mels, n_bins), dtype=np.float64)
    for m in range(n_mels):
        left, center, right = hz_pts[m], hz_pts[m + 1], hz_pts[m + 2]
        if center > left:
            up = (bin_freqs - left) / (center - left)
            fb[m] = np.where((bin_freqs >= left) & (bin_freqs <= center), up, fb[m])
        if right > center:
            down = (right - bin_freqs) / (right - center)
            fb[m] = np.where((bin_freqs > center) & (bin_freqs <= right), down, fb[m])
    return fb


def build_dct_matrix(n_mfcc: int = N_MFCC, n_mels: int = N_MELS) -> np.ndarray:
    """Orthonormal DCT-II matrix, shape (n_mfcc, n_mels)."""
    n = np.arange(n_mels, dtype=np.float64)[None, :]
    k = np.arange(n_mfcc, dtype=np.float64)[:, None]
    mat = np.cos(math.pi * k * (2.0 * n + 1.0) / (2.0 * n_mels))
    mat[0, :] *= math.sqrt(1.0 / n_mels)
    mat[1:, :] *= math.sqrt(2.0 / n_mels)
    return mat


_HANN = 0.5 - 0.5 * np.cos(2.0 * math.pi * np.arange(N_FFT, dtype=np.float64) / N_FFT)
_MEL_FB = build_mel_filterbank()
_DCT = build_dct_matrix()


def portable_mfcc_stats(y: np.ndarray) -> np.ndarray:
    """160-d feature vector matching Dart `MfccExtractor.extract`."""
    sig = np.asarray(y, dtype=np.float64)
    if len(sig) < N_FFT:
        sig = np.pad(sig, (0, N_FFT - len(sig)))
    n_frames = 1 + (len(sig) - N_FFT) // HOP_LENGTH
    frames = np.lib.stride_tricks.as_strided(
        sig,
        shape=(n_frames, N_FFT),
        strides=(sig.strides[0] * HOP_LENGTH, sig.strides[0]),
    )
    windowed = frames * _HANN[None, :]
    spec = np.fft.rfft(windowed, n=N_FFT, axis=1)
    power = (spec.real ** 2 + spec.imag ** 2)  # (n_frames, 513)
    mel_e = power @ _MEL_FB.T  # (n_frames, 64)
    log_mel = np.log(mel_e + 1e-10)
    mfcc = log_mel @ _DCT.T  # (n_frames, 40)

    # First-order delta via linear regression over half-width N (edge-padded)
    half = (DELTA_WIDTH - 1) // 2 if n_frames >= DELTA_WIDTH else 1
    denom = 2.0 * sum(n * n for n in range(1, half + 1))
    padded = np.pad(mfcc, ((half, half), (0, 0)), mode="edge")
    delta = np.zeros_like(mfcc)
    for n in range(1, half + 1):
        delta += n * (padded[half + n : half + n + n_frames] - padded[half - n : half - n + n_frames])
    delta /= denom

    feats = np.concatenate([mfcc, delta], axis=1)  # (n_frames, 80)
    mean = feats.mean(axis=0)
    std = feats.std(axis=0)  # ddof=0, matches Dart
    return np.concatenate([mean, std]).astype(np.float32)


def main() -> None:
    repo_root = Path(__file__).resolve().parents[2]
    out_path = repo_root / "app" / "assets" / "models" / "track_a_mfcc_v1.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)

    df = data.build_index()
    y = df.label.to_numpy()
    states = df.state.to_numpy()
    audio = [load(p) for p in df.path]
    profiles = np.stack([ltas(a) for a in audio])
    groups, _ = group_by_source(profiles, y, 0.02)

    X_clean = np.stack([portable_mfcc_stats(a) for a in audio])

    # Build 2x noise-augmented copies for robust deployment training
    bank = NoiseBank()
    rng = np.random.default_rng(42)
    aug_X = []
    for _ in range(2):
        clips = [mix_at_snr(a, bank.sample(rng, "train"), rng.uniform(0.0, 20.0), rng) for a in audio]
        aug_X.append(np.stack([portable_mfcc_stats(c) for c in clips]))

    # Verify grouped CV performance of portable MFCC + noise aug
    labels = list(LABELS)

    def fit_predict(tr, ytr, te, _seed, state_aware: bool):
        Xtr = np.vstack([X_clean[tr], aug_X[0][tr], aug_X[1][tr]])
        Ytr = np.concatenate([ytr, ytr, ytr])
        pipe = make_pipeline(StandardScaler(), LogisticRegression(C=1.0, max_iter=3000))
        pipe.fit(Xtr, Ytr)
        if state_aware:
            proba = pipe.predict_proba(X_clean[te])
            out = []
            for p, s in zip(proba, states[te]):
                allowed = np.isin(pipe.classes_, classes_for_state(s))
                out.append(pipe.classes_[np.argmax(np.where(allowed, p, -1))])
            return np.array(out)
        return pipe.predict(X_clean[te])

    res_full = run_protocol("portable_mfcc", y, groups, labels, lambda tr, ytr, te, s: fit_predict(tr, ytr, te, s, False), seeds=SEEDS)
    res_state = run_protocol("portable_mfcc_state", y, groups, labels, lambda tr, ytr, te, s: fit_predict(tr, ytr, te, s, True), seeds=SEEDS)
    print(f"portable_mfcc       macro-F1 {mean_ci(res_full.macro_f1)}")
    print(f"portable_mfcc_state macro-F1 {mean_ci(res_state.macro_f1)}")

    # Train final model on all 949 clips + 2x noise-augmented copies
    X_all = np.vstack([X_clean, aug_X[0], aug_X[1]])
    y_all = np.concatenate([y, y, y])
    scaler = StandardScaler().fit(X_all)
    clf = LogisticRegression(C=1.0, max_iter=3000).fit(scaler.transform(X_all), y_all)

    # Reorder classes to match LABELS order exactly
    order = [list(clf.classes_).index(lab) for lab in labels]
    coef = clf.coef_[order]
    intercept = clf.intercept_[order]

    # Deterministic synthetic verification clip (1 second at 16 kHz)
    t = np.arange(SR, dtype=np.float64) / SR
    test_sig = (0.4 * np.sin(2 * math.pi * 200 * t) + 0.3 * np.sin(2 * math.pi * 600 * t) + 0.2 * np.sin(2 * math.pi * 1400 * t)).astype(np.float32)
    test_feat = portable_mfcc_stats(test_sig)
    z = (test_feat - scaler.mean_) / scaler.scale_
    logits = coef @ z + intercept
    logits = logits - logits.max()
    probs = np.exp(logits) / np.exp(logits).sum()

    payload = {
        "model_id": "track_a_mfcc_v1",
        "description": "On-device Track A engine-sound classifier (portable 40-MFCC + delta -> StandardScaler -> LogisticRegression, trained on 949 clips + 2x noise aug).",
        "sample_rate": SR,
        "n_fft": N_FFT,
        "hop_length": HOP_LENGTH,
        "n_mels": N_MELS,
        "n_mfcc": N_MFCC,
        "delta_width": DELTA_WIDTH,
        "cv_macro_f1_full": mean_ci(res_full.macro_f1).to_dict(),
        "cv_macro_f1_state": mean_ci(res_state.macro_f1).to_dict(),
        "labels": labels,
        "scaler_mean": [round(float(v), 6) for v in scaler.mean_],
        "scaler_scale": [round(float(v), 6) for v in scaler.scale_],
        "coef": [[round(float(v), 6) for v in row] for row in coef],
        "intercept": [round(float(v), 6) for v in intercept],
        "verification": {
            "first5_features": [round(float(v), 5) for v in test_feat[:5]],
            "probabilities": [round(float(v), 6) for v in probs],
        },
    }
    out_path.write_text(json.dumps(payload, indent=2))
    print(f"Exported {out_path} ({out_path.stat().st_size / 1024:.1f} KB)")


if __name__ == "__main__":
    main()
