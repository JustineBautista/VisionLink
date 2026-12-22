import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image_picker/image_picker.dart';

import '../app_state.dart';
import '../language_widgets.dart';
import '../theme.dart';
import '../translator.dart';
import '../visionlink_link.dart';
import '../widgets.dart';
import 'camera_translator_screen.dart';

/// A translator that runs on the phone itself: type, paste, or scan text with
/// the phone camera and see the translation as you go. Works without glasses;
/// when they are connected the result can be spoken on them.
class TranslateScreen extends StatefulWidget {
  const TranslateScreen({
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
  State<TranslateScreen> createState() => _TranslateScreenState();
}

class _TranslateScreenState extends State<TranslateScreen> {
  final _input = TextEditingController();
  final _translator = TextTranslator();
  final _picker = ImagePicker();
  Timer? _debounce;

  /// Bumped on every translation so a slow, older result never replaces a newer one.
  int _request = 0;
  String? _result;
  String? _error;
  bool _translating = false;
  bool _scanning = false;
  bool _saved = false;
  (TranslateLanguage?, TranslateLanguage?, bool) _lastLanguages = (null, null, false);

  TranslationSettings get _langs => widget.languages;

  @override
  void initState() {
    super.initState();
    _input.addListener(_onInputChanged);
    _langs.addListener(_onLanguagesChanged);
    if (!_langs.loaded) _langs.load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _langs.removeListener(_onLanguagesChanged);
    _input.dispose();
    _translator.close();
    super.dispose();
  }

  void _onInputChanged() {
    setState(() {}); // Updates the clear button.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), _translate);
  }

  void _onLanguagesChanged() {
    final now = (_langs.source, _langs.target, _langs.packsReady);
    if (now == _lastLanguages) return;
    _lastLanguages = now;
    _translate();
  }

  Future<void> _translate() async {
    _debounce?.cancel();
    final text = _input.text.trim();
    final from = _langs.source, to = _langs.target;
    final id = ++_request;

    if (text.isEmpty || from == null || to == null || !_langs.packsReady) {
      setState(() {
        _result = null;
        _error = null;
        _translating = false;
      });
      return;
    }
    setState(() => _translating = true);
    try {
      final result = from == to ? text : await _translator.translate(text, from, to);
      if (!mounted || id != _request) return;
      setState(() {
        _result = result;
        _error = null;
        _saved = false;
      });
    } catch (e) {
      if (!mounted || id != _request) return;
      setState(() => _error = 'Could not translate: ${_clean(e)}');
    } finally {
      if (mounted && id == _request) setState(() => _translating = false);
    }
  }

  Future<void> _scan(ImageSource source) async {
    FocusScope.of(context).unfocus();
    setState(() => _scanning = true);
    try {
      final photo = await _picker.pickImage(source: source, maxWidth: 2400, imageQuality: 90);
      if (photo == null) return;
      final text = await _translator.readText(photo.path);
      if (!mounted) return;
      if (text.isEmpty) {
        _toast('No text found. Try a sharper, closer photo.');
        return;
      }
      _input.text = text;
      await _translate();
    } catch (e) {
      _toast('Could not read the photo: ${_clean(e)}');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _openCamera() {
    FocusScope.of(context).unfocus();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CameraTranslatorScreen(
          link: widget.link,
          prefs: widget.prefs,
          history: widget.history,
          languages: _langs,
        ),
      ),
    );
  }

  Future<void> _swap() async {
    // Like a two-way conversation: the translation becomes the new input.
    // Set the text first; the language change then translates it once.
    final result = _result;
    if (result != null && result.isNotEmpty) _input.text = result;
    await _langs.swap();
  }

  HistoryEntry _entry() {
    final from = _langs.source!, to = _langs.target!;
    return HistoryEntry(
      kind: EntryKind.translation,
      text: _result!,
      original: _input.text.trim(),
      languages: '${from.bcpCode.toUpperCase()} → ${to.bcpCode.toUpperCase()}',
      voice: to.bcpCode,
    );
  }

  Future<void> _save() async {
    if (_result == null || _saved) return;
    await widget.history.add(_entry());
    if (mounted) setState(() => _saved = true);
  }

  Future<void> _speak() async {
    final result = _result;
    if (result == null) return;
    await runWithToast(context, () async {
      await widget.link.send({'type': 'speak', 'text': result, 'voice': _langs.target!.bcpCode});
      await _save();
    });
  }

  Future<void> _copy() async {
    final result = _result;
    if (result == null) return;
    await Clipboard.setData(ClipboardData(text: result));
    _toast('Translation copied');
  }

  void _clear() {
    _input.clear();
    setState(() {
      _result = null;
      _error = null;
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String _clean(Object e) =>
      '$e'.replaceFirst(RegExp(r'^(Exception|Bad state|PlatformException)[:(] ?'), '');

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.link, widget.prefs, _langs]),
      builder: (context, _) {
        return SafeArea(
          bottom: false,
          child: GestureDetector(
            onTap: () => FocusScope.of(context).unfocus(),
            behavior: HitTestBehavior.translucent,
            child: ListView(
              padding: const EdgeInsets.only(bottom: 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                const PageHeader('Translate', eyebrow: 'On this phone, works offline'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _langs.loaded
                        ? [
                            TranslationLanguageBar(languages: _langs, onSwap: _swap),
                            if (!_langs.packsReady) ...[
                              const SizedBox(height: 12),
                              DownloadPrompt(
                                downloading: _langs.downloading,
                                onDownload: () => runWithToast(
                                  context,
                                  _langs.downloadPacks,
                                  success: 'Language packs ready',
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            _inputCard(),
                            const SizedBox(height: 12),
                            _outputCard(),
                          ]
                        : [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: const LinearProgressIndicator(minHeight: 6),
                            ),
                          ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _inputCard() {
    return Panel(
      radius: 24,
      bordered: true,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 6, 0),
          child: Row(children: [
            Expanded(child: _CardLabel(languageName(_langs.source!), color: VL.muted)),
            if (_input.text.isNotEmpty)
              IconButton(
                onPressed: _clear,
                tooltip: 'Clear text',
                icon: const Icon(Icons.close, color: VL.muted, size: 20),
              )
            else
              const SizedBox(height: 48),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
          child: TextField(
            controller: _input,
            minLines: 3,
            maxLines: 8,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            style: bodyFont(size: 18, height: 1.4),
            decoration: const InputDecoration(
              hintText: 'Type or paste text to translate',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(children: [
            Expanded(
              child: TextButton.icon(
                onPressed: _openCamera,
                icon: const Icon(Icons.photo_camera_outlined, size: 20),
                label: const Text('Camera'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                onPressed: _scanning ? null : () => _scan(ImageSource.gallery),
                icon: _scanning
                    ? const SizedBox.square(
                        dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.photo_library_outlined, size: 20),
                label: Text(_scanning ? 'Reading…' : 'From photo'),
              ),
            ),
          ]),
        ),
      ],
    );
  }

  Widget _outputCard() {
    final scale = widget.prefs.captionSize.scale;
    final connected = widget.link.isConnected;
    final hasResult = _result != null && _result!.isNotEmpty;

    final Widget body;
    if (_error != null) {
      body = Text(_error!, style: bodyFont(size: 14, color: VL.danger, height: 1.4));
    } else if (hasResult) {
      body = SelectableText(
        _result!,
        style: displayFont(size: 26 * scale, height: 1.25, letterSpacing: -0.3),
      );
    } else {
      body = Text(
        !_langs.packsReady
            ? 'Download the language packs above to start translating.'
            : 'The translation shows here as you type.',
        style: bodyFont(size: 14, color: VL.muted, height: 1.4),
      );
    }

    return Panel(
      radius: 24,
      bordered: true,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Icon(Icons.translate, size: 16, color: VL.accent),
              const SizedBox(width: 8),
              Expanded(child: _CardLabel(languageName(_langs.target!), color: VL.accent)),
              if (_translating)
                const SizedBox.square(
                    dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
            const SizedBox(height: 14),
            AnimatedOpacity(
              opacity: _translating ? 0.5 : 1,
              duration: const Duration(milliseconds: 150),
              child: body,
            ),
            if (hasResult) ...[
              const SizedBox(height: 18),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: connected ? _speak : null,
                    icon: const Icon(Icons.volume_up_outlined, size: 18),
                    label: Text(connected ? 'Speak on glasses' : 'Glasses not connected'),
                  ),
                ),
                const SizedBox(width: 10),
                _SquareIconButton(
                  icon: Icons.copy_rounded,
                  tooltip: 'Copy translation',
                  onPressed: _copy,
                ),
                const SizedBox(width: 10),
                _SquareIconButton(
                  icon: _saved ? Icons.bookmark_added : Icons.bookmark_add_outlined,
                  tooltip: _saved ? 'Saved to history' : 'Save to history',
                  onPressed: _saved ? null : _save,
                  active: _saved,
                ),
              ]),
            ],
          ],
        ),
      ],
    );
  }
}

class _CardLabel extends StatelessWidget {
  const _CardLabel(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      overflow: TextOverflow.ellipsis,
      style: bodyFont(size: 12, weight: FontWeight.w600, color: color, letterSpacing: 1.2),
    );
  }
}

class _SquareIconButton extends StatelessWidget {
  const _SquareIconButton({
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
      icon: Icon(icon, size: 20),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(48),
        foregroundColor: VL.text,
        disabledForegroundColor: active ? VL.accent : VL.muted,
        backgroundColor: VL.background,
        disabledBackgroundColor: VL.background,
        side: BorderSide(color: active ? VL.accent : VL.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }
}
