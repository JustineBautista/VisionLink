import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "English", "Spanish", ...
String languageName(TranslateLanguage l) => '${l.name[0].toUpperCase()}${l.name.substring(1)}';

/// Every language the translator supports, sorted by name.
final sortedLanguages = [...TranslateLanguage.values]..sort((a, b) => a.name.compareTo(b.name));

/// Reads text from a photo and translates it, all on the phone (works offline
/// once the language packs are downloaded).
class TextTranslator {
  final _recognizer = TextRecognizer(script: TextRecognitionScript.latin);

  Future<String> readText(String imagePath) async {
    final result = await _recognizer.processImage(InputImage.fromFilePath(imagePath));
    return result.text.trim();
  }

  /// Each paragraph of text in the photo with where it sits, in the photo's
  /// upright pixel coordinates.
  Future<List<TextBlock>> readBlocks(String imagePath) async {
    final result = await _recognizer.processImage(InputImage.fromFilePath(imagePath));
    return result.blocks.where((b) => b.text.trim().isNotEmpty).toList();
  }

  /// Same as [readBlocks], for a camera frame.
  Future<List<TextBlock>> readBlocksFrom(InputImage image) async {
    final result = await _recognizer.processImage(image);
    return result.blocks.where((b) => b.text.trim().isNotEmpty).toList();
  }

  /// Translates several pieces of text with one translator, in order.
  Future<List<String>> translateAll(
      List<String> texts, TranslateLanguage from, TranslateLanguage to) async {
    if (from == to) return texts;
    final translator = OnDeviceTranslator(sourceLanguage: from, targetLanguage: to);
    try {
      return [for (final t in texts) await translator.translateText(t)];
    } finally {
      await translator.close();
    }
  }

  Future<String> translate(String text, TranslateLanguage from, TranslateLanguage to) async {
    final translator = OnDeviceTranslator(sourceLanguage: from, targetLanguage: to);
    try {
      return await translator.translateText(text);
    } finally {
      await translator.close();
    }
  }

  Future<void> close() => _recognizer.close();
}

/// Keeps one translator open and remembers recent results, so the live camera
/// can re-translate the same sign many times a second without delay.
class CachedTranslator {
  OnDeviceTranslator? _translator;
  TranslateLanguage? _from;
  TranslateLanguage? _to;
  final _cache = <String, String>{};

  Future<List<String>> translateAll(
      List<String> texts, TranslateLanguage from, TranslateLanguage to) async {
    if (from == to) return texts;
    if (_translator == null || from != _from || to != _to) {
      await _translator?.close();
      _translator = OnDeviceTranslator(sourceLanguage: from, targetLanguage: to);
      _from = from;
      _to = to;
      _cache.clear();
    }
    final translator = _translator!;
    if (_cache.length > 400) _cache.clear();
    return [for (final t in texts) _cache[t] ??= await translator.translateText(t)];
  }

  Future<void> close() async {
    await _translator?.close();
    _translator = null;
  }
}

class LanguagePacks {
  static final _manager = OnDeviceTranslatorModelManager();

  static Future<bool> isDownloaded(TranslateLanguage lang) =>
      _manager.isModelDownloaded(lang.bcpCode);

  /// Needs internet, so do it before opening camera view.
  static Future<bool> download(TranslateLanguage lang) =>
      _manager.downloadModel(lang.bcpCode, isWifiRequired: false);
}

/// Translation languages are a phone-side setting.
class TranslationPrefs {
  static const _sourceKey = 'translate_source';
  static const _targetKey = 'translate_target';

  static Future<TranslateLanguage> source() => _read(_sourceKey, TranslateLanguage.english);
  static Future<TranslateLanguage> target() => _read(_targetKey, TranslateLanguage.spanish);

  static Future<void> setSource(TranslateLanguage l) => _write(_sourceKey, l);
  static Future<void> setTarget(TranslateLanguage l) => _write(_targetKey, l);

  static Future<TranslateLanguage> _read(String key, TranslateLanguage fallback) async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(key);
    for (final lang in TranslateLanguage.values) {
      if (lang.name == name) return lang;
    }
    return fallback;
  }

  static Future<void> _write(String key, TranslateLanguage l) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, l.name);
  }
}

/// The chosen languages and whether their packs are on the phone, shared by
/// the Translate and Settings tabs so a change in one shows in the other.
class TranslationSettings extends ChangeNotifier {
  TranslateLanguage? source;
  TranslateLanguage? target;
  bool packsReady = false;
  bool downloading = false;

  bool get loaded => source != null && target != null;

  Future<void> load() async {
    final s = await TranslationPrefs.source();
    final t = await TranslationPrefs.target();
    var ready = false;
    try {
      ready = await LanguagePacks.isDownloaded(s) && await LanguagePacks.isDownloaded(t);
    } catch (e) {
      // Don't let a language-pack check stop the app from opening.
      debugPrint('Could not check language packs: $e');
    }
    source = s;
    target = t;
    packsReady = ready;
    notifyListeners();
  }

  Future<void> setSource(TranslateLanguage l) async {
    await TranslationPrefs.setSource(l);
    await load();
  }

  Future<void> setTarget(TranslateLanguage l) async {
    await TranslationPrefs.setTarget(l);
    await load();
  }

  Future<void> swap() async {
    if (!loaded) return;
    final s = source!, t = target!;
    await TranslationPrefs.setSource(t);
    await TranslationPrefs.setTarget(s);
    await load();
  }

  /// Downloads both language packs. Needs internet. Throws on failure.
  Future<void> downloadPacks() async {
    if (!loaded || downloading) return;
    downloading = true;
    notifyListeners();
    try {
      for (final lang in {source!, target!}) {
        if (!await LanguagePacks.download(lang)) {
          throw Exception(
              'Could not download ${languageName(lang)}. Check the internet and try again.');
        }
      }
    } finally {
      downloading = false;
      await load();
    }
  }
}
