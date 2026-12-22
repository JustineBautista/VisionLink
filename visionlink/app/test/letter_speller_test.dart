import 'package:flutter_test/flutter_test.dart';
import 'package:visionlink_app/sign/letter_speller.dart';

/// Feeds [letter] (or no hand) for [ms] milliseconds at 10 frames a second.
DateTime feed(LetterSpeller s, DateTime t, String? letter, int ms,
    {List<String>? words, HandSpot? at}) {
  for (var i = 0; i < ms ~/ 100; i++) {
    t = t.add(const Duration(milliseconds: 100));
    s.update(letter, hand: letter != null, now: t, at: at);
    if (s.finishedWord != null) words?.add(s.finishedWord!);
  }
  return t;
}

void main() {
  test('holding a letter adds it once', () {
    final s = LetterSpeller();
    feed(s, DateTime(2026), 'A', 1200);
    expect(s.text, 'A');
  });

  test('a quick flicker of another letter is ignored', () {
    final s = LetterSpeller();
    var t = feed(s, DateTime(2026), 'B', 300);
    t = feed(s, t, 'X', 100); // one wrong frame
    feed(s, t, 'B', 900);
    expect(s.text, 'B');
  });

  test('holding a letter for a long time still adds it only once', () {
    final s = LetterSpeller();
    feed(s, DateTime(2026), 'A', 5000, at: (x: 0.5, y: 0.5, size: 0.3));
    expect(s.text, 'A');
  });

  test('sliding the hand and holding again adds the letter twice', () {
    final s = LetterSpeller();
    var t = feed(s, DateTime(2026), 'L', 1200, at: (x: 0.5, y: 0.5, size: 0.3));
    t = feed(s, t, 'L', 200, at: (x: 0.65, y: 0.5, size: 0.3)); // slide half a hand
    feed(s, t, 'L', 1200, at: (x: 0.65, y: 0.5, size: 0.3));
    expect(s.text, 'LL');
  });

  test('small hand shake does not add the letter again', () {
    final s = LetterSpeller();
    var t = DateTime(2026);
    for (var i = 0; i < 40; i++) {
      t = feed(s, t, 'O', 100, at: (x: 0.5 + (i.isEven ? 0.02 : -0.02), y: 0.5, size: 0.3));
    }
    expect(s.text, 'O');
  });

  test('lowering the hand for a moment also adds the letter again', () {
    final s = LetterSpeller();
    var t = feed(s, DateTime(2026), 'L', 1200);
    t = feed(s, t, null, 500);
    feed(s, t, 'L', 1200);
    expect(s.text, 'LL');
  });

  test('lowering the hand finishes the word and reports it', () {
    final s = LetterSpeller();
    final words = <String>[];
    var t = DateTime(2026);
    for (final l in ['H', 'I']) {
      t = feed(s, t, l, 1200);
      t = feed(s, t, null, 300); // brief pause between letters, not a word end
    }
    feed(s, t, null, 2000, words: words);
    expect(s.text, 'HI ');
    expect(words, ['HI']);
    expect(s.status, SignStatus.wordTranslated);
  });

  test('status follows the hand', () {
    final s = LetterSpeller();
    expect(s.status, SignStatus.showHand);
    var t = feed(s, DateTime(2026), 'C', 700); // 6 of 8 frames must agree
    expect(s.status, SignStatus.identified);
    t = feed(s, t, null, 100);
    s.update(null, hand: true, now: t.add(const Duration(milliseconds: 100)));
    s.update(null, hand: true, now: t.add(const Duration(milliseconds: 200)));
    s.update(null, hand: true, now: t.add(const Duration(milliseconds: 300)));
    expect(s.status, SignStatus.notIdentified);
  });
}
