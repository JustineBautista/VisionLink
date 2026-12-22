import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'hand_tracker.dart';

/// A letter guess with how sure it is.
class FslPrediction {
  const FslPrediction(this.letter, this.confidence, this.margin);

  final String letter;

  /// How likely this letter is, 0..1.
  final double confidence;

  /// How far ahead of the second-best letter it is.
  final double margin;
}

/// One fully connected layer: out = in · w + b.
class _Layer {
  _Layer(this.inputs, this.outputs, this.w, this.b);

  final int inputs;
  final int outputs;

  /// Row-major [inputs][outputs], as scikit-learn stores it.
  final Float32List w;
  final Float32List b;

  Float64List apply(Float64List x, {required bool relu}) {
    final out = Float64List(outputs);
    for (var o = 0; o < outputs; o++) {
      out[o] = b[o];
    }
    for (var i = 0; i < inputs; i++) {
      final xi = x[i];
      if (xi == 0) continue;
      final row = i * outputs;
      for (var o = 0; o < outputs; o++) {
        out[o] += xi * w[row + o];
      }
    }
    if (relu) {
      for (var o = 0; o < outputs; o++) {
        if (out[o] < 0) out[o] = 0;
      }
    }
    return out;
  }
}

/// The Filipino Sign Language A–Z alphabet learned from the Capstone
/// "Collated" photos.
///
/// A hand's 21 joints (wrist at 0, left hands mirrored, farthest joint at
/// distance 1) plus 20 shape measurements go into a small neural network
/// trained by tool/train_fsl_model.py (about 99% right on held-out photos with
/// live-camera wobble). Older model files that hold samples instead are read
/// as a nearest-neighbour model.
class FslModel {
  FslModel._({
    required this.letters,
    required this.minConfidence,
    required this.minMargin,
    Float64List? mean,
    Float64List? scale,
    List<_Layer>? layers,
    Float32List? samples,
    Int32List? labels,
    int dims = 0,
    this.k = 7,
  })  : _mean = mean,
        _scale = scale,
        _layers = layers,
        _samples = samples,
        _labels = labels,
        _dims = dims;

  static const asset = 'assets/fsl_alphabet.json';

  /// The "not a letter" class, if the model was trained with one.
  static const nothing = 'NOTHING';
  static const _geoWeight = 1.5;
  static const _tips = [4, 8, 12, 16, 20];
  static const _bases = [1, 5, 9, 13, 17];

  final List<String> letters;
  final double minConfidence;
  final double minMargin;

  // Neural network.
  final Float64List? _mean;
  final Float64List? _scale;
  final List<_Layer>? _layers;

  // Nearest neighbours (older model files).
  final Float32List? _samples;
  final Int32List? _labels;
  final int _dims;
  final int k;

  bool get isNetwork => _layers != null;
  int get sampleCount => _labels?.length ?? 0;

  static Future<FslModel>? _shared;

  /// Loads the model once and shares it between screens.
  static Future<FslModel> shared() => _shared ??= load().catchError((Object e) {
        _shared = null; // Let a later call try again.
        throw e;
      });

  static Future<FslModel> load() async {
    final raw = await rootBundle.loadString(asset);
    return compute(_parse, raw);
  }

  static Float32List _f32(Object? list) =>
      Float32List.fromList([for (final v in list as List) (v as num).toDouble()]);
  static Float64List _f64(Object? list) =>
      Float64List.fromList([for (final v in list as List) (v as num).toDouble()]);

