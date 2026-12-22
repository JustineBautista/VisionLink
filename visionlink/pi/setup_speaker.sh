#!/usr/bin/env bash
# Points the Pi's sound at the speaker amp on the glasses. Run ONE of:
#
#   sudo ./setup_speaker.sh pam8403     # PAM8403 analog amp (pins L / R / GND)
#                                        #   GPIO18 (pin 12) -> RC filter -> PAM8403 L in + R in
#                                        #   GND (pin 14) -> PAM8403 input G
#   sudo ./setup_speaker.sh max98357a   # MAX98357A I2S amps (pins LRC / BCLK / DIN)
#                                        #   BCLK GPIO18 (pin 12), LRC GPIO19 (pin 35),
#                                        #   DIN GPIO21 (pin 40)
#
# Sending the sound to the wrong pins gives only static or hum: the amp then
# amplifies an input with nothing on it. This removes the other amp's
# settings, so the two can't clash. A backup of config.txt is kept.
# Reboot afterwards, then test both speakers:  speaker-test -c 2 -t wav -l 1
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
  echo "Please run with sudo: sudo ./setup_speaker.sh pam8403|max98357a"
  exit 1
fi

AMP="${1:-}"
case "$AMP" in
  pam8403|max98357a) ;;
  *)
    echo "Usage: sudo ./setup_speaker.sh pam8403|max98357a"
    echo "  pam8403    amp board with pins L / R / GND (analog, wired to GPIO18 pin 12)"
    echo "  max98357a  amp board with pins LRC / BCLK / DIN (I2S, GPIO18/19/21)"
    exit 1
    ;;
esac

CONFIG=/boot/firmware/config.txt
[ -f "$CONFIG" ] || CONFIG=/boot/config.txt
cp "$CONFIG" "$CONFIG.visionlink-backup"
echo "==> Backed up $CONFIG to $CONFIG.visionlink-backup"

# Forget earlier speaker settings (either amp).
sed -i \
  -e '/^dtoverlay=max98357a/d' \
  -e '/^dtoverlay=hifiberry-dac/d' \
  -e '/^dtoverlay=audremap/d' \
  -e '/^dtparam=i2s=on/d' \
  -e '/^# VisionLink audio/d' \
  -e '/^# VisionLink: PWM audio/d' \
  "$CONFIG"

# HDMI sound off, so the amp is the only (and so the default) sound card.
sed -i 's/^dtoverlay=vc4-kms-v3d$/dtoverlay=vc4-kms-v3d,noaudio/' "$CONFIG"

set_audio_param() {
  if grep -qE '^#?dtparam=audio=' "$CONFIG"; then
    sed -i -E "s/^#?dtparam=audio=.*/dtparam=audio=$1/" "$CONFIG"
  else
    echo "dtparam=audio=$1" >> "$CONFIG"
  fi
}

if [ "$AMP" = pam8403 ]; then
  echo "==> PAM8403: Pi sound (PWM) on GPIO18 (pin 12)"
  set_audio_param on
  printf '\n[all]\n# VisionLink audio: PWM sound on GPIO18 (pin 12) -> PAM8403\ndtoverlay=audremap,pins_18_19\n' >> "$CONFIG"
else
  echo "==> MAX98357A: I2S sound on GPIO18 / GPIO19 / GPIO21"
  set_audio_param off
  printf '\n[all]\n# VisionLink audio: I2S on GPIO18/19/21 -> MAX98357A\ndtparam=i2s=on\ndtoverlay=max98357a\n' >> "$CONFIG"
fi

# A leftover /etc/asound.conf can send the sound to a card that isn't there.
if [ -f /etc/asound.conf ]; then
  mv /etc/asound.conf /etc/asound.conf.visionlink-backup
  echo "==> Moved the old /etc/asound.conf to /etc/asound.conf.visionlink-backup"
fi

echo
echo "Done. Now reboot:  sudo reboot"
echo "Then check the sound card:   aplay -l"
echo "And test both speakers:      speaker-test -c 2 -t wav -l 1"
echo "(with L in and R in joined you hear one of \"Front Left\" / \"Front Right\", on both speakers)"
