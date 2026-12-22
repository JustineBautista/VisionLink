import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import '../glasses_camera.dart';
import '../sign/fsl_dictionary.dart';
import '../sign/fsl_lessons.dart';
import '../sign/fsl_model.dart';
import '../sign/hand_tracker.dart';
import '../sign/letter_speller.dart';
import '../sign/sign_classifier.dart';
import '../theme.dart';
import '../visionlink_link.dart';
import '../widgets.dart';

/// Lets screens pause their camera while another page covers them.
final pageRouteObserver = RouteObserver<PageRoute<dynamic>>();

/// The live Filipino Sign Language view, laid out like the Capstone
/// prototype's window: the camera with the hand skeleton and a box around the
/// hand, a status panel (FPS, hand, letter + confidence, status, text), and
/// the signed text as a subtitle.
///
/// The picture comes from the glasses (Raspberry Pi) camera when they are
/// connected, streamed over the glasses Wi-Fi, or from the phone camera. Either
/// way the phone finds the hand and reads the letter with the FSL model.
///
/// [embedded] is for the Live tab (no back button); [active] says whether the
/// tab is showing, so the camera only runs while it is.
class SignScreen extends StatefulWidget {
  const SignScreen({
    super.key,
    required this.link,
    required this.prefs,
    required this.history,
    this.embedded = false,
    this.active = true,
    this.onOpenGlasses,
    this.useGlassesRequests,
  });

  /// Each change asks the Live view to switch to the glasses camera
  /// (e.g. "Read signs with the glasses" on the Glasses tab).
  final ValueListenable<int>? useGlassesRequests;

  /// Opens the Glasses tab (to connect them).
  final VoidCallback? onOpenGlasses;

  final VisionLinkLink link;
  final AppPrefs prefs;
  final HistoryStore history;
  final bool embedded;
  final bool active;

  @override
  State<SignScreen> createState() => _SignScreenState();
}

class _SignScreenState extends State<SignScreen> with WidgetsBindingObserver, RouteAware {
  /// Same key the glasses camera screen uses for its picture rotation.
  static const _turnsKey = 'glasses_camera_turns';

  final _tracker = HandTracker();
  final _samples = SignSamples();
  late final _classifier = SignClassifier(_samples);
  final _speller = LetterSpeller();

  /// Where the picture comes from: the glasses (Pi) camera or the phone's.
  late bool _onGlasses = widget.link.isConnected;

  /// The camera is on (phone camera, or the glasses video).
  bool _running = false;
  bool _coveredByPage = false;
  bool _modelReady = false;

  /// The Capstone word list: meanings, and fixes for misread letters.
  FslDictionary? _dictionary;
  bool _trackerReady = false;
  bool _busy = false;
  String? _error;

  // Phone camera.
  CameraController? _camera;
  List<CameraDescription> _cameras = [];
  CameraDescription? _description;
  bool _front = true;
  bool _permissionDenied = false;

  // Glasses camera.
  GlassesCamera? _glasses;
  StreamSubscription<Uint8List>? _glassesSub;
  String? _glassesStatus;
  Uint8List? _glassesFrame;
  Size? _glassesFrameSize;
  int _turns = 0;

  // What was found in the latest picture.
  Hand? _hand;
  SignGuess? _guess;

  /// Why the hand can't be read well right now (cut off, too far), or null.
  String? _handIssue;

  // Frames per second.
  int _frames = 0;
  DateTime _fpsSince = DateTime.now();
  double _fps = 0;

  /// Learn mode: the letter the user is learning to sign, or null.
  String? _learning;
  final _progress = LessonProgress();

  /// When the hand started showing [_learning], and whether it was signed right.
  DateTime? _learnMatchSince;
  bool _learnDone = false;
  Timer? _learnNextTimer;

  /// How long the right sign must be held to count.
  static const _learnHold = Duration(milliseconds: 900);

  /// Keeps the glasses video for a while after leaving the Live tab, so a quick
  /// look at another tab doesn't mean rejoining the glasses Wi-Fi.
  static const _glassesGrace = Duration(seconds: 60);
  Timer? _graceTimer;

  /// The video is still on but nothing is read (Live tab not showing).
  bool _idle = false;

  /// The user picked the phone camera this session; don't offer the glasses.
  bool _userChosePhone = false;
  late bool _wasConnected = widget.link.isConnected;

  bool get _shouldRun => widget.active && !_coveredByPage;
  String get _text => _speller.text;

