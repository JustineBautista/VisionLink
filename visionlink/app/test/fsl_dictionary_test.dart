import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionlink_app/sign/fsl_dictionary.dart';

/// Checks the word list exported from the Capstone fsl_dictionary.py and the
/// spelling correction built on it.
void main() {
  late FslDictionary dict;

  setUpAll(() {
    dict = FslDictionary.fromJson(File('assets/fsl_words.json').readAsStringSync());
  });

  test('loads the Capstone word list', () {
    expect(dict.length, greaterThan(60));
    expect(dict.lookup('salamat')?.meaning, 'Thank you');
  });

  test('English spelling shows the Filipino word, like translate_sign("HELLO")', () {
    final m = dict.lookup('HELLO')!;
    expect(m.entry.filipino, 'KAMUSTA');
    expect(m.meaning, 'Kamusta');
  });

  test('one wrong letter in a long word is fixed', () {
    final m = dict.match('SALAMAN')!; // T read as N
    expect(m.word, 'SALAMAT');
    expect(m.corrected, isTrue);
  });

  test('a letter the model often mixes up is fixed even in short words', () {
    // N is read as S sometimes (measured), so SALAMAT with S for N... and
    // TUBIG with R for U: R/U is the most common mix-up.
    expect(dict.match('TRBIG')?.word, 'TUBIG');
  });

  test('a missed or doubled letter is fixed', () {
    expect(dict.match('SALAAMAT')?.word, 'SALAMAT'); // a letter held too long
    expect(dict.match('PAARALN')?.word, 'PAARALAN'); // a letter missed
  });

  test('names and unknown words are left alone', () {
    expect(dict.match('JUAN'), isNull);
    expect(dict.match('MARIA'), isNull);
    expect(dict.match('HELD'), isNull); // not turned into HELP
    expect(dict.match('CAT'), isNull); // too short to guess
  });

  test('meaning of a sentence, including two-word entries', () {
    expect(dict.meaningOf('KAMUSTA SALAMAT'), 'Hello · Thank you');
    expect(dict.meaningOf('MAHAL KITA JUAN'), 'I love you');
    expect(dict.meaningOf('JUAN'), isNull);
  });
}
