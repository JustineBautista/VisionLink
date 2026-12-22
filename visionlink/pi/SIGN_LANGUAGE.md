# Sign-language letters on the glasses

> **You don't need this to use sign language with the glasses.** The app's
> Live tab already uses the glasses camera: it asks the Pi for its camera
> stream (`camera_on`, the same as the camera view) and reads the letters on
> the phone. Nothing on the Pi has to change.
>
> This folder is an optional extra: it lets the Pi read the letters by itself
> (`python3 sign_reader.py --test`), for example to try them without the
> phone, or for a future version that works without the phone.

```
Pi camera ─► MediaPipe hand joints ─► FSL alphabet / taught signs ─► "HELLO"
```

Files (copy all three next to `visionlink_service.py` on the Pi):

- `sign_reader.py`: camera, hand tracking, letters, text
- `hand_landmarker.task`: Google's MediaPipe hand model (7.8 MB)
- `fsl_alphabet.json`: the FSL A–Z alphabet learned from the Capstone
  `Collated` photos (4,160 hand samples, 26 letters). Remake it with
  `app/tool/export_fsl_dataset.py` after retraining.

## 1. Install on the Pi

Raspberry Pi OS Bookworm 64-bit (Python 3.11):

```bash
sudo apt install -y python3-picamera2 python3-numpy
sudo pip3 install --break-system-packages mediapipe
```

`mediapipe` is large. On a Pi Zero 2W (512 MB RAM), give it some swap first
if the install or the first run is killed:

```bash
sudo dphys-swapfile swapoff
sudo sed -i 's/^CONF_SWAPSIZE=.*/CONF_SWAPSIZE=1024/' /etc/dphys-swapfile
sudo dphys-swapfile setup && sudo dphys-swapfile swapon
```

## 2. Test it alone

Stop the service so the camera is free, then sign at the camera:

```bash
sudo systemctl stop visionlink
python3 sign_reader.py --test            # add --turns 1 (2, 3) if the picture is sideways
```

You should see the letter in view, a bar filling while you hold it, and the
text growing. Ctrl+C to stop, then `sudo systemctl start visionlink`.

## 3. Connect it to the service

In `visionlink_service.py`, next to the other handlers in `_handlers`:

```python
from sign_reader import SignReader

# send_to_phone(msg_dict) must send one message to the phone, the same way
# the service sends "done" or "settings". speak(text) must say text on the
# speakers, the same way the "speak" handler does.
sign = SignReader(send=send_to_phone, speak=speak)

_handlers["sign_on"] = lambda msg: sign.start(turns=msg.get("turns", 0),
                                              speak_words=msg.get("speak", False))
_handlers["sign_off"] = lambda msg: sign.stop()
for kind in ("sign_space", "sign_backspace", "sign_clear", "sign_teach", "sign_forget"):
    _handlers[kind] = sign.command
```

Adjust the two function names to whatever your service uses. The camera can
only be used by one thing at a time, so the app turns the camera stream off
before starting sign reading.

## Messages

Phone → glasses

| `type` | Extra fields | Does |
|---|---|---|
| `sign_on` | `turns` (0–3), `speak` (bool) | Start reading signs. Replies `sign_ready`. |
| `sign_off` | | Stop. Replies `sign_off`. |
| `sign_space` / `sign_backspace` / `sign_clear` | | Edit the text. |
| `sign_teach` | `letter` | Record 2 s of the current hand as that letter. Replies `sign_taught`. |
| `sign_forget` | optional `letter` | Forget taught signs (all, or one letter). |

Glasses → phone

| `type` | Fields |
|---|---|
| `sign` | `letter` (or null), `text`, `hand` (bool), `held` (0–1, how long the letter has been held), `conf` (0–1), `fps` |
| `sign_teaching` | `letter`, `recording` (bool), `hand` (bool) |
| `sign_taught` | `letter`, `added`, `count` |
| `error` | `for: "sign_on"`, `message` |

`sign` is sent at most 5 times a second, and only when something changes.

## Accuracy

With `fsl_alphabet.json`, all 26 letters (J and Z by their hand shape) are
read by a small neural network trained on the Capstone photos
(`app/tool/train_fsl_model.py`): about 99% correct on held-out photos with
simulated camera wobble, 97% with heavy wobble. Without the file, built-in rules
are used (much weaker). Letters taught from the app (Live → Teach) are saved
on the Pi in `sign_samples.json` and are checked first.