  /// The phone's front camera is mirrored like a selfie; the others aren't.
  bool get _mirrored => !_onGlasses && _front;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _samples.load();
    _progress.load();
    FslDictionary.shared().then((d) {
      if (mounted) setState(() => _dictionary = d);
    }).catchError((Object e) {
      debugPrint('FSL word list not loaded: $e');
    });
    FslModel.shared().then((m) {
      _classifier.model = m;
      if (mounted) setState(() => _modelReady = true);
    }).catchError((Object e) {
      debugPrint('FSL model not loaded, using built-in rules: $e');
    });
    widget.link.addListener(_onLinkChanged);
    widget.useGlassesRequests?.addListener(_onUseGlassesRequest);
    if (_shouldRun) _start();
    // First time on the Live tab: explain how signing letters works.
    if (widget.embedded && !widget.prefs.seenSignHelp) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) _showHelp();
      });
    }
  }

  Future<void> _showHelp() async {
    await widget.prefs.markSignHelpSeen();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _HowToSheet(),
    );
  }

  void _glassesUnavailable() {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: const Text('Connect your glasses first to use their camera.'),
      action: widget.onOpenGlasses == null
          ? null
          : SnackBarAction(label: 'Connect', onPressed: widget.onOpenGlasses!),
    ));
  }

  /// Says why the battery shows what it shows.
  void _explainBattery() {
    final link = widget.link;
    final percent = link.batteryPercent;
    final String text;
    if (!link.isConnected) {
      text = 'Connect your glasses to see their battery.';
    } else if (percent != null) {
      text = 'Glasses battery: $percent%${link.batteryCharging == true ? ', charging' : ''}.';
    } else if (link.batteryReported) {
      text = "The glasses can't read their battery. Check the battery board "
          '(see BATTERY.md on the Pi).';
    } else {
      text = 'Waiting for the glasses to report their battery…';
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(text),
      action: link.isConnected || widget.onOpenGlasses == null
          ? null
          : SnackBarAction(label: 'Connect', onPressed: widget.onOpenGlasses!),
    ));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) pageRouteObserver.subscribe(this, route);
  }

  @override
  void didUpdateWidget(SignScreen old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) _sync();
  }

  @override
  void dispose() {
    pageRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    widget.link.removeListener(_onLinkChanged);
    widget.useGlassesRequests?.removeListener(_onUseGlassesRequest);
    _graceTimer?.cancel();
    _learnNextTimer?.cancel();
    _progress.dispose();
    _stop();
    super.dispose();
  }

  /// Glasses came or went: offer their camera, or fall back to the phone's.
  void _onLinkChanged() {
    final connected = widget.link.isConnected;
    if (connected == _wasConnected || !mounted) return;
    _wasConnected = connected;
    final messenger = ScaffoldMessenger.of(context);
    if (!connected && _onGlasses) {
      // Not the user's choice, so keep offering the glasses when they return.
      final chose = _userChosePhone;
      _useGlasses(false);
      _userChosePhone = chose;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(const SnackBar(
        content: Text('The glasses disconnected, so the phone camera is used now.'),
      ));
    } else if (connected && !_onGlasses && !_userChosePhone && widget.active) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(
        content: const Text('Glasses connected.'),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(label: 'Use their camera', onPressed: () => _useGlasses(true)),
      ));
    }
  }

  void _onUseGlassesRequest() {
    if (widget.link.isConnected) _useGlasses(true);
  }

  // Another page covered this one, or came off it.
  @override
  void didPushNext() {
    _coveredByPage = true;
    _sync();
  }

  @override
  void didPopNext() {
    _coveredByPage = false;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The phone camera must be released in the background; the glasses video
    // can keep going.
    if (_onGlasses || !_running) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      final c = _camera;
      _camera = null;
      c?.dispose();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed && _camera == null) {
      _openCamera();
    }
  }

  /// Starts or stops to match whether the screen is showing.
  void _sync() {
    if (_shouldRun) {
      _graceTimer?.cancel();
      _graceTimer = null;
      _idle = false;
      if (!_running) _start();
    } else if (_running) {
      // Another page needs the camera now; a tab switch can wait a minute.
      if (_onGlasses && !_coveredByPage) {
        _idle = true;
        _graceTimer ??= Timer(_glassesGrace, () {
          _graceTimer = null;
          if (!_shouldRun && _running) {
            _stop();
            if (mounted) setState(() {});
          }
        });
      } else {
        _stop();
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _start() async {
    _running = true;
    setState(() => _error = null);
    try {
      await _tracker.start();
      _trackerReady = true;
    } catch (e) {
      if (mounted) setState(() => _error = 'Hand tracking could not start: $e');
      return;
    }
    if (!_running || !mounted) return;
    await (_onGlasses ? _startGlasses() : _openCamera());
  }

  void _stop() {
    _running = false;
    _idle = false;
    _graceTimer?.cancel();
    _graceTimer = null;
    _glassesSub?.cancel();
    _glassesSub = null;
    final g = _glasses;
    _glasses = null;
    g?.dispose();
    _glassesFrame = null;
    final c = _camera;
    _camera = null;
    c?.dispose();
    if (_trackerReady) {
      _trackerReady = false;
      _tracker.stop().catchError((_) {});
    }
    _hand = null;
    _guess = null;
  }

  Future<void> _useGlasses(bool glasses) async {
    if (!glasses) _userChosePhone = true;
    if (glasses == _onGlasses) return;
    if (glasses && !widget.link.isConnected) {
      _toast('Connect the glasses first.');
      return;
    }
    _stop();
    setState(() {
      _onGlasses = glasses;
      _error = null;
      _learnMatchSince = null;
      _fps = 0;
    });
    _classifier.reset();
    _speller.reset();
    if (_shouldRun) await _start();
  }

  // ------------------------------------------------------- glasses camera

  Future<void> _startGlasses() async {
    _turns = (await SharedPreferences.getInstance()).getInt(_turnsKey) ?? 0;
    final glasses = GlassesCamera(widget.link);
    _glasses = glasses;
    setState(() => _glassesStatus = 'Turning on the glasses camera…');
    try {
      await glasses.start(status: (s) {
        if (mounted && _glasses == glasses) setState(() => _glassesStatus = s);
      });
      if (!mounted || _glasses != glasses) return;
      _glassesSub = glasses.frames.listen(_onGlassesFrame);
    } catch (e) {
      if (!mounted || _glasses != glasses) return;
      setState(() {
        _glassesStatus = null;
        _error = 'The glasses camera could not start.\n'
            '${'$e'.replaceFirst(RegExp(r'^(Exception|Bad state): '), '')}';
      });
    }
  }

  void _onGlassesFrame(Uint8List jpeg) {
    if (!mounted || _idle) return;
    if (_glassesStatus != null || _glassesFrame == null) {
      // First picture: work out its size for the hand overlay.
      decodeImageFromList(jpeg).then((img) {
        if (mounted) setState(() => _glassesFrameSize = Size(img.width * 1.0, img.height * 1.0));
        img.dispose();
      }).catchError((_) {});
    }
    setState(() {
      _glassesStatus = null;
      _glassesFrame = jpeg;
    });
    if (_busy || !_trackerReady) return;
    _busy = true;
    _readGlassesFrame(jpeg).whenComplete(() => _busy = false);
  }

  Future<void> _readGlassesFrame(Uint8List jpeg) async {
    try {
      final hands = await _tracker.detectJpeg(jpeg, turns: _turns);
      if (mounted && _onGlasses && _running) _update(hands.isEmpty ? null : hands.first);
    } catch (e) {
      debugPrint('Glasses frame skipped: $e');
    }
  }

  // ------------------------------------------------------- phone camera

  /// True while the camera is being opened, so a second call (e.g. when the
  /// app comes back from the camera permission popup) doesn't open it twice.
  bool _cameraStarting = false;

  Future<void> _openCamera() async {
    if (_cameraStarting) return;
    _cameraStarting = true;
    try {
      await _openCameraNow();
    } finally {
      _cameraStarting = false;
    }
  }

  Future<void> _openCameraNow() async {
    setState(() {
      _error = null;
      _permissionDenied = false;
    });
    try {
      if (_cameras.isEmpty) _cameras = await availableCameras();
      if (_cameras.isEmpty) throw Exception('This phone has no camera.');
      final want = _front ? CameraLensDirection.front : CameraLensDirection.back;
      final description = _cameras.firstWhere(
        (c) => c.lensDirection == want,
        orElse: () => _cameras.first,
      );
      final old = _camera;
      _camera = null;
      await old?.dispose();
      final controller = CameraController(
        description,
        // Hands are big in the picture, so a small frame is enough and fast.
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      if (!mounted || _onGlasses || !_running) {
        await controller.dispose();
        return;
      }
      setState(() {
        _camera = controller;
        _description = description;
        _front = description.lensDirection == CameraLensDirection.front;
      });
      await controller.startImageStream(_onFrame);
    } on CameraException catch (e) {
      if (!mounted) return;
      setState(() {
        _permissionDenied = e.code.contains('AccessDenied');
        _error = _permissionDenied
            ? 'Allow camera access so the app can see the signs.'
            : 'The camera could not start (${e.description ?? e.code}).';
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _switchCamera() async {
    _front = !_front;
    _classifier.reset();
    await _openCamera();
  }

  void _onFrame(CameraImage image) {
    if (_busy || !_trackerReady) return;
    _busy = true;
    _readFrame(image).whenComplete(() => _busy = false);
  }

  Future<void> _readFrame(CameraImage image) async {
    final c = _camera, cam = _description;
    if (c == null || cam == null) return;
    try {
      final hands = await _tracker.detect(
        image,
        rotation: _rotation(cam, c.value.deviceOrientation),
        mirror: cam.lensDirection == CameraLensDirection.front,
      );
      if (!mounted || _onGlasses || !_running) return;
      _update(hands.isEmpty ? null : hands.first);
    } catch (e) {
      debugPrint('Sign frame skipped: $e');
    }
  }

  int _rotation(CameraDescription camera, DeviceOrientation device) {
    const degrees = {
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };
    final d = degrees[device] ?? 0;
    return camera.lensDirection == CameraLensDirection.front
        ? (camera.sensorOrientation + d) % 360
        : (camera.sensorOrientation - d + 360) % 360;
  }

  // ----------------------------------------------------------- reading

  void _update(Hand? hand) {
    final now = DateTime.now();
    _frames++;
    final span = now.difference(_fpsSince).inMilliseconds;
    if (span >= 1000) {
      _fps = _frames * 1000 / span;
      _frames = 0;
      _fpsSince = now;
    }

    if (_learning != null) {
      // Learning: check the sign against the letter; nothing is typed.
      if (hand == null) _classifier.reset();
      _handIssue = hand == null ? null : _checkHand(hand);
      final guess = hand == null || _handIssue != null ? null : _classifier.classify(hand);
      _checkLesson(guess, now);
      setState(() {
        _hand = hand;
        _guess = guess;
      });
      return;
    }

    if (hand == null) _classifier.reset();
    _handIssue = hand == null ? null : _checkHand(hand);
    // A cut-off or tiny hand is often read as the wrong letter, so don't guess.
    final guess = hand == null || _handIssue != null ? null : _classifier.classify(hand);
    _speller.update(guess?.letter,
        hand: hand != null, now: now, at: hand == null ? null : _spot(hand));
    final added = _speller.added;
    if (added != null) {
      HapticFeedback.selectionClick();
      // Say the letter on the glasses speakers right away.
      if (widget.prefs.speakLetters && widget.link.isConnected) {
        widget.link.send({'type': 'speak', 'text': added}).catchError((_) {});
      }
    }
    final word = _speller.finishedWord;
    if (word != null && word.isNotEmpty) _onWordFinished(word);
    setState(() {
      _hand = hand;
      _guess = guess;
    });
  }

  /// The middle and size of the hand, in picture heights, so the speller can
  /// tell a slide (to sign a letter twice) from holding still.
  static HandSpot _spot(Hand hand) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final p in hand.points) {
      final x = p.x * hand.aspect;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
    final w = maxX - minX, h = maxY - minY;
    return (x: (minX + maxX) / 2, y: (minY + maxY) / 2, size: w > h ? w : h);
  }

  /// A word was finished: fix a misread letter if it is clearly a known word,
  /// then say it (with its meaning) on the glasses.
  void _onWordFinished(String spelled) {
    final match = _dictionary?.match(spelled);
    var word = spelled;
    if (match != null && match.corrected) {
      word = match.word;
      _replaceLastWord(spelled, word);
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(
        content: Text('Read “$spelled”, corrected to “$word” (${match.meaning}).'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            if (mounted) setState(() => _replaceLastWord(word, spelled));
          },
        ),
      ));
    }
    if (widget.prefs.autoSpeak && widget.link.isConnected) {
      final meaning = match?.meaning;
      final say = meaning == null || meaning.toUpperCase() == word ? word : '$word. $meaning';
      widget.link.send({'type': 'speak', 'text': say}).catchError((_) {});
    }
  }

  /// Swaps the last occurrence of the word [from] in the text for [to].
  void _replaceLastWord(String from, String to) {
    final text = _speller.text;
    final at = text.lastIndexOf(from);
    if (at < 0) return;
    _speller.text = text.replaceRange(at, at + from.length, to);
  }

  /// Fingers outside the picture or a far-away hand make letters unreliable.
  static String? _checkHand(Hand hand) {
    var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0;
    for (final p in hand.points) {
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
    if (minX < 0.01 || maxX > 0.99 || minY < 0.01 || maxY > 0.99) {
      return 'Move your whole hand into the picture';
    }
    // Size in square units (x is a share of the width, y of the height).
    final w = (maxX - minX) * hand.aspect, h = maxY - minY;
    if ((w > h ? w : h) < 0.12) return 'Bring your hand a little closer';
    return null;
  }

  // ----------------------------------------------------------- text

  void _space() => setState(_speller.space);
  void _backspace() => setState(_speller.backspace);

  /// The text last saved to History, so Clear doesn't save it twice.
  String? _savedText;

  /// Clears the text after keeping it in History, with a few seconds to undo.
  Future<void> _clear() async {
    final before = _speller.text;
    if (before.isEmpty) return;
    final entry = await _saveText(quiet: true);
    if (!mounted) return;
    setState(() {
      _speller.clear();
      _speller.reset();
      _classifier.reset();
    });
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(entry == null ? 'Text cleared' : 'Text cleared and kept in History'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          if (entry != null) widget.history.remove(entry);
          if (_savedText == before.trim()) _savedText = null;
          if (mounted) setState(() => _speller.text = before);
        },
      ),
    ));
  }

  Future<void> _speak() async {
    final text = _text.trim();
    if (text.isEmpty) return;
    await runWithToast(context, () => widget.link.send({'type': 'speak', 'text': text}));
  }

  /// Keeps the text in History (once). Returns the new entry, if any.
  Future<HistoryEntry?> _saveText({bool quiet = false}) async {
    final text = _text.trim();
    if (text.isEmpty) return null;
    if (text == _savedText) {
      if (!quiet) _toast('Already in History');
      return null;
    }
    final entry = HistoryEntry(
      kind: EntryKind.translation,
      text: text,
      original: _dictionary?.meaningOf(text),
      languages: signLanguageLabel,
    );
    await widget.history.add(entry);
    _savedText = text;
    if (!quiet) _toast('Saved to History');
    return entry;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  // ----------------------------------------------------------- learn

  /// Lets the user pick a letter to learn, then shows how to sign it.
  Future<void> _openLearn() async {
    final letter = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _LearnSheet(progress: _progress, samples: _samples),
    );
    if (letter == null || !mounted) return;
    _startLesson(letter);
  }

  void _startLesson(String letter) {
    _learnNextTimer?.cancel();
    _classifier.reset();
    setState(() {
      _learning = letter;
      _learnMatchSince = null;
      _learnDone = false;
    });
  }

  /// The letter before (-1) or after (1) the one being learned.
  void _stepLesson(int by) {
    final i = signLetters.indexOf(_learning!);
    _startLesson(signLetters[(i + by + signLetters.length) % signLetters.length]);
  }

  void _endLessons() {
    _learnNextTimer?.cancel();
    _classifier.reset();
    _speller.reset();
    setState(() {
      _learning = null;
      _learnMatchSince = null;
      _learnDone = false;
    });
  }

  /// 0..1: how long the right sign has been held.
  double get _learnHeld {
    if (_learnDone) return 1;
    final since = _learnMatchSince;
    if (since == null) return 0;
    return (DateTime.now().difference(since).inMilliseconds / _learnHold.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  /// The sign counts once the camera reads the right letter for [_learnHold].
  void _checkLesson(SignGuess? guess, DateTime now) {
    final letter = _learning!;
    if (_learnDone) return;
    if (guess?.letter != letter) {
      _learnMatchSince = null;
      return;
    }
    _learnMatchSince ??= now;
    if (now.difference(_learnMatchSince!) < _learnHold) return;
    _learnDone = true;
    HapticFeedback.mediumImpact();
    _progress.markLearned(letter);
    if (widget.prefs.speakLetters && widget.link.isConnected) {
      widget.link.send({'type': 'speak', 'text': '$letter. Correct!'}).catchError((_) {});
    }
    // A moment to enjoy it, then the next letter.
    _learnNextTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted && _learning == letter) _stepLesson(1);
    });
  }

  // ----------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.link, widget.prefs]),
      builder: (context, _) {
        final live = _running && _error == null && _glassesStatus == null;
        return Scaffold(
          backgroundColor: Colors.black,
          body: Stack(children: [
            Positioned.fill(child: _onGlasses ? _glassesView() : _viewfinder()),
            Positioned(left: 0, right: 0, top: 0, child: _topBar()),
            if (live && _learning == null)
              Positioned(
                left: 12,
                right: 12,
                top: MediaQuery.paddingOf(context).top + 72,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: _LetterCard(
                    hint: _hand != null ? _handIssue : null,
                    letter: _speller.stable ?? _guess?.letter,
                    confidence: _guess?.confidence ?? 0,
                    held: _speller.held,
                    status: _speller.status,
                    showDetails: widget.prefs.liveDetails,
                    onToggleDetails: () => widget.prefs.setLiveDetails(!widget.prefs.liveDetails),
                    details: '${_fps.toStringAsFixed(1)} fps · '
                        '${_onGlasses ? 'Glasses camera' : (_front ? 'Front camera' : 'Back camera')}'
                        ' · Hand: ${_handLabel() ?? '—'}'
                        '${_modelReady ? '' : ' · loading model…'}',
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _learning != null ? _learnPanel() : _bottom(),
            ),
          ]),
        );
      },
    );
  }

  /// "Right (98%)". MediaPipe names hands as seen in a mirror, so for a
  /// picture that isn't mirrored its left and right are swapped.
  String? _handLabel() {
    final h = _hand;
    if (h == null) return null;
    final left = _mirrored ? h.isLeft : !h.isLeft;
    return '${left ? 'Left' : 'Right'} (${(h.score * 100).round()}%)';
  }

  Widget _problem(String message, {VoidCallback? retry, String? retryLabel, IconData? retryIcon}) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 96, 32, 140),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(_onGlasses ? Icons.videocam_off_outlined : Icons.no_photography_outlined,
              size: 56, color: VL.danger),
          const SizedBox(height: 16),
          Text(message,
              textAlign: TextAlign.center, style: bodyFont(color: Colors.white, height: 1.4)),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: retry,
            icon: Icon(retryIcon ?? (_permissionDenied ? Icons.settings : Icons.refresh)),
            label: Text(retryLabel ?? (_permissionDenied ? 'Open phone settings' : 'Try again')),
          ),
          if (_permissionDenied)
            TextButton(onPressed: _openCamera, child: const Text('I allowed it, try again')),
          if (_onGlasses)
            TextButton.icon(
              onPressed: () => _useGlasses(false),
              icon: const Icon(Icons.smartphone),
              label: const Text('Use the phone camera instead'),
            ),
        ]),
      ),
    );
  }

  Widget _paused() => Center(child: Text('Camera paused', style: bodyFont(color: VL.muted)));

  void _retry() {
    _stop();
    _start();
  }

  /// The glasses camera picture, turned upright, with the hand drawn on it.
  Widget _glassesView() {
    if (!widget.link.isConnected) {
      return _problem(
        'The glasses disconnected. Reconnect them, or use this phone’s camera.',
        retry: () => _useGlasses(false),
        retryLabel: 'Use phone camera',
        retryIcon: Icons.smartphone,
      );
    }
    if (_error != null) return _problem(_error!, retry: _retry);
    if (!_running) return _paused();
    final frame = _glassesFrame;
    if (_glassesStatus != null || frame == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_glassesStatus ?? 'Waiting for the picture…',
                textAlign: TextAlign.center, style: bodyFont(color: Colors.white)),
          ]),
        ),
      );
    }
    return LayoutBuilder(builder: (context, box) {
      final raw = _glassesFrameSize;
      final hand = _hand;
      Widget? overlay;
      if (raw != null && hand != null) {
        final upright = _turns.isOdd ? Size(raw.height, raw.width) : raw;
        final fitted = applyBoxFit(BoxFit.contain, upright, box.biggest).destination;
        final rect = Alignment.center.inscribe(fitted, Offset.zero & box.biggest);
        overlay = Positioned.fromRect(
          rect: rect,
          child: IgnorePointer(
            child: CustomPaint(
              painter: _HandPainter(
                hand,
                color: _overlayColor,
                scale: 1,
                label: _learning == null ? _handLabel() : null,
              ),
            ),
          ),
        );
      }
      return Stack(children: [
        Positioned.fill(
          child: RotatedBox(
            quarterTurns: _turns,
            child: Image.memory(frame, fit: BoxFit.contain, gaplessPlayback: true),
          ),
        ),
        if (overlay != null) overlay,
      ]);
    });
  }

  Color get _overlayColor => _learning != null
      ? (_learnDone || _learnMatchSince != null ? VL.accent : VL.lavender)
      : _speller.status == SignStatus.identified
          ? VL.accent
          : const Color(0xFFFFC857);

  Widget _viewfinder() {
    if (_error != null) {
      return _problem(_error!, retry: _permissionDenied ? openAppSettings : _retry);
    }
    if (!_running) return _paused();
    final c = _camera;
    if (c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    final preview = c.value.previewSize!;
    final screen = MediaQuery.sizeOf(context);
    final landscape = screen.width > screen.height;
    final boxW = landscape ? preview.width : preview.height;
    final boxH = landscape ? preview.height : preview.width;
    final sx = screen.width / boxW, sy = screen.height / boxH;
    final fitScale = sx > sy ? sx : sy;
    final hand = _hand;
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: boxW,
          height: boxH,
          child: Stack(fit: StackFit.expand, children: [
            CameraPreview(c),
            if (hand != null)
              IgnorePointer(
                child: CustomPaint(
                  painter: _HandPainter(
                    hand,
                    color: _overlayColor,
                    scale: 1 / fitScale,
                    label: _learning == null ? _handLabel() : null,
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _topBar() {
    final connected = widget.link.isConnected;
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
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
          child: Row(children: [
            if (!widget.embedded) ...[
              _RoundButton(
                  icon: Icons.arrow_back,
                  tooltip: 'Back',
                  onPressed: () => Navigator.maybePop(context)),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                // Shrinks on narrow screens instead of cutting off a word.
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: _SourceSwitch(
                    onGlasses: _onGlasses,
                    glassesAvailable: connected,
                    onChanged: _useGlasses,
                    onUnavailable: _glassesUnavailable,
                  ),
                ),
              ),
            ),
            // The glasses' battery, always shown: "—" until there is a reading.
            ListenableBuilder(
              listenable: widget.link,
              builder: (context, _) {
                final link = widget.link;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: BatteryBadge(
                    percent: link.isConnected ? link.batteryPercent : null,
                    charging: link.isConnected ? link.batteryCharging : null,
                    onTap: _explainBattery,
                  ),
                );
              },
            ),
            _RoundButton(
              icon: Icons.help_outline,
              tooltip: 'How to sign letters',
              onPressed: _showHelp,
            ),
            const SizedBox(width: 8),
            _RoundButton(
              icon: Icons.school_outlined,
              tooltip: 'Learn to sign letters',
              onPressed: _error == null && _running ? _openLearn : null,
            ),
            if (!_onGlasses) ...[
              const SizedBox(width: 8),
              _RoundButton(
                icon: Icons.cameraswitch_outlined,
                tooltip: _front ? 'Use back camera' : 'Use front camera',
                onPressed: _cameras.length > 1 && _running ? _switchCamera : null,
              ),
            ],
          ]),
        ),
      ),
    );
  }

  /// Learn mode: the photo and how to sign the letter, and what the camera sees.
  Widget _learnPanel() {
    final letter = _learning!;
    final guess = _guess;
    final matching = _learnDone || _learnMatchSince != null;
    const warn = Color(0xFFFFC857);
    final (String feedback, Color color) = _learnDone
        ? ('Correct! Well done.', VL.accent)
        : _hand == null
            ? ('Show your hand to the camera', Colors.white)
            : _handIssue != null
                ? (_handIssue!, warn)
                : matching
                    ? ('That’s it, hold still…', VL.accent)
                    : guess != null
                        ? ('That looks like “${guess.letter}”. Compare with the picture.', warn)
                        : ('Copy the picture with your hand', Colors.white);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            decoration: BoxDecoration(
              color: const Color(0xE6000000),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: matching ? VL.accent : Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      fslLessonPhoto(letter),
                      width: 104,
                      height: 104,
                      fit: BoxFit.cover,
                      semanticLabel: 'How to sign $letter',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Text('Sign the letter', style: bodyFont(size: 12, color: VL.muted)),
                        const Spacer(),
                        Text('${_progress.count}/${signLetters.length} learned',
                            style: bodyFont(size: 11, color: VL.muted)),
                      ]),
                      Row(children: [
                        Text(letter,
                            style: displayFont(
                                size: 36, weight: FontWeight.w700, color: Colors.white)),
                        if (_progress.has(letter)) ...[
                          const SizedBox(width: 6),
                          const Icon(Icons.check_circle, color: VL.accent, size: 20),
                        ],
                      ]),
                      Text(fslLessonTips[letter] ?? '',
                          style: bodyFont(size: 13, color: Colors.white, height: 1.35)),
                    ]),
                  ),
                ]),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _learnHeld,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                  color: VL.accent,
                  backgroundColor: Colors.white12,
                ),
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(feedback,
                      style: bodyFont(size: 15, weight: FontWeight.w600, color: color)),
                ),
                Row(children: [
                  TextButton.icon(
                    onPressed: () => _stepLesson(-1),
                    icon: const Icon(Icons.chevron_left),
                    label: const Text('Back'),
                  ),
                  const Spacer(),
                  TextButton(onPressed: _endLessons, child: const Text('Done')),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _stepLesson(1),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Text('Next'),
                      Icon(Icons.chevron_right),
                    ]),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottom() {
    final connected = widget.link.isConnected;
    final screenH = MediaQuery.sizeOf(context).height;
    final live = _running && _error == null && _glassesStatus == null;
    final hint = !live
        ? null
        : _hand == null
            ? 'Show one hand to the camera'
            : 'Hold the sign still to add the letter';
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_text.trim().isNotEmpty)
              SubtitleView(
                text: _text,
                // What the signed words mean, from the Capstone word list.
                translation: _dictionary?.meaningOf(_text),
                scale: widget.prefs.captionSize.scale,
                maxHeight: screenH * 0.22,
              )
            else if (hint != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0x99000000),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  hint,
                  style: bodyFont(
                    size: 13,
                    color: _hand != null ? Colors.white : const Color(0xFFFFC857),
                  ),
                ),
              ),
            const SizedBox(height: 10),
            const SizedBox(height: 2),
            Row(children: [
              _ActionButton(icon: Icons.space_bar, label: 'Space', onPressed: _space),
              _ActionButton(icon: Icons.backspace_outlined, label: 'Delete', onPressed: _backspace),
              _ActionButton(
                icon: Icons.delete_sweep_outlined,
                label: 'Clear',
                onPressed: _text.isEmpty ? null : _clear,
              ),
              _ActionButton(
                icon: Icons.volume_up_outlined,
                label: 'Speak',
                onPressed: connected && _text.trim().isNotEmpty ? _speak : null,
                highlight: connected,
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// The letter being read, large, with what is happening in plain words.
/// "Details" adds the prototype's technical line (FPS, camera, hand).
class _LetterCard extends StatelessWidget {
  const _LetterCard({
    required this.letter,
    required this.confidence,
    required this.held,
    required this.status,
    required this.showDetails,
    required this.onToggleDetails,
    required this.details,
    this.hint,
  });

  /// A tip that replaces the status message (e.g. "Bring your hand closer").
  final String? hint;

  final String? letter;
  final double confidence;
  final double held;
  final SignStatus status;
  final bool showDetails;
  final VoidCallback onToggleDetails;
  final String details;

  static const _warn = Color(0xFFFFC857);

  (String, Color) get _message => switch (status) {
        SignStatus.showHand => ('Show one hand to the camera', Colors.white),
        SignStatus.analyzing => ('Reading your hand…', Colors.white),
        SignStatus.identified => (
            held >= 1 ? 'Added “$letter”' : 'Hold still to add “$letter”',
            VL.accent
          ),
        SignStatus.notIdentified => ('Not sure — try the sign again', _warn),
        SignStatus.wordTranslated => ('Word finished', VL.accent),
      };

  @override
  Widget build(BuildContext context) {
    final (message, color) = hint != null ? (hint!, _warn) : _message;
    final width = (MediaQuery.sizeOf(context).width - 24).clamp(220.0, 380.0);
    return Semantics(
      liveRegion: true,
      label: letter == null ? message : 'Letter $letter. $message',
      excludeSemantics: true,
      child: Container(
        width: width,
        padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
        decoration: BoxDecoration(
          color: const Color(0xC0000000),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            // The letter, with a ring that fills while it is held.
            SizedBox.square(
              dimension: 64,
              child: Stack(alignment: Alignment.center, children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: letter == null ? 0 : held,
                    strokeWidth: 4,
                    color: VL.accent,
                    backgroundColor: Colors.white12,
                  ),
                ),
                Text(
                  letter ?? '–',
                  style: displayFont(
                    size: 32,
                    weight: FontWeight.w700,
                    color: letter == null ? Colors.white38 : Colors.white,
                  ),
                ),
              ]),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(message, style: bodyFont(size: 16, weight: FontWeight.w600, color: color)),
                const SizedBox(height: 4),
                Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(status.label,
                        style: bodyFont(size: 10, weight: FontWeight.w700, color: color)),
                  ),
                  if (letter != null && confidence > 0) ...[
                    const SizedBox(width: 8),
                    Text('${(confidence * 100).round()}% sure',
                        style: bodyFont(size: 12, color: VL.muted)),
                  ],
                ]),
              ]),
            ),
            IconButton(
              onPressed: onToggleDetails,
              tooltip: showDetails ? 'Hide details' : 'Show details',
              icon: Icon(showDetails ? Icons.expand_less : Icons.info_outline,
                  color: VL.muted, size: 20),
            ),
          ]),
          if (showDetails) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 8),
              child: Text(details, style: bodyFont(size: 11, color: VL.muted)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// A round button with its name under it.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.highlight = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final on = highlight && enabled;
    return Expanded(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: on ? VL.accent : const Color(0x99000000),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon,
                    size: 22, color: on ? VL.onAccent : (enabled ? Colors.white : Colors.white38)),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: bodyFont(
                  size: 12,
                  weight: FontWeight.w600,
                  color: enabled ? Colors.white : Colors.white38,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Short, illustrated steps for signing letters on the Live tab.
class _HowToSheet extends StatelessWidget {
  const _HowToSheet();

  @override
  Widget build(BuildContext context) {
    Widget step(IconData icon, String title, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: VL.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, color: VL.accent),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: bodyFont(weight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(body, style: bodyFont(size: 14, color: VL.muted, height: 1.4)),
              ]),
            ),
          ]),
        );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('How to sign letters', style: displayFont(size: 22)),
          const SizedBox(height: 6),
          Text(
            'The camera reads the Filipino Sign Language alphabet (A–Z), one letter at a time.',
            style: bodyFont(size: 14, color: VL.muted, height: 1.4),
          ),
          const SizedBox(height: 20),
          step(Icons.back_hand_outlined, 'Show one hand',
              'Keep your whole hand in the picture, in good light, about an arm’s length away.'),
          step(Icons.timer_outlined, 'Hold the sign still',
              'When the ring around the letter fills up (about 1 second), the letter is added.'),
          step(Icons.space_bar, 'Lower your hand for a space',
              'Take your hand out of view for a moment to finish the word.'),
          step(
              Icons.swipe_right_alt,
              'Same letter twice',
              'For a double letter (like the L in “HELLO”), slide your hand a little to the side '
                  'and hold it again.'),
          step(Icons.volume_up_outlined, 'Speak or clear it',
              'Tap Speak to say the text on the glasses. Clear starts over and keeps the text in History.'),
          step(
              Icons.school_outlined,
              'Learn the letters',
              'Tap the cap at the top and pick a letter. Copy the picture with your hand: the '
                  'camera tells you when your sign is right.'),
          step(Icons.visibility_outlined, 'Use the glasses camera',
              'Connect your glasses, then tap Glasses at the top to read signs through them.'),
          const SizedBox(height: 4),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Got it'),
          ),
        ]),
      ),
    );
  }
}

