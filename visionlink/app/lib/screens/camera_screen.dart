import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_mjpeg/flutter_mjpeg.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wifi_iot/wifi_iot.dart';

import '../app_state.dart';
import '../glasses_camera.dart';
import '../language_widgets.dart';
import '../theme.dart';
import '../translator.dart';
import '../visionlink_link.dart';
import '../widgets.dart';

/// The glasses camera. While it is open it keeps reading the text the
/// glasses see and shows the translation over the picture.
class CameraScreen extends StatefulWidget {
  const CameraScreen({
    super.key,
    required this.link,
    required this.prefs,
    required this.history,
    required this.languages,
  });

  final VisionLinkLink link;
  final AppPrefs prefs;
  final HistoryStore history;
  final TranslationSettings languages;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  static const _turnsKey = 'glasses_camera_turns';

  /// Pause between automatic reads of the glasses camera.
  static const _autoGap = Duration(milliseconds: 700);

  /// Empty reads in a row before the subtitles clear, so they don't flicker.
  static const _emptyReadsToClear = 2;

  final _translator = TextTranslator();
  final _cached = CachedTranslator();
  String? _streamUrl;
  String? _photoUrl;
  String _status = '';
  int _step = 0;
  bool _failed = false;
  bool _busy = false;

  /// The words on screen now, and their translation when Translate is on.
  String? _text;
  String? _translation;

  /// The last text saved to History and spoken, so a sign isn't repeated.
  String? _lastSaved;
  int _emptyReads = 0;

  /// Quarter turns (clockwise) that make the glasses picture upright.
  int _turns = 0;

  /// Read whatever the glasses see, without tapping.
  bool _auto = true;
  bool _looping = false;
  String _autoHint = 'Looking for text…';

  TranslationSettings get _langs => widget.languages;
  bool get _translateOn => widget.prefs.cameraTranslate;
  bool get _canTranslate =>
      _translateOn && _langs.packsReady && _langs.source != null && _langs.source != _langs.target;

  @override
  void initState() {
    super.initState();
    _langs.addListener(_onLanguagesChanged);
    _loadTurns();
    _start();
  }

  @override
  void dispose() {
    _langs.removeListener(_onLanguagesChanged);
    _stop();
    super.dispose();
  }

  Future<void> _loadTurns() async {
    final turns = (await SharedPreferences.getInstance()).getInt(_turnsKey) ?? 0;
    if (mounted) setState(() => _turns = turns % 4);
  }

  Future<void> _turnPicture() async {
    setState(() {
      _turns = (_turns + 1) % 4;
      _text = null; // Read again the right way up.
      _translation = null;
    });
    await (await SharedPreferences.getInstance()).setInt(_turnsKey, _turns);
  }

  void _onLanguagesChanged() {
    if (mounted) setState(() => _translation = null);
  }

  Future<void> _toggleTranslate() async {
    await widget.prefs.setCameraTranslate(!_translateOn);
    if (mounted) setState(() => _translation = null);
  }

