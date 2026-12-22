<p align="center">
  <img src="visionlink/branding/visionlink_logo_wordmark.png" alt="VisionLink Logo" width="420" />
</p>

# VisionLink

VisionLink is a wearable assistive smart-glasses system combining a **Raspberry Pi Zero 2W** embedded service with a **Flutter Android** companion app. It provides real-time **Filipino Sign Language (FSL) A–Z fingerspelling recognition**, **on-device OCR & translation**, **text-to-speech playback** on the glasses' speakers, and **battery monitoring** over Bluetooth Low Energy (BLE) with on-demand Wi-Fi video streaming.

---

## System Architecture

```mermaid
flowchart LR
    subgraph Glasses["Smart Glasses (Raspberry Pi Zero 2W)"]
        BLE["BLE GATT Server\nvisionlink_service.py"]
        TTS["espeak-ng + aplay\nspeech.py"]
        CAM["Picamera2 MJPEG\ncamera_stream.py (:8000)"]
        AP["On-demand Wi-Fi AP\nhotspot.py (10.42.0.1)"]
        BAT["Battery Monitor\nbattery.py"]
        OPT["Optional On-Pi Reader\nsign_reader.py"]
    end

    subgraph Phone["Android Companion App (Flutter)"]
        LINK["VisionLinkLink\nBLE JSON-lines"]
        GCAM["GlassesCamera\nWi-Fi + MJPEG Client"]
        MP["MediaPipe Hand Tracking\nHandTracker.kt"]
        MLP["FSL MLP Classifier\nFslModel + LetterSpeller"]
        DICT["FSL Word Dictionary\nFslDictionary"]
        OCR["ML Kit OCR & Translate\nTextTranslator"]
        UI["4-Tab UI\nLive / History / Glasses / Settings"]
    end

    LINK <-->|"BLE JSON lines\nService b8a3e000-..."| BLE
    BLE --> TTS
    BLE --> BAT
    BLE --> AP
    BLE --> CAM
    CAM -->|"HTTP MJPEG / JPEG\n/stream.mjpg, /photo.jpg"| GCAM
    GCAM --> MP
    MP --> MLP
    MLP --> DICT
    DICT --> UI
    GCAM --> OCR
    OCR --> UI
    UI --> LINK
    OPT -.->|"Optional standalone mode"| CAM
```

**Design highlights:**
- **Always-on, low-power BLE** handles commands, speech, settings, battery updates, and camera lifecycle.
- **Wi-Fi stays off by default** (`VISIONLINK_WIFI_ON_DEMAND=1`). The Pi never joins external networks; it spins up its own WPA2 hotspot (`VisionLink-XXXX`) only while a camera view is active, streaming at **1024×768 @ 15 fps** to avoid starving the shared Wi-Fi/BT radio.
- **All AI inference runs on the phone** (MediaPipe hand landmarks via Kotlin `MethodChannel`, FSL neural network, and Google ML Kit OCR/translation), keeping the Pi Zero 2W lightweight.

---

## Repository Structure

