#!/usr/bin/env python3
"""Battery level of the glasses, sent to the phone over Bluetooth.

A Raspberry Pi can't measure its own battery. The battery board (UPS HAT)
has to tell it. This file reads the common boards for the Pi Zero, picking
the first one it finds:

    pisugar   PiSugar 2 / 3 (needs pisugar-server running, the PiSugar default)
    max17048  boards with a MAX17048 / MAX17043 fuel gauge (I2C 0x36)
    ina219    Waveshare UPS HAT (C) for Pi Zero and similar (I2C 0x43, 0x42,
              0x41 or 0x40). Percent is worked out from the battery voltage.
    sysfs     any board with a Linux driver (/sys/class/power_supply)

Force one with VISIONLINK_BATTERY=pisugar|max17048|ina219|ina219:0x43|sysfs|none.
If an INA219 board shows "charging" the wrong way round, set
VISIONLINK_BATTERY_INVERT=1.

The phone gets:

    {"type": "battery", "percent": 87, "charging": false, "source": "ina219"}

every time the level changes (and at least once a minute), and as the reply
to {"type": "get_battery"}. With no battery board, "percent" is null.

Test it alone on the Pi:

    python3 battery.py           # prints the battery every few seconds

See BATTERY.md for the three lines that connect it to visionlink_service.py.
"""

from __future__ import annotations

import glob
import os
import socket
import statistics
import threading
import time
from collections import deque

READ_EVERY_S = 10  # how often the battery is read
SEND_AT_LEAST_EVERY_S = 60  # send even when nothing changed
SMOOTHING = 5  # readings in the median (the speakers make the voltage jump)

# Resting voltage of one Li-ion / LiPo cell -> percent left.
_CELL_CURVE = [
    (4.20, 100), (4.15, 95), (4.11, 90), (4.08, 85), (4.02, 80), (3.98, 75),
    (3.95, 70), (3.91, 65), (3.87, 60), (3.85, 55), (3.84, 50), (3.82, 45),
    (3.80, 40), (3.79, 35), (3.77, 30), (3.75, 25), (3.73, 20), (3.71, 15),
    (3.69, 10), (3.61, 5), (3.27, 0),
]


def percent_from_voltage(volts: float) -> float:
    """Percent left in a single Li-ion cell at [volts]."""
    if volts >= _CELL_CURVE[0][0]:
        return 100.0
    for (v_hi, p_hi), (v_lo, p_lo) in zip(_CELL_CURVE, _CELL_CURVE[1:]):
        if volts >= v_lo:
            return p_lo + (p_hi - p_lo) * (volts - v_lo) / (v_hi - v_lo)
    return 0.0


# ---------------------------------------------------------------- readers
# Each reader returns (percent 0-100, charging True/False/None), or raises.


def _smbus(bus=1):
    try:
        from smbus2 import SMBus
    except ImportError:
        from smbus import SMBus  # python3-smbus
    return SMBus(bus)


def _word_be(bus, addr, reg) -> int:
    """A 16-bit register sent high byte first (smbus reads it the other way)."""
    w = bus.read_word_data(addr, reg)
    return ((w & 0xFF) << 8) | (w >> 8)


class PiSugar:
    name = "pisugar"

    def _ask(self, command: str) -> str:
        with socket.create_connection(("127.0.0.1", 8423), timeout=2) as s:
            s.sendall((command + "\n").encode())
            return s.recv(256).decode().strip()

    def read(self):
        # Replies look like "battery: 87.53" and "battery_charging: true".
        percent = float(self._ask("get battery").split(":", 1)[1])
        try:
            charging = self._ask("get battery_charging").split(":", 1)[1].strip() == "true"
        except Exception:
            charging = None
        return percent, charging


class Max17048:
    name = "max17048"
    ADDR = 0x36

    def __init__(self):
        self.bus = _smbus()

    def read(self):
        soc = _word_be(self.bus, self.ADDR, 0x04)  # high byte = %, low byte = 1/256 %
        percent = soc / 256.0
        if not 0 <= percent <= 110:
            raise ValueError(f"not a fuel gauge (SOC {percent})")
        charging = None
        try:
            crate = _word_be(self.bus, self.ADDR, 0x16)  # MAX17048 only, %/hour
            if crate >= 0x8000:
                crate -= 0x10000
            charging = crate * 0.208 > 0.5
        except OSError:
            pass
        return percent, charging