  Future<void> _start() async {
    try {
      await [Permission.locationWhenInUse, Permission.nearbyWifiDevices].request();
      await GlassesCamera.ensureWifiOn(
        status: (s) {
          if (mounted) setState(() => _status = s);
        },
        stillWanted: () => mounted,
      );
      if (!mounted) return;

      // 1. Ask the Pi (over Bluetooth) to start its hotspot and camera.
      final ready = await widget.link.request(
        {'type': 'camera_on'},
        'camera_ready',
        timeout: const Duration(seconds: 45),
      );
      if (!mounted) return;
      setState(() => _step = 1);

      // 2. Join the hotspot just for this app. The phone keeps mobile data.
      // The new network takes a few seconds to show up in the phone's scans,
      // so wait first and retry a couple of times.
      var joined = false;
      for (var attempt = 1; attempt <= 3 && !joined; attempt++) {
        if (!mounted) return;
        setState(() => _status =
            attempt == 1 ? 'Tap "Connect" if Android asks.' : 'Retrying (attempt $attempt of 3)…');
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
      if (!mounted) {
        // The screen was closed while joining; dispose() already ran, so undo the join here.
        if (joined) await WiFiForIoTPlugin.disconnect();
        return;
      }
      if (!joined) {
        throw Exception('Could not join the glasses Wi-Fi '
            '(${ready['ssid']}). Make sure Location is on and tap "Connect" '
            'when Android asks.');
      }
      await WiFiForIoTPlugin.forceWifiUsage(true);

      if (!mounted) return;
      setState(() {
        _streamUrl = ready['stream_url'] as String;
        _photoUrl = ready['photo_url'] as String;
        _status = '';
      });
      _runAutoLoop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _status = '$e'.replaceFirst(RegExp(r'^(Exception|Bad state): '), '');
      });
    }
  }

  void _retry() {
    setState(() {
      _failed = false;
      _step = 0;
      _status = '';
    });
    _start();
  }

  Future<void> _stop() async {
    _auto = false;
    // Queue "camera off" first. Sent after leaving the Wi-Fi, it could reach
    // the glasses after the Live tab's "camera on" and turn their camera and
    // hotspot off under it (Bluetooth messages go out in the order sent).
    widget.link.send({'type': 'camera_off'}).catchError((_) {});
    try {
      await WiFiForIoTPlugin.forceWifiUsage(false);
      await WiFiForIoTPlugin.disconnect();
    } catch (_) {}
    await _translator.close();
    await _cached.close();
  }

  void _setAuto(bool on) {
    setState(() {
      _auto = on;
      _autoHint = 'Looking for text…';
    });
    if (on) _runAutoLoop();
  }

  /// Keeps reading while auto is on and the camera is live.
  Future<void> _runAutoLoop() async {
    if (_looping) return;
    _looping = true;
    try {
      while (mounted && _auto && _photoUrl != null) {
        if (!_busy) await _read(auto: true);
        await Future.delayed(_autoGap);
      }
    } finally {
      _looping = false;
    }
  }

  /// Reads the text the glasses see and shows it as subtitles.
  Future<void> _read({bool auto = false}) async {
    if (_photoUrl == null) return;
    setState(() => _busy = true);
    try {
      final res = await http.get(Uri.parse(_photoUrl!)).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) throw Exception('Photo failed (${res.statusCode})');
      final path = await _uprightPhoto(res.bodyBytes, _turns);

      final text = await _translator.readText(path);
      if (!mounted) return;
      if (text.isEmpty) {
        if (!auto) _toast('No text found. Hold the text closer and try again.');
        setState(() {
          _autoHint = 'Looking for text…';
          if (++_emptyReads >= _emptyReadsToClear) {
            _text = null;
            _translation = null;
          }
        });
        return;
      }
      _emptyReads = 0;

      final from = _langs.source, to = _langs.target;
      String? translation;
      if (_canTranslate) {
        translation = (await _cached.translateAll([text], from!, to!)).first;
      }
      if (!mounted) return;
      setState(() {
        _text = text;
        _translation = translation;
        _autoHint = 'Reading live';
      });

      // Save and speak only new text, not the same sign over and over.
      if (auto && _sameText(text, _lastSaved)) return;
      _lastSaved = text;
      final translated = translation != null;
      await widget.history.add(HistoryEntry(
        kind: EntryKind.translation,
        text: translation ?? text,
        original: translated ? text : null,
        languages:
            translated ? '${from!.bcpCode.toUpperCase()} → ${to!.bcpCode.toUpperCase()}' : null,
        voice: translated ? to!.bcpCode : null,
      ));
      if (widget.prefs.autoSpeak) {
        await widget.link.send({
          'type': 'speak',
          'text': translation ?? text,
          if (translated) 'voice': to!.bcpCode,
        });
      }
    } catch (e) {
      if (auto) {
        debugPrint('Auto read skipped: $e');
      } else {
        _toast('$e'.replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// True when two reads are the same text give or take a few OCR slips.
  bool _sameText(String a, String? b) {
    if (b == null) return false;
    Set<String> words(String s) =>
        s.toLowerCase().split(RegExp(r'[^a-z0-9à-ÿ]+')).where((w) => w.length > 1).toSet();
    final wa = words(a), wb = words(b);
    if (wa.isEmpty || wb.isEmpty) return a.trim() == b.trim();
    final shared = wa.intersection(wb).length;
    return shared / wa.union(wb).length >= 0.7;
  }

  /// Saves the photo, turned upright, and returns its path.
  Future<String> _uprightPhoto(Uint8List jpeg, int turns) async {
    final dir = Directory.systemTemp.path;
    if (turns == 0) {
      final file = File('$dir/visionlink_photo.jpg');
      await file.writeAsBytes(jpeg);
      return file.path;
    }
    final codec = await ui.instantiateImageCodec(jpeg);
    final image = (await codec.getNextFrame()).image;
    final w = image.width.toDouble(), h = image.height.toDouble();
    final outW = turns.isOdd ? h : w, outH = turns.isOdd ? w : h;
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..translate(outW / 2, outH / 2)
      ..rotate(turns * math.pi / 2)
      ..drawImage(image, Offset(-w / 2, -h / 2), Paint());
    final turned = await recorder.endRecording().toImage(outW.round(), outH.round());
    final png = await turned.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    turned.dispose();
    final file = File('$dir/visionlink_photo.png');
    await file.writeAsBytes(png!.buffer.asUint8List());
    return file.path;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.prefs, _langs]),
      builder: (context, _) => _page(),
    );
  }

  Widget _page() {
    final live = _streamUrl != null;
    final needsPacks = _translateOn && _langs.loaded && !_langs.packsReady;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Glasses camera'),
        actions: [
          if (live)
            IconButton(
              onPressed: _turnPicture,
              tooltip: 'Turn the picture upright',
              icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
            ),
          if (live) const _LiveBadge(),
        ],
      ),
      body: Column(
        children: [
          if (_translateOn)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: TranslationLanguageBar(languages: _langs),
            ),
          if (needsPacks)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: DownloadPrompt(
                downloading: _langs.downloading,
                onDownload: () =>
                    runWithToast(context, _langs.downloadPacks, success: 'Language packs ready'),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => Stack(children: [
                Positioned.fill(child: live ? _liveView() : _setupView()),
                // The glasses' battery, while connected and known.
                Positioned(
                  top: 12,
                  right: 12,
                  child: ListenableBuilder(
                    listenable: widget.link,
                    builder: (context, _) {
                      final percent = widget.link.batteryPercent;
                      if (!widget.link.isConnected || percent == null) {
                        return const SizedBox.shrink();
                      }
                      return BatteryBadge(
                          percent: percent, charging: widget.link.batteryCharging);
                    },
                  ),
                ),
                if (_text != null)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: SubtitleView(
                          text: _text!,
                          translation: _translation,
                          scale: widget.prefs.captionSize.scale,
                          maxHeight: box.maxHeight * 0.55,
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          if (live) _controls(),
        ],
      ),
    );
  }

  Widget _controls() {
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(children: [
        Expanded(
          child: Material(
            color: VL.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: _auto ? VL.accent : VL.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _setAuto(!_auto),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.only(left: 14, right: 4),
                  child: Row(children: [
                    if (_auto && _busy)
                      const SizedBox.square(
                          dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    else
                      StatusDot(color: _auto ? VL.accent : VL.muted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _auto ? _autoHint : 'Live text off',
                        overflow: TextOverflow.ellipsis,
                        style: bodyFont(size: 14),
                      ),
                    ),
                    Switch(value: _auto, onChanged: _setAuto),
                  ]),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        IconButton(
          onPressed: _toggleTranslate,
          tooltip: _translateOn ? 'Translate is on' : 'Translate is off',
          icon: const Icon(Icons.translate, size: 20),
          style: IconButton.styleFrom(
            fixedSize: const Size.square(48),
            backgroundColor: _translateOn ? VL.accent : VL.surface,
            foregroundColor: _translateOn ? VL.onAccent : VL.text,
            side: BorderSide(color: _translateOn ? VL.accent : VL.border),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
        const SizedBox(width: 10),
        FilledButton.icon(
          onPressed: _busy ? null : _read,
          icon: const Icon(Icons.text_fields, size: 18),
          label: const Text('Read now'),
        ),
      ]),
    );
  }

  Widget _liveView() {
    return ColoredBox(
      color: Colors.black,
      child: RotatedBox(
        quarterTurns: _turns,
        child: Mjpeg(
          stream: _streamUrl!,
          isLive: true,
          fit: BoxFit.contain,
          error: (context, error, stack) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Stream error: $error',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _setupView() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: _failed
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.videocam_off_outlined, size: 56, color: VL.danger),
                const SizedBox(height: 16),
                Text('Camera could not start', style: displayFont(size: 22)),
                const SizedBox(height: 8),
                Text(
                  _status,
                  textAlign: TextAlign.center,
                  style: bodyFont(size: 14, color: VL.muted),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _retry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ])
            : SetupSteps(current: _step, detail: _status),
      ),
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 16),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: VL.dangerSurface,
        border: Border.all(color: VL.dangerBorder),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        'LIVE',
        style: bodyFont(size: 12, weight: FontWeight.w700, color: VL.danger, letterSpacing: 1.2),
      ),
    );
  }
}
