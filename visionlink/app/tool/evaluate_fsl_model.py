"""Measure the app's letter model on hands you recorded (collect_fsl_samples.py).

Runs exactly what the phone runs: the same model file (assets/fsl_alphabet.json),
the same 83 features, the same confidence rules. Use it before and after a
change to see whether accuracy really went up.

Prints:
    - accuracy on every frame (top guess)
    - how often the app would show a letter (confident enough) and how often
      that shown letter is right
    - a per-letter report (precision / recall) and the confusion matrix
      (also written next to the CSV as <name>_confusion.csv)

Usage (needs numpy and scikit-learn):
    python evaluate_fsl_model.py my_test_signs.csv [--model ../assets/fsl_alphabet.json]
"""

from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

import numpy as np
from sklearn.metrics import classification_report, confusion_matrix

from export_fsl_dataset import features

HERE = Path(__file__).resolve().parent
NOTHING = "NOTHING"


def load_csv(path: Path):
    labels, hands = [], []
    with path.open(newline="") as f:
        for r in csv.DictReader(f):
            labels.append(r["label"])
            hands.append([float(r[f"{a}{i}"]) for i in range(21) for a in "xyz"])
    return np.array(labels), np.array(hands, dtype=np.float32)


def predict(model: dict, canon63: np.ndarray) -> np.ndarray:
    """Per-letter probabilities, the same forward pass as FslModel._network."""
    x = features(canon63).astype(np.float64)
    scale = np.array(model["scale"])
    x = (x - np.array(model["mean"])) / np.where(scale == 0, 1, scale)
    layers = model["layers"]
    for i, l in enumerate(layers):
        x = x @ np.array(l["w"]).reshape(l["in"], l["out"]) + np.array(l["b"])
        if i < len(layers) - 1:
            x = np.maximum(x, 0)
    x = np.exp(x - x.max(1, keepdims=True))
    return x / x.sum(1, keepdims=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", type=Path)
    ap.add_argument("--model", type=Path, default=HERE.parent / "assets" / "fsl_alphabet.json")
    args = ap.parse_args()

    model = json.loads(args.model.read_text())
    if model.get("type") != "mlp":
        raise SystemExit("This checks the neural-network model (train_fsl_model.py).")
    letters = model["letters"]
    labels, hands = load_csv(args.csv)
    if len(labels) == 0:
        raise SystemExit("No rows in the CSV")
    probs = predict(model, hands)
    top = np.sort(probs, 1)
    pred = np.array(letters)[probs.argmax(1)]
    shown = (top[:, -1] >= model["minConfidence"]) & (top[:, -1] - top[:, -2] >= model["minMargin"])
    # What the user sees: a letter only when confident and not NOTHING.
    shown_letter = np.where(shown & (pred != NOTHING), pred, NOTHING)

    known = np.isin(labels, letters)
    if not known.all():
        print(f"Skipping {np.sum(~known)} rows with labels the model doesn't know: "
              f"{sorted(set(labels[~known].tolist()))}")
    labels, pred, shown, shown_letter = labels[known], pred[known], shown[known], shown_letter[known]

    print(f"Model: {args.model.name} ({model.get('source', '')})")
    print(f"Hands: {len(labels)}")
    print(f"Top guess right:            {np.mean(pred == labels):6.1%}")
    is_sign = labels != NOTHING
    if is_sign.any():
        s = shown_letter[is_sign] != NOTHING
        right = shown_letter[is_sign] == labels[is_sign]
        print(f"Letter shown (confident):   {np.mean(s):6.1%} of signing frames")
        print(f"Shown letter right:         {right[s].mean() if s.any() else 0:6.1%}")
    if (~is_sign).any():
        print(f"NOTHING frames shown as a letter (false letters): "
              f"{np.mean(shown_letter[~is_sign] != NOTHING):6.1%}")

    names = sorted(set(labels) | set(shown_letter))
    print("\nPer-letter report (what the app would show):")
    print(classification_report(labels, shown_letter, labels=names, zero_division=0))

    cm = confusion_matrix(labels, shown_letter, labels=names)
    out = args.csv.with_name(args.csv.stem + "_confusion.csv")
    with out.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["signed \\ shown"] + names)
        for n, row in zip(names, cm):
            w.writerow([n] + row.tolist())
    mistakes = [(cm[i, j], names[i], names[j]) for i in range(len(names)) for j in range(len(names))
                if i != j and cm[i, j]]
    print("Most common mistakes (signed -> shown):")
    for n, a, b in sorted(mistakes, reverse=True)[:15]:
        print(f"  {a:>7s} -> {b:<7s} {n}")
    print(f"\nFull confusion matrix: {out}")


if __name__ == "__main__":
    main()
