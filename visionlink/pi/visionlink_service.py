#!/usr/bin/env python3
"""VisionLink glasses service.

Runs a BLE GATT server the Flutter app connects to:
  Command characteristic  phone -> glasses (write)   JSON lines
  Status characteristic   glasses -> phone (notify)  JSON lines
Every message is one JSON object followed by "\n", split into chunks when it
is bigger than one BLE packet.
"""

import collections
import json
import logging
import os
import queue
import signal
import sys
import threading

from bluezero import adapter, peripheral
from gi.repository import GLib

import camera_stream
import hotspot
from battery import BatteryMonitor
from config import Settings
from speech import Speaker

SERVICE_UUID = "b8a3e000-4c1d-4f3a-9a2b-5c6d7e8f9a01"
COMMAND_UUID = "b8a3e001-4c1d-4f3a-9a2b-5c6d7e8f9a01"
STATUS_UUID = "b8a3e002-4c1d-4f3a-9a2b-5c6d7e8f9a01"

NOTIFY_CHUNK_MAX = 180    # most bytes per notification (after the phone tells its MTU)
NOTIFY_CHUNK_MIN = 20     # fits any BLE link, used until the phone tells its MTU
NOTIFY_INTERVAL_MS = 15   # gap between notification chunks
MAX_MESSAGE = 16 * 1024   # drop anything bigger than this from the phone
CAMERA_PORT = 8000

WIFI_ON_DEMAND = os.environ.get("VISIONLINK_WIFI_ON_DEMAND", "1") == "1"

log = logging.getLogger("visionlink")


