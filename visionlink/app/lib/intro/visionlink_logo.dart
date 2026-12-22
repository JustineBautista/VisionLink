import 'package:flutter/material.dart';

/// The VisionLink "VL glasses" emblem as vector paths, traced from the
/// brand storyboard. Everything is in a 1620 x 560 design space; use
/// [VisionLinkMark.bounds] to fit it into a rect.
abstract final class VisionLinkMark {
  /// Tight box around the emblem in design units.
  static const bounds = Rect.fromLTRB(105, 48, 1515, 500);

  /// Brand gradient: bright cyan on top, deeper blue at the bottom.
  static const top = Color(0xFF6BE6FF);
  static const bottom = Color(0xFF1F9BEF);
  static const glow = Color(0xFF2FB8FF);

  static Shader fillShader([Rect r = bounds]) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, Color(0xFF3CC8F7), bottom],
        stops: [0, 0.45, 1],
      ).createShader(r);

  static Path _frame() {
    final bar = Path()
      ..moveTo(112, 104)
      ..cubicTo(330, 50, 620, 52, 810, 122)
      ..cubicTo(1000, 52, 1290, 50, 1508, 104)
      ..lineTo(1496, 154)
      ..cubicTo(1250, 116, 975, 112, 858, 186)
      ..quadraticBezierTo(810, 228, 762, 186)
      ..cubicTo(645, 112, 370, 116, 124, 154)
      ..close();
    final leftWing = Path()
      ..moveTo(114, 110)
      ..cubicTo(128, 250, 245, 372, 388, 418)
      ..cubicTo(292, 352, 218, 262, 210, 148)
      ..close();
    final rightWing = Path()
      ..moveTo(1506, 110)
      ..cubicTo(1492, 250, 1375, 372, 1232, 418)
      ..cubicTo(1328, 352, 1402, 262, 1410, 148)
      ..close();
    return Path.combine(PathOperation.union,
        Path.combine(PathOperation.union, bar, leftWing), rightWing);
  }

  static Path _vee() => Path()
    ..moveTo(258, 150)
    ..lineTo(384, 150)
    ..lineTo(556, 382)
    ..lineTo(768, 186)
    ..lineTo(862, 196)
    ..lineTo(596, 458)
    ..quadraticBezierTo(566, 486, 538, 458)
    ..close();

  static Path _ell() => Path()
    ..moveTo(912, 150)
    ..lineTo(1072, 136)
    ..lineTo(944, 406)
    ..lineTo(1206, 406)
    ..lineTo(1290, 494)
    ..lineTo(766, 494)
    ..close();

  static Path _quotes() => Path()
    ..moveTo(1222, 250)
    ..lineTo(1262, 250)
    ..lineTo(1330, 166)
    ..lineTo(1286, 166)
    ..close()
    ..moveTo(1288, 250)
    ..lineTo(1328, 250)
    ..lineTo(1396, 166)
    ..lineTo(1352, 166)
    ..close();

  /// The "I love you" hand sign inside the V, drawn as round-capped strokes.
  static Path _hand() => Path()
    // little finger
    ..moveTo(464, 228)
    ..lineTo(488, 318)
    // folded ring + middle fingers ("m")
    ..moveTo(506, 320)
    ..lineTo(503, 262)
    ..quadraticBezierTo(516, 238, 530, 262)
    ..lineTo(533, 320)
    ..moveTo(531, 266)
    ..quadraticBezierTo(546, 244, 560, 266)
    ..lineTo(563, 320)
    // index finger
    ..moveTo(688, 168)
    ..lineTo(634, 328)
    // thumb
    ..moveTo(610, 338)
    ..quadraticBezierTo(690, 344, 772, 316);

  static const handStroke = 14.0;

  static final Path frame = _frame();
  static final Path vee = _vee();
  static final Path ell = _ell();
  static final Path quotes = _quotes();
  static final Path hand = _hand();

  /// One merged outline of the whole solid emblem (frame + V + L + glints).
  static final Path solid = Path.combine(
    PathOperation.union,
    Path.combine(PathOperation.union,
        Path.combine(PathOperation.union, frame, vee), ell),
    quotes,
  );

  /// Scale + offset that fits the emblem into [dst], keeping aspect ratio.
  static Matrix4 fit(Rect dst) {
    final s = (dst.width / bounds.width) < (dst.height / bounds.height)
        ? dst.width / bounds.width
        : dst.height / bounds.height;
    final dx = dst.center.dx - bounds.center.dx * s;
    final dy = dst.center.dy - bounds.center.dy * s;
    return Matrix4.identity()
      ..translate(dx, dy)
      ..scale(s, s);
  }

  /// Paints the finished emblem (solid fill + hand) into the current canvas,
  /// already in design units. [opacity] 0..1.
  static void paintSolid(Canvas canvas, {double opacity = 1}) {
    if (opacity <= 0) return;
    final shader = fillShader();
    final fill = Paint()
      ..shader = shader
      ..isAntiAlias = true;
    final stroke = Paint()
      ..shader = shader
      ..style = PaintingStyle.stroke
      ..strokeWidth = handStroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (opacity < 1) {
      canvas.saveLayer(bounds.inflate(40),
          Paint()..color = Color.fromRGBO(255, 255, 255, opacity));
    }
    canvas.drawPath(solid, fill);
    canvas.drawPath(hand, stroke);
    if (opacity < 1) canvas.restore();
  }
}

/// Static VisionLink emblem, for headers / about pages.
class VisionLinkLogo extends StatelessWidget {
  const VisionLinkLogo({super.key, this.width = 160, this.glow = true});

  final double width;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    const b = VisionLinkMark.bounds;
    return SizedBox(
      width: width,
      height: width * b.height / b.width,
      child: CustomPaint(painter: _LogoPainter(glow)),
    );
  }
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.glow);
  final bool glow;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.transform(VisionLinkMark.fit(Offset.zero & size).storage);
    if (glow) {
      canvas.drawPath(
        VisionLinkMark.solid,
        Paint()
          ..color = VisionLinkMark.glow.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28),
      );
    }
    VisionLinkMark.paintSolid(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.glow != glow;
}

/// "VisionLink" wordmark: white "Vision", cyan "Link".
TextSpan visionLinkWordmark(double size, {double opacity = 1}) {
  TextStyle style(Color c) => TextStyle(
        fontFamily: 'Exo2',
        fontSize: size,
        fontVariations: const [FontVariation('wght', 640)],
        letterSpacing: size * 0.01,
        height: 1,
        color: c.withValues(alpha: opacity),
      );
  return TextSpan(children: [
    TextSpan(text: 'Vision', style: style(const Color(0xFFF4F8FF))),
    TextSpan(text: 'Link', style: style(const Color(0xFF3CC8F7))),
  ]);
}
