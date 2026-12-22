import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sign_classifier.dart';

/// How to make each letter of the FSL alphabet, for learning to sign on the
/// Live tab. The photo for each letter is assets/fsl_learn/<letter>.jpg, taken
/// from the Capstone Collated set the app reads letters with.
const fslLessonTips = {
  'A': 'Make a fist. Rest your thumb against the side of your index finger.',
  'B': 'Hold your fingers straight up and together. Fold your thumb across your palm.',
  'C': 'Curve your fingers and thumb into the shape of a C.',
  'D': 'Point your index finger up. Touch the other fingertips to your thumb to make a circle.',
  'E': 'Bend all your fingertips down to touch your thumb, folded across your palm.',
  'F': 'Touch your index finger to your thumb in a circle. Keep the other three fingers up.',
  'G': 'Point your index finger to the side with your thumb above it. Close the other fingers.',
  'H': 'Point your index and middle fingers to the side, together. Close the other fingers.',
  'I': 'Raise your little finger. Close the other fingers with your thumb across them.',
  'J': 'Make the I (little finger up), then turn your hand so the little finger points to the side, '
      'as if drawing a J. Hold the end of the J.',
  'K': 'Raise your index finger, angle your middle finger forward, and put your thumb between them.',
  'L': 'Point your index finger up and your thumb out to the side, like an L.',
  'M': 'Fold your index, middle and ring fingers down over your thumb.',
  'N': 'Fold your index and middle fingers down over your thumb.',
  'O': 'Touch all your fingertips to your thumb to make an O.',
  'P': 'Make the K, then point it down: index finger down, middle finger forward, thumb between.',
  'Q': 'Point your thumb and index finger down. Close the other fingers.',
  'R': 'Cross your middle finger over your index finger.',
  'S': 'Make a fist with your thumb across the front of your fingers.',
  'T': 'Make a fist with your thumb tucked under your index finger.',
  'U': 'Raise your index and middle fingers, together.',
  'V': 'Raise your index and middle fingers, apart, like a V.',
  'W': 'Raise your index, middle and ring fingers, spread apart.',
  'X': 'Bend your index finger like a hook. Close the other fingers.',
  'Y': 'Stretch out your thumb and little finger. Close the other fingers.',
  'Z': 'Point your index finger and draw a Z in the air. Hold the pointing hand still at the end.',
};

String fslLessonPhoto(String letter) => 'assets/fsl_learn/$letter.jpg';

/// The letters the user has signed correctly at least once, saved on the phone.
class LessonProgress extends ChangeNotifier {
  static const _key = 'learned_letters_v1';

  final Set<String> _learned = {};

  bool has(String letter) => _learned.contains(letter);
  int get count => _learned.length;

  /// The first letter not learned yet, after [after] (wrapping round), or
  /// null when every letter is learned.
  String? nextToLearn({String? after}) {
    final start = after == null ? 0 : signLetters.indexOf(after) + 1;
    for (var i = 0; i < signLetters.length; i++) {
      final l = signLetters[(start + i) % signLetters.length];
      if (!_learned.contains(l)) return l;
    }
    return null;
  }

  Future<void> load() async {
    final list = (await SharedPreferences.getInstance()).getStringList(_key);
    if (list == null) return;
    _learned
      ..clear()
      ..addAll(list);
    notifyListeners();
  }

  Future<void> markLearned(String letter) async {
    if (!_learned.add(letter)) return;
    notifyListeners();
    await _save();
  }

  Future<void> reset() async {
    _learned.clear();
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    await (await SharedPreferences.getInstance()).setStringList(_key, _learned.toList()..sort());
  }
}
