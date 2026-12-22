"""Wi-Fi control through NetworkManager (nmcli).

Wi-Fi is off by default. The Pi never joins other networks; it only starts its
own hotspot when the phone asks for camera view, and turns it off afterwards.
"""

import logging
import subprocess
import time

log = logging.getLogger(__name__)

IFACE = "wlan0"
CON_NAME = "VisionLinkHotspot"
HOST_IP = "10.42.0.1"  # NetworkManager's default address for a shared hotspot


def _nmcli(*args, check=True):
    return subprocess.run(
        ["nmcli", *args], capture_output=True, text=True, timeout=30, check=check
    )


def disable_autoconnect():
    """Stop the Pi from trying to join any saved Wi-Fi network by itself."""
    out = _nmcli("-t", "-f", "NAME,TYPE", "connection", "show", check=False).stdout
    for line in out.splitlines():
        name, _, ctype = line.rpartition(":")
        if ctype == "802-11-wireless":
            name = name.replace("\\:", ":")
            _nmcli("connection", "modify", name, "connection.autoconnect", "no", check=False)
            log.info("Auto-connect disabled for %r", name)


def radio(on: bool):
    _nmcli("radio", "wifi", "on" if on else "off", check=False)


def start(ssid: str, password: str, attempts: int = 3):
    """Turn the radio on and start the hotspot. Raises RuntimeError on failure."""
    radio(True)
    last_error = ""
    for attempt in range(attempts):
        result = _nmcli(
            "device", "wifi", "hotspot",
            "ifname", IFACE, "con-name", CON_NAME,
            "ssid", ssid, "password", password,
            check=False,
        )
        if result.returncode == 0:
            # Never bring the hotspot back on its own after a reboot.
            _nmcli("connection", "modify", CON_NAME, "connection.autoconnect", "no", check=False)
            log.info("Hotspot %r up", ssid)
            return
        last_error = (result.stderr or result.stdout).strip()
        time.sleep(2)  # the radio can take a moment to come up
    raise RuntimeError(f"hotspot failed: {last_error}")


def stop(radio_off: bool = True):
    _nmcli("connection", "down", CON_NAME, check=False)
    if radio_off:
        radio(False)
    log.info("Hotspot down")