class Ina219:
    name = "ina219"
    ADDRESSES = (0x43, 0x42, 0x41, 0x40)

    def __init__(self, addr: int | None = None):
        self.bus = _smbus()
        self.invert = os.environ.get("VISIONLINK_BATTERY_INVERT") == "1"
        for a in ([addr] if addr else self.ADDRESSES):
            try:
                self.bus.read_word_data(a, 0x02)
                self.addr = a
                break
            except OSError:
                continue
        else:
            raise OSError("no INA219 found")

    def read(self):
        bus_v = (_word_be(self.bus, self.addr, 0x02) >> 3) * 0.004  # 4 mV steps
        if not 2.5 < bus_v < 4.5:
            raise ValueError(f"battery voltage looks wrong ({bus_v:.2f} V)")
        shunt = _word_be(self.bus, self.addr, 0x01)  # 10 uV steps, signed
        if shunt >= 0x8000:
            shunt -= 0x10000
        shunt_mv = shunt * 0.01
        if self.invert:
            shunt_mv = -shunt_mv
        # Current flowing into the battery: charging (> about 5 mA on a 0.1 ohm shunt).
        charging = shunt_mv > 0.5
        return percent_from_voltage(bus_v), charging


class Sysfs:
    name = "sysfs"

    def __init__(self):
        for path in glob.glob("/sys/class/power_supply/*"):
            try:
                with open(os.path.join(path, "type")) as f:
                    if f.read().strip() != "Battery":
                        continue
                if os.path.exists(os.path.join(path, "capacity")):
                    self.path = path
                    return
            except OSError:
                continue
        raise OSError("no battery in /sys/class/power_supply")

    def read(self):
        with open(os.path.join(self.path, "capacity")) as f:
            percent = float(f.read().strip())
        charging = None
        try:
            with open(os.path.join(self.path, "status")) as f:
                status = f.read().strip()
            charging = status in ("Charging", "Full")
        except OSError:
            pass
        return percent, charging


def find_battery():
    """The first battery board that answers, or None."""
    choice = os.environ.get("VISIONLINK_BATTERY", "").strip().lower()
    if choice == "none":
        return None
    makers = {
        "pisugar": PiSugar,
        "max17048": Max17048,
        "ina219": Ina219,
        "sysfs": Sysfs,
    }
    if choice.startswith("ina219:"):
        options = [lambda: Ina219(int(choice.split(":", 1)[1], 0))]
    elif choice in makers:
        options = [makers[choice]]
    else:
        options = [PiSugar, Max17048, Ina219, Sysfs]
    for make in options:
        try:
            reader = make()
            reader.read()
            return reader
        except Exception:
            continue
    return None


# ----------------------------------------------------------------- monitor


class BatteryMonitor:
    """Reads the battery in the background and sends it to the phone.

    send(dict) is called with each {"type": "battery", ...} message.
    """

    def __init__(self, send):
        self._send = send
        self._reader = None
        self._readings: deque[float] = deque(maxlen=SMOOTHING)
        self._percent: int | None = None
        self._charging: bool | None = None
        self._last_sent: tuple | None = None
        self._last_sent_at = 0.0
        self._lock = threading.Lock()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None

    def start(self):
        if self._thread and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="battery", daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()

    def message(self) -> dict:
        with self._lock:
            return {
                "type": "battery",
                "percent": self._percent,
                "charging": self._charging,
                "source": self._reader.name if self._reader else "none",
            }

    def send_now(self, _msg=None):
        """Handler for {"type": "get_battery"}: send the level right away."""
        self._send_message(self.message())

    def _send_message(self, msg):
        try:
            self._send(msg)
            self._last_sent = (msg["percent"], msg["charging"])
            self._last_sent_at = time.monotonic()
        except Exception:
            pass  # phone not connected; it asks again when it connects

    def _read_once(self):
        if self._reader is None:
            self._reader = find_battery()
            if self._reader is None:
                return
        try:
            raw, charging = self._reader.read()
        except Exception:
            self._reader = None  # board unplugged or busy; look again next time
            return
        with self._lock:
            if charging != self._charging:
                self._readings.clear()  # plugging in makes the voltage jump
            self._readings.append(max(0.0, min(100.0, raw)))
            level = round(statistics.median(self._readings))
            # While running on battery, don't let noise push the level back up.
            if (self._percent is not None and charging is False and self._charging is False
                    and level > self._percent and level - self._percent < 3):
                level = self._percent
            self._percent = level
            self._charging = charging

    def _run(self):
        while not self._stop.is_set():
            self._read_once()
            msg = self.message()
            changed = (msg["percent"], msg["charging"]) != self._last_sent
            if changed or time.monotonic() - self._last_sent_at > SEND_AT_LEAST_EVERY_S:
                self._send_message(msg)
            self._stop.wait(READ_EVERY_S)


if __name__ == "__main__":
    reader = find_battery()
    if reader is None:
        print("No battery board found. Is I2C on (sudo raspi-config > Interface"
              " Options > I2C) and is pisugar-server running, if you use a PiSugar?")
        raise SystemExit(1)
    print(f"Battery board: {reader.name}")
    while True:
        percent, charging = reader.read()
        state = {True: "charging", False: "on battery", None: "charging unknown"}[charging]
        print(f"{percent:5.1f} %  {state}")
        time.sleep(3)
