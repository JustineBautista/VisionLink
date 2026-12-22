# VisionLink — first working version

Two parts that talk over Bluetooth Low Energy:

- `pi/` — Python service for the Raspberry Pi Zero 2W in the glasses
- `app/` — Flutter Android app

## What works in this version

| Feature | How |
|---|---|
| Connect phone ↔ glasses | BLE, always on, low power |
| Speak text on the glasses | Phone sends text → `espeak-ng` → I2S amps → speakers |
| Settings | Volume, speaking speed, voice (saved on the Pi); translation languages (saved on the phone) |
| Camera view | Pi starts its own Wi-Fi hotspot only while the camera screen is open, streams MJPEG |
| Translate text | Pi sends a photo → phone reads and translates it offline (Google ML Kit) → glasses speak the result |
| Translator tab | Type, paste, or scan text with the phone's own camera and see the translation live — works without the glasses; can speak the result on them when connected |
| Sign-language letters (Live tab) | Reads FSL fingerspelling A–Z from the glasses camera (streamed to the phone) or the phone camera, using the Capstone `Collated` dataset; shows the letter, confidence, status and text like the Capstone prototype |
| Glasses battery | Percent (red at 20 % and below, plug sign while charging) on the Glasses tab and the Live tab. Needs a battery board that reports it: see `pi/BATTERY.md` |
| No Wi-Fi reconnecting | Wi-Fi is off by default; the Pi never joins other networks |

## Hardware wiring

**Speakers.** The Pi must send its sound to the pins your amp is wired to, or you only hear static or hum. Set it with `sudo ./setup_speaker.sh pam8403` or `sudo ./setup_speaker.sh max98357a`, reboot, then test both speakers with `speaker-test -c 2 -t wav -l 1`.

| Amp board (pin labels) | Wiring | Setting |
|---|---|---|
| PAM8403 (L / R / GND) | GPIO18 (pin 12) → 270 Ω → node (33 nF to GND; 22–100 nF works) → 10 µF → L in + R in, GND (pin 14) → input G, 5V/GND → power with 470 µF across it. Never ground L− or R− | `pam8403` (Pi PWM sound on GPIO18) |
| MAX98357A (LRC / BCLK / DIN) | see below | `max98357a` (I2S) |

**MAX98357A: two amps share the same I2S lines:**

| MAX98357A | Pi Zero 2W |
|---|---|
| VIN | 5V (pin 2) |
| GND | GND (pin 6) |
| BCLK | GPIO18 (pin 12) |
| LRC | GPIO19 (pin 35) |
| DIN | GPIO21 (pin 40) |

Set one amp to the left channel and the other to the right using its **SD** pin. Check your amp board's guide for the exact wiring (on many boards it's a direct wire or a resistor between SD and VIN).

**Camera:** any Pi camera with the Pi Zero's narrow 22-pin ribbon cable (e.g. Camera Module 3 or v2).

## Set up the Pi

1. Flash **Raspberry Pi OS Lite (Bookworm, 64-bit)** and enable SSH.
2. Copy the `pi/` folder to the Pi, then:
   ```bash
   cd pi
   sudo SPEAKER=pam8403 ./install.sh     # or SPEAKER=max98357a, see Hardware wiring
   sudo reboot
   ```
3. Watch the logs: `journalctl -u visionlink -f`
4. Test the speakers alone: `espeak-ng "hello"`

> **If you use SSH over Wi-Fi**, Wi-Fi turns off when the service starts. While developing, edit `/etc/systemd/system/visionlink.service`, set `VISIONLINK_WIFI_ON_DEMAND=0`, then run `sudo systemctl daemon-reload && sudo systemctl restart visionlink`. Set it back to `1` when you're done.

## Set up the app

1. Create the Flutter project and copy the code in:
   ```bash
   flutter create --platforms=android visionlink_app
   ```
   Replace `visionlink_app/pubspec.yaml` and `visionlink_app/lib/` with the ones from `app/`.
2. Open `android/app/src/main/AndroidManifest.xml` and add everything from `app/android_setup/AndroidManifest_additions.xml`.
3. In `android/app/build.gradle` (or `build.gradle.kts`), set `minSdk = 24` (hand tracking needs Android 7.0+).
4. Connect your Android phone and run:
   ```bash
   flutter pub get
   flutter run
   ```
5. In the app: **Settings → Download language packs** (needs internet, do it once), then **Connect** → **Camera view and translate**.

**Connecting needs no other app** (no nRF Connect, no pairing in Android settings). The app finds the glasses by their VisionLink service, by a name containing "VisionLink", or as the glasses this phone used before. It also picks them up if Android or another app is already connected to them. After the first connection the phone remembers them and reconnects by itself when the app opens. If they aren't found, the app says what to check (glasses on, Location on for Android 11 and older, other apps like nRF Connect closed).

If `flutter pub get` reports a version conflict, run `flutter pub upgrade --major-versions`.

## How the two sides talk

BLE service `b8a3e000-4c1d-4f3a-9a2b-5c6d7e8f9a01`:

| Characteristic | UUID | Direction |
|---|---|---|
| Command | `b8a3e001-…` | phone → glasses (write) |
| Status | `b8a3e002-…` | glasses → phone (notify) |

Each message is one JSON object followed by a newline. Long messages are split across several BLE packets and joined back together on the other side.

**Phone → glasses**

| `type` | Extra fields | Reply |
|---|---|---|
| `ping` | | `pong` |
| `speak` | `text`, optional `voice`, `id` | `done` with the same `id` |
| `stop_speaking` | | |
| `get_settings` | | `settings` |
| `set_settings` | `settings: {volume, speed, voice}` | `settings` |
| `camera_on` | | `camera_ready` with `ssid`, `password`, `stream_url`, `photo_url` |
| `camera_off` | | `camera_off` |
| `get_battery` | | `battery` with `percent` (0–100 or `null`), `charging` |

**Glasses → phone:** `hello` (on connect), `settings`, `battery` (also sent by itself when the level changes), `done`, `pong`, `camera_ready`, `camera_off`, `error` (with `for` and `message`).

To add a new feature, add a handler in `_handlers` in `pi/visionlink_service.py` and send the matching message from the app.

## Known limits of this version

- Text reading supports Latin-alphabet languages only. Other scripts (Chinese, Japanese, Korean, Devanagari) need the matching ML Kit recognizer added.
- espeak-ng sounds robotic. `piper` sounds much better and can replace it in `pi/speech.py` later.
- The hotspot password is sent over unpaired BLE. That's fine for a prototype, but turn on BLE pairing before using this outside your own testing.
- The app isn't kept alive in the background yet, and phone notifications aren't forwarded yet. Those are the next steps.
