import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'protocol.dart';

enum LinkState { disconnected, scanning, connecting, connected }

/// The Bluetooth connection to the glasses.
///
/// Messages are JSON objects ending in "\n". Long messages are split into
/// several BLE packets and joined back together on the other side.
class VisionLinkLink extends ChangeNotifier {
  LinkState state = LinkState.disconnected;
  String? error;

  /// The last search failed because the phone's Location is off (Android 11
  /// and older can't search for Bluetooth devices without it).
  bool needsLocation = false;
  Timer? _locationWatch;
  Map<String, dynamic> settings = {};

  /// The glasses' battery, 0-100, or null when unknown (not connected yet,
  /// an older Pi service, or no battery board that reports it).
  int? batteryPercent;

  /// True while the glasses are charging; null when the board doesn't say.
  bool? batteryCharging;

  /// The glasses answered about their battery (even if with "no board").
  bool batteryReported = false;

  /// The glasses' own Wi-Fi (name and password), known once the camera has
  /// been turned on. Shown so a laptop can join it to update the Pi.
  String? hotspotSsid;
  String? hotspotPassword;
  Timer? _batteryPoll;

  /// Reconnecting by itself after the link dropped (not after Disconnect).
  bool reconnecting = false;
  Timer? _reconnectTimer;
  int _reconnectTries = 0;
  bool _userDisconnected = false;
  static const _reconnectDelays = [2, 5, 10, 20, 30, 60];

  BluetoothDevice? _device;
  BluetoothCharacteristic? _command;
  BluetoothCharacteristic? _status;
  StreamSubscription? _connectionSub;
  StreamSubscription? _notifySub;
  final List<int> _rxBuffer = [];
  Future<void> _writeChain = Future.value();
  final _messages = StreamController<Map<String, dynamic>>.broadcast();

  /// Every message the glasses send.
  Stream<Map<String, dynamic>> get messages => _messages.stream;
  bool get isConnected => state == LinkState.connected;

