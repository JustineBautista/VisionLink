import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionlink_app/sign/fsl_model.dart';
import 'package:visionlink_app/sign/hand_tracker.dart';

/// Checks the phone's FSL model against hands from the Capstone dataset that
/// are NOT inside the exported model (test/fixtures/fsl_unseen.json, one per
/// letter, made from collated_alphabet_landmarks.npz).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FslModel model;
  late List<Map<String, dynamic>> unseen;

  setUpAll(() async {
    final raw = File('assets/fsl_alphabet.json').readAsStringSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(message!.buffer.asUint8List());
      if (key != FslModel.asset) return null;
      return ByteData.sublistView(utf8.encode(raw));
    });
    model = await FslModel.load();
    unseen = (jsonDecode(File('test/fixtures/fsl_unseen.json').readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
  });

  Hand handFrom(Map<String, dynamic> row) => Hand(
        points: [
          for (final p in (row['points'] as List).cast<List>())
            Vec3((p[0] as num).toDouble(), (p[1] as num).toDouble(), (p[2] as num).toDouble()),
        ],
        isLeft: false,
        score: 1,
        aspect: 1,
      );

  test('loads the neural network with all 26 letters', () {
    expect(model.letters.where((l) => l != FslModel.nothing).length, 26);
    expect(model.letters, containsAll(['A', 'J', 'M', 'Z']));
    expect(model.isNetwork, isTrue);
  });

  test('network gives the same answers as the trained model in Python', () {
    final rows = (jsonDecode(File('test/fixtures/fsl_check.json').readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
    for (final row in rows) {
      final probs = model.probabilities(handFrom(row));
      final want = (row['probs'] as List).cast<num>();
      for (var i = 0; i < want.length; i++) {
        expect(probs[i], closeTo(want[i].toDouble(), 2e-3), reason: '${row['letter']} p[$i]');
      }
      // A shown letter is always the right one; an unsure hand shows none.
      expect(model.decide(probs)?.letter, anyOf(isNull, row['letter']));
    }
  });

  test('wrong left/right or a hand seen from behind still reads the same letter', () {
    // MediaPipe sometimes calls a right hand "Left" (fists, the glasses'
    // view from behind). The network is trained to give the same answer.
    var same = 0;
    for (final row in unseen) {
      final hand = handFrom(row);
      final want = model.decide(model.probabilities(hand))?.letter;
      final mirrored = Hand(points: hand.points, isLeft: true, score: 1, aspect: 1);
      final behind = Hand(
        points: [for (final p in hand.points) Vec3(1 - p.x, p.y, -p.z)],
        isLeft: false,
        score: 1,
        aspect: 1,
      );
      if (model.decide(model.probabilities(mirrored))?.letter == want &&
          model.decide(model.probabilities(behind))?.letter == want) {
        same++;
      }
    }
    expect(same, greaterThanOrEqualTo(unseen.length - 1));
  });

  test('features match the Python export exactly', () {
    for (final row in unseen) {
      final f = FslModel.features(handFrom(row));
      final want = (row['features'] as List).cast<num>();
      for (var i = 0; i < want.length; i++) {
        expect(f[i], closeTo(want[i].toDouble(), 2e-3), reason: '${row['letter']} feature $i');
      }
    }
  });

  test('mirroring a left hand gives the same answer as the right hand', () {
    final row = unseen.first;
    final right = handFrom(row);
    final left = Hand(
      points: [for (final p in right.points) Vec3(1 - p.x, p.y, p.z)],
      isLeft: true,
      score: 1,
      aspect: 1,
    );
    final a = FslModel.features(right), b = FslModel.features(left);
    for (var i = 0; i < a.length; i++) {
      expect(b[i], closeTo(a[i], 1e-5));
    }
  });

  test('reads unseen photos correctly', () {
    var correct = 0;
    final wrong = <String>[];
    for (final row in unseen) {
      final guess = model.decide(model.probabilities(handFrom(row)));
      if (guess?.letter == row['letter']) {
        correct++;
      } else {
        wrong.add('${row['letter']}→${guess?.letter ?? 'unsure'}');
      }
    }
    // ignore: avoid_print
    print('Unseen photos read correctly: $correct/26 ${wrong.isEmpty ? '' : wrong}');
    expect(correct, greaterThanOrEqualTo(25));
  });
}
