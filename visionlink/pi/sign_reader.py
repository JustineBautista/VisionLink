#!/usr/bin/env python3
"""Sign-language letters on the glasses (Raspberry Pi Zero 2W).

The Pi camera watches a hand doing fingerspelling, MediaPipe finds the 21 hand
joints, and the joints are turned into letters of the one-hand manual alphabet
(the ASL-style alphabet Filipino Sign Language also uses). A letter held still
for a moment is added to the text; no hand for a moment adds a space.

Everything runs on the Pi. The phone only shows what the Pi sends:

    {"type": "sign", "letter": "A", "text": "HEL", "hand": true, "held": 0.5}

Run it alone to test the camera and the letters without the phone:

    python3 sign_reader.py --test            # prints letters as you sign
    python3 sign_reader.py --test --turns 1  # if the picture is sideways

See SIGN_LANGUAGE.md for setup and for the three lines that connect it to
visionlink_service.py.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import threading
import time
from collections import Counter, deque
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODEL_PATH = HERE / "hand_landmarker.task"
# FSL A-Z learned from the Capstone "Collated" photos (app/tool/export_fsl_dataset.py).
FSL_MODEL_PATH = HERE / "fsl_alphabet.json"
SAMPLES_PATH = Path(os.environ.get("VISIONLINK_SIGN_SAMPLES", HERE / "sign_samples.json"))

# The FSL alphabet. J and Z are read from their hand shape, as in the photos.
LETTERS = list("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

HOLD_S = 0.8  # hold a letter this long to add it
REPEAT_HOLD_S = 1.4  # hold the same letter this much longer to add it again
SPACE_AFTER_S = 1.3  # no hand this long adds a space
SMOOTHING = 5  # recent guesses that vote on the letter
SEND_EVERY_S = 0.2  # at most this often over Bluetooth


# --------------------------------------------------------------- geometry


def _sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def _len(v):
    return math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])


def _dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def _angle(v1, v2):
    n = _len(v1) * _len(v2)
    if n == 0:
        return 180.0
    return math.degrees(math.acos(max(-1.0, min(1.0, _dot(v1, v2) / n))))


def normalize_hand(points, is_left, aspect):
    """Wrist at 0, left hands mirrored to look like right ones, palm length 1."""
    flip = -1.0 if is_left else 1.0
    pts = [(x * aspect, y, z * aspect) for x, y, z in points]
    wrist = pts[0]
    size = _len(_sub(pts[9], wrist)) or 1.0
    return [((p[0] - wrist[0]) * flip / size, (p[1] - wrist[1]) / size, (p[2] - wrist[2]) / size)
            for p in pts]


def features(norm):
    return [c for p in norm for c in p]


# ------------------------------------------------------------ taught signs


class SignSamples:
    """Hand shapes the user taught for each letter, saved on the Pi."""

    MAX_PER_LETTER = 60

    def __init__(self, path: Path = SAMPLES_PATH):
        self.path = path
        self.data: dict[str, list[list[float]]] = {}
        self.spread = 0.5
        try:
            self.data = json.loads(path.read_text())
        except (OSError, ValueError):
            self.data = {}
        self._update_spread()

    def count(self, letter):
        return len(self.data.get(letter, []))

    @property
    def total(self):
        return sum(len(v) for v in self.data.values())

    def add(self, letter, samples):
        items = self.data.setdefault(letter, [])
        items.extend([[round(n, 3) for n in s] for s in samples])
        del items[:-self.MAX_PER_LETTER]
        self._update_spread()
        self._save()

    def clear(self, letter=None):
        if letter is None:
            self.data = {}
        else:
            self.data.pop(letter, None)
        self._update_spread()
        self._save()

    def _save(self):
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            self.path.write_text(json.dumps(self.data))
        except OSError as e:
            print(f"Could not save sign samples: {e}")

    def _update_spread(self):
        total, n = 0.0, 0
        for items in self.data.values():
            for i, a in enumerate(items):
                best = min((_dist(a, b) for j, b in enumerate(items) if j != i), default=None)
                if best is not None:
                    total += best
                    n += 1
        self.spread = total / n if n else 0.5


def _dist(a, b):
    return math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)))


# ------------------------------------------------------------- FSL model

_TIPS = (4, 8, 12, 16, 20)
_BASES = (1, 5, 9, 13, 17)


class FslModel:
    """Nearest-neighbour FSL alphabet from the Capstone Collated photos.

    Same numbers as the phone (lib/sign/fsl_model.dart): 21 joints with the
    wrist at 0, left hands mirrored, farthest joint at distance 1, plus 20
    hand-shape measurements weighted x1.5.
    """

    GEO_WEIGHT = 1.5

    def __init__(self, path: Path):
        import numpy as np
        self.np = np
        data = json.loads(path.read_text())
        self.letters = data["letters"]
        self.min_conf = float(data.get("minConfidence", 0.6))
        self.min_margin = float(data.get("minMargin", 0.1))
        # Neural network (app/tool/train_fsl_model.py) or, in older files, samples.
        self.layers = None
        if data.get("type") == "mlp":
            self.mean = np.asarray(data["mean"], dtype=np.float32)
            self.scale = np.asarray(data["scale"], dtype=np.float32)
            self.scale[self.scale == 0] = 1
            self.layers = [
                (np.asarray(l["w"], dtype=np.float32).reshape(l["in"], l["out"]),
                 np.asarray(l["b"], dtype=np.float32))
                for l in data["layers"]
            ]
        else:
            self.labels = np.asarray(data["labels"], dtype=np.int32)
            self.samples = np.asarray(data["samples"], dtype=np.float32)
            self.k = int(data.get("k", 7))

    def features(self, points, is_left, aspect):
        np = self.np
        pts = np.asarray(points, dtype=np.float32).copy()
        pts[:, 0] *= aspect
        pts[:, 2] *= aspect
        pts -= pts[0]
        if is_left:
            pts[:, 0] *= -1
        d = np.linalg.norm(pts, axis=1).max()
        if d > 1e-6:
            pts /= d
        extras = []
        for i in range(5):
            for j in range(i + 1, 5):
                extras.append(np.linalg.norm(pts[_TIPS[i]] - pts[_TIPS[j]]))
        for b in _BASES:
            v1, v2 = pts[b] - pts[b + 1], pts[b + 3] - pts[b + 1]
            extras.append(float(v1 @ v2) / (np.linalg.norm(v1) * np.linalg.norm(v2) + 1e-6))
        for t in _TIPS:
            extras.append(np.linalg.norm(pts[t]))
        return np.concatenate([pts.reshape(-1), self.GEO_WEIGHT * np.asarray(extras, np.float32)])

    def probabilities(self, points, is_left, aspect):
        np = self.np
        f = self.features(points, is_left, aspect)
        if self.layers is not None:
            x = (f - self.mean) / self.scale
            for i, (w, b) in enumerate(self.layers):
                x = x @ w + b
                if i < len(self.layers) - 1:
                    x = np.maximum(x, 0)
            e = np.exp(x - x.max())
            return e / e.sum()
        d = ((self.samples - f) ** 2).sum(1)
        k = min(self.k, len(d))
        nearest = np.argpartition(d, k - 1)[:k]
        votes = np.zeros(len(self.letters))
        for i in nearest:
            votes[self.labels[i]] += 1.0 / (math.sqrt(float(d[i])) + 1e-3)
        return votes / votes.sum()

    def decide(self, probs):
        order = self.np.argsort(probs)
        best = int(order[-1])
        conf = float(probs[best])
        margin = conf - (float(probs[order[-2]]) if len(order) > 1 else 0.0)
        # NOTHING: a model trained with recorded "not a letter" hands.
        if conf < self.min_conf or margin < self.min_margin or self.letters[best] == "NOTHING":
            return None
        return self.letters[best], conf


# -------------------------------------------------------------- classifier


class SignClassifier:
    """Taught signs first, then the FSL model, then built-in rules."""

    AVERAGE_FRAMES = 4

    def __init__(self, samples: SignSamples, model: "FslModel | None" = None):
        self.samples = samples
        self.model = model
        self._recent: deque = deque(maxlen=self.AVERAGE_FRAMES)

    def reset(self):
        self._recent.clear()

    def classify(self, norm, points=None, is_left=False, aspect=1.0):
        """Returns (letter, confidence, taught) or None."""
        taught = self._from_samples(features(norm))
        if taught:
            return taught
        if self.model is not None and points is not None:
            self._recent.append(self.model.probabilities(points, is_left, aspect))
            best = self.model.decide(sum(self._recent) / len(self._recent))
            return (best[0], best[1], False) if best else None
        return self._from_rules(norm)

    def _from_samples(self, f, k=5):
        if self.samples.total < 5:
            return None
        nearest = sorted(
            (_dist(f, s), letter) for letter, items in self.samples.data.items() for s in items
        )[:k]
        if not nearest or nearest[0][0] > max(self.samples.spread * 3, 0.35):
            return None
        letter, votes = Counter(l for _, l in nearest).most_common(1)[0]
        if votes < math.ceil(len(nearest) / 2):
            return None
        return letter, votes / len(nearest), True

    def _from_rules(self, p):
        d = lambda a, b: _len(_sub(p[a], p[b]))  # noqa: E731
        at = lambda a, b, c: _angle(_sub(p[a], p[b]), _sub(p[c], p[b]))  # noqa: E731

        fingers = [(5, 6, 7, 8), (9, 10, 11, 12), (13, 14, 15, 16), (17, 18, 19, 20)]
        bend = [at(f[0], f[1], f[2]) for f in fingers]
        tip_bend = [at(f[1], f[2], f[3]) for f in fingers]
        ext = [bend[i] > 150 and tip_bend[i] > 140 and d(0, f[3]) > d(0, f[1])
               for i, f in enumerate(fingers)]
        curled = [bend[i] < 100 or d(0, f[3]) < d(0, f[1]) for i, f in enumerate(fingers)]
        n_ext = sum(ext)

        thumb_straight = at(2, 3, 4) > 150
        thumb_out = thumb_straight and d(4, 9) > 0.75 and d(4, 5) > 0.45

        def direction(i):
            f = fingers[i]
            v = _sub(p[f[3]], p[f[0]])
            if v[1] < -abs(v[0]) * 0.8:
                return "up"
            if v[1] > abs(v[0]) * 0.8:
                return "down"
            return "side"

        def g(letter, conf=0.6):
            return letter, conf, False

        if d(4, 8) < 0.3 and ext[1] and ext[2] and ext[3]:
            return g("F")
        if d(4, 8) < 0.35 and d(4, 12) < 0.5 and not ext[0] and not ext[1]:
            return g("O") if bend[0] > 105 else g("E", 0.45)
        if n_ext == 4:
            return None if thumb_out else g("B")
        if ext[0] and ext[1] and ext[2] and not ext[3]:
            return g("W")
        if ext[3] and not ext[0] and not ext[1] and not ext[2]:
            return g("Y") if thumb_out else g("I")

        if ext[0] and ext[1] and not ext[2] and not ext[3]:
            dr = direction(0)
            if dr == "side":
                return g("H")
            if dr == "down":
                return g("P", 0.5)
            crossed = math.copysign(1, p[8][0] - p[12][0]) != math.copysign(1, p[5][0] - p[9][0])
            if crossed:
                return g("R", 0.55)
            if d(4, 10) < 0.35 and p[4][1] < p[5][1]:
                return g("K", 0.5)
            spread = _angle(_sub(p[8], p[5]), _sub(p[12], p[9]))
            return g("V") if spread > 14 else g("U")

        if ext[0] and not ext[1] and not ext[2] and not ext[3]:
            dr = direction(0)
            if dr == "side":
                return g("G", 0.5)
            if dr == "down":
                return g("Q", 0.45)
            between = _angle(_sub(p[4], p[2]), _sub(p[8], p[5]))
            return g("L") if thumb_out and between > 50 else g("D", 0.55)

        if (not ext[0] and curled[1] and curled[2] and curled[3] and 70 < bend[0] < 150
                and tip_bend[0] < 130 and d(4, 8) > 0.4):
            return g("X", 0.5)

        half_bent = sum(1 for i in range(4) if not ext[i] and not curled[i])
        if n_ext == 0 and half_bent >= 3 and 0.35 < d(4, 8) < 1.1:
            return g("C", 0.55)

        if n_ext == 0 and sum(curled) >= 3:
            if d(4, 8) < 0.3 and d(4, 12) < 0.4:
                return g("E", 0.45)
            if thumb_straight and d(4, 9) > 0.55 and p[4][1] < p[6][1] + 0.15:
                return g("A")
            spots = {6: "T", 10: "S", 14: "N", 18: "M"}
            best = min(spots, key=lambda j: d(4, j))
            return g(spots[best], 0.4)
        return None


# ------------------------------------------------------------ text builder


class LetterSpeller:
    """Turns a stream of per-frame guesses into steady letters and text."""

    def __init__(self):
        self.recent: deque = deque(maxlen=SMOOTHING)
        self.text = ""
        self.stable = None
        self.hold_letter = None
        self.hold_since = 0.0
        self.committed = False
        self.last_hand = time.monotonic()
        self.added = None  # letter added on the last update, if any

    def update(self, letter, hand_seen, now=None):
        now = now or time.monotonic()
        self.added = None
        self.recent.append(letter)
        votes = Counter(l for l in self.recent if l)
        stable = None
        if votes:
            top, n = votes.most_common(1)[0]
            if n * 2 > len(self.recent):
                stable = top

        if hand_seen:
            self.last_hand = now
        elif now - self.last_hand > SPACE_AFTER_S and self.text and not self.text.endswith(" "):
            self.text += " "

        if stable != self.hold_letter:
            self.hold_letter, self.hold_since, self.committed = stable, now, False
        elif stable is not None:
            need = REPEAT_HOLD_S if self.committed else HOLD_S
            if now - self.hold_since >= need:
                self.text += stable
                self.added = stable
                self.committed = True
                self.hold_since = now
        self.stable = stable

    @property
    def held(self):
        if self.hold_letter is None:
            return 0.0
        need = REPEAT_HOLD_S if self.committed else HOLD_S
        return max(0.0, min(1.0, (time.monotonic() - self.hold_since) / need))

    def space(self):
        if self.text and not self.text.endswith(" "):
            self.text += " "

    def backspace(self):
        self.text = self.text[:-1]

    def clear(self):
        self.text = ""

    def last_word(self):
        return self.text.rstrip().split(" ")[-1] if self.text.strip() else ""


# ------------------------------------------------------------------ reader


class SignReader:
    """Runs the camera, the hand tracker and the speller on a background thread.

    send(dict)   is called with each message for the phone.
    speak(text)  (optional) is called with each finished word.
    """

    def __init__(self, send, speak=None, size=(640, 480)):
        self._send = send
        self._speak = speak
        self._size = size
        self._turns = 0
        self._thread = None
        self._stop = threading.Event()
        self._lock = threading.Lock()
        self.samples = SignSamples()
        self.classifier = SignClassifier(self.samples)
        self.speller = LetterSpeller()
        self.confidence = 0.0
        self.fps = 0.0
        self._fps_frames = 0
        self._fps_since = time.monotonic()
        self.speak_words = False
        self._teach_letter = None
        self._teach_until = 0.0
        self._teach_got: list = []
        self._last_sent = 0.0
        self._last_msg = None

    @property
    def running(self):
        return self._thread is not None and self._thread.is_alive()

    def start(self, turns=0, speak_words=False):
        """turns: quarter turns clockwise that make the camera picture upright."""
        self._turns = int(turns) % 4
        self.speak_words = bool(speak_words)
        if self.running:
            # Already reading (e.g. the app restarted without sign_off): just answer.
            self._send({"type": "sign_ready"})
            self._publish(force=True)
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="sign-reader", daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()
        if self._thread:
            self._thread.join(timeout=5)
        self._thread = None

    # Commands from the phone -------------------------------------------

    def command(self, msg):
        """Handles sign_space / sign_backspace / sign_clear / sign_teach / sign_forget."""
        kind = msg.get("type")
        with self._lock:
            if kind == "sign_space":
                self.speller.space()
            elif kind == "sign_backspace":
                self.speller.backspace()
            elif kind == "sign_clear":
                self.speller.clear()
            elif kind == "sign_teach":
                letter = str(msg.get("letter", "")).upper()[:1]
                if letter in LETTERS:
                    self._teach_letter = letter
                    self._teach_got = []
                    self._teach_until = time.monotonic() + 1.5 + 2.0  # get ready, then record
            elif kind == "sign_forget":
                self.samples.clear(msg.get("letter"))
        self._publish(force=True)

    # Camera loop ---------------------------------------------------------

    def _run(self):
        try:
            import numpy as np
            import mediapipe as mp
            from mediapipe.tasks import python as mp_python
            from mediapipe.tasks.python import vision
            from picamera2 import Picamera2
        except ImportError as e:
            self._send({"type": "error", "for": "sign_on",
                        "message": f"Sign reading is not installed on the glasses ({e}). "
                                   "See SIGN_LANGUAGE.md."})
            return

        if FSL_MODEL_PATH.exists() and self.classifier.model is None:
            try:
                self.classifier.model = FslModel(FSL_MODEL_PATH)
                print(f"Loaded FSL alphabet ({len(self.classifier.model.letters)} letters).")
            except Exception as e:  # fall back to the built-in rules
                print(f"Could not load {FSL_MODEL_PATH.name}: {e}")

        if not MODEL_PATH.exists():
            self._send({"type": "error", "for": "sign_on",
                        "message": f"Missing {MODEL_PATH.name} next to sign_reader.py."})
            return

        options = vision.HandLandmarkerOptions(
            base_options=mp_python.BaseOptions(model_asset_path=str(MODEL_PATH)),
            running_mode=vision.RunningMode.VIDEO,
            num_hands=1,
            min_hand_detection_confidence=0.5,
            min_hand_presence_confidence=0.5,
            min_tracking_confidence=0.5,
        )
        camera = None
        try:
            camera = Picamera2()
            camera.configure(camera.create_video_configuration(
                main={"size": self._size, "format": "RGB888"}))
            camera.start()
        except Exception as e:  # camera busy (e.g. the stream is on) or missing
            if camera:
                camera.close()
            self._send({"type": "error", "for": "sign_on",
                        "message": f"The glasses camera is busy or missing ({e}). "
                                   "Close the camera view first."})
            return

        self._send({"type": "sign_ready"})
        start = time.monotonic()
        try:
            with vision.HandLandmarker.create_from_options(options) as landmarker:
                while not self._stop.is_set():
                    frame = camera.capture_array()  # "RGB888" is stored B, G, R
                    rgb = np.ascontiguousarray(np.rot90(frame[:, :, ::-1], k=-self._turns))
                    image = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
                    stamp = int((time.monotonic() - start) * 1000)
                    result = landmarker.detect_for_video(image, stamp)
                    self._on_result(result, rgb.shape[1] / rgb.shape[0])
        finally:
            camera.stop()
            camera.close()
            self._send({"type": "sign_off"})

    def _on_result(self, result, aspect):
        hand_seen = bool(result.hand_landmarks)
        norm = points = None
        is_left = False
        if hand_seen:
            points = [(lm.x, lm.y, lm.z) for lm in result.hand_landmarks[0]]
            side = result.handedness[0][0].category_name if result.handedness else "Right"
            is_left = side == "Left"
            norm = normalize_hand(points, is_left, aspect)

        now = time.monotonic()
        self._fps_frames += 1
        if now - self._fps_since >= 1.0:
            self.fps = self._fps_frames / (now - self._fps_since)
            self._fps_frames, self._fps_since = 0, now

        with self._lock:
            if self._teach_letter:
                self._teach(norm, now)
                return
            if norm:
                guess = self.classifier.classify(norm, points, is_left, aspect)
            else:
                self.classifier.reset()
                guess = None
            letter = guess[0] if guess else None
            self.confidence = guess[1] if guess else 0.0
            before = self.speller.text
            self.speller.update(letter, hand_seen, now)
            finished_word = (self.speller.text.endswith(" ") and not before.endswith(" ")
                             and self.speller.last_word())
        if finished_word and self.speak_words and self._speak:
            threading.Thread(target=self._speak, args=(finished_word,), daemon=True).start()
        self._publish(force=self.speller.added is not None)

    def _teach(self, norm, now):
        ready_at = self._teach_until - 2.0
        if now >= ready_at and norm:
            self._teach_got.append(features(norm))
        if now >= self._teach_until:
            letter, got = self._teach_letter, self._teach_got
            self._teach_letter, self._teach_got = None, []
            if len(got) >= 3:
                self.samples.add(letter, got)
            self._send({"type": "sign_taught", "letter": letter,
                        "added": len(got) if len(got) >= 3 else 0,
                        "count": self.samples.count(letter)})
        else:
            self._send_throttled({"type": "sign_teaching", "letter": self._teach_letter,
                                  "recording": now >= ready_at, "hand": norm is not None})

    def _publish(self, force=False):
        s = self.speller
        msg = {"type": "sign", "letter": s.stable, "text": s.text,
               "hand": s.stable is not None or time.monotonic() - s.last_hand < 0.3,
               "held": round(s.held * 4) / 4,
               "conf": round(self.confidence, 2) if s.stable else 0,
               "fps": round(self.fps)}
        if msg == self._last_msg and not force:
            return
        if force:
            self._last_msg = msg
            self._last_sent = time.monotonic()
            self._send(msg)
        else:
            self._send_throttled(msg)

    def _send_throttled(self, msg):
        now = time.monotonic()
        if now - self._last_sent < SEND_EVERY_S:
            return
        self._last_sent = now
        self._last_msg = msg
        self._send(msg)


# ------------------------------------------------------------- test mode


def _test(turns):
    def show(msg):
        if msg.get("type") == "sign":
            letter = msg["letter"] or ("?" if msg["hand"] else "-")
            print(f"\r[{letter}] {'#' * int(msg['held'] * 4):<4}  {msg['text'][-50:]:<50}",
                  end="", flush=True)
        else:
            print(f"\n{msg}")

    reader = SignReader(send=show)
    reader.start(turns=turns)
    print("Sign a letter at the glasses camera. Ctrl+C to stop.")
    try:
        while reader.running:
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    reader.stop()
    print(f"\nText: {reader.speller.text}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="VisionLink sign-language letters")
    parser.add_argument("--test", action="store_true", help="print letters in the terminal")
    parser.add_argument("--turns", type=int, default=0, help="quarter turns to make the picture upright")
    args = parser.parse_args()
    if args.test:
        _test(args.turns)
    else:
        parser.print_help()