  static FslModel _parse(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    final letters = (j['letters'] as List).cast<String>();
    final minConfidence = (j['minConfidence'] as num?)?.toDouble() ?? 0.6;
    final minMargin = (j['minMargin'] as num?)?.toDouble() ?? 0.1;

    if (j['type'] == 'mlp') {
      return FslModel._(
        letters: letters,
        minConfidence: minConfidence,
        minMargin: minMargin,
        mean: _f64(j['mean']),
        scale: _f64(j['scale']),
        layers: [
          for (final l in (j['layers'] as List).cast<Map<String, dynamic>>())
            _Layer((l['in'] as num).toInt(), (l['out'] as num).toInt(), _f32(l['w']), _f32(l['b'])),
        ],
      );
    }

    final rows = j['samples'] as List;
    final dims = (rows.first as List).length;
    final samples = Float32List(rows.length * dims);
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r] as List;
      for (var c = 0; c < dims; c++) {
        samples[r * dims + c] = (row[c] as num).toDouble();
      }
    }
    return FslModel._(
      letters: letters,
      minConfidence: minConfidence,
      minMargin: minMargin,
      samples: samples,
      labels: Int32List.fromList((j['labels'] as List).cast<int>()),
      dims: dims,
      k: (j['k'] as num?)?.toInt() ?? 7,
    );
  }

  /// The 83 numbers for one hand, matching the exported samples.
  static Float32List features(Hand hand) {
    final p = hand.points;
    final flip = hand.isLeft ? -1.0 : 1.0;
    final w = p[0];
    final pts = List<List<double>>.generate(21, (i) {
      final v = p[i];
      return [
        (v.x - w.x) * hand.aspect * flip,
        v.y - w.y,
        (v.z - w.z) * hand.aspect,
      ];
    });
    var maxD = 0.0;
    for (final q in pts) {
      maxD = math.max(maxD, math.sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2]));
    }
    if (maxD > 1e-6) {
      for (final q in pts) {
        q[0] /= maxD;
        q[1] /= maxD;
        q[2] /= maxD;
      }
    }

    double dist(List<double> a, List<double> b) {
      final dx = a[0] - b[0], dy = a[1] - b[1], dz = a[2] - b[2];
      return math.sqrt(dx * dx + dy * dy + dz * dz);
    }

    final out = Float32List(83);
    var n = 0;
    for (final q in pts) {
      out[n++] = q[0];
      out[n++] = q[1];
      out[n++] = q[2];
    }
    for (var i = 0; i < 5; i++) {
      for (var j = i + 1; j < 5; j++) {
        out[n++] = _geoWeight * dist(pts[_tips[i]], pts[_tips[j]]);
      }
    }
    for (final b in _bases) {
      final v1 = [for (var c = 0; c < 3; c++) pts[b][c] - pts[b + 1][c]];
      final v2 = [for (var c = 0; c < 3; c++) pts[b + 3][c] - pts[b + 1][c]];
      final dot = v1[0] * v2[0] + v1[1] * v2[1] + v1[2] * v2[2];
      final norms = math.sqrt(v1[0] * v1[0] + v1[1] * v1[1] + v1[2] * v1[2]) *
          math.sqrt(v2[0] * v2[0] + v2[1] * v2[1] + v2[2] * v2[2]);
      out[n++] = _geoWeight * dot / (norms + 1e-6);
    }
    final origin = [0.0, 0.0, 0.0];
    for (final t in _tips) {
      out[n++] = _geoWeight * dist(pts[t], origin);
    }
    return out;
  }

  /// Per-letter probabilities for one hand.
  Float64List probabilities(Hand hand) {
    final f = features(hand);
    final layers = _layers;
    if (layers != null) return _network(f, layers);
    return _nearest(f);
  }

  Float64List _network(Float32List f, List<_Layer> layers) {
    final mean = _mean!, scale = _scale!;
    var x = Float64List(f.length);
    for (var i = 0; i < f.length; i++) {
      x[i] = (f[i] - mean[i]) / (scale[i] == 0 ? 1 : scale[i]);
    }
    for (var l = 0; l < layers.length; l++) {
      x = layers[l].apply(x, relu: l < layers.length - 1);
    }
    // Softmax.
    var top = x[0];
    for (final v in x) {
      if (v > top) top = v;
    }
    var sum = 0.0;
    for (var i = 0; i < x.length; i++) {
      x[i] = math.exp(x[i] - top);
      sum += x[i];
    }
    for (var i = 0; i < x.length; i++) {
      x[i] /= sum;
    }
    return x;
  }

  /// Distance-weighted k nearest samples (older model files).
  Float64List _nearest(Float32List f) {
    final samples = _samples!, labels = _labels!;
    final dims = math.min(_dims, f.length);
    final kk = math.min(k, labels.length);
    final bestD = Float64List(kk)..fillRange(0, kk, double.infinity);
    final bestI = Int32List(kk);
    for (var r = 0; r < labels.length; r++) {
      final base = r * _dims;
      var d = 0.0;
      for (var c = 0; c < dims; c++) {
        final x = f[c] - samples[base + c];
        d += x * x;
        if (d >= bestD[kk - 1]) break; // Can't make the top k.
      }
      if (d >= bestD[kk - 1]) continue;
      var pos = kk - 1;
      while (pos > 0 && bestD[pos - 1] > d) {
        bestD[pos] = bestD[pos - 1];
        bestI[pos] = bestI[pos - 1];
        pos--;
      }
      bestD[pos] = d;
      bestI[pos] = r;
    }
    final votes = Float64List(letters.length);
    var total = 0.0;
    for (var i = 0; i < kk; i++) {
      final v = 1 / (math.sqrt(bestD[i]) + 1e-3);
      votes[labels[bestI[i]]] += v;
      total += v;
    }
    if (total > 0) {
      for (var i = 0; i < votes.length; i++) {
        votes[i] /= total;
      }
    }
    return votes;
  }

  /// Best letter from (possibly averaged) probabilities, or null when unsure.
  FslPrediction? decide(Float64List probs) {
    var best = 0, second = -1;
    for (var i = 1; i < probs.length; i++) {
      if (probs[i] > probs[best]) {
        second = best;
        best = i;
      } else if (second < 0 || probs[i] > probs[second]) {
        second = i;
      }
    }
    final conf = probs[best];
    final margin = conf - (second < 0 ? 0 : probs[second]);
    final p = FslPrediction(letters[best], conf, margin);
    return conf >= minConfidence && margin >= minMargin ? p : null;
  }
}
