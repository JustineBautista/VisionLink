import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fsl_model.dart';
import 'hand_tracker.dart';

/// A letter guessed from a hand shape.
class SignGuess {
  const SignGuess(this.letter, this.confidence, {this.taught = false});

  final String letter;

  /// 0..1, how sure the guess is.
  final double confidence;

  /// True when it came from signs the user taught.
  final bool taught;
}

/// The FSL alphabet. J and Z are read from their hand shape (as in the
/// Capstone photos), not from the movement.
const signLetters = [
  'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', //
  'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
];

/// The hand's joints moved so the wrist is at 0, a left hand is mirrored to
/// look like a right one, and the palm length (wrist to middle knuckle) is 1.
/// Same hand shape gives the same numbers anywhere in the picture.
List<Vec3> normalizedHand(Hand hand) {
  final p = hand.points;
  final flip = hand.isLeft ? -1.0 : 1.0;
  Vec3 scaled(Vec3 v) => Vec3(v.x * hand.aspect, v.y, v.z * hand.aspect);
  final wrist = scaled(p[0]);
  final size = (scaled(p[9]) - wrist).length;
  final s = size == 0 ? 1.0 : size;
  return [
    for (final v in p)
      Vec3(
        (scaled(v).x - wrist.x) * flip / s,
        (scaled(v).y - wrist.y) / s,
        (scaled(v).z - wrist.z) / s,
      ),
  ];
}

List<double> handFeatures(Hand hand) => [
      for (final v in normalizedHand(hand)) ...[v.x, v.y, v.z],
    ];

/// Hand shapes the user recorded for each letter, saved on the phone.
class SignSamples extends ChangeNotifier {
  static const _key = 'sign_samples_v1';
  static const maxPerLetter = 60;

  final Map<String, List<List<double>>> _data = {};

  /// Typical distance between two samples of the same letter.
  double _spread = 0.5;

  int count(String letter) => _data[letter]?.length ?? 0;
  int get total => _data.values.fold(0, (n, l) => n + l.length);
  Iterable<String> get letters => _data.keys.where((k) => _data[k]!.isNotEmpty);
  Map<String, List<List<double>>> get data => _data;
  double get spread => _spread;

  Future<void> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _data.clear();
      map.forEach((letter, list) {
        _data[letter] = [
          for (final s in list as List) [for (final n in s as List) (n as num).toDouble()],
        ];
      });
      _updateSpread();
      notifyListeners();
    } catch (e) {
      debugPrint('Ignoring unreadable sign samples: $e');
    }
  }

  Future<void> add(String letter, List<List<double>> samples) async {
    final list = _data.putIfAbsent(letter, () => []);
    list.addAll(samples);
    if (list.length > maxPerLetter) list.removeRange(0, list.length - maxPerLetter);
    _updateSpread();
    notifyListeners();
    await _save();
  }

  Future<void> clear([String? letter]) async {
    if (letter == null) {
      _data.clear();
    } else {
      _data.remove(letter);
    }
    _updateSpread();
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final rounded = {
      for (final e in _data.entries)
        e.key: [
          for (final s in e.value) [for (final n in s) (n * 1000).round() / 1000],
        ],
    };
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode(rounded));
  }

  void _updateSpread() {
    var sum = 0.0;
    var n = 0;
    for (final list in _data.values) {
      for (var i = 0; i < list.length; i++) {
        var best = double.infinity;
        for (var j = 0; j < list.length; j++) {
          if (i != j) best = math.min(best, _distance(list[i], list[j]));
        }
        if (best.isFinite) {
          sum += best;
          n++;
        }
      }
    }
    _spread = n == 0 ? 0.5 : sum / n;
  }
}

double _distance(List<double> a, List<double> b) {
  var s = 0.0;
  for (var i = 0; i < a.length && i < b.length; i++) {
    final d = a[i] - b[i];
    s += d * d;
  }
  return math.sqrt(s);
}

