"""Train the FSL A-Z letter model for the app and the glasses.

A small neural network (83 -> 256 -> 128 -> 26) on MediaPipe hand joints from
the Capstone "Collated" photos, trained with extra copies of every hand that
are wobbled, rolled and tilted like a live camera sees them.

Every copy is also added mirrored (left/right), depth-flipped and both. A
mirrored hand used to be misread most of the time (about 40% right), and that
is exactly what happens when MediaPipe guesses the wrong hand (common with
fists) or when the glasses camera sees the hand from behind. Now the answer
is the same whichever way round the hand is.

Held-out photos (20% of source photos per letter, never trained on):

    condition                    old k-NN   network v2   this network
    clean                          97.8%       99.0%        99.2%
    live wobble                    95.7%       98.8%        99.1%
    heavy wobble                   91.6%       97.2%        98.0%
    camera angle (35 deg)            -           -          98.3%
    steep angle (50 deg)             -           -          97.9%
    wrong hand / mirrored            -         ~40%         99.1%
    seen from behind (glasses)       -         ~36%         98.8%

(network v2's mirrored / from-behind numbers were measured on a different
held-out split, so they are approximate.)

Your own recordings (collect_fsl_samples.py) can be added with --extra, as
many times as you like. Record a NOTHING class there (relaxed hands, hands
between signs) and the app learns to show no letter for them instead of the
closest-looking one.

Writes:
    app/assets/fsl_alphabet.json         the model the phone uses
    pi/fsl_alphabet.json                 the same model for sign_reader.py
    app/test/fixtures/fsl_check.json     hands + expected answers for the Dart test

Usage (needs numpy and scikit-learn):
    python train_fsl_model.py <collated_alphabet_landmarks.npz> [--extra my_signs.csv ...] [--eval]

--eval holds out 20% of the source photos / recording bursts, trains on the
rest and prints accuracy, a per-letter report and the most common mix-ups.
"""

from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

import numpy as np
from sklearn.metrics import classification_report, confusion_matrix
from sklearn.neural_network import MLPClassifier
from sklearn.preprocessing import StandardScaler

from export_fsl_dataset import features

HERE = Path(__file__).resolve().parent
APP_ASSET = HERE.parent / "assets" / "fsl_alphabet.json"
PI_COPY = HERE.parent.parent / "pi" / "fsl_alphabet.json"
FIXTURE = HERE.parent / "test" / "fixtures" / "fsl_check.json"

# Extra copies of each hand: (wobble, in-plane roll in degrees, 3D tilt in degrees).
AUGMENT = [(0.02, 12, 0), (0.04, 20, 0), (0.02, 12, 25), (0.03, 15, 35), (0.03, 20, 50)]
# Every copy is also added flipped along these axes (x = mirror, z = depth).
FLIPS = [(0,), (2,), (0, 2)]
MIN_CONFIDENCE = 0.8  # measured: hides a few wrong letters, almost no right ones
MIN_MARGIN = 0.1


def renorm(pts):
    pts = pts - pts[:, :1]
    m = np.linalg.norm(pts, axis=2).max(1, keepdims=True)[:, :, None]
    return (pts / np.maximum(m, 1e-6)).reshape(-1, 63).astype(np.float32)


def augment(c63, noise, roll, tilt, rng):
    """Wobble, in-plane roll and 3D tilt (a different camera angle) of each hand."""
    p = c63.reshape(-1, 21, 3).astype(np.float64).copy()
    n = len(p)
    if tilt:
        for axis in (0, 1):  # pitch, then yaw
            a = np.deg2rad(rng.uniform(-tilt, tilt, n))[:, None]
            c, s = np.cos(a), np.sin(a)
            if axis == 0:
                yy, zz = p[:, :, 1].copy(), p[:, :, 2].copy()
                p[:, :, 1], p[:, :, 2] = c * yy - s * zz, s * yy + c * zz
            else:
                xx, zz = p[:, :, 0].copy(), p[:, :, 2].copy()
                p[:, :, 0], p[:, :, 2] = c * xx + s * zz, -s * xx + c * zz
    a = np.deg2rad(rng.uniform(-roll, roll, n))[:, None]
    c, s = np.cos(a), np.sin(a)
    xx, yy = p[:, :, 0].copy(), p[:, :, 1].copy()
    p[:, :, 0], p[:, :, 1] = c * xx - s * yy, s * xx + c * yy
    p += rng.normal(0, noise, p.shape)
    return renorm(p)


def flip(c63, axes):
    """Mirror (axis 0) and/or depth-flip (axis 2) each hand."""
    p = c63.reshape(-1, 21, 3).copy()
    for a in axes:
        p[:, :, a] *= -1
    return p.reshape(-1, 63).astype(np.float32)


def load_recordings(path: Path):
    """Rows saved by collect_fsl_samples.py: labels, groups (bursts), canonical hands."""
    labels, groups, hands = [], [], []
    with path.open(newline="") as f:
        for r in csv.DictReader(f):
            labels.append(r["label"])
            groups.append(f"{path.stem}/{r['group']}")
            hands.append([float(r[f"{a}{i}"]) for i in range(21) for a in "xyz"])
    return np.array(labels), np.array(groups), np.array(hands, dtype=np.float32).reshape(-1, 63)