class VisionLinkService:
    def __init__(self, bt_address):
        self.settings = Settings()
        self.speaker = Speaker(self.settings)
        self.camera = camera_stream.CameraStream()
        # Battery level for the phone (see BATTERY.md); "percent" is null without a battery board.
        self.battery = BatteryMonitor(send=self.send)
        self.ssid = f"{self.settings.get('device_name')}-{bt_address.replace(':', '')[-4:]}"

        self._rx = bytearray()
        self._status_char = None
        self._notifying = False
        self._out = collections.deque()
        self._pumping = False
        self._camera_lock = threading.Lock()
        # Bytes per notification. BlueZ silently cuts a notification longer
        # than the link's MTU, which breaks the JSON, so start with the size
        # every link fits until the phone says its MTU ("mtu" message).
        self._chunk = NOTIFY_CHUNK_MIN

        # camera_on / camera_off run one at a time, in the order the phone sent
        # them. (With a thread each, an "off" could run after a later "on" and
        # turn off the hotspot the phone is joining.)
        self._camera_jobs = queue.Queue()
        threading.Thread(target=self._camera_worker, name="camera-jobs", daemon=True).start()

        self._handlers = {
            "ping": lambda m: self.send({"type": "pong"}),
            "speak": self._speak,
            "stop_speaking": lambda m: self.speaker.stop(),
            "get_settings": lambda m: self._send_settings(),
            "set_settings": self._set_settings,
            "get_battery": self.battery.send_now,
            "mtu": self._set_mtu,
            "camera_on": lambda m: self._camera_jobs.put((self._camera_on, m)),
            "camera_off": lambda m: self._camera_jobs.put((self._camera_off, m)),
        }

    # ---------- BLE callbacks (run on the GLib main loop) ----------

    def on_command_write(self, value, options):
        self._rx.extend(bytes(value))
        if len(self._rx) > MAX_MESSAGE:
            log.warning("Message too large, dropping")
            self._rx.clear()
            return
        while b"\n" in self._rx:
            line, _, rest = bytes(self._rx).partition(b"\n")
            self._rx = bytearray(rest)
            self._dispatch(line)

    def on_status_notify(self, notifying, characteristic):
        self._status_char = characteristic
        self._notifying = notifying
        log.info("Phone %s status updates", "subscribed to" if notifying else "unsubscribed from")
        if notifying:
            self.send({"type": "hello", "ssid": self.ssid})
            self._send_settings()
            self.battery.send_now()
        else:
            self._out.clear()

    def on_disconnect(self, *args):
        log.info("Phone disconnected")
        self._notifying = False
        self._out.clear()
        self._rx.clear()
        self._chunk = NOTIFY_CHUNK_MIN  # the next phone tells its own MTU
        # No phone, no reason to keep the camera and hotspot draining the battery.
        self._camera_jobs.put((self._camera_off, {"type": "camera_off"}))

    # ---------- incoming messages ----------

    def _dispatch(self, line):
        try:
            msg = json.loads(line.decode("utf-8"))
            if not isinstance(msg, dict):
                raise ValueError("expected a JSON object")
        except (UnicodeDecodeError, ValueError) as exc:
            self.send({"type": "error", "for": None, "message": f"bad message: {exc}"})
            return
        kind = msg.get("type")
        handler = self._handlers.get(kind)
        if handler is None:
            self.send({"type": "error", "for": kind, "message": f"unknown command {kind!r}"})
            return
        log.info("<- %s", kind)
        try:
            handler(msg)
        except Exception as exc:
            log.exception("%s failed", kind)
            self.send({"type": "error", "for": kind, "message": str(exc)})

    def _camera_worker(self):
        while True:
            func, msg = self._camera_jobs.get()
            try:
                func(msg)
            except Exception as exc:
                log.exception("%s failed", msg.get("type"))
                self.send({"type": "error", "for": msg.get("type"), "message": str(exc)})

    def _set_mtu(self, msg):
        mtu = int(msg.get("mtu") or 23)
        # Each packet carries a 3-byte ATT header.
        self._chunk = max(NOTIFY_CHUNK_MIN, min(NOTIFY_CHUNK_MAX, mtu - 3))
        log.info("Phone MTU %d: notifications of %d bytes", mtu, self._chunk)

    def _speak(self, msg):
        text = msg.get("text")
        if not text:
            raise ValueError("speak needs 'text'")
        msg_id = msg.get("id")

        def done(ok):
            reply = {"type": "done", "id": msg_id, "ok": ok}
            if not ok:
                reply["message"] = ("The glasses could not play the sound. "
                                    "Check the speaker setup (journalctl -u visionlink).")
            self.send(reply)

        self.speaker.say(text, voice=msg.get("voice"), on_done=done)

    def _send_settings(self):
        self.send({"type": "settings", "settings": self.settings.public()})

    def _set_settings(self, msg):
        self.settings.update(msg.get("settings") or {})
        self._send_settings()

    def _camera_on(self, msg):
        with self._camera_lock:
            if not self.camera.running:
                hotspot.start(self.ssid, self.settings.get("hotspot_password"))
                try:
                    self.camera.start(port=CAMERA_PORT)
                except Exception:
                    hotspot.stop(radio_off=WIFI_ON_DEMAND)
                    raise
        base = f"http://{hotspot.HOST_IP}:{CAMERA_PORT}"
        self.send({
            "type": "camera_ready",
            "ssid": self.ssid,
            "password": self.settings.get("hotspot_password"),
            "stream_url": f"{base}/stream.mjpg",
            "photo_url": f"{base}/photo.jpg",
        })

    def _camera_off(self, msg):
        with self._camera_lock:
            was_running = self.camera.running
            self.camera.stop()
            if was_running:
                hotspot.stop(radio_off=WIFI_ON_DEMAND)
        self.send({"type": "camera_off"})

    # ---------- outgoing messages ----------

    def send(self, obj):
        """Thread-safe: queue a JSON message to the phone as notification chunks."""
        data = (json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8")
        size = self._chunk
        chunks = [data[i:i + size] for i in range(0, len(data), size)]
        GLib.idle_add(self._enqueue, chunks)

    def _enqueue(self, chunks):
        if self._notifying:
            self._out.extend(chunks)
            if not self._pumping:
                self._pumping = True
                GLib.timeout_add(NOTIFY_INTERVAL_MS, self._pump)
        return False  # run once

    def _pump(self):
        if not self._out or not self._notifying or self._status_char is None:
            self._pumping = False
            return False
        self._status_char.set_value(list(self._out.popleft()))
        return True  # keep pumping

    def shutdown(self):
        self.speaker.stop()
        self.battery.stop()
        try:
            self._camera_off({"type": "camera_off"})
        except Exception:
            log.exception("cleanup failed")


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")

    adapters = list(adapter.Adapter.available())
    if not adapters:
        sys.exit("No Bluetooth adapter found")
    dongle = adapters[0]
    if not dongle.powered:
        dongle.powered = True

    if WIFI_ON_DEMAND:
        log.info("Wi-Fi on demand: disabling auto-connect and turning the radio off")
        hotspot.disable_autoconnect()
        hotspot.radio(False)

    service = VisionLinkService(dongle.address)
    service.battery.start()
    ble = peripheral.Peripheral(dongle.address, local_name=service.settings.get("device_name"))
    ble.add_service(srv_id=1, uuid=SERVICE_UUID, primary=True)
    ble.add_characteristic(
        srv_id=1, chr_id=1, uuid=COMMAND_UUID, value=[], notifying=False,
        flags=["write", "write-without-response"],
        write_callback=service.on_command_write,
    )
    ble.add_characteristic(
        srv_id=1, chr_id=2, uuid=STATUS_UUID, value=[], notifying=False,
        flags=["notify"],
        notify_callback=service.on_status_notify,
    )
    try:
        ble.on_disconnect = service.on_disconnect
    except AttributeError:
        log.warning("This bluezero version has no disconnect callback")

    def quit_loop(*_):
        if hasattr(ble, "mainloop"):
            ble.mainloop.quit()
        return False

    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, quit_loop)
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, quit_loop)

    log.info("Advertising as %s", service.settings.get("device_name"))
    try:
        ble.publish()  # runs the main loop until stopped
    finally:
        service.shutdown()


if __name__ == "__main__":
    main()