/// Draws the hand's joints and bones, and a labelled box around the hand.
class _HandPainter extends CustomPainter {
  _HandPainter(this.hand, {required this.color, required this.scale, this.label});

  final Hand hand;
  final Color color;

  /// Converts screen pixels to picture pixels, so lines look the same on any phone.
  final double scale;
  final String? label;

  static const _bones = [
    [0, 1], [1, 2], [2, 3], [3, 4], //
    [0, 5], [5, 6], [6, 7], [7, 8],
    [5, 9], [9, 10], [10, 11], [11, 12],
    [9, 13], [13, 14], [14, 15], [15, 16],
    [13, 17], [17, 18], [18, 19], [19, 20], [0, 17],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(int i) => Offset(hand.points[i].x * size.width, hand.points[i].y * size.height);
    final line = Paint()
      ..color = color.withValues(alpha: 0.9)
      ..strokeWidth = 4 * scale
      ..strokeCap = StrokeCap.round;
    for (final b in _bones) {
      canvas.drawLine(at(b[0]), at(b[1]), line);
    }
    final dot = Paint()..color = Colors.white;
    for (var i = 0; i < hand.points.length; i++) {
      canvas.drawCircle(at(i), (i % 4 == 0 && i > 0 ? 6 : 4) * scale, dot);
    }

    // Box around the hand, like the prototype.
    var box = Rect.fromPoints(at(0), at(0));
    for (var i = 1; i < hand.points.length; i++) {
      box = box.expandToInclude(Rect.fromPoints(at(i), at(i)));
    }
    box = box.inflate(20 * scale);
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, Radius.circular(10 * scale)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 * scale,
    );
    final text = label;
    if (text != null) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(color: color, fontSize: 15 * scale, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(box.left, box.top - tp.height - 4 * scale));
    }
  }

  @override
  bool shouldRepaint(_HandPainter old) =>
      old.hand != hand || old.color != color || old.label != label;
}