  /// Connects to the glasses. [auto] is a reconnect the user didn't ask for:
  /// it never asks to turn Bluetooth on.
  Future<void> connect({bool auto = false}) async {
    if (state != LinkState.disconnected) return;
    if (!auto) _stopReconnecting();
    _userDisconnected = false;
    error = null;
    needsLocation = false;
    _locationWatch?.cancel();

    final perms = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    if (!(perms[Permission.bluetoothScan]?.isGranted ?? false) ||
        !(perms[Permission.bluetoothConnect]?.isGranted ?? false)) {
      _fail('Bluetooth permission was denied.');
      return;
    }

    if (await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) {
      if (auto) {
        _fail('Bluetooth is off. Turn it on to reconnect the glasses.');
        return;
      }
      try {
        await FlutterBluePlus.turnOn();
      } catch (_) {
        _fail('Please turn on Bluetooth.');
        return;
      }
    }

    _setState(LinkState.scanning);
    BluetoothDevice? found;
    try {
      found = await _findGlasses();
    } catch (e) {
      final text = '$e'.toLowerCase();
      if (text.contains('location')) {
        if (text.contains('permission')) {
          _fail('Allow Location for VisionLink. This phone needs it to search for '
              'Bluetooth devices. Open the phone settings > Apps > VisionLink > Permissions.');
        } else {
          needsLocation = true;
          _fail('Location is off. This phone needs Location turned on to find the '
              'glasses over Bluetooth.');
        }
      } else {
        _fail('Could not search for the glasses: $e');
      }
      return;
    }

    if (found == null) {
      _fail(await _notFoundHelp());
      return;
    }

    _device = found;
    _setState(LinkState.connecting);
    try {
      // Android often fails the first attempt with "GATT error 133"; retry once.
      for (var attempt = 1;; attempt++) {
        try {
          await found.connect(timeout: const Duration(seconds: 15), autoConnect: false);
          break;
        } catch (e) {
          if (attempt >= 3) rethrow;
          debugPrint('Connect attempt $attempt failed: $e');
          try {
            await found.disconnect();
          } catch (_) {}
          await Future.delayed(const Duration(seconds: 2));
        }
      }
      _connectionSub = found.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected) _onDisconnected();
      });
      if (defaultTargetPlatform == TargetPlatform.android) {
        // Forget services Android remembered from an earlier run of the Pi,
        // otherwise it can look for characteristics that have moved.
        try {
          await found.clearGattCache();
        } catch (_) {}
        try {
          await found.requestMtu(512);
        } catch (_) {}
      }

      final services = await found.discoverServices();
      final matches = services.where((s) => s.uuid == VisionLinkProtocol.serviceUuid);
      if (matches.isEmpty) {
        throw Exception('VisionLink service not found on the device '
            '(found ${services.length} services). Restart the visionlink service on the Pi.');
      }
      final service = matches.first;
      _command =
          service.characteristics.firstWhere((c) => c.uuid == VisionLinkProtocol.commandUuid);
      _status = service.characteristics.firstWhere((c) => c.uuid == VisionLinkProtocol.statusUuid);

      _notifySub = _status!.onValueReceived.listen(_onBytes);
      await _status!.setNotifyValue(true);
      _stopReconnecting();
      _setState(LinkState.connected);
      // Tell the glasses how big a Bluetooth packet may be, so their replies
      // aren't cut off (older glasses answer "unknown command"; harmless).
      send({'type': 'mtu', 'mtu': found.mtuNow}).catchError((_) {});
      _remember(found);
      _startBatteryPoll();
    } catch (e) {
      try {
        await found.disconnect();
      } catch (_) {}
      _fail('Could not connect: $e');
    }
  }

  static const _system = MethodChannel('visionlink/system');

  /// Opens the phone's Location settings, then connects by itself as soon as
  /// Location is switched on (watching for up to two minutes).
  Future<void> turnOnLocation() async {
    try {
      await _system.invokeMethod('openLocationSettings');
    } catch (_) {}
    _locationWatch?.cancel();
    var checks = 0;
    _locationWatch = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (++checks > 120 || state != LinkState.disconnected) {
        t.cancel();
        return;
      }
      try {
        if (await Permission.locationWhenInUse.serviceStatus.isEnabled) {
          t.cancel();
          connect();
        }
      } catch (_) {}
    });
  }

  // ----------------------------------------------------------- finding

  static const _rememberedKey = 'glasses_device_id';

  /// The name the glasses may advertise (checked without caring about case).
  static const _nameHint = 'visionlink';

  /// Finds the glasses without any other app (no nRF Connect needed):
  ///
  /// 1. Glasses the phone is *already* connected to (by Android, an earlier
  ///    run, or another app). A connected Pi stops advertising, so a search
  ///    would never find it.
  /// 2. A search for nearby devices. It does NOT use the phone's built-in
  ///    service filter, which misses devices on some phones; every result is
  ///    checked here instead: the VisionLink service, the glasses this phone
  ///    used before, or a VisionLink name.
  Future<BluetoothDevice?> _findGlasses() async {
    final remembered = await _rememberedId();

    bool isGlasses(BluetoothDevice d, {String advName = '', List<Guid> services = const []}) {
      if (services.contains(VisionLinkProtocol.serviceUuid)) return true;
      if (remembered != null && d.remoteId.str == remembered) return true;
      final name = '${d.platformName} $advName'.toLowerCase();
      return name.contains(_nameHint);
    }

    // 1. Already connected.
    try {
      final connected = await FlutterBluePlus.systemDevices([VisionLinkProtocol.serviceUuid]);
      for (final d in connected) {
        if (isGlasses(d)) return d;
      }
    } catch (e) {
      debugPrint('Could not list connected devices: $e');
    }

    // 2. Search. Glasses with the VisionLink service win straight away; a
    // name-only match is kept as a fallback until the search ends.
    BluetoothDevice? byName;
    final done = Completer<BluetoothDevice?>();
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        final ad = r.advertisementData;
        final hasService = ad.serviceUuids.contains(VisionLinkProtocol.serviceUuid) ||
            (remembered != null && r.device.remoteId.str == remembered);
        if (hasService) {
          if (!done.isCompleted) done.complete(r.device);
          return;
        }
        if (isGlasses(r.device, advName: ad.advName)) byName ??= r.device;
      }
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    });
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
      // startScan returns at once; wait for a match or for the search to end.
      final ended = FlutterBluePlus.isScanning.where((s) => !s).first;
      return await Future.any([done.future, ended.then((_) => byName)])
          .timeout(const Duration(seconds: 14), onTimeout: () => byName);
    } finally {
      await sub.cancel();
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }
  }

  /// Why the glasses weren't found, with what to try.
  Future<String> _notFoundHelp() async {
    var locationOff = false, locationDenied = false;
    try {
      // Android 11 and older only find Bluetooth devices while Location is on
      // and the app may use it.
      locationOff = !(await Permission.locationWhenInUse.serviceStatus.isEnabled);
      locationDenied = !(await Permission.locationWhenInUse.isGranted);
    } catch (_) {}
    return [
      'VisionLink glasses not found.',
      if (locationOff) '• Turn on Location (older phones need it to find Bluetooth devices).',
      if (locationDenied)
        '• Allow Location for VisionLink in the phone settings (older phones need it for Bluetooth).',
      '• Make sure the glasses are on (wait about 30 seconds after switching them on) and close by.',
      '• Close nRF Connect or any other app that is connected to the glasses.',
      '• Still nothing? Switch the glasses off and on, then tap Connect again.',
    ].join('\n');
  }

  Future<String?> _rememberedId() async {
    try {
      return (await SharedPreferences.getInstance()).getString(_rememberedKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> _remember(BluetoothDevice d) async {
    try {
      await (await SharedPreferences.getInstance()).setString(_rememberedKey, d.remoteId.str);
    } catch (_) {}
  }

  /// Disconnects on purpose: no reconnecting by itself afterwards.
  Future<void> disconnect() async {
    _userDisconnected = true;
    _stopReconnecting();
    try {
      await _device?.disconnect();
    } catch (_) {}
    _onDisconnected();
  }

  /// Send one message to the glasses.
  Future<void> send(Map<String, dynamic> msg) {
    final command = _command;
    final device = _device;
    if (command == null || device == null || !isConnected) {
      return Future.error(StateError('Not connected to the glasses'));
    }
    final data = utf8.encode('${jsonEncode(msg)}\n');
    final chunk = max(20, min(509, device.mtuNow - 3));
    // Writes are chained so chunks from different messages never interleave.
    final next = _writeChain.catchError((_) {}).then((_) async {
      for (var i = 0; i < data.length; i += chunk) {
        await command.write(data.sublist(i, min(i + chunk, data.length)));
      }
    });
    _writeChain = next;
    return next;
  }

  /// Send a message and wait for a reply of type [replyType].
  Future<Map<String, dynamic>> request(
    Map<String, dynamic> msg,
    String replyType, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final reply = messages
        .firstWhere(
            (m) => m['type'] == replyType || (m['type'] == 'error' && m['for'] == msg['type']))
        .timeout(timeout);
    try {
      await send(msg);
    } catch (_) {
      reply.ignore();
      rethrow;
    }
    final result = await reply;
    if (result['type'] == 'error') {
      throw Exception(result['message'] ?? 'Glasses reported an error');
    }
    // e.g. {"type": "done", "ok": false}: the glasses tried but it failed.
    if (result['ok'] == false) {
      throw Exception(result['message'] ?? 'The glasses could not do that.');
    }
    return result;
  }

  void _onBytes(List<int> bytes) {
    _rxBuffer.addAll(bytes);
    var newline = _rxBuffer.indexOf(10);
    while (newline != -1) {
      final line = utf8.decode(_rxBuffer.sublist(0, newline), allowMalformed: true);
      _rxBuffer.removeRange(0, newline + 1);
      try {
        final msg = jsonDecode(line);
        if (msg is Map<String, dynamic>) _handle(msg);
      } catch (_) {
        debugPrint('Ignoring bad message: $line');
      }
      newline = _rxBuffer.indexOf(10);
    }
    if (_rxBuffer.length > 65536) _rxBuffer.clear();
  }

  /// Asks for the battery now and every minute (the glasses also send it by
  /// themselves when it changes).
  void _startBatteryPoll() {
    _batteryPoll?.cancel();
    void ask() => send({'type': 'get_battery'}).catchError((_) {});
    ask();
    _batteryPoll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (isConnected) ask();
    });
  }

  void _handle(Map<String, dynamic> msg) {
    if (msg['type'] == 'settings' && msg['settings'] is Map) {
      settings = Map<String, dynamic>.from(msg['settings'] as Map);
      notifyListeners();
    }
    if (msg['type'] == 'camera_ready' && msg['ssid'] is String) {
      hotspotSsid = msg['ssid'] as String;
      hotspotPassword = msg['password'] as String?;
      notifyListeners();
    }
    if (msg['type'] == 'battery') {
      final percent = msg['percent'];
      batteryPercent = percent is num ? percent.round().clamp(0, 100) : null;
      final charging = msg['charging'];
      batteryCharging = charging is bool ? charging : null;
      batteryReported = true;
      notifyListeners();
    }
    _messages.add(msg);
  }

  void _onDisconnected() {
    final dropped = state == LinkState.connected && !_userDisconnected;
    _notifySub?.cancel();
    _connectionSub?.cancel();
    _notifySub = null;
    _connectionSub = null;
    _command = null;
    _status = null;
    _device = null;
    _rxBuffer.clear();
    _batteryPoll?.cancel();
    _batteryPoll = null;
    batteryPercent = null;
    batteryCharging = null;
    batteryReported = false;
    if (state != LinkState.disconnected) _setState(LinkState.disconnected);
    // The glasses went out of range, restarted, or the radio was busy: try
    // again by itself, waiting longer each time.
    if (dropped) {
      _reconnectTries = 0;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_userDisconnected || _reconnectTries >= _reconnectDelays.length) {
      _stopReconnecting();
      return;
    }
    reconnecting = true;
    notifyListeners();
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: _reconnectDelays[_reconnectTries++]), () async {
      if (!reconnecting || state != LinkState.disconnected) return;
      await connect(auto: true);
      if (reconnecting && state == LinkState.disconnected) _scheduleReconnect();
    });
  }

  void _stopReconnecting() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (reconnecting) {
      reconnecting = false;
      notifyListeners();
    }
  }

  void _fail(String message) {
    error = message;
    _setState(LinkState.disconnected);
  }

  void _setState(LinkState s) {
    state = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _userDisconnected = true;
    _reconnectTimer?.cancel();
    _locationWatch?.cancel();
    _batteryPoll?.cancel();
    disconnect();
    _messages.close();
    super.dispose();
  }
}