```text
visionlink/
├── README.md                          # Earlier first-version overview
├── app.zip / pi.zip                   # Packaged snapshots
├── branding/
│   ├── visionlink_logo.png
│   ├── visionlink_logo_wordmark.png
│   └── intro_preview.gif
├── wiring/
│   ├── pam8403_battery_switch.png     # PAM8403 analog amp + battery switch diagram
│   └── max98357a_battery_switch.png   # MAX98357A I2S amp + battery switch diagram
├── pi/                                # Raspberry Pi Zero 2W Python service
│   ├── visionlink_service.py          # BLE GATT server & command dispatcher
│   ├── config.py                      # Persistent settings (~/.config/visionlink/settings.json)
│   ├── speech.py                      # Queued espeak-ng -> aplay audio playback
│   ├── hotspot.py                     # NetworkManager (nmcli) on-demand Wi-Fi AP
│   ├── camera_stream.py               # Hardware MJPEG HTTP server (/stream.mjpg, /photo.jpg)
│   ├── battery.py                     # Multi-board battery monitor (PiSugar/MAX17048/INA219/sysfs)
│   ├── sign_reader.py                 # Optional standalone Pi-side FSL reader
│   ├── hand_landmarker.task           # MediaPipe hand landmarker model (for sign_reader.py)
│   ├── fsl_alphabet.json              # FSL MLP model copy for Pi-side reading
│   ├── install.sh                     # Dependency installation & service setup
│   ├── setup_speaker.sh               # Boot config audio switcher (pam8403 | max98357a)
│   ├── update_pi.ps1                  # Windows PowerShell deploy + reboot script
│   ├── BATTERY.md                     # Detailed battery hardware & env var guide
│   └── SIGN_LANGUAGE.md               # Optional on-Pi sign recognition guide
└── app/                               # Flutter Android companion app
    ├── pubspec.yaml                   # Dependencies, assets, and Exo2 font
    ├── HOW_TO_INSTALL.txt             # Manual Flutter project copy instructions
    ├── android_setup/                 # Reference AndroidManifest files
    ├── android/app/src/main/
    │   ├── assets/gesture_recognizer.task
    │   └── kotlin/com/example/visionlink_app/
    │       ├── MainActivity.kt        # MethodChannels: visionlink/hands, visionlink/system
    │       └── HandTracker.kt         # Native MediaPipe GestureRecognizer (VIDEO mode)
    ├── assets/
    │   ├── fsl_alphabet.json          # FSL A–Z MLP model (v3, mirror-invariant)
    │   ├── fsl_words.json             # 68 Filipino/English words + confusion pairs
    │   ├── fsl_learn/                 # 26 reference sign images (A.jpg–Z.jpg)
    │   └── fonts/                     # Exo 2 font + OFL license
    ├── lib/
    │   ├── main.dart                  # App entry point & state initialization
    │   ├── protocol.dart              # Shared BLE GATT UUIDs
    │   ├── visionlink_link.dart       # BLE scanner, MTU chunking, auto-reconnect, battery poll
    │   ├── glasses_camera.dart        # Wi-Fi hotspot joiner & MJPEG frame splitter
    │   ├── translator.dart            # Offline ML Kit Latin OCR & translation (+ cache)
    │   ├── app_state.dart             # AppPrefs & HistoryStore (SharedPreferences)
    │   ├── theme.dart / widgets.dart / language_widgets.dart
    │   ├── intro/                     # Intro screen & animated logo
    │   ├── sign/
    │   │   ├── hand_tracker.dart      # Dart bridge to visionlink/hands MethodChannel
    │   │   ├── fsl_model.dart         # Pure-Dart MLP / k-NN classifier
    │   │   ├── sign_classifier.dart   # Hand normalization, user-taught samples, classifier
    │   │   ├── letter_speller.dart    # Temporal smoothing, hold/slide debounce, word spacing
    │   │   ├── fsl_dictionary.dart    # Word lookup & confusion-weighted autocorrect
    │   │   └── fsl_lessons.dart       # A–Z signing tips & reference photo paths
    │   └── screens/
    │       ├── main_shell.dart        # 4-tab shell: Live, History, Glasses, Settings
    │       ├── sign_screen.dart       # Live FSL recognition (phone or glasses camera)
    │       ├── history_screen.dart    # Searchable, filterable conversation log
    │       ├── glasses_screen.dart    # Pairing, battery, speaker test, camera, hotspot info, sliders
    │       ├── settings_screen.dart   # Speech toggles, caption size, history privacy
    │       ├── camera_screen.dart     # Glasses camera live OCR + translation overlay
    │       ├── camera_translator_screen.dart  # Standalone phone camera subtitle translator
    │       └── translate_screen.dart  # Standalone text/photo translator screen
    ├── test/
    │   ├── fsl_dictionary_test.dart
    │   ├── fsl_model_test.dart        # Verifies Dart MLP against test/fixtures/*.json
    │   ├── letter_speller_test.dart
    │   └── mjpeg_splitter_test.dart
    └── tool/                          # Python FSL dataset, training & eval pipeline
        ├── collect_fsl_samples.py     # Record webcam hand landmarks to CSV (incl. NOTHING)
        ├── train_fsl_model.py         # Train augmented, mirror-invariant MLP -> JSON
        ├── evaluate_fsl_model.py      # Evaluate model JSON against recorded CSVs
        ├── export_fsl_words.py        # Export dictionary words + confusion pairs
        └── export_fsl_dataset.py      # Legacy k-NN exporter (superseded by train_fsl_model.py)
```

---

## Features

