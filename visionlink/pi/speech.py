"""Text-to-speech queue: espeak-ng makes the sound, aplay plays it on the speaker amp.

The sound goes to the ALSA device in VISIONLINK_AUDIO_DEVICE (default: the
Pi's default sound card, which setup_speaker.sh points at your amp). If
playback fails (no sound card, wrong device), the error is logged and the
phone is told "ok": false instead of a silent success.
"""

import logging
import os
import queue
import re
import subprocess
import threading

log = logging.getLogger(__name__)

MAX_TEXT = 4000  # characters per message
AUDIO_DEVICE = os.environ.get("VISIONLINK_AUDIO_DEVICE", "default")


def _unmute_default_card():
    """Turn every playback control on the default card up to 100% and unmute it.

    The loudness is then set by espeak-ng (the app's Volume slider), so a mixer
    left at 0% or muted can't make the speaker silent. Cards without mixer
    controls (the MAX98357A) are skipped.
    """
    try:
        out = subprocess.run(["amixer", "scontrols"], capture_output=True, text=True,
                             timeout=10).stdout
        for name in re.findall(r"'([^']+)'", out):
            subprocess.run(["amixer", "-q", "sset", name, "100%", "unmute"],
                           capture_output=True, timeout=10)
    except (OSError, subprocess.SubprocessError) as exc:
        log.warning("Could not set the speaker volume: %s", exc)


class Speaker:
    def __init__(self, settings):
        self.settings = settings
        self._queue = queue.Queue()
        self._procs = ()
        self._lock = threading.Lock()
        _unmute_default_card()
        threading.Thread(target=self._run, name="speaker", daemon=True).start()

    def say(self, text, voice=None, on_done=None):
        """Queue text. on_done(ok: bool) is called from the speaker thread."""
        text = (text or "").strip()[:MAX_TEXT]
        if text:
            self._queue.put((text, voice, on_done))

    def stop(self):
        """Drop anything queued and cut off what is playing now."""
        while True:
            try:
                self._queue.get_nowait()
            except queue.Empty:
                break
        with self._lock:
            for proc in self._procs:
                if proc.poll() is None:
                    proc.terminate()

    def _run(self):
        while True:
            text, voice, on_done = self._queue.get()
            default_voice = self.settings.get("voice")
            ok = self._speak(text, voice or default_voice)
            if not ok and voice and voice != default_voice:
                log.info("Voice %r failed, retrying with %r", voice, default_voice)
                ok = self._speak(text, default_voice)
            if on_done:
                try:
                    on_done(ok)
                except Exception:
                    log.exception("on_done callback failed")

    def _speak(self, text, voice):
        volume = int(self.settings.get("volume") or 0)
        espeak_cmd = [
            "espeak-ng", "--stdout",
            "-v", str(voice),
            "-s", str(self.settings.get("speed")),
            "-a", str(volume * 2),  # espeak amplitude is 0-200
        ]
        aplay_cmd = ["aplay", "-q", "-D", AUDIO_DEVICE]
        espeak = aplay = None
        try:
            with self._lock:
                espeak = subprocess.Popen(espeak_cmd, stdin=subprocess.PIPE,
                                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                aplay = subprocess.Popen(aplay_cmd, stdin=espeak.stdout,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
                espeak.stdout.close()  # aplay owns the pipe now
                self._procs = (espeak, aplay)
            # Text goes in on stdin so it can never be mistaken for an option.
            espeak.stdin.write(text.encode("utf-8"))
            espeak.stdin.close()
            _, err = aplay.communicate(timeout=300)
            espeak.wait(timeout=10)
            if aplay.returncode != 0:
                log.error("aplay could not play on %r: %s", AUDIO_DEVICE,
                          err.decode(errors="replace").strip() or f"exit {aplay.returncode}")
                return False
            return espeak.returncode == 0
        except subprocess.TimeoutExpired:
            for proc in (espeak, aplay):
                if proc:
                    proc.kill()
            return False
        except BrokenPipeError:
            log.error("espeak-ng stopped early (unknown voice %r?)", voice)
            return False
        except FileNotFoundError as exc:
            log.error("%s is not installed (sudo apt install espeak-ng alsa-utils)", exc.filename)
            return False
