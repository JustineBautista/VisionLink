import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_iot/wifi_iot.dart';

import 'visionlink_link.dart';

/// The glasses (Raspberry Pi) camera, as a stream of JPEG pictures.
///
/// Uses what the Pi already does for the camera view: over Bluetooth it is
/// asked to turn on its hotspot and camera (`camera_on`), the phone joins that
/// Wi-Fi just for this app, and reads the MJPEG stream. Each picture in the
/// stream is passed on through [frames], for showing and for reading signs.
class GlassesCamera {
  GlassesCamera(this.link);

  static const _system = MethodChannel('visionlink/system');

  /// The phone's Wi-Fi must be ON to join the glasses' Wi-Fi (it doesn't have
  /// to be connected to anything). If it's off, shows the Wi-Fi switch (or
  /// turns it on, on older phones) and waits up to a minute for it.
  /// Throws a readable message if Wi-Fi stays off.
  static Future<void> ensureWifiOn({
    void Function(String status)? status,
    bool Function()? stillWanted,
  }) async {
    if (await WiFiForIoTPlugin.isEnabled()) return;
    status?.call('Turn on Wi-Fi to see the glasses camera.\n'
        'You don’t need to connect to a network.');
    try {
      await _system.invokeMethod('openWifiPanel');
    } catch (_) {}
    for (var i = 0; i < 60; i++) {
      await Future.delayed(const Duration(seconds: 1));
      if (stillWanted != null && !stillWanted()) return;
      if (await WiFiForIoTPlugin.isEnabled()) {
        // Give Wi-Fi a moment to start scanning.
        await Future.delayed(const Duration(seconds: 2));
        return;
      }
    }
    throw Exception('Wi-Fi is off. Turn on Wi-Fi (no network needed) to see the glasses camera.');
  }

  final VisionLinkLink link;
  final _frames = StreamController<Uint8List>.broadcast();
  http.Client? _client;
  StreamSubscription<List<int>>? _sub;
  String? _streamUrl;
  bool _running = false;
  bool _joined = false;

  /// Every picture from the glasses camera, as JPEG bytes.
  Stream<Uint8List> get frames => _frames.stream;

  /// Turns the glasses camera on and starts reading pictures. [status] gets
  /// short progress messages. Throws with a readable message on failure.
  Future<void> start({void Function(String status)? status}) async {
    _running = true;
    await [Permission.locationWhenInUse, Permission.nearbyWifiDevices].request();
    await ensureWifiOn(status: status, stillWanted: () => _running);
    if (!_running) return;

    status?.call('Turning on the glasses camera…');
    final ready = await link.request(
      {'type': 'camera_on'},
      'camera_ready',
      timeout: const Duration(seconds: 45),
    );
    if (!_running) return;

    // The new network takes a few seconds to appear in the phone's scans.
    var joined = false;
    for (var attempt = 1; attempt <= 3 && !joined && _running; attempt++) {
      status?.call(attempt == 1
          ? 'Joining the glasses Wi-Fi… tap "Connect" if Android asks.'
          : 'Joining the glasses Wi-Fi (try $attempt of 3)…');
      await Future.delayed(const Duration(seconds: 4));
      joined = await WiFiForIoTPlugin.connect(
        ready['ssid'] as String,
        password: ready['password'] as String,
        security: NetworkSecurity.WPA,
        joinOnce: true,
        withInternet: false,
        timeoutInSeconds: 40,
      );
    }
    _joined = joined;
    if (!_running) {
      await stop();
      return;
    }
    if (!joined) {
      throw Exception('Could not join the glasses Wi-Fi (${ready['ssid']}). '
          'Make sure Location is on and tap "Connect" when Android asks.');
    }
    await WiFiForIoTPlugin.forceWifiUsage(true);
    _streamUrl = ready['stream_url'] as String;
    status?.call('Starting the video…');
    unawaited(_readStream());
  }

  /// Reads the MJPEG stream, reconnecting if it drops.
  Future<void> _readStream() async {
    while (_running && _streamUrl != null) {
      final client = http.Client();
      _client = client;
      final done = Completer<void>();
      try {
        final response = await client.send(http.Request('GET', Uri.parse(_streamUrl!)));
        final splitter = MjpegSplitter();
        _sub = response.stream.listen(
          (chunk) {
            for (final frame in splitter.add(chunk)) {
              if (!_frames.isClosed) _frames.add(frame);
            }
          },
          onDone: () => done.complete(),
          onError: (Object e) => done.complete(),
          cancelOnError: true,
        );
        await done.future;
      } catch (e) {
        debugPrint('Glasses video stream: $e');
      } finally {
        client.close();
      }
      if (_running) await Future.delayed(const Duration(seconds: 1));
    }
  }

  /// Stops the video, leaves the glasses Wi-Fi and turns their camera off.
  Future<void> stop() async {
    final wasRunning = _running;
    _running = false;
    // Queue "camera off" right away, so it can't land after another screen's
    // "camera on" (Bluetooth messages go out in the order they are sent).
    if (wasRunning) link.send({'type': 'camera_off'}).catchError((_) {});
    await _sub?.cancel();
    _sub = null;
    _client?.close();
    _client = null;
    _streamUrl = null;
    try {
      await WiFiForIoTPlugin.forceWifiUsage(false);
      if (_joined) await WiFiForIoTPlugin.disconnect();
    } catch (_) {}
    _joined = false;
  }

  Future<void> dispose() async {
    await stop();
    await _frames.close();
  }
}

/// Cuts an MJPEG byte stream into whole JPEG pictures (FF D8 ... FF D9),
/// however the bytes are split into network chunks.
class MjpegSplitter {
  /// Drop a half picture bigger than this (a broken stream).
  static const maxFrameBytes = 4 * 1024 * 1024;

  final _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  /// Index in [_pending] already searched, so bytes aren't scanned twice.
  int _scanned = 0;
  int _start = -1;

  List<Uint8List> add(List<int> chunk) {
    _buffer
      ..add(_pending)
      ..add(chunk);
    final data = _buffer.takeBytes();
    final frames = <Uint8List>[];
    var keepFrom = 0;
    for (var i = _scanned > 0 ? _scanned - 1 : 0; i < data.length - 1; i++) {
      if (data[i] != 0xFF) continue;
      final next = data[i + 1];
      if (next == 0xD8 && _start < 0) {
        _start = i;
      } else if (next == 0xD9 && _start >= 0) {
        frames.add(Uint8List.fromList(Uint8List.sublistView(data, _start, i + 2)));
        keepFrom = i + 2;
        _start = -1;
      }
    }
    final from = _start >= 0 ? _start : math.max(keepFrom, data.length - 1);
    if (data.length - from > maxFrameBytes) {
      _pending = Uint8List(0);
      _scanned = 0;
      _start = -1;
      return frames;
    }
    _pending = Uint8List.sublistView(data, from);
    _scanned = _pending.length;
    if (_start >= 0) _start = 0;
    return frames;
  }
}