| Area | Capabilities |
|---|---|
| **Live tab** (`sign_screen.dart`) | Reads FSL A–Z fingerspelling from either the **glasses camera** (over Wi-Fi MJPEG) or the **phone camera**. Uses MediaPipe hand landmarks, a mirror-invariant MLP classifier, user-taught sign samples (saved locally), temporal smoothing & slide detection (`LetterSpeller`), and dictionary lookup with typo/confusion correction. Includes A–Z learning tips and reference photos. |
| **History tab** (`history_screen.dart`) | Chronological log of recognized signs, camera reads/translations, and spoken replies (up to 300 entries). Supports search, filtering (`All`, `Read & translated`, `You said`), and local deletion. |
| **Glasses tab** (`glasses_screen.dart`) | Auto-discovery & auto-reconnect over BLE (no pairing app required). Displays connection status, volume, speaking speed, and battery level (red ≤ 20%, plug icon when charging). Provides **Read signs with the glasses**, **Test the speakers**, **Say something** (custom TTS), **Glasses camera** (OCR + translation overlay via `camera_screen.dart`), **Glasses Wi-Fi** credentials (for laptop SSH/updates while active), **Volume** (0–100) and **Speaking speed** (80–300 wpm) sliders, and **Disconnect**. |
| **Settings tab** (`settings_screen.dart`) | Toggles for **Say each letter** and **Auto speak aloud**, **Caption size** (`Small`, `Medium`, `Large`), **Save conversation history**, and **Clear history**. |
| **Standalone Translator screens** | `camera_translator_screen.dart` and `translate_screen.dart` implement offline phone-only live OCR/translation and typed/photo translation using Google ML Kit (not currently mounted as top-level tabs in `MainShell`). |

---

## Hardware & Wiring

### Audio Amplifier Options

Configure the matching overlay with `sudo ./setup_speaker.sh pam8403` or `sudo ./setup_speaker.sh max98357a`, then reboot and run `speaker-test -c 2 -t wav -l 1`.

| Amplifier | Wiring to Raspberry Pi Zero 2W | Script Arg |
|---|---|---|
| **PAM8403** (analog, `L` / `R` / `GND`) | `GPIO18` (pin 12) → 270 Ω → node (33 nF to GND; 22–100 nF works) → 10 µF → `L in` + `R in`; `GND` (pin 14) → input `G`; 5V/GND power with 470 µF cap across it. Never ground `L−` or `R−`. | `pam8403` (PWM audio) |
| **MAX98357A** (I2S, dual amps) | `VIN` → 5V (pin 2), `GND` → GND (pin 6), `BCLK` → `GPIO18` (pin 12), `LRC` → `GPIO19` (pin 35), `DIN` → `GPIO21` (pin 40). Configure left/right channel on each amp via its `SD` pin. | `max98357a` (I2S audio) |

Wiring diagrams:
- [pam8403_battery_switch.png](visionlink/wiring/pam8403_battery_switch.png)
- [max98357a_battery_switch.png](visionlink/wiring/max98357a_battery_switch.png)

### Camera & Battery

- **Camera:** Raspberry Pi Camera Module (e.g., v2 or Camera Module 3) using the Pi Zero's narrow 22-pin ribbon cable.
- **Battery telemetry:** Supported automatically via `battery.py` (polls every 10 s with 5-sample median smoothing, reports on change and at least every 60 s). Auto-detection order:
  1. **PiSugar 2 / 3** (`pisugar-server` on `127.0.0.1:8423`)
  2. **MAX17048 / MAX17043** fuel gauge (I2C `0x36`)
  3. **INA219** boards such as Waveshare UPS HAT (C) (I2C `0x43`, `0x42`, `0x41`, `0x40`)
  4. **Linux sysfs** (`/sys/class/power_supply/*`)
  
  See [BATTERY.md](visionlink/pi/BATTERY.md) for wiring and testing details. Plain USB power banks cannot report charge level (`percent: null`).

---

## Setup & Deployment

### 1. Raspberry Pi Service (`visionlink/pi/`)

1. Flash **Raspberry Pi OS Lite (Bookworm, 64-bit)** and enable SSH.
2. Copy `visionlink/pi/` to the Pi and install:
   ```bash
   cd pi
   sudo SPEAKER=pam8403 ./install.sh   # or SPEAKER=max98357a
   sudo reboot
   ```
   > **Note:** `install.sh` copies `visionlink.service` to `/etc/systemd/system/visionlink.service`, which is not currently included in `visionlink/pi/`. Ensure you provide that systemd unit file (running `python3 /opt/visionlink/visionlink_service.py`) before running `install.sh`.
