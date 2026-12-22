#!/usr/bin/env bash
# Installs the VisionLink service on Raspberry Pi OS Bookworm (Lite is fine).
# Run from this folder:
#   sudo SPEAKER=pam8403 ./install.sh     # PAM8403 analog amp on GPIO18 pin 12 (pins L / R / GND)
#   sudo SPEAKER=max98357a ./install.sh   # MAX98357A I2S amps (pins LRC / BCLK / DIN)
# Without SPEAKER, the glasses' wiring is used: PAM8403 on GPIO18 (pin 12).
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
  echo "Please run with sudo: sudo SPEAKER=pam8403 ./install.sh"
  exit 1
fi

cd "$(dirname "$0")"

echo "==> Installing packages"
apt-get update
apt-get install -y python3-dbus python3-gi python3-picamera2 espeak-ng alsa-utils \
  network-manager bluez python3-smbus2 i2c-tools
pip3 install --break-system-packages bluezero

echo "==> Copying service files"
install -d /opt/visionlink /etc/visionlink
install -m 644 config.py speech.py hotspot.py camera_stream.py battery.py /opt/visionlink/
install -m 755 visionlink_service.py /opt/visionlink/
install -m 644 visionlink.service /etc/systemd/system/visionlink.service

echo "==> Speaker amp"
CONFIG=/boot/firmware/config.txt
[ -f "$CONFIG" ] || CONFIG=/boot/config.txt
if [ -n "${SPEAKER:-}" ]; then
  bash setup_speaker.sh "$SPEAKER"
else
  bash setup_speaker.sh pam8403
fi

echo "==> Turning on I2C (battery board)"
if command -v raspi-config >/dev/null; then
  raspi-config nonint do_i2c 0 || true
fi

echo "==> Starting the service"
systemctl daemon-reload
systemctl enable visionlink.service

echo
echo "Done. Reboot now (sudo reboot) to turn on the speaker amp."
echo "After reboot, check it with:  journalctl -u visionlink -f"
echo "Test the speakers alone with: speaker-test -c 2 -t wav -l 1"
echo
echo "NOTE: Wi-Fi will switch off when the service starts. If you use SSH over"
echo "Wi-Fi, set VISIONLINK_WIFI_ON_DEMAND=0 in /etc/systemd/system/visionlink.service first."
