"""Camera MJPEG stream over HTTP (only runs while the hotspot is on).

GET /stream.mjpg  live video for the app's camera view
GET /photo.jpg    the latest single frame, used for text translation
"""

import io
import logging
import socketserver
import threading
from http import server

log = logging.getLogger(__name__)

BOUNDARY = "FRAME"


class FrameBuffer(io.BufferedIOBase):
    """Holds the most recent JPEG frame from the encoder."""

    def __init__(self):
        self.frame = None
        self.condition = threading.Condition()

    def write(self, buf):
        with self.condition:
            self.frame = bytes(buf)
            self.condition.notify_all()
        return len(buf)

    def wait_frame(self, timeout=5.0):
        with self.condition:
            self.condition.wait(timeout)
            return self.frame


class _Handler(server.BaseHTTPRequestHandler):
    frames: FrameBuffer = None  # set per server

    def do_GET(self):
        if self.path == "/stream.mjpg":
            self._stream()
        elif self.path == "/photo.jpg":
            self._photo()
        else:
            self.send_error(404)

    def _photo(self):
        frame = self.frames.frame or self.frames.wait_frame()
        if not frame:
            self.send_error(503, "camera not ready")
            return
        self.send_response(200)
        self.send_header("Content-Type", "image/jpeg")
        self.send_header("Content-Length", str(len(frame)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(frame)

    def _stream(self):
        self.send_response(200)
        self.send_header("Content-Type", f"multipart/x-mixed-replace; boundary={BOUNDARY}")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            while True:
                frame = self.frames.wait_frame()
                if not frame:
                    continue
                self.wfile.write(f"--{BOUNDARY}\r\n".encode())
                self.wfile.write(b"Content-Type: image/jpeg\r\n")
                self.wfile.write(f"Content-Length: {len(frame)}\r\n\r\n".encode())
                self.wfile.write(frame)
                self.wfile.write(b"\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass  # app closed the view

    def log_message(self, fmt, *args):
        log.debug("http: " + fmt, *args)


class _Server(socketserver.ThreadingMixIn, server.HTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class CameraStream:
    def __init__(self, size=(1024, 768), fps=15):
        self.size = size
        # The Pi Zero 2W's Wi-Fi and Bluetooth share one radio. A full-rate
        # stream starves Bluetooth and can drop the phone's connection; 15 fps
        # is more than hand tracking on the phone reads anyway.
        self.fps = fps
        self._picam2 = None
        self._server = None

    @property
    def running(self):
        return self._server is not None

    def start(self, port=8000):
        if self.running:
            return
        # Imported here so the rest of the service runs without a camera attached.
        from picamera2 import Picamera2
        from picamera2.encoders import MJPEGEncoder
        from picamera2.outputs import FileOutput

        frames = FrameBuffer()
        self._picam2 = Picamera2()
        self._picam2.configure(self._picam2.create_video_configuration(
            main={"size": self.size},
            controls={"FrameRate": self.fps},
        ))
        # MJPEGEncoder uses the Pi's hardware JPEG encoder, which keeps CPU load low.
        self._picam2.start_recording(MJPEGEncoder(), FileOutput(frames))

        handler = type("Handler", (_Handler,), {"frames": frames})
        self._server = _Server(("", port), handler)
        threading.Thread(target=self._server.serve_forever, name="camera-http", daemon=True).start()
        log.info("Camera streaming on port %d", port)

    def stop(self):
        if self._server:
            self._server.shutdown()
            self._server.server_close()
            self._server = None
        if self._picam2:
            try:
                self._picam2.stop_recording()
            finally:
                self._picam2.close()
                self._picam2 = None
        log.info("Camera stopped")