/// Pick a letter to learn to sign, and see which ones are learned.
class _LearnSheet extends StatelessWidget {
  const _LearnSheet({required this.progress, required this.samples});

  final LessonProgress progress;

  /// Signs taught to the app by older versions; they can still be cleared.
  final SignSamples samples;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([progress, samples]),
      builder: (context, _) {
        final next = progress.nextToLearn();
        final total = signLetters.length;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Learn to sign letters', style: displayFont(size: 20)),
              const SizedBox(height: 6),
              Text(
                'Pick a letter to see how it is signed in Filipino Sign Language, then copy it '
                'with your hand. The camera tells you when your sign is right.',
                style: bodyFont(size: 14, color: VL.muted, height: 1.4),
              ),
              const SizedBox(height: 14),
              Text('${progress.count} of $total letters learned',
                  style: bodyFont(size: 13, weight: FontWeight.w600, color: VL.accent)),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: progress.count / total,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
                color: VL.accent,
                backgroundColor: VL.border,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, next ?? signLetters.first),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                icon: const Icon(Icons.play_arrow),
                label: Text(progress.count == 0
                    ? 'Start from A'
                    : next == null
                        ? 'Practise again from A'
                        : 'Continue with $next'),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final l in signLetters)
                  _LetterTile(
                    letter: l,
                    learned: progress.has(l),
                    onTap: () => Navigator.pop(context, l),
                  ),
              ]),
              if (progress.count > 0) ...[
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: progress.reset,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Start over (forget what I learned)'),
                ),
              ],
              if (samples.total > 0)
                TextButton.icon(
                  onPressed: () => samples.clear(),
                  style: TextButton.styleFrom(foregroundColor: VL.danger),
                  icon: const Icon(Icons.delete_outline),
                  label: Text('Forget signs taught to the app (${samples.total})'),
                ),
            ]),
          ),
        );
      },
    );
  }
}

