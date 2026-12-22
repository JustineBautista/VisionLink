import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum CaptionSize {
  small('Small', 0.8, 13),
  medium('Medium', 1.0, 15),
  large('Large', 1.2, 18);

  const CaptionSize(this.label, this.scale, this.sampleSize);
  final String label;

  /// Multiplies the size of the live caption text.
  final double scale;

  /// Font size of this option's button in Settings.
  final double sampleSize;
}

/// Phone-side preferences shown on the Settings tab.
class AppPrefs extends ChangeNotifier {
  bool autoSpeak = true;

  /// The glasses say each letter as soon as it is added.
  bool speakLetters = true;
  CaptionSize captionSize = CaptionSize.medium;
  bool saveHistory = true;

  /// Camera subtitles also show a translation line.
  bool cameraTranslate = false;

  /// Live tab shows technical details (FPS, camera, hand, status code).
  bool liveDetails = false;

  /// The "how to sign letters" help has been shown once.
  bool seenSignHelp = false;

  /// Reconnect to the glasses when the app opens (set after a successful
  /// connection, cleared when the user taps Disconnect).
  bool autoConnect = false;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    autoSpeak = p.getBool('auto_speak') ?? true;
    speakLetters = p.getBool('speak_letters') ?? true;
    captionSize = CaptionSize.values.asNameMap()[p.getString('caption_size')] ?? CaptionSize.medium;
    saveHistory = p.getBool('save_history') ?? true;
    cameraTranslate = p.getBool('camera_translate') ?? false;
    liveDetails = p.getBool('live_details') ?? false;
    seenSignHelp = p.getBool('seen_sign_help') ?? false;
    autoConnect = p.getBool('auto_connect') ?? false;
    notifyListeners();
  }

  Future<void> setAutoSpeak(bool value) async {
    autoSpeak = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool('auto_speak', value);
  }

  Future<void> setSpeakLetters(bool value) async {
    speakLetters = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool('speak_letters', value);
  }

  Future<void> setCaptionSize(CaptionSize value) async {
    captionSize = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString('caption_size', value.name);
  }

  Future<void> setCameraTranslate(bool value) async {
    cameraTranslate = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool('camera_translate', value);
  }

  Future<void> setLiveDetails(bool value) async {
    liveDetails = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool('live_details', value);
  }

  Future<void> setAutoConnect(bool value) async {
    if (autoConnect == value) return;
    autoConnect = value;
    await (await SharedPreferences.getInstance()).setBool('auto_connect', value);
  }

  Future<void> markSignHelpSeen() async {
    seenSignHelp = true;
    await (await SharedPreferences.getInstance()).setBool('seen_sign_help', true);
  }

  Future<void> setSaveHistory(bool value) async {
    saveHistory = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool('save_history', value);
  }
}

enum EntryKind { translation, reply }

/// One line of conversation: text the camera translated, or a reply you sent.
class HistoryEntry {
  HistoryEntry({
    required this.kind,
    required this.text,
    this.original,
    this.languages,
    this.voice,
    DateTime? at,
  }) : at = at ?? DateTime.now();

  final EntryKind kind;
  final String text;

  /// The text before translation.
  final String? original;

  /// Short label such as "EN → ES".
  final String? languages;

  /// Voice code the glasses should speak [text] with.
  final String? voice;
  final DateTime at;

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'text': text,
        if (original != null) 'original': original,
        if (languages != null) 'languages': languages,
        if (voice != null) 'voice': voice,
        'at': at.toIso8601String(),
      };

  static HistoryEntry? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = EntryKind.values.asNameMap()[json['kind']];
    final text = json['text'];
    final at = DateTime.tryParse('${json['at']}');
    if (kind == null || text is! String || at == null) return null;
    return HistoryEntry(
      kind: kind,
      text: text,
      original: json['original'] as String?,
      languages: json['languages'] as String?,
      voice: json['voice'] as String?,
      at: at,
    );
  }
}

/// Text written by the sign-language screen in [HistoryEntry.languages].
const signLanguageLabel = 'Sign → Text';

extension HistoryEntryLabel on HistoryEntry {
  /// What kind of result this is, in plain words.
  String get label {
    if (kind == EntryKind.reply) return 'You said';
    if (languages == signLanguageLabel) return 'Sign language';
    if (languages != null) return 'Translated $languages';
    return 'Read by camera';
  }
}

/// The conversation so far, oldest first. Saved on the phone while
/// [AppPrefs.saveHistory] is on; otherwise kept only until the app closes.
class HistoryStore extends ChangeNotifier {
  HistoryStore(this.prefs);

  final AppPrefs prefs;
  static const _key = 'history';
  static const _maxEntries = 300;
  final List<HistoryEntry> _entries = [];

  List<HistoryEntry> get entries => List.unmodifiable(_entries);

  HistoryEntry? get latestTranslation {
    for (var i = _entries.length - 1; i >= 0; i--) {
      if (_entries[i].kind == EntryKind.translation) return _entries[i];
    }
    return null;
  }

  Future<void> load() async {
    if (!prefs.saveHistory) return;
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        _entries
          ..clear()
          ..addAll(list.map(HistoryEntry.fromJson).whereType<HistoryEntry>());
      }
    } catch (e) {
      debugPrint('Ignoring unreadable history: $e');
    }
    notifyListeners();
  }

  Future<void> add(HistoryEntry entry) async {
    _entries.add(entry);
    if (_entries.length > _maxEntries) {
      _entries.removeRange(0, _entries.length - _maxEntries);
    }
    notifyListeners();
    await save();
  }

  Future<void> remove(HistoryEntry entry) async {
    _entries.remove(entry);
    notifyListeners();
    await save();
  }

  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
    await save();
  }

  /// Writes the history to the phone, or deletes the saved copy when saving
  /// is off. Call again after changing [AppPrefs.saveHistory].
  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    if (prefs.saveHistory) {
      await p.setString(_key, jsonEncode([for (final e in _entries) e.toJson()]));
    } else {
      await p.remove(_key);
    }
  }
}
