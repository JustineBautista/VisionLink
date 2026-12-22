"""Export the Collated FSL alphabet landmarks for the app and the glasses.

NOTE: superseded by train_fsl_model.py (a neural network, ~99% vs ~96% on
held-out photos with live wobble). Running this script replaces the network
with the older nearest-neighbour model; the app still reads either.

Reads the landmark cache made by the Capstone project's collated_alphabet.py
(dataset/collated_alphabet_landmarks.npz: one MediaPipe hand per photo,
already wrist-centred, left hands mirrored, scaled so the farthest joint is 1)
and writes a compact nearest-neighbour model:

    app/assets/fsl_alphabet.json   (used by the phone)
    pi/fsl_alphabet.json           (used by sign_reader.py on the glasses)

Each sample = 63 joint coordinates + 20 hand-shape measurements (the same
geometric features as landmark_extractor.add_geometric_features), with the
measurements weighted so they count as much as the coordinates.

Usage:
    python export_fsl_dataset.py <path to collated_alphabet_landmarks.npz> [--per-letter 160] [--eval]
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np

TIPS = (4, 8, 12, 16, 20)
BASES = (1, 5, 9, 13, 17)
GEO_WEIGHT = 1.5
K = 7
MIN_CONFIDENCE = 0.6
MIN_MARGIN = 0.1

HERE = Path(__file__).resolve().parent
APP_ASSET = HERE.parent / "assets" / "fsl_alphabet.json"
PI_COPY = HERE.parent.parent / "pi" / "fsl_alphabet.json"


def features(canonical63: np.ndarray) -> np.ndarray:
    """(N, 63) canonical joints -> (N, 83) model features."""
    pts = canonical63.reshape(-1, 21, 3)
    extras = []
    for i in range(5):
        for j in range(i + 1, 5):
            extras.append(np.linalg.norm(pts[:, TIPS[i]] - pts[:, TIPS[j]], axis=1))
    for b in BASES:
        v1 = pts[:, b] - pts[:, b + 1]
        v2 = pts[:, b + 3] - pts[:, b + 1]
        n = np.linalg.norm(v1, axis=1) * np.linalg.norm(v2, axis=1)
        extras.append((v1 * v2).sum(1) / (n + 1e-6))
    for t in TIPS:
        extras.append(np.linalg.norm(pts[:, t], axis=1))
    return np.hstack([canonical63, GEO_WEIGHT * np.stack(extras, 1)]).astype(np.float32)


def jitter(canonical63, noise, max_deg, rng):
    """Live-camera wobble and tilt, like collated_alphabet._augment_live_conditions."""
    pts = canonical63.reshape(-1, 21, 3).copy()
    a = np.deg2rad(rng.uniform(-max_deg, max_deg, len(pts)))[:, None]
    x, y = pts[:, :, 0].copy(), pts[:, :, 1].copy()
    pts[:, :, 0] = np.cos(a) * x - np.sin(a) * y
    pts[:, :, 1] = np.sin(a) * x + np.cos(a) * y
    pts += rng.normal(0, noise, pts.shape)
    pts -= pts[:, :1]
    d = np.linalg.norm(pts, axis=2).max(1, keepdims=True)[:, :, None]
    return (pts / np.maximum(d, 1e-6)).reshape(-1, 63).astype(np.float32)


def knn(train_x, train_y, x, n_classes):
    """Distance-weighted k-NN, returns (best, confidence, margin) per row."""
    out = []
    for chunk in np.array_split(x, max(1, len(x) // 500)):
        d = ((chunk[:, None, :] - train_x[None, :, :]) ** 2).sum(2)
        idx = np.argpartition(d, K, axis=1)[:, :K]
        for row, nn in zip(d, idx):
            votes = np.zeros(n_classes)
            for i in nn:
                votes[train_y[i]] += 1.0 / (np.sqrt(row[i]) + 1e-3)
            p = votes / votes.sum()
            o = np.argsort(p)
            out.append((o[-1], p[o[-1]], p[o[-1]] - p[o[-2]]))
    return out


def pick(labels, groups, per_letter, rng):
    """Up to per_letter samples per letter, one per source photo first."""
    keep = []
    for letter in np.unique(labels):
        idx = np.flatnonzero(labels == letter)
        rng.shuffle(idx)
        seen, first, rest = set(), [], []
        for i in idx:
            (rest if groups[i] in seen else first).append(i)
            seen.add(groups[i])
        keep.extend((first + rest)[:per_letter])
    return np.array(sorted(keep))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("npz")
    ap.add_argument("--per-letter", type=int, default=160)
    ap.add_argument("--eval", action="store_true", help="measure accuracy on held-out photos")
    args = ap.parse_args()

    data = np.load(args.npz, allow_pickle=False)
    canon = data["features"][:, :63].astype(np.float32)  # one-hand slot
    labels_text = data["labels"]
    groups = data["groups"]
    letters = sorted(set(labels_text.tolist()))
    y = np.array([letters.index(l) for l in labels_text])
    rng = np.random.default_rng(42)

    if args.eval:
        # Hold out 20% of source photos per letter (augmented copies stay together).
        test = np.zeros(len(y), bool)
        for c in range(len(letters)):
            g = np.unique(groups[y == c])
            rng.shuffle(g)
            held = set(g[: max(1, len(g) // 5)])
            test |= (y == c) & np.isin(groups, list(held))
        tr = np.flatnonzero(~test)
        sub = tr[pick(labels_text[tr], groups[tr], args.per_letter, rng)]
        tx = features(canon[sub])
        for name, q in [("clean", canon[test]),
                        ("live wobble", jitter(canon[test], 0.02, 12, rng)),
                        ("heavy wobble", jitter(canon[test], 0.04, 20, rng))]:
            res = knn(tx, y[sub], features(q), len(letters))
            pred = np.array([r[0] for r in res])
            ok = np.array([r[1] >= MIN_CONFIDENCE and r[2] >= MIN_MARGIN for r in res])
            acc = (pred == y[test]).mean()
            acc_ok = (pred[ok] == y[test][ok]).mean() if ok.any() else 0
            print(f"{name:13s} accuracy {acc:6.1%} | answered {ok.mean():6.1%}, "
                  f"of those correct {acc_ok:6.1%}")

    keep = pick(labels_text, groups, args.per_letter, rng)
    feats = features(canon[keep])
    model = {
        "version": 1,
        "source": "Capstone VisionLink Collated A-Z (MediaPipe landmarks)",
        "feature": "canonical63_maxdist_mirrorLeft + 20 geometric x1.5",
        "k": K,
        "minConfidence": MIN_CONFIDENCE,
        "minMargin": MIN_MARGIN,
        "letters": letters,
        "labels": [int(v) for v in y[keep]],
        "samples": [[round(float(v), 3) for v in row] for row in feats],
    }
    text = json.dumps(model, separators=(",", ":"))
    for path in (APP_ASSET, PI_COPY):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        print(f"Wrote {path} ({len(text) // 1024} KB, {len(keep)} samples, {len(letters)} letters)")


if __name__ == "__main__":
    main()