/// A letter's photo with the letter on it, and a tick once it is learned.
class _LetterTile extends StatelessWidget {
  const _LetterTile({required this.letter, required this.learned, required this.onTap});

  final String letter;
  final bool learned;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Letter $letter${learned ? ', learned' : ''}',
      excludeSemantics: true,
      child: Material(
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: learned ? VL.accent : VL.border, width: learned ? 2 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: 64,
            child: Stack(fit: StackFit.expand, children: [
              Image.asset(fslLessonPhoto(letter), fit: BoxFit.cover),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xB0000000)],
                  ),
                ),
              ),
              Positioned(
                left: 6,
                bottom: 2,
                child: Text(letter,
                    style: displayFont(size: 20, weight: FontWeight.w700, color: Colors.white)),
              ),
              if (learned)
                const Positioned(
                  right: 4,
                  top: 4,
                  child: Icon(Icons.check_circle, color: VL.accent, size: 18),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// "Glasses | Phone": which camera the Live view uses.
class _SourceSwitch extends StatelessWidget {
  const _SourceSwitch({
    required this.onGlasses,
    required this.glassesAvailable,
    required this.onChanged,
    required this.onUnavailable,
  });

  final bool onGlasses;
  final bool glassesAvailable;
  final ValueChanged<bool> onChanged;

  /// Tapped "Glasses" while they aren't connected.
  final VoidCallback onUnavailable;

  @override
  Widget build(BuildContext context) {
    Widget option(String label, bool value, bool enabled) {
      final selected = value == onGlasses;
      return Semantics(
        button: true,
        selected: selected,
        enabled: enabled,
        label: '$label camera',
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: selected
              ? null
              : enabled
                  ? () => onChanged(value)
                  : onUnavailable,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 88),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? VL.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: bodyFont(
                size: 15,
                weight: FontWeight.w600,
                color: selected
                    ? VL.onAccent
                    : enabled
                        ? Colors.white
                        : Colors.white38,
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: const Color(0x99000000),
      shape: const StadiumBorder(side: BorderSide(color: VL.border)),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          option('Glasses', true, glassesAvailable),
          option('Phone', false, true),
        ]),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 22),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(48),
        backgroundColor: const Color(0x99000000),
        foregroundColor: Colors.white,
        disabledBackgroundColor: const Color(0x66000000),
        disabledForegroundColor: Colors.white38,
      ),
    );
  }
}