3. Verify logs and audio:
   ```bash
   journalctl -u visionlink -f
   espeak-ng "hello"
   speaker-test -c 2 -t wav -l 1
   python3 battery.py
   ```

#### Deploying Updates from Windows

When your laptop can reach the Pi (same LAN or while joined to the glasses' `VisionLink-XXXX` hotspot at `10.42.0.1` during camera view):

```powershell
cd visionlink\pi
.\update_pi.ps1 -Amp pam8403                        # or -Amp max98357a
.\update_pi.ps1 -Amp pam8403 -PiAddress 192.168.1.30 -PiUser visionlink
```

#### Environment Variables (Pi Service)

| Variable | Default | Purpose |
|---|---|---|
| `VISIONLINK_WIFI_ON_DEMAND` | `1` | When `1`, disables Wi-Fi auto-connect and powers off `wlan0` except during camera streaming. Set to `0` while developing over Wi-Fi SSH. |
| `VISIONLINK_CONFIG` | `~/.config/visionlink` | Directory storing `settings.json` (device name, volume, speed, voice, generated WPA2 hotspot password). |
| `VISIONLINK_AUDIO_DEVICE` | `default` | ALSA device passed to `aplay -D`. |
| `VISIONLINK_BATTERY` | *(auto)* | Force a battery backend: `pisugar`, `max17048`, `ina219`, `ina219:0x43`, `sysfs`, or `none`. |
| `VISIONLINK_BATTERY_INVERT` | `0` | Set to `1` if an INA219 board reports charging polarity backwards. |
| `VISIONLINK_SIGN_SAMPLES` | `./sign_samples.json` | Path for user-taught signs in optional `sign_reader.py`. |

#### Optional Standalone On-Pi Sign Reader

The app already performs FSL recognition on the phone using the Pi's camera stream. If you want to test sign reading directly on the Pi, see [SIGN_LANGUAGE.md](visionlink/pi/SIGN_LANGUAGE.md).

---

### 2. Android Companion App (`visionlink/app/`)

**Requirements:** Flutter SDK (Dart `>=3.3.0 <4.0.0`), Android SDK with `minSdk = 24` (Android 7.0+), physical Android device with BLE.

```bash
cd visionlink/app
flutter pub get
flutter run
```

**Important Android build notes** (already configured in `android/app/build.gradle.kts`):
- `minSdk = 24` (required by MediaPipe)
- `androidResources.noCompress += "task"` (MediaPipe reads `gesture_recognizer.task` uncompressed from the APK)
- `isMinifyEnabled = false` / `isShrinkResources = false` on release builds (prevents R8 from breaking MediaPipe reflective class lookups)
- Required permissions (`android_setup/AndroidManifest.xml`): `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `ACCESS_FINE_LOCATION`, `NEARBY_WIFI_DEVICES`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_STATE`, `ACCESS_NETWORK_STATE`, `CHANGE_NETWORK_STATE`, `INTERNET`, and `usesCleartextTraffic="true"` (for local HTTP MJPEG stream at `10.42.0.1:8000`).

#### Running Dart Tests

```bash
cd visionlink/app
flutter test
```

Covers dictionary matching/autocorrect (`fsl_dictionary_test.dart`), Dart-vs-Python MLP parity (`fsl_model_test.dart`), letter debouncing/sliding (`letter_speller_test.dart`), and MJPEG stream splitting (`mjpeg_splitter_test.dart`).

---

## Communication Protocol

### BLE GATT Service

- **Service UUID:** `b8a3e000-4c1d-4f3a-9a2b-5c6d7e8f9a01`
- **Command Characteristic (Phone → Glasses, write / write-without-response):** `b8a3e001-4c1d-4f3a-9a2b-5c6d7e8f9a01`
- **Status Characteristic (Glasses → Phone, notify):** `b8a3e002-4c1d-4f3a-9a2b-5c6d7e8f9a01`

**Framing:** Each message is one UTF-8 JSON object terminated by `\n`. The Pi starts with 20-byte notification chunks until the phone sends its negotiated `mtu` (chunks capped at `min(180, mtu - 3)` bytes, paced at 15 ms). Incoming messages over 16 KB are dropped.

#### Phone → Glasses

| `type` | Fields | Reply |
|---|---|---|
| `ping` | — | `pong` |
| `mtu` | `mtu` (int) | *(updates notification chunk size)* |
| `speak` | `text`, optional `voice`, optional `id` | `done` (`id`, `ok`, optional `message`) |
| `stop_speaking` | — | — |
| `get_settings` | — | `settings` |
| `set_settings` | `settings: {volume, speed, voice}` | `settings` |
| `camera_on` | — | `camera_ready` (`ssid`, `password`, `stream_url`, `photo_url`) |
| `camera_off` | — | `camera_off` |
| `get_battery` | — | `battery` |

#### Glasses → Phone

| `type` | Fields | When sent |
|---|---|---|
| `hello` | `ssid` | On BLE status subscribe |
| `settings` | `settings: {device_name, volume, speed, voice}` | On subscribe, `get_settings`, `set_settings` |
| `battery` | `percent` (0–100 or `null`), `charging` (`true`/`false`/`null`), `source` | On subscribe, `get_battery`, on change, and every 60 s |
| `done` | `id`, `ok`, optional `message` | When `speak` finishes (or fails) |
| `pong` | — | Reply to `ping` |
| `camera_ready` | `ssid`, `password`, `stream_url`, `photo_url` | After hotspot and MJPEG server start |
| `camera_off` | — | After hotspot and camera stop (also triggered on disconnect) |
| `error` | `for`, `message` | On malformed JSON, unknown command, or handler exception |

### On-Demand Camera HTTP Endpoints

Served on `http://10.42.0.1:8000` while the hotspot is active:

| Endpoint | Response | Description |
|---|---|---|
| `GET /stream.mjpg` | `multipart/x-mixed-replace; boundary=FRAME` | Live MJPEG stream (1024×768 @ 15 fps) |
| `GET /photo.jpg` | `image/jpeg` | Latest single frame (used for OCR/translation) |

---

## FSL Recognition & Training Pipeline

Both the phone (`app/assets/fsl_alphabet.json`) and optional Pi reader (`pi/fsl_alphabet.json`) use the same **v3 mirror-invariant MLP model**:
- **Input:** 83 features = 63 canonical joint coordinates (wrist-origin, aspect-corrected, left hands mirrored, normalized by max distance) + 20 weighted geometric measurements (`× 1.5`).
- **Classes:** 26 letters (`A`–`Z`, with `J`/`Z` recognized by hand shape).
- **Thresholds:** `minConfidence: 0.8`, `minMargin: 0.1`.
- **Word dictionary:** `app/assets/fsl_words.json` contains **68** Filipino/English word entries plus model confusion pairs used by `FslDictionary` for weighted typo correction.

Tools in `visionlink/app/tool/`:

```bash
# 1. Record custom webcam samples (press 0 for NOTHING, A–Z for letters, SPACE to record)
python collect_fsl_samples.py my_signs.csv --camera 0

# 2. Train augmented mirror-invariant MLP (updates app/assets/, pi/, and test/fixtures/)
python train_fsl_model.py <collated_alphabet_landmarks.npz> --extra my_signs.csv --eval

# 3. Evaluate the deployed JSON model on recorded CSV data
python evaluate_fsl_model.py my_test_signs.csv --model ../assets/fsl_alphabet.json

# 4. Export dictionary words and held-out confusion pairs
python export_fsl_words.py <path_to_fsl_dictionary.py> --npz <collated_alphabet_landmarks.npz>
```

---

## Known Limitations

- **Latin-script OCR only:** `TextTranslator` configures ML Kit with `TextRecognitionScript.latin`. Other scripts (Chinese, Japanese, Korean, Devanagari) require adding the corresponding recognizer.
- **Robotic TTS voice:** `espeak-ng` is used for zero-dependency offline speech on the Pi Zero 2W. Replacing it with Piper in `pi/speech.py` would improve naturalness.
- **Unpaired BLE:** The hotspot password is transmitted over unpaired BLE notifications—acceptable for prototyping, but BLE bonding/pairing should be enabled before wider use.
- **Foreground execution:** Background keep-alive and phone notification forwarding are not yet implemented.
- **Release signing:** Android release builds currently use the debug signing config in `android/app/build.gradle.kts`.