/// Turns a hand into a letter of the one-hand manual alphabet (the ASL-style
/// alphabet that Filipino Sign Language also uses). Signs the user taught come
/// first; the built-in rules cover the rest.
class SignClassifier {
  SignClassifier(this.samples);

  final SignSamples samples;

  /// The FSL alphabet learned from the Capstone photos. While it loads (or if
  /// it can't), the built-in rules are used instead.
  FslModel? model;

  /// Frames averaged before deciding, so one shaky frame can't flip the letter.
  static const _averageFrames = 4;
  final List<List<double>> _recentProbs = [];

  /// Order: letters the user taught, then the FSL model, then the rules.
  /// Null means a hand was seen but no letter is clear.
  SignGuess? classify(Hand hand) {
    if (hand.points.length < 21) return null;
    final taught = _fromSamples(handFeatures(hand));
    if (taught != null) return taught;
    final m = model;
    if (m == null) return _fromRules(normalizedHand(hand));

    _recentProbs.add(m.probabilities(hand));
    if (_recentProbs.length > _averageFrames) _recentProbs.removeAt(0);
    final avg = Float64List(m.letters.length);
    for (final p in _recentProbs) {
      for (var i = 0; i < avg.length; i++) {
        avg[i] += p[i] / _recentProbs.length;
      }
    }
    final best = m.decide(avg);
    // A model trained with recorded NOTHING hands (relaxed, between signs)
    // says so instead of guessing the closest-looking letter.
    if (best == null || best.letter == FslModel.nothing) return null;
    return SignGuess(best.letter, best.confidence);
  }

  /// Forget the averaged frames (e.g. when the hand leaves the picture).
  void reset() => _recentProbs.clear();

  // ------------------------------------------------------- taught signs

  SignGuess? _fromSamples(List<double> f) {
    if (samples.total < 5) return null;
    const k = 5;
    final nearest = <(double, String)>[];
    samples.data.forEach((letter, list) {
      for (final s in list) {
        nearest.add((_distance(f, s), letter));
      }
    });
    nearest.sort((a, b) => a.$1.compareTo(b.$1));
    final top = nearest.take(k).toList();
    // Too far from anything taught: let the rules decide.
    if (top.first.$1 > math.max(samples.spread * 3, 0.35)) return null;
    final votes = <String, int>{};
    for (final t in top) {
      votes[t.$2] = (votes[t.$2] ?? 0) + 1;
    }
    final best = votes.entries.reduce((a, b) => a.value >= b.value ? a : b);
    if (best.value < (top.length / 2).ceil()) return null;
    return SignGuess(best.key, best.value / top.length, taught: true);
  }

  // ------------------------------------------------------- built-in rules

