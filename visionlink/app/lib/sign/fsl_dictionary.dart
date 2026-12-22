import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';

/// One word from the Capstone project's FSL dictionary (fsl_dictionary.py).
class FslWord {
  const FslWord(this.filipino, this.english, this.category);

  final String filipino;
  final String english;
  final String category;
}

/// A finished spelled word matched to the dictionary.
class WordMatch {
  const WordMatch(this.spelled, this.word, this.entry, {required this.byEnglish});

  /// What was signed, e.g. "SALAMT".
  final String spelled;

  /// The dictionary word it is, e.g. "SALAMAT" (or "HELLO" if spelled in English).
  final String word;
  final FslWord entry;

  /// Matched the English meaning ("HELLO") rather than the Filipino word.
  final bool byEnglish;

  bool get corrected => spelled != word;

  /// The other language: English for a Filipino word, Filipino for an English one.
  String get meaning => byEnglish ? _title(entry.filipino) : entry.english;

  static String _title(String s) =>
      s.split(' ').map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase()).join(' ');
}

/// The Filipino words (with English meanings) from the Capstone project, used
/// to show what a spelled word means and to fix a letter that was misread.
///
/// Corrections are careful: only words of 4+ letters, only one clear best
/// match, short words only for a likely misread, longer ones at most about
/// one letter off (one and a half for 8+ letters). Swapping
/// letters the model is known to mix up (measured by
/// tool/export_fsl_words.py, e.g. R/U, S/M) counts as half a mistake, and so
/// does a doubled or missing double letter ("SALAAMAT", "HELO").
class FslDictionary {
  FslDictionary(List<FslWord> words, Iterable<String> confusablePairs) : _confusable = {} {
    for (final p in confusablePairs) {
      if (p.length == 2) {
        _confusable
          ..add(p)
          ..add('${p[1]}${p[0]}');
      }
    }
    for (final w in words) {
      _byFilipino[w.filipino] = w;
      // English meanings that are plain words ("HELLO", "THANK YOU") can be
      // spelled too; ones like "Fine / good" can't.
      final eng = w.english.toUpperCase();
      if (RegExp(r'^[A-Z ]+$').hasMatch(eng)) _byEnglish.putIfAbsent(eng, () => w);
    }
  }

  static const asset = 'assets/fsl_words.json';

  final _byFilipino = <String, FslWord>{};
  final _byEnglish = <String, FslWord>{};
  final Set<String> _confusable;

  int get length => _byFilipino.length;

  static Future<FslDictionary>? _shared;

  static Future<FslDictionary> shared() =>
      _shared ??= rootBundle.loadString(asset).then(FslDictionary.fromJson).catchError((Object e) {
        _shared = null;
        throw e;
      });

  static FslDictionary fromJson(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return FslDictionary(
      [
        for (final w in (j['words'] as List).cast<Map<String, dynamic>>())
          FslWord(w['fil'] as String, w['eng'] as String, (w['cat'] as String?) ?? ''),
      ],
      ((j['confusions'] as Map<String, dynamic>?) ?? const {}).keys,
    );
  }

  /// Exact match on the Filipino word or its English meaning.
  WordMatch? lookup(String text) {
    final q = text.trim().toUpperCase();
    if (q.isEmpty) return null;
    final fil = _byFilipino[q];
    if (fil != null) return WordMatch(q, q, fil, byEnglish: false);
    final eng = _byEnglish[q];
    if (eng != null) return WordMatch(q, q, eng, byEnglish: true);
    return null;
  }

  /// The dictionary word [spelled] most likely is, or null if none is close
  /// enough (names and other words are left alone).
  WordMatch? match(String spelled) {
    final q = spelled.trim().toUpperCase();
    final exact = lookup(q);
    if (exact != null || q.length < 4 || q.contains(' ')) return exact;

    // Short words: only a likely misread (half a mistake). Longer words can
    // be one letter off, long ones a letter and a half.
    final limit = q.length <= 5
        ? 0.5
        : q.length <= 7
            ? 1.0
            : 1.5;
    double best = double.infinity, second = double.infinity;
    String? bestWord;
    FslWord? bestEntry;
    var bestEnglish = false;
    void consider(String word, FslWord entry, bool english) {
      if (word.contains(' ') || (word.length - q.length).abs() > 2) return;
      final d = distance(q, word);
      if (d < best) {
        second = best;
        best = d;
        bestWord = word;
        bestEntry = entry;
        bestEnglish = english;
      } else if (d < second) {
        second = d;
      }
    }

    _byFilipino.forEach((w, e) => consider(w, e, false));
    _byEnglish.forEach((w, e) => consider(w, e, true));
    // Close enough, and clearly closer than any other word.
    if (bestWord == null || best > limit || second - best < 0.5) return null;
    return WordMatch(q, bestWord!, bestEntry!, byEnglish: bestEnglish);
  }

  /// Edit distance where likely misreads cost less.
  double distance(String a, String b) {
    final prev = List<double>.generate(b.length + 1, (j) => j.toDouble());
    final cur = List<double>.filled(b.length + 1, 0);
    for (var i = 1; i <= a.length; i++) {
      cur[0] = i.toDouble();
      for (var j = 1; j <= b.length; j++) {
        final ca = a[i - 1], cb = b[j - 1];
        final sub = ca == cb
            ? 0.0
            : _confusable.contains('$ca$cb')
                ? 0.5
                : 1.0;
        // An extra copy of a letter (held too long) or a missing double letter.
        final del = i >= 2 && a[i - 2] == ca ? 0.5 : 1.0;
        final ins = j >= 2 && b[j - 2] == cb ? 0.5 : 1.0;
        cur[j] = math.min(prev[j - 1] + sub, math.min(prev[j] + del, cur[j - 1] + ins));
      }
      for (var j = 0; j <= b.length; j++) {
        prev[j] = cur[j];
      }
    }
    return prev[b.length];
  }

  /// What the words in [text] mean, e.g. "KAMUSTA SALAMAT" -> "Hello · Thank you".
  /// Two-word entries ("MAHAL KITA") are found too. Unknown words are skipped.
  String? meaningOf(String text) {
    final words =
        text.trim().toUpperCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final parts = <String>[];
    for (var i = 0; i < words.length; i++) {
      if (i + 1 < words.length) {
        final pair = lookup('${words[i]} ${words[i + 1]}');
        if (pair != null) {
          parts.add(pair.meaning);
          i++;
          continue;
        }
      }
      final one = lookup(words[i]);
      if (one != null) parts.add(one.meaning);
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }
}
