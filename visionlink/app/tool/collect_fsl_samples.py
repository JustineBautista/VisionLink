"""Record your own FSL hand signs from a webcam, for training or for testing.

Each saved row is one hand in one camera frame, normalized exactly like the
app does it (FslModel.features in lib/sign/fsl_model.dart):

    1. wrist (joint 0) becomes the origin
    2. x and z are multiplied by width/height, so the hand isn't squashed
    3. a left hand is mirrored to look like a right hand
    4. everything is divided by the distance to the farthest joint

That is the same "canonical" hand the Capstone dataset stores, so these rows
can be mixed with it (train_fsl_model.py --extra) or used to measure the
model on real webcam hands (evaluate_fsl_model.py).

Keys:
    A-Z      choose the letter to record
    0        choose NOTHING: a relaxed hand, a hand moving between signs,
             scratching, waving... anything that is NOT a letter
    SPACE    start / stop recording (records every frame with a hand)
    BACKSPACE  delete the last recording burst
    ESC      save and quit

Tips for good data: record each letter in several short bursts (2-3 s),
move the hand around a little, tilt it, change the distance, and record
some bursts with the other hand. Ask other people to record too.

Usage (needs opencv-python and mediapipe):
    python collect_fsl_samples.py my_signs.csv [--camera 0]
"""

from __future__ import annotations

import argparse
import csv
import time
from collections import Counter
from pathlib import Path

import cv2
import numpy as np
from mediapipe import Image, ImageFormat
from mediapipe.tasks.python import BaseOptions
from mediapipe.tasks.python.vision import HandLandmarker, HandLandmarkerOptions, RunningMode

HERE = Path(__file__).resolve().parent
DEFAULT_MODEL = HERE.parent.parent / "pi" / "hand_landmarker.task"
NOTHING = "NOTHING"
HEADER = ["label", "group", "hand"] + [f"{a}{i}" for i in range(21) for a in "xyz"]
BONES = [(0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (5, 9), (9, 10),
         (10, 11), (11, 12), (9, 13), (13, 14), (14, 15), (15, 16), (13, 17), (0, 17),
         (17, 18), (18, 19), (19, 20)]


def canonical(points: np.ndarray, is_left: bool, aspect: float) -> np.ndarray:
    """21x3 MediaPipe points (0..1 of the picture) -> 63 canonical numbers."""
    p = points.astype(np.float64) - points[0]
    p[:, 0] *= aspect
    p[:, 2] *= aspect
    if is_left:
        p[:, 0] *= -1
    d = np.linalg.norm(p, axis=1).max()
    if d > 1e-6:
        p /= d
    return p.reshape(63).astype(np.float32)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", type=Path)
    ap.add_argument("--camera", type=int, default=0)
    ap.add_argument("--model", type=Path, default=DEFAULT_MODEL, help="hand_landmarker.task")
    args = ap.parse_args()

    new_file = not args.csv.exists()
    rows: list[list] = []
    counts = Counter()
    if not new_file:
        with args.csv.open(newline="") as f:
            for r in csv.DictReader(f):
                counts[r["label"]] += 1

    landmarker = HandLandmarker.create_from_options(HandLandmarkerOptions(
        base_options=BaseOptions(model_asset_path=str(args.model)),
        running_mode=RunningMode.VIDEO, num_hands=1,
        min_hand_detection_confidence=0.5, min_hand_presence_confidence=0.5,
        min_tracking_confidence=0.5))
    cam = cv2.VideoCapture(args.camera)
    if not cam.isOpened():
        raise SystemExit(f"Camera {args.camera} could not be opened")

    session = time.strftime("%Y%m%d-%H%M%S")
    label, recording, burst, burst_start = "A", False, 0, 0
    start = time.monotonic()
    while True:
        ok, frame = cam.read()
        if not ok:
            break
        # Mirror like a selfie camera, so MediaPipe's left/right is your real hand.
        frame = cv2.flip(frame, 1)
        h, w = frame.shape[:2]
        rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        result = landmarker.detect_for_video(Image(image_format=ImageFormat.SRGB, data=rgb),
                                             int((time.monotonic() - start) * 1000))
        if result.hand_landmarks:
            pts = np.array([[q.x, q.y, q.z] for q in result.hand_landmarks[0]])
            side = result.handedness[0][0].category_name if result.handedness else ""
            for a, b in BONES:
                cv2.line(frame, (int(pts[a, 0] * w), int(pts[a, 1] * h)),
                         (int(pts[b, 0] * w), int(pts[b, 1] * h)), (0, 255, 160), 2)
            if recording:
                c = canonical(pts, side.lower().startswith("left"), w / h)
                rows.append([label, f"{session}-{burst}", side] + [round(float(v), 5) for v in c])
                counts[label] += 1

        status = f"REC {label}" if recording else f"Ready: {label}  (SPACE to record)"
        cv2.rectangle(frame, (0, 0), (w, 34), (0, 0, 200) if recording else (40, 40, 40), -1)
        cv2.putText(frame, status, (10, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255, 255, 255), 2)
        summary = "  ".join(f"{k}:{v}" for k, v in sorted(counts.items()))
        cv2.putText(frame, summary[:110], (10, h - 12), cv2.FONT_HERSHEY_SIMPLEX, 0.45, (255, 255, 255), 1)
        cv2.imshow("FSL recorder (ESC to quit)", frame)

        key = cv2.waitKey(1) & 0xFF
        if key == 27:
            break
        if key == ord(" "):
            recording = not recording
            if recording:
                burst += 1
                burst_start = len(rows)
        elif key == 8 and not recording and burst_start < len(rows):
            for r in rows[burst_start:]:
                counts[r[0]] -= 1
            del rows[burst_start:]
            print("Deleted the last burst")
        elif key == ord("0") and not recording:
            label = NOTHING
        elif 0 <= key - ord("a") < 26 and not recording:
            label = chr(key - ord("a") + ord("A"))
        elif 0 <= key - ord("A") < 26 and not recording:
            label = chr(key)

    cam.release()
    cv2.destroyAllWindows()
    landmarker.close()
    with args.csv.open("a", newline="") as f:
        writer = csv.writer(f)
        if new_file:
            writer.writerow(HEADER)
        writer.writerows(rows)
    print(f"Saved {len(rows)} hands to {args.csv}")


if __name__ == "__main__":
    main()
