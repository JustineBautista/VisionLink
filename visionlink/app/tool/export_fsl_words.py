"""Export the Capstone FSL word list (and which letters get mixed up) for the app.

Reads the word list from the Capstone project's fsl_dictionary.py *without
running it* (the file imports its own config), so only the plain
(Filipino, English, category) entries are taken.

With --npz, it also measures which letters the letter model confuses on
held-out photos with live-camera wobble. The app uses that to correct a
misspelled word: swapping two letters the model often mixes up costs less
than swapping two that it never mixes up.

Writes app/assets/fsl_words.json.

Usage:
    python export_fsl_words.py <path to fsl_dictionary.py> [--npz collated_alphabet_landmarks.npz]
"""

from __future__ import annotations

import argparse
import ast
import json
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / "assets" / "fsl_words.json"


def read_words(path: Path):
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and any(
                isinstance(t, ast.Name) and t.id == "_RAW_WORDS" for t in node.targets):
            words = ast.literal_eval(node.value)
            return [{"fil": f.strip().upper(), "eng": e.strip(), "cat": c.strip()} for f, e, c in words]
    raise SystemExit(f"No _RAW_WORDS list found in {path}")


def measure_confusions(npz: Path):
    """Letter pairs the network mixes up on held-out photos (signed -> read)."""
    import numpy as np
    import train_fsl_model as t
    from export_fsl_dataset import features

    data = np.load(npz, allow_pickle=False)
    canon = data["features"][:, :63].astype(np.float32)
    letters = sorted(set(data["labels"].tolist()))
    y = np.array([letters.index(l) for l in data["labels"]])
    groups = data["groups"]
    rng = np.random.default_rng(7)
    test = np.zeros(len(y), bool)
    for c in range(len(letters)):
        g = np.unique(groups[y == c])
        rng.shuffle(g)
        test |= (y == c) & np.isin(groups, list(g[: max(1, len(g) // 5)]))
    scaler, net = t.train(canon[~test], y[~test], rng)
    pairs = Counter()
    total = 0
    for noise, roll, tilt in [(0.02, 12, 0), (0.04, 20, 0), (0.02, 12, 25), (0.03, 15, 35)]:
        q = t.augment(canon[test], noise, roll, tilt, rng)
        pred = net.predict(scaler.transform(features(q)))
        total += len(pred)
        for a, b in zip(y[test], pred):
            if a != b:
                pairs[letters[a] + letters[b]] += 1
    print(f"Mistakes: {sum(pairs.values())} of {total} test hands")
    # Keep pairs seen at least 3 times; store as "AB": share of A's tests read as B.
    per_letter = Counter()
    for a in y[test]:
        per_letter[letters[a]] += 4
    return {k: round(v / per_letter[k[0]], 4) for k, v in pairs.most_common() if v >= 3}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dictionary", type=Path)
    ap.add_argument("--npz", type=Path)
    args = ap.parse_args()

    words = read_words(args.dictionary)
    out = {"source": "Capstone VisionLink fsl_dictionary.py", "words": words}
    if args.npz:
        out["confusions"] = measure_confusions(args.npz)
        print("Most mixed-up letters:", ", ".join(f"{k[0]}->{k[1]}" for k in list(out["confusions"])[:12]))
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(out, ensure_ascii=False, indent=1))
    print(f"Wrote {OUT} ({len(words)} words)")


if __name__ == "__main__":
    main()
