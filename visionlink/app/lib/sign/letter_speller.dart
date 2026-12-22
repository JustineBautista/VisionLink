/// What the live view says about the hand, like the Capstone prototype's
/// status line.
enum SignStatus {
  showHand('SHOW HAND'),
  analyzing('ANALYZING'),
  identified('IDENTIFIED'),
  notIdentified('NOT IDENTIFIED'),
  wordTranslated('WORD TRANSLATED');

  const SignStatus(this.label);
  final String label;
}

/// Where the hand is in the picture, so a slide can be told from holding still.
/// [x], [y] and [size] are in the same units (e.g. picture heights).
typedef HandSpot = ({double x, double y, double size});

/// Turns one guess per camera frame into steady letters and words.
///
/// - A letter at least [votes] of the last [smoothing] frames agree on is the
///   *steady* letter. Unsure frames vote for nothing, and the frames are
///   forgotten when the hand leaves, so a letter needs fresh agreement.
/// - Holding it for [hold] adds it to [text] once. Holding it longer does
///   not add it again, so a slow signer doesn't get "SALAAMAT".
/// - To add the same letter twice (the L in "HELLO"), slide the hand a
///   little ([slide] of its size) and hold again, or lower it for a moment.
/// - No hand for [spaceAfter] ends the word (adds a space).
class LetterSpeller {
  LetterSpeller({
    this.hold = const Duration(milliseconds: 600),
    this.spaceAfter = const Duration(milliseconds: 1300),
    this.smoothing = 8,
    this.votes = 6,
    this.slide = 0.4,
  });

  final Duration hold;
  final Duration spaceAfter;
  final int smoothing;

  /// How many of the last [smoothing] frames must agree on a letter.
  final int votes;

  /// How far (as a share of the hand's size) the hand must move for the same
  /// letter to be added again.
  final double slide;

  String text = '';

  /// The letter most recent frames agree on, or null.
  String? stable;

  /// This frame's guess, or null.
  String? raw;

  /// The letter added on the last update, if any.
  String? added;

  /// The word finished on the last update (the hand left the picture), if any.
  String? finishedWord;

  bool handSeen = false;
  final List<String?> _recent = [];
  String? _holdLetter;
  DateTime? _holdSince;
  bool _committed = false;
  DateTime _lastHand = DateTime.now();
  DateTime? _wordDoneUntil;

  /// Where the hand was when the steady letter was added (or last moved to).
  HandSpot? _anchor;

  /// Time of the last frame, so the status matches the frames it came from.
  DateTime _clock = DateTime.now();

  void update(String? letter, {required bool hand, DateTime? now, HandSpot? at}) {
    now ??= DateTime.now();
    _clock = now;
    added = null;
    finishedWord = null;
    raw = letter;
    handSeen = hand;
    if (hand) {
      _recent.add(letter);
      if (_recent.length > smoothing) _recent.removeAt(0);
    } else {
      _recent.clear();
    }

    final counts = <String, int>{};
    for (final l in _recent) {
      if (l != null) counts[l] = (counts[l] ?? 0) + 1;
    }
    String? steady;
    if (counts.isNotEmpty) {
      final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
      if (top.value >= votes) steady = top.key;
    }

    if (hand) {
      _lastHand = now;
    } else if (now.difference(_lastHand) > spaceAfter && text.isNotEmpty && !text.endsWith(' ')) {
      finishedWord = text.split(' ').last;
      text += ' ';
      _wordDoneUntil = now.add(const Duration(seconds: 2));
    }

    if (steady != _holdLetter) {
      _holdLetter = steady;
      _holdSince = now;
      _committed = false;
      _anchor = at;
    } else if (steady != null && _holdSince != null) {
      if (_committed) {
        // Added already: only a slide to a new spot lets it be added again.
        // The spot follows the hand while it moves, and the hold starts over
        // once it settles.
        final a = _anchor;
        if (at != null && a != null) {
          final dx = at.x - a.x, dy = at.y - a.y;
          final size = a.size > at.size ? a.size : at.size;
          if (dx * dx + dy * dy > slide * slide * size * size) {
            _committed = false;
            _holdSince = now;
            _anchor = at;
          }
        } else {
          _anchor ??= at;
        }
      } else if (now.difference(_holdSince!) >= hold) {
        text += steady;
        added = steady;
        _committed = true;
        _holdSince = now;
        _anchor = at;
      } else if (at != null && _anchor != null) {
        // Still moving into place: keep the spot up to date.
        final a = _anchor!;
        final dx = at.x - a.x, dy = at.y - a.y;
        if (dx * dx + dy * dy > slide * slide * a.size * a.size / 4) {
          _anchor = at;
          _holdSince = now;
        }
      }
    }
    stable = steady;
  }

  /// 0..1, how long the steady letter has been held towards being added
  /// (1 once it has been added).
  double get held {
    if (_holdLetter == null || _holdSince == null) return 0;
    if (_committed) return 1;
    return (DateTime.now().difference(_holdSince!).inMilliseconds / hold.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  SignStatus get status {
    final now = _clock;
    if (!handSeen) {
      return _wordDoneUntil != null && now.isBefore(_wordDoneUntil!)
          ? SignStatus.wordTranslated
          : SignStatus.showHand;
    }
    if (stable != null) return raw == stable ? SignStatus.identified : SignStatus.analyzing;
    final unknown = _recent.where((l) => l == null).length;
    return unknown * 2 > _recent.length ? SignStatus.notIdentified : SignStatus.analyzing;
  }

  void space() {
    if (text.isNotEmpty && !text.endsWith(' ')) text += ' ';
  }

  void backspace() {
    if (text.isNotEmpty) text = text.substring(0, text.length - 1);
  }

  void clear() {
    text = '';
    _wordDoneUntil = null;
  }

  /// Forget the recent frames (like the prototype's R key).
  void reset() {
    _recent.clear();
    _holdLetter = null;
    _holdSince = null;
    _committed = false;
    _anchor = null;
    stable = null;
  }
}
