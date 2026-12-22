import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../app_state.dart';
import '../language_widgets.dart';
import '../theme.dart';
import '../translator.dart';
import '../visionlink_link.dart';
import '../widgets.dart';

/// The phone camera as a live subtitle view: while it is open it keeps
/// reading the letters and words in view and shows them in large text at the
/// bottom, like subtitles. Turn on Translate to add a translation line.
/// Works without the glasses and, with Translate off, without any download.
class CameraTranslatorScreen extends StatefulWidget {
  const CameraTranslatorScreen({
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
  State<CameraTranslatorScreen> createState() => _CameraTranslatorScreenState();
}

enum _Phase {
  /// Camera running, subtitles updating by themselves.
  live,

  /// Camera picture frozen on the last subtitles.
  paused,

  /// Reading a photo from the gallery.
  reading,

  /// Showing a gallery photo and its text.
  photo,
}

/// One paragraph found in the picture.
class _Block {
  _Block(this.rect, this.text, this.translated);

  /// Where it sits, in upright image pixels.
  final Rect rect;
  final String text;

  /// Null when Translate is off.
  final String? translated;
}

class _CameraTranslatorScreenState extends State<CameraTranslatorScreen>
    with WidgetsBindingObserver {
  /// How often a camera frame is read.
  static const _frameGap = Duration(milliseconds: 400);

  /// Empty frames in a row before the subtitles clear, so they don't flicker.
  static const _emptyFramesToClear = 3;

  final _reader = TextTranslator();
  final _translator = CachedTranslator();
  CameraController? _camera;
  CameraDescription? _description;
  String? _cameraError;
  bool _permissionDenied = false;
  bool _torch = false;

  _Phase _phase = _Phase.live;
  bool _frameBusy = false;
  int _emptyFrames = 0;
  DateTime _lastFrame = DateTime.fromMillisecondsSinceEpoch(0);

  List<_Block> _liveBlocks = [];
  Size? _liveSize;

  File? _photo;
  Size? _photoSize;
  List<_Block> _photoBlocks = [];

  TranslationSettings get _langs => widget.languages;
  List<_Block> get _blocks => _phase == _Phase.photo ? _photoBlocks : _liveBlocks;
  bool get _translateOn => widget.prefs.cameraTranslate;

  /// Translate is on and possible right now.
  bool get _canTranslate =>
      _translateOn && _langs.packsReady && _langs.source != null && _langs.source != _langs.target;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!_langs.loaded) _langs.load();
    _langs.addListener(_onLanguagesChanged);
    _startCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _langs.removeListener(_onLanguagesChanged);
    _camera?.dispose();
    _reader.close();
    _translator.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The camera must be released while the app is in the background.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      final c = _camera;
      _camera = null;
      if (mounted) setState(() => _torch = false);
      c?.dispose();
    } else if (state == AppLifecycleState.resumed && _camera == null) {
      _startCamera();
    }
  }

  // ---------------------------------------------------------------- camera

  /// True while the camera is being opened, so a second call (e.g. when the
  /// app comes back from the camera permission popup) doesn't open it twice.
  bool _cameraStarting = false;

  Future<void> _startCamera() async {
    if (_cameraStarting) return;
    _cameraStarting = true;
    try {
      await _startCameraNow();
    } finally {
      _cameraStarting = false;
    }
  }

  Future<void> _startCameraNow() async {
    setState(() {
      _cameraError = null;
      _permissionDenied = false;
    });
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('This phone has no camera.');
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        back,
        // 720p reads signs and menus well and keeps each frame quick.
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _camera = controller;
        _description = back;
        if (_phase == _Phase.paused) _phase = _Phase.live;
      });
      if (_phase == _Phase.live) await _startStream();
    } on CameraException catch (e) {
      if (!mounted) return;
      setState(() {
        _permissionDenied = e.code.contains('AccessDenied');
        _cameraError = _permissionDenied
            ? 'Allow camera access so the app can read the text.'
            : 'The camera could not start (${e.description ?? e.code}).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _cameraError = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _startStream() async {
    final c = _camera;
    if (c == null || !c.value.isInitialized || c.value.isStreamingImages) return;
    try {
      await c.startImageStream(_onFrame);
    } catch (e) {
      debugPrint('Could not start the camera stream: $e');
    }
  }

  Future<void> _stopStream() async {
    final c = _camera;
    if (c == null || !c.value.isStreamingImages) return;
    try {
      await c.stopImageStream();
    } catch (_) {}
  }

  void _onFrame(CameraImage image) {
    if (_frameBusy || _phase != _Phase.live) return;
    final now = DateTime.now();
    if (now.difference(_lastFrame) < _frameGap) return;
    _frameBusy = true;
    _lastFrame = now;
    _readFrame(image).whenComplete(() => _frameBusy = false);
  }

  Future<void> _readFrame(CameraImage image) async {
    final camera = _description, c = _camera;
    if (camera == null || c == null) return;
    try {
      final rotation = _rotation(camera, c.value.deviceOrientation);
      final input = InputImage.fromBytes(
        bytes: _toNv21(image),
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width,
        ),
      );
      // Text positions come back in the upright picture's pixels.
      final sideways = rotation == InputImageRotation.rotation90deg ||
          rotation == InputImageRotation.rotation270deg;
      final upright = sideways
          ? Size(image.height.toDouble(), image.width.toDouble())
          : Size(image.width.toDouble(), image.height.toDouble());
      final blocks = await _readAndTranslate(() => _reader.readBlocksFrom(input));
      if (!mounted || _phase != _Phase.live) return;
      if (blocks.isEmpty) {
        // Keep the last subtitles for a moment so they don't flicker.
        if (++_emptyFrames >= _emptyFramesToClear && _liveBlocks.isNotEmpty) {
          setState(() => _liveBlocks = []);
        }
        return;
      }
      _emptyFrames = 0;
      setState(() {
        _liveSize = upright;
        _liveBlocks = blocks;
      });
    } catch (e) {
      debugPrint('Live text skipped a frame: $e');
    }
  }

  /// Reads the text, in reading order, and translates it when Translate is on.
  Future<List<_Block>> _readAndTranslate(Future<List<TextBlock>> Function() read) async {
    final found = await read();
    found.sort((a, b) {
      // Same row (overlapping vertically): left to right; otherwise top to bottom.
      final ra = a.boundingBox, rb = b.boundingBox;
      final sameRow = ra.top < rb.bottom && rb.top < ra.bottom;
      return sameRow ? ra.left.compareTo(rb.left) : ra.top.compareTo(rb.top);
    });
    final texts = [for (final b in found) b.lines.map((l) => l.text).join(' ')];
    List<String>? translated;
    if (_canTranslate && texts.isNotEmpty) {
      translated = await _translator.translateAll(texts, _langs.source!, _langs.target!);
    }
    return [
      for (var i = 0; i < found.length; i++) _Block(found[i].boundingBox, texts[i], translated?[i]),
    ];
  }

  /// Which way to turn the camera frame so the text is upright.
  InputImageRotation _rotation(CameraDescription camera, DeviceOrientation device) {
    const degrees = {
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };
    final d = degrees[device] ?? 0;
    final turn = camera.lensDirection == CameraLensDirection.front
        ? (camera.sensorOrientation + d) % 360
        : (camera.sensorOrientation - d + 360) % 360;
    return InputImageRotationValue.fromRawValue(turn) ?? InputImageRotation.rotation0deg;
  }

  /// Text reading only needs brightness, so copy the Y plane and leave the
  /// colour half grey. Much faster than converting every colour pixel.
  Uint8List _toNv21(CameraImage image) {
    final w = image.width, h = image.height;
    final out = Uint8List(w * h + 2 * (w ~/ 2) * (h ~/ 2));
    final y = image.planes.first;
    if (y.bytesPerRow == w) {
      out.setRange(0, w * h, y.bytes);
    } else {
      for (var row = 0; row < h; row++) {
        out.setRange(row * w, row * w + w, y.bytes, row * y.bytesPerRow);
      }
    }
    out.fillRange(w * h, out.length, 128);
    return out;
  }

  void _onLanguagesChanged() {
    if (!mounted) return;
    setState(() => _liveBlocks = []);
    if (_phase == _Phase.photo && _photo != null) _readPhoto(_photo!, save: false);
  }

  Future<void> _toggleTranslate() async {
    await widget.prefs.setCameraTranslate(!_translateOn);
    if (!mounted) return;
    setState(() => _liveBlocks = []);
    if (_phase == _Phase.photo && _photo != null) _readPhoto(_photo!, save: false);
  }

  // ----------------------------------------------------------- pause/resume

  Future<void> _pause() async {
    final c = _camera;
    setState(() => _phase = _Phase.paused);
    await _stopStream();
    try {
      await c?.pausePreview();
    } catch (_) {}
    await _saveAndSpeak(_liveBlocks);
  }

  Future<void> _resume() async {
    if (!mounted) return;
    final c = _camera;
    setState(() {
      _phase = _Phase.live;
      _photo = null;
      _photoBlocks = [];
    });
    try {
      if (c != null && c.value.isPreviewPaused) await c.resumePreview();
    } catch (_) {}
    await _startStream();
  }

  String _textOf(List<_Block> blocks) => blocks.map((b) => b.text).join('\n');

  String? _translationOf(List<_Block> blocks) => blocks.isEmpty || blocks.first.translated == null
      ? null
      : blocks.map((b) => b.translated).join('\n');

  /// Keeps the text in History and, if wanted, speaks it on the glasses.
  Future<void> _saveAndSpeak(List<_Block> blocks) async {
    if (blocks.isEmpty) return;
    final text = _textOf(blocks);
    final translation = _translationOf(blocks);
    final from = _langs.source, to = _langs.target;
    final translated = translation != null && from != null && to != null;
    await widget.history.add(HistoryEntry(
      kind: EntryKind.translation,
      text: translation ?? text,
      original: translated ? text : null,
      languages: translated ? '${from.bcpCode.toUpperCase()} → ${to.bcpCode.toUpperCase()}' : null,
      voice: translated ? to.bcpCode : null,
    ));
    if (widget.prefs.autoSpeak && widget.link.isConnected) {
      try {
        await widget.link.send({
          'type': 'speak',
          'text': translation ?? text,
          if (translated) 'voice': to.bcpCode,
        });
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------ gallery

  Future<void> _fromGallery() async {
    await _stopStream();
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) {
      if (_phase == _Phase.live) await _startStream();
      return;
    }
    await _readPhoto(File(picked.path));
  }

  Future<void> _readPhoto(File photo, {bool save = true}) async {
    setState(() {
      _phase = _Phase.reading;
      _photo = photo;
      _photoSize = null;
      _photoBlocks = [];
    });
    try {
      final size = await _imageSize(photo);
      final blocks = await _readAndTranslate(() => _reader.readBlocks(photo.path));
      if (!mounted) return;
      if (blocks.isEmpty) {
        _toast('No text found in that photo.');
        await _resume();
        return;
      }
      setState(() {
        _photoSize = size;
        _photoBlocks = blocks;
        _phase = _Phase.photo;
      });
      if (save) await _saveAndSpeak(blocks);
    } catch (e) {
      _toast('Could not read the photo: ${'$e'.replaceFirst('Exception: ', '')}');
      await _resume();
    }
  }

  /// The photo's size as Flutter draws it (already turned upright).
  Future<Size> _imageSize(File file) {
    final done = Completer<Size>();
    final stream = FileImage(file).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (!done.isCompleted) {
        done.complete(Size(info.image.width.toDouble(), info.image.height.toDouble()));
      }
      stream.removeListener(listener);
    }, onError: (e, _) {
      if (!done.isCompleted) done.completeError(e);
      stream.removeListener(listener);
    });
    stream.addListener(listener);
    return done.future;
  }

  // ------------------------------------------------------------- actions

  Future<void> _toggleTorch() async {
    final c = _camera;
    if (c == null) return;
    try {
      await c.setFlashMode(_torch ? FlashMode.off : FlashMode.torch);
      setState(() => _torch = !_torch);
    } catch (_) {
      _toast('This camera has no light.');
    }
  }

  Future<void> _speak() {
    final translation = _translationOf(_blocks);
    return runWithToast(
      context,
      () => widget.link.send({
        'type': 'speak',
        'text': translation ?? _textOf(_blocks),
        if (translation != null) 'voice': _langs.target!.bcpCode,
      }),
    );
  }

  Future<void> _copy() async {
    final translation = _translationOf(_blocks);
    final text = _textOf(_blocks);
    await Clipboard.setData(
        ClipboardData(text: translation == null ? text : '$text\n\n$translation'));
    _toast('Text copied');
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: ListenableBuilder(
        listenable: Listenable.merge([_langs, widget.link, widget.prefs]),
        builder: (context, _) => Stack(children: [
          Positioned.fill(child: _viewfinder()),
          Positioned(left: 0, right: 0, top: 0, child: _topBar()),
          Positioned(left: 0, right: 0, bottom: 0, child: _bottom()),
        ]),
      ),
    );
  }

  Widget _viewfinder() {
    if ((_phase == _Phase.photo || _phase == _Phase.reading) && _photo != null) {
      return _PhotoWithOutlines(
        photo: _photo!,
        photoSize: _photoSize,
        blocks: _photoBlocks,
        reading: _phase == _Phase.reading,
      );
    }
    final c = _camera;
    if (_cameraError != null) return _cameraProblem();
    if (c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    // Fill the screen with the preview (cropping the edges if needed) and
    // outline the text it found in the same coordinates.
    final preview = c.value.previewSize!;
    final screen = MediaQuery.sizeOf(context);
    final landscape = screen.width > screen.height;
    final boxW = landscape ? preview.width : preview.height;
    final boxH = landscape ? preview.height : preview.width;
    final sx = screen.width / boxW, sy = screen.height / boxH;
    final fitScale = sx > sy ? sx : sy;
    final size = _liveSize;

    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: boxW,
          height: boxH,
          child: Stack(fit: StackFit.expand, children: [
            CameraPreview(c),
            if (size != null)
              for (final b in _liveBlocks)
                Positioned.fromRect(
                  rect: Rect.fromLTRB(
                    b.rect.left * boxW / size.width,
                    b.rect.top * boxH / size.height,
                    b.rect.right * boxW / size.width,
                    b.rect.bottom * boxH / size.height,
                  ).inflate(4 / fitScale),
                  child: _TextOutline(strokeWidth: 2.5 / fitScale),
                ),
          ]),
        ),
      ),
    );
  }

  Widget _cameraProblem() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.no_photography_outlined, size: 56, color: VL.danger),
          const SizedBox(height: 16),
          Text(
            _cameraError!,
            textAlign: TextAlign.center,
            style: bodyFont(color: Colors.white, height: 1.4),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _permissionDenied ? openAppSettings : _startCamera,
            icon: Icon(_permissionDenied ? Icons.settings : Icons.refresh),
            label: Text(_permissionDenied ? 'Open phone settings' : 'Try again'),
          ),
          if (_permissionDenied)
            TextButton(onPressed: _startCamera, child: const Text('I allowed it, try again')),
        ]),
      ),
    );
  }

  Widget _topBar() {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 20),
          child: Row(children: [
            _RoundButton(
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onPressed: () => Navigator.maybePop(context),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Center(
                child: _translateOn
                    ? ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: TranslationLanguageBar(languages: _langs),
                      )
                    : Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0x99000000),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.subtitles_outlined, size: 18, color: VL.accent),
                          const SizedBox(width: 8),
                          Text('Live text',
                              style: bodyFont(weight: FontWeight.w600, color: Colors.white)),
                        ]),
                      ),
              ),
            ),
            const SizedBox(width: 8),
            if (_phase == _Phase.live && _camera != null)
              _RoundButton(
                icon: _torch ? Icons.flashlight_on : Icons.flashlight_off_outlined,
                tooltip: _torch ? 'Light off' : 'Light on',
                onPressed: _toggleTorch,
                active: _torch,
              )
            else
              const SizedBox(width: 48),
          ]),
        ),
      ),
    );
  }

  Widget _bottom() {
    final Widget content;
    if (_phase == _Phase.paused || _phase == _Phase.photo) {
      content = _frozenPanel();
    } else {
      content = _liveControls();
    }
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: content,
        ),
      ),
    );
  }

  Widget _liveControls() {
    final reading = _phase == _Phase.reading;
    final screenH = MediaQuery.sizeOf(context).height;
    final needsPacks = _translateOn && _langs.loaded && !_langs.packsReady;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (needsPacks) ...[
        DownloadPrompt(
          downloading: _langs.downloading,
          onDownload: () =>
              runWithToast(context, _langs.downloadPacks, success: 'Language packs ready'),
        ),
        const SizedBox(height: 10),
      ],
      if (_liveBlocks.isNotEmpty && !reading)
        SubtitleView(
          text: _textOf(_liveBlocks),
          translation: _translationOf(_liveBlocks),
          scale: widget.prefs.captionSize.scale,
          maxHeight: screenH * 0.32,
        )
      else
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0x99000000),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            reading ? 'Reading the photo…' : 'Point at letters or words to see them here',
            style: bodyFont(size: 13, color: Colors.white),
          ),
        ),
      const SizedBox(height: 12),
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _RoundButton(
          icon: Icons.photo_library_outlined,
          tooltip: 'Read a saved photo',
          onPressed: reading ? null : _fromGallery,
        ),
        Semantics(
          button: true,
          label: 'Pause and keep this text',
          child: GestureDetector(
            onTap: reading || _camera == null ? null : _pause,
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 4),
              ),
              padding: const EdgeInsets.all(5),
              child: DecoratedBox(
                decoration: const BoxDecoration(color: VL.accent, shape: BoxShape.circle),
                child: Center(
                  child: reading
                      ? const SizedBox.square(
                          dimension: 24,
                          child: CircularProgressIndicator(strokeWidth: 3, color: VL.onAccent),
                        )
                      : const Icon(Icons.pause_rounded, color: VL.onAccent, size: 30),
                ),
              ),
            ),
          ),
        ),
        _RoundButton(
          icon: Icons.translate,
          tooltip: _translateOn ? 'Translate is on' : 'Translate is off',
          onPressed: _toggleTranslate,
          active: _translateOn,
        ),
      ]),
    ]);
  }

  Widget _frozenPanel() {
    final connected = widget.link.isConnected;
    final screenH = MediaQuery.sizeOf(context).height;
    final empty = _blocks.isEmpty;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (empty)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0x99000000),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text('No text was in view.', style: bodyFont(size: 13, color: Colors.white)),
        )
      else
        SubtitleView(
          text: _textOf(_blocks),
          translation: _translationOf(_blocks),
          scale: widget.prefs.captionSize.scale,
          maxHeight: screenH * 0.36,
        ),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: _resume,
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            label: const Text('Resume'),
          ),
        ),
        if (!empty) ...[
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: connected ? _speak : null,
              style: OutlinedButton.styleFrom(
                backgroundColor: const Color(0xCC000000),
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.volume_up_outlined, size: 18),
              label: Text(
                connected ? 'Speak on glasses' : 'Glasses off',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: 8),
          _RoundButton(icon: Icons.copy_rounded, tooltip: 'Copy text', onPressed: _copy),
        ],
      ]),
    ]);
  }
}