def report(y_true, y_pred, letters):
    """Per-letter precision/recall and the most common mix-ups."""
    names = list(range(len(letters)))
    print(classification_report(y_true, y_pred, labels=names, target_names=letters,
                                digits=3, zero_division=0))
    cm = confusion_matrix(y_true, y_pred, labels=names)
    mistakes = sorted(((cm[i, j], letters[i], letters[j]) for i in names for j in names
                       if i != j and cm[i, j]), reverse=True)
    print("Most common mix-ups (signed -> read):",
          ", ".join(f"{a}->{b} {n}" for n, a, b in mistakes[:12]) or "none")


def train(canon, y, rng):
    xs, ys = [canon], [y]
    for noise, roll, tilt in AUGMENT:
        xs.append(augment(canon, noise, roll, tilt, rng))
        ys.append(y)
    base = np.vstack(xs)
    xs = [base] + [flip(base, axes) for axes in FLIPS]
    x = features(np.vstack(xs))
    ys = [np.concatenate(ys)] * len(xs)
    scaler = StandardScaler().fit(x)
    net = MLPClassifier(hidden_layer_sizes=(256, 128), alpha=1e-4, batch_size=256,
                        learning_rate_init=1e-3, max_iter=60, early_stopping=True,
                        n_iter_no_change=6, random_state=0)
    net.fit(scaler.transform(x), np.concatenate(ys))
    return scaler, net


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("npz")
    ap.add_argument("--extra", type=Path, action="append", default=[],
                    help="CSV recorded with collect_fsl_samples.py (can repeat)")
    ap.add_argument("--eval", action="store_true", help="also report held-out accuracy")
    args = ap.parse_args()

    data = np.load(args.npz, allow_pickle=False)
    canon = data["features"][:, :63].astype(np.float32)
    labels = data["labels"].astype(str)
    groups = data["groups"].astype(str)
    for path in args.extra:
        l, g, h = load_recordings(path)
        print(f"{path.name}: {len(l)} hands, {len(set(g))} bursts, labels {sorted(set(l))}")
        labels = np.concatenate([labels, l])
        groups = np.concatenate([groups, g])
        canon = np.vstack([canon, h])
    letters = sorted(set(labels.tolist()))
    y = np.array([letters.index(l) for l in labels])
    rng = np.random.default_rng(1)

    if args.eval:
        test = np.zeros(len(y), bool)
        for c in range(len(letters)):
            g = np.unique(groups[y == c])
            rng.shuffle(g)
            test |= (y == c) & np.isin(groups, list(g[: max(1, len(g) // 5)]))
        scaler, net = train(canon[~test], y[~test], rng)
        clean = canon[test]
        for name, q in [("clean", clean),
                        ("live wobble", augment(clean, 0.02, 12, 0, rng)),
                        ("heavy wobble", augment(clean, 0.04, 20, 0, rng)),
                        ("camera angle", augment(clean, 0.03, 15, 35, rng)),
                        ("steep angle", augment(clean, 0.03, 20, 50, rng)),
                        ("mirrored", flip(clean, (0,))),
                        ("from behind", flip(augment(clean, 0.02, 12, 25, rng), (0, 2)))]:
            pred = net.predict(scaler.transform(features(q)))
            print(f"{name:13s} {np.mean(pred == y[test]):6.1%}")
            if name == "live wobble":
                live_pred = pred
        print()
        print("Per-letter report (held-out, live wobble):")
        report(y[test], live_pred, letters)

    # Final model: every photo.
    scaler, net = train(canon, y, rng)
    r = lambda a: [round(float(v), 5) for v in np.asarray(a).reshape(-1)]  # noqa: E731
    model = {
        "version": 3,
        "mirrorInvariant": True,
        "type": "mlp",
        "source": "Capstone VisionLink Collated A-Z (MediaPipe landmarks), augmented + mirrored",
        "feature": "canonical63_maxdist_mirrorLeft + 20 geometric x1.5",
        "letters": letters,
        "minConfidence": MIN_CONFIDENCE,
        "minMargin": MIN_MARGIN,
        "mean": r(scaler.mean_),
        "scale": r(scaler.scale_),
        # Each layer: rows = inputs, columns = outputs (scikit-learn's layout).
        "layers": [
            {"in": int(w.shape[0]), "out": int(w.shape[1]), "w": r(w), "b": r(b)}
            for w, b in zip(net.coefs_, net.intercepts_)
        ],
    }
    text = json.dumps(model, separators=(",", ":"))
    for path in (APP_ASSET, PI_COPY):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        print(f"Wrote {path} ({len(text) // 1024} KB)")

    # One wobbled hand per letter with the network's answer, so the Dart code
    # can be checked against scikit-learn exactly.
    pick = [int(rng.choice(np.flatnonzero(y == c))) for c in range(len(letters))]
    hands = augment(canon[pick], 0.02, 12, 15, rng)
    probs = net.predict_proba(scaler.transform(features(hands)))
    rows = []
    for c, (h, p) in enumerate(zip(hands, probs)):
        rows.append({
            "letter": letters[c],
            "points": (h.reshape(21, 3) * 0.3 + [0.5, 0.5, 0]).round(6).tolist(),
            "probs": [round(float(v), 5) for v in p],
        })
    FIXTURE.parent.mkdir(parents=True, exist_ok=True)
    FIXTURE.write_text(json.dumps(rows))
    print(f"Wrote {FIXTURE}")


if __name__ == "__main__":
    main()
