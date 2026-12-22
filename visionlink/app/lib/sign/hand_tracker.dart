import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

/// A point in 3D. x and y are 0..1 across the upright camera frame.
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  double get length => math.sqrt(x * x + y * y + z * z);
  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;
}

/// One hand found in a camera frame: 21 joints in MediaPipe order
/// (0 wrist, 1–4 thumb, 5–8 index, 9–12 middle, 13–16 ring, 17–20 pinky).
class Hand {
  const Hand({
    required this.points,
    required this.isLeft,
    required this.score,
    required this.aspect,
  });

  /// Joint positions, 0..1 of the upright frame.
  final List<Vec3> points;

  /// MediaPipe's handedness, used only to line up left and right hands.
  final bool isLeft;
  final double score;

  /// Frame width / height, so distances are measured in square units.
  final double aspect;
}

/// Talks to HandTracker.kt, which runs MediaPipe hand tracking on the phone.
class HandTracker {
  static const _channel = MethodChannel('visionlink/hands');

  Future<void> start() => _channel.invokeMethod('start');
  Future<void> stop() => _channel.invokeMethod('stop');

  /// Finds a hand in a camera frame. [rotation] turns the frame upright;
  /// [mirror] flips it like a selfie (front camera).
  Future<List<Hand>> detect(
    CameraImage image, {
    required int rotation,
    required bool mirror,
  }) async {
    if (image.planes.length < 3) return const [];
    final y = image.planes[0], u = image.planes[1], v = image.planes[2];
    final result = await _channel.invokeListMethod<Map<Object?, Object?>>('detect', {
      'width': image.width,
      'height': image.height,
      'rotation': rotation,
      'mirror': mirror,
      'y': y.bytes,
      'u': u.bytes,
      'v': v.bytes,
      'yRowStride': y.bytesPerRow,
      'uvRowStride': u.bytesPerRow,
      'uvPixelStride': u.bytesPerPixel ?? 1,
    });
    return [
      for (final h in result ?? const <Map<Object?, Object?>>[]) _toHand(h),
    ];
  }

  /// Finds a hand in a JPEG picture (e.g. a frame from the glasses camera),
  /// first turned upright by [turns] quarter turns clockwise.
  Future<List<Hand>> detectJpeg(Uint8List jpeg, {int turns = 0}) async {
    final result = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'detectJpeg',
      {'jpeg': jpeg, 'turns': turns % 4},
    );
    return [
      for (final h in result ?? const <Map<Object?, Object?>>[]) _toHand(h),
    ];
  }

  Hand _toHand(Map<Object?, Object?> h) {
    final raw = (h['landmarks'] as List).cast<num>();
    final w = (h['imageWidth'] as num?)?.toDouble() ?? 1;
    final ht = (h['imageHeight'] as num?)?.toDouble() ?? 1;
    return Hand(
      points: [
        for (var i = 0; i + 2 < raw.length; i += 3)
          Vec3(raw[i].toDouble(), raw[i + 1].toDouble(), raw[i + 2].toDouble()),
      ],
      isLeft: h['handedness'] == 'Left',
      score: (h['score'] as num?)?.toDouble() ?? 0,
      aspect: ht == 0 ? 1 : w / ht,
    );
  }
}