  SignGuess? _fromRules(List<Vec3> p) {
    double d(int a, int b) => (p[a] - p[b]).length;
    double angleAt(int a, int b, int c) {
      final v1 = p[a] - p[b], v2 = p[c] - p[b];
      final len = v1.length * v2.length;
      if (len == 0) return 180;
      return math.acos((v1.dot(v2) / len).clamp(-1.0, 1.0)) * 180 / math.pi;
    }

    // Finger joints: [knuckle, middle joint, top joint, tip].
    const fingers = [
      [5, 6, 7, 8],
      [9, 10, 11, 12],
      [13, 14, 15, 16],
      [17, 18, 19, 20],
    ];
    final bend = [for (final f in fingers) angleAt(f[0], f[1], f[2])];
    final tipBend = [for (final f in fingers) angleAt(f[1], f[2], f[3])];
    final ext = [
      for (var i = 0; i < 4; i++)
        bend[i] > 150 && tipBend[i] > 140 && d(0, fingers[i][3]) > d(0, fingers[i][1]),
    ];
    final curled = [
      for (var i = 0; i < 4; i++) bend[i] < 100 || d(0, fingers[i][3]) < d(0, fingers[i][1]),
    ];
    final extCount = ext.where((e) => e).length;

    final thumbStraight = angleAt(2, 3, 4) > 150;
    // Thumb sticking out from the hand rather than folded over the palm.
    final thumbOut = thumbStraight && d(4, 9) > 0.75 && d(4, 5) > 0.45;

    /// 'up', 'down' or 'side' for a finger, from knuckle to tip.
    String dir(int finger) {
      final f = fingers[finger];
      final v = p[f[3]] - p[f[0]];
      if (v.y < -v.x.abs() * 0.8) return 'up';
      if (v.y > v.x.abs() * 0.8) return 'down';
      return 'side';
    }

    SignGuess guess(String l, [double c = 0.6]) => SignGuess(l, c);

    // F: thumb and index make a circle, the other three stand up.
    if (d(4, 8) < 0.3 && ext[1] && ext[2] && ext[3]) return guess('F');

    // O / E: fingertips meet the thumb.
    if (d(4, 8) < 0.35 && d(4, 12) < 0.5 && !ext[0] && !ext[1]) {
      return bend[0] > 105 ? guess('O') : guess('E', 0.45);
    }

    // B: four fingers up together, thumb folded across the palm.
    if (extCount == 4) return thumbOut ? null : guess('B');

    // W: three fingers up.
    if (ext[0] && ext[1] && ext[2] && !ext[3]) return guess('W');

    // I / Y: only the little finger up.
    if (ext[3] && !ext[0] && !ext[1] && !ext[2]) return thumbOut ? guess('Y') : guess('I');

    // Index and middle out.
    if (ext[0] && ext[1] && !ext[2] && !ext[3]) {
      switch (dir(0)) {
        case 'side':
          return guess('H');
        case 'down':
          return guess('P', 0.5);
      }
      // Crossed: the tips swap sides compared with the knuckles.
      final crossed = (p[8].x - p[12].x).sign != (p[5].x - p[9].x).sign;
      if (crossed) return guess('R', 0.55);
      if (d(4, 10) < 0.35 && p[4].y < p[5].y) return guess('K', 0.5);
      final v1 = p[8] - p[5], v2 = p[12] - p[9];
      final spread =
          math.acos((v1.dot(v2) / (v1.length * v2.length)).clamp(-1.0, 1.0)) * 180 / math.pi;
      return spread > 14 ? guess('V') : guess('U');
    }

    // Only the index out.
    if (ext[0] && !ext[1] && !ext[2] && !ext[3]) {
      switch (dir(0)) {
        case 'side':
          return guess('G', 0.5);
        case 'down':
          return guess('Q', 0.45);
      }
      final thumb = p[4] - p[2], index = p[8] - p[5];
      final between =
          math.acos((thumb.dot(index) / (thumb.length * index.length)).clamp(-1.0, 1.0)) *
              180 /
              math.pi;
      return thumbOut && between > 50 ? guess('L') : guess('D', 0.55);
    }

    // X: index hooked, the rest folded.
    if (!ext[0] &&
        curled[1] &&
        curled[2] &&
        curled[3] &&
        bend[0] > 70 &&
        bend[0] < 150 &&
        tipBend[0] < 130 &&
        d(4, 8) > 0.4) {
      return guess('X', 0.5);
    }

    // C: all fingers half bent, thumb opposite with a gap.
    final halfBent = [for (var i = 0; i < 4; i++) !ext[i] && !curled[i]].where((b) => b).length;
    if (extCount == 0 && halfBent >= 3 && d(4, 8) > 0.35 && d(4, 8) < 1.1) {
      return guess('C', 0.55);
    }

    // Fist shapes: A, S, T, N, M differ by where the thumb sits.
    if (extCount == 0 && curled.where((c) => c).length >= 3) {
      if (d(4, 8) < 0.3 && d(4, 12) < 0.4) return guess('E', 0.45);
      if (thumbStraight && d(4, 9) > 0.55 && p[4].y < p[6].y + 0.15) return guess('A');
      const spots = {6: 'T', 10: 'S', 14: 'N', 18: 'M'};
      var best = 6;
      for (final j in spots.keys) {
        if (d(4, j) < d(4, best)) best = j;
      }
      return guess(spots[best]!, 0.4);
    }
    return null;
  }
}
