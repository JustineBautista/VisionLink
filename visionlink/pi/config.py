"""Settings stored on the glasses (JSON file), shared between the BLE service and speech."""

import json
import logging
import os
import secrets
import threading
from pathlib import Path

log = logging.getLogger(__name__)

CONFIG_DIR = Path(os.environ.get("VISIONLINK_CONFIG", Path.home() / ".config" / "visionlink"))

DEFAULTS = {
    "device_name": "VisionLink",
    "volume": 70,        # 0-100
    "speed": 160,        # words per minute for espeak-ng
    "voice": "en",       # espeak-ng voice code
    "hotspot_password": None,
}

# Values the phone is allowed to change, with validators.
_EDITABLE = {
    "volume": lambda v: max(0, min(100, int(v))),
    "speed": lambda v: max(80, min(400, int(v))),
    "voice": lambda v: str(v).strip()[:20] or "en",
}

_PRIVATE = {"hotspot_password"}


class Settings:
    def __init__(self, path: Path = CONFIG_DIR / "settings.json"):
        self.path = Path(path)
        self._lock = threading.Lock()
        self._data = dict(DEFAULTS)
        self._load()

    def _load(self):
        if self.path.exists():
            try:
                self._data.update(json.loads(self.path.read_text()))
            except (OSError, ValueError) as exc:
                log.warning("Could not read %s (%s); using defaults", self.path, exc)
        if not self._data.get("hotspot_password"):
            self._data["hotspot_password"] = secrets.token_urlsafe(9)  # 12 chars, WPA2 needs 8+
            self._save()

    def _save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self._data, indent=2))
        os.replace(tmp, self.path)

    def get(self, key):
        with self._lock:
            return self._data.get(key)

    def update(self, changes: dict) -> dict:
        with self._lock:
            for key, value in (changes or {}).items():
                if key in _EDITABLE:
                    try:
                        self._data[key] = _EDITABLE[key](value)
                    except (TypeError, ValueError):
                        raise ValueError(f"bad value for {key}: {value!r}")
            self._save()
        return self.public()

    def public(self) -> dict:
        """Settings safe to send to the phone."""
        with self._lock:
            return {k: v for k, v in self._data.items() if k not in _PRIVATE}