/// A thin frame around text the camera has read.
class _TextOutline extends StatelessWidget {
  const _TextOutline({required this.strokeWidth});

  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0x223DD6F5),
          border: Border.all(color: VL.accent, width: strokeWidth),
          borderRadius: BorderRadius.circular(strokeWidth * 2),
        ),
      ),
    );
  }
}

/// A gallery photo with the text it contains outlined.
class _PhotoWithOutlines extends StatelessWidget {
  const _PhotoWithOutlines({
    required this.photo,
    required this.photoSize,
    required this.blocks,
    required this.reading,
  });

  final File photo;
  final Size? photoSize;
  final List<_Block> blocks;
  final bool reading;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final size = photoSize;
      final children = <Widget>[
        Positioned.fill(child: Image.file(photo, fit: BoxFit.contain, gaplessPlayback: true)),
      ];
      if (size != null) {
        // Where the photo lands on screen with BoxFit.contain.
        final fitted = applyBoxFit(BoxFit.contain, size, box.biggest).destination;
        final scale = fitted.width / size.width;
        final offset = Offset(
          (box.maxWidth - fitted.width) / 2,
          (box.maxHeight - fitted.height) / 2,
        );
        for (final b in blocks) {
          final r = Rect.fromLTWH(
            offset.dx + b.rect.left * scale,
            offset.dy + b.rect.top * scale,
            b.rect.width * scale,
            b.rect.height * scale,
          ).inflate(3);
          children.add(Positioned.fromRect(rect: r, child: const _TextOutline(strokeWidth: 2)));
        }
      }
      if (reading) {
        children.add(const Positioned.fill(
          child: ColoredBox(
            color: Color(0x66000000),
            child: Center(child: CircularProgressIndicator()),
          ),
        ));
      }
      return Stack(children: children);
    });
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 22),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(48),
        backgroundColor: active ? VL.accent : const Color(0x99000000),
        foregroundColor: active ? VL.onAccent : Colors.white,
        disabledBackgroundColor: const Color(0x66000000),
        disabledForegroundColor: Colors.white38,
      ),
    );
  }
}
