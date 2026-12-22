import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'visionlink_logo.dart';

/// Animated VisionLink intro, following the brand storyboard:
///  1. a lens flare streak opens in the dark,
///  2. light trails sweep round and draw the glasses outline,
///  3. the glowing VL emblem forms with shards and sparks,
///  4. the emblem turns solid, HUD rings + the wordmark come in,
///  5. a floor reflection and side ticks appear,
///  6. the HUD settles into two brackets, then it fades into the app.
/// Tap anywhere to skip.
class IntroScreen extends StatefulWidget {
  const IntroScreen({super.key, required this.next});

  /// The screen to show once the intro ends.
  final WidgetBuilder next;

  /// Length of the animation itself (the fade into the app comes after).
  static const length = Duration(milliseconds: 5400);

  @override
  State<IntroScreen> createState() => _IntroScreenState();
}

class _IntroScreenState extends State<IntroScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: IntroScreen.length)
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) _finish();
        })
        ..forward();
  final _fx = _Effects(7);
  bool _done = false;

  void _finish() {
    if (_done || !mounted) return;
    _done = true;
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 700),
      pageBuilder: (context, _, __) => widget.next(context),
      transitionsBuilder: (context, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: child,
      ),
    ));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: _bg,
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _finish,
        child: ColoredBox(
          color: _bg,
          child: SizedBox.expand(
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) => CustomPaint(
                painter: _IntroPainter(
                  _c.value * IntroScreen.length.inMilliseconds / 1000,
                  _fx,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _bg = Color(0xFF01040B);
const _cyan = Color(0xFF3CC8F7);
const _ice = Color(0xFFBFF3FF);

/// 0..1 progress of [t] through [a]..[b].
double _seg(double t, double a, double b) =>
    ((t - a) / (b - a)).clamp(0.0, 1.0).toDouble();
double _out(double x) => 1 - math.pow(1 - x, 3).toDouble();
double _inOut(double x) => Curves.easeInOutCubic.transform(x);

/// Random but fixed particles, shards and streaks.
class _Effects {
  _Effects(int seed) {
    final r = math.Random(seed);
    shards = List.generate(16, (i) {
      final a = (i / 16) * 2 * math.pi + r.nextDouble() * 0.35;
      return _Shard(
        angle: a,
        start: 0.18 + r.nextDouble() * 0.25,
        speed: 0.35 + r.nextDouble() * 0.55,
        size: 5 + r.nextDouble() * 12,
        spin: (r.nextDouble() - 0.5) * 6,
        delay: r.nextDouble() * 0.35,
      );
    });
    dust = List.generate(70, (_) {
      return _Dust(
        Offset(r.nextDouble() * 2 - 1, r.nextDouble() * 2 - 1),
        0.6 + r.nextDouble() * 1.6,
        r.nextDouble() * 2 * math.pi,
        (r.nextDouble() - 0.5) * 0.06,
      );
    });
    streaks = List.generate(9, (_) {
      return _Streak(
        r.nextDouble() * 2 - 1,
        r.nextDouble() < 0.5 ? -1 : 1,
        0.25 + r.nextDouble() * 0.5,
        r.nextDouble() * 0.6,
      );
    });
  }

  late final List<_Shard> shards;
  late final List<_Dust> dust;
  late final List<_Streak> streaks;
}

class _Shard {
  const _Shard({
    required this.angle,
    required this.start,
    required this.speed,
    required this.size,
    required this.spin,
    required this.delay,
  });
  final double angle, start, speed, size, spin, delay;
}

class _Dust {
  const _Dust(this.pos, this.radius, this.phase, this.drift);
  final Offset pos;
  final double radius, phase, drift;
}

class _Streak {
  const _Streak(this.y, this.dir, this.length, this.delay);
  final double y, length, delay;
  final int dir;
}

class _IntroPainter extends CustomPainter {
  _IntroPainter(this.t, this.fx);

  final double t;
  final _Effects fx;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final w = math.min(math.min(size.width * 0.74, size.height * 1.1), 520.0);
    const b = VisionLinkMark.bounds;
    final s = w / b.width; // design units -> pixels
    final logoH = b.height * s;
    final textSize = w * 0.185;
    final groupH = logoH + w * 0.09 + textSize;
    final top = size.height * 0.45 - groupH / 2;
    final logoRect = Rect.fromLTWH(cx - w / 2, top, w, logoH);
    final c = logoRect.center;
    final textTop = logoRect.bottom + w * 0.09;

    _background(canvas, size, c);
    // Ring radius: sized from the logo but kept on screen in portrait.
    final ringR = math.min(w * 0.62, size.width * 0.43);
    _hudRings(canvas, size, c, ringR);
    _dust(canvas, size, c, w);
    _flare(canvas, size, c);
    _trails(canvas, c, w, logoH);
    _streaks(canvas, size, c, logoH);
    _emblem(canvas, logoRect, s);
    _shards(canvas, size, c, w);
    _wordmark(canvas, size, cx, textTop, textSize);
  }

  // Deep navy with a soft glow behind the logo that grows as it forms.
  void _background(Canvas canvas, Size size, Offset c) {
    final a = 0.15 + 0.55 * _seg(t, 1.6, 3.0);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(c, size.longestSide * 0.55, [
          const Color(0xFF0B1E40).withValues(alpha: a),
          const Color(0xFF06102A).withValues(alpha: a * 0.5),
          _bg.withValues(alpha: 0),
        ], [0, 0.45, 1]),
    );
  }

  // Stage 1: a horizontal lens-flare streak opening from the centre.
  void _flare(Canvas canvas, Size size, Offset c) {
    final grow = _out(_seg(t, 0.05, 1.1));
    final fade = 1 - _seg(t, 1.3, 2.0);
    if (grow <= 0 || fade <= 0) return;
    final half = size.width * 0.6 * grow;
    final y = c.dy;
    final line = Paint()
      ..blendMode = BlendMode.plus
      ..shader = ui.Gradient.linear(
        Offset(c.dx - half, y),
        Offset(c.dx + half, y),
        [
          _cyan.withValues(alpha: 0),
          _cyan.withValues(alpha: 0.55 * fade),
          Colors.white.withValues(alpha: fade),
          _cyan.withValues(alpha: 0.55 * fade),
          _cyan.withValues(alpha: 0),
        ],
        [0, 0.35, 0.5, 0.65, 1],
      );
    canvas.drawRect(Rect.fromCenter(center: c, width: half * 2, height: 2.2),
        line);
    canvas.drawRect(
      Rect.fromCenter(center: c, width: half * 2, height: 14),
      Paint()
        ..blendMode = BlendMode.plus
        ..color = _cyan.withValues(alpha: 0.18 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    final pulse = 1 + 0.15 * math.sin(t * 14);
    final r = 46.0 * pulse * (0.4 + 0.6 * grow);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = ui.Gradient.radial(c, r, [
          Colors.white.withValues(alpha: fade),
          _cyan.withValues(alpha: 0.5 * fade),
          _cyan.withValues(alpha: 0),
        ], [0, 0.18, 1]),
    );
  }

  // Stage 2: comet-like light trails orbiting the logo on tilted ellipses.
  void _trails(Canvas canvas, Offset c, double w, double logoH) {
    final env = _seg(t, 0.55, 0.9) * (1 - _seg(t, 1.8, 2.3));
    if (env <= 0) return;
    canvas.save();
    canvas.translate(c.dx, c.dy + logoH * 0.2);
    canvas.rotate(-0.10);
    for (var i = 0; i < 3; i++) {
      final rx = w * (0.60 + 0.09 * i);
      final ry = w * (0.13 + 0.035 * i);
      final head = -math.pi * 0.9 + (t - 0.55) * (4.2 - i * 0.5) + i * 0.7;
      const tail = 2.4;
      const n = 46;
      Offset? prev;
      for (var k = 0; k <= n; k++) {
        final a = head - tail * (k / n);
        final p = Offset(rx * math.cos(a), ry * math.sin(a));
        if (prev != null) {
          final f = 1 - k / n;
          final front = 0.55 + 0.45 * math.sin(a).clamp(0.0, 1.0);
          canvas.drawLine(
            prev,
            p,
            Paint()
              ..blendMode = BlendMode.plus
              ..strokeCap = StrokeCap.round
              ..strokeWidth = (1 + 3.2 * f) * front
              ..color = Color.lerp(_cyan, Colors.white, f * f)!
                  .withValues(alpha: env * f * front),
          );
        }
        prev = p;
      }
      final hp = Offset(rx * math.cos(head), ry * math.sin(head));
      canvas.drawCircle(
        hp,
        9,
        Paint()
          ..blendMode = BlendMode.plus
          ..color = Colors.white.withValues(alpha: 0.6 * env)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }
    canvas.restore();
  }

  // Fast horizontal speed lines around the emblem as it charges up.
  void _streaks(Canvas canvas, Size size, Offset c, double logoH) {
    for (final st in fx.streaks) {
      final u = _seg(t, 1.9 + st.delay, 2.7 + st.delay);
      if (u <= 0 || u >= 1) continue;
      final y = c.dy + st.y * logoH * 0.9;
      final x0 = c.dx + st.dir * size.width * (0.1 + 0.55 * u);
      final len = size.width * st.length * (1 - u);
      final a = math.sin(u * math.pi) * 0.8;
      canvas.drawLine(
        Offset(x0, y),
        Offset(x0 - st.dir * len, y),
        Paint()
          ..blendMode = BlendMode.plus
          ..strokeWidth = 1.4
          ..shader = ui.Gradient.linear(
            Offset(x0, y),
            Offset(x0 - st.dir * len, y),
            [Colors.white.withValues(alpha: a), _cyan.withValues(alpha: 0)],
          ),
      );
    }
    // Stage 4: one long beam coming in from the left under the logo.
    final u = _seg(t, 2.3, 3.4);
    if (u > 0 && u < 1) {
      final y = c.dy + logoH * 0.62;
      final head = size.width * _out(u) * 0.55;
      final a = math.sin(u * math.pi);
      canvas.drawLine(
        Offset(0, y),
        Offset(head, y),
        Paint()
          ..blendMode = BlendMode.plus
          ..strokeWidth = 1.6
          ..shader = ui.Gradient.linear(Offset(0, y), Offset(head, y), [
            _cyan.withValues(alpha: 0),
            _cyan.withValues(alpha: 0.7 * a),
            Colors.white.withValues(alpha: a),
          ], [0, 0.8, 1]),
      );
      canvas.drawCircle(
        Offset(head, y),
        7,
        Paint()
          ..blendMode = BlendMode.plus
          ..color = Colors.white.withValues(alpha: 0.7 * a)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
  }

  // Stages 2-4: outline draws on, glows, then fills solid with a shine.
  void _emblem(Canvas canvas, Rect logoRect, double s) {
    final draw = _inOut(_seg(t, 0.75, 2.05));
    if (draw <= 0) return;
    final fill = _out(_seg(t, 1.95, 2.75));
    final outlineA = 1 - 0.85 * _seg(t, 2.4, 3.1);
    final px = 1 / s; // one screen pixel in design units

    canvas.save();
    canvas.transform(VisionLinkMark.fit(logoRect).storage);

    // Partial outline of every contour, plus the hand sign.
    final outline = Path();
    final heads = <Offset>[];
    for (final src in [VisionLinkMark.solid, VisionLinkMark.hand]) {
      for (final m in src.computeMetrics()) {
        final len = m.length * draw;
        outline.addPath(m.extractPath(0, len), Offset.zero);
        if (draw < 1 && m.length > 300) {
          final tan = m.getTangentForOffset(len);
          if (tan != null) heads.add(tan.position);
        }
      }
    }

    // Bloom under everything; it peaks as the fill flashes in.
    final flash = math.sin(_seg(t, 1.9, 2.9) * math.pi);
    final bloomA = 0.25 * draw + 0.35 * fill + 0.35 * flash;
    canvas.drawPath(
      VisionLinkMark.solid,
      Paint()
        ..blendMode = BlendMode.plus
        ..color = VisionLinkMark.glow.withValues(alpha: bloomA * 0.55 * draw)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 26 * px),
    );

    // Electric glass look before it turns solid.
    final glassA = 0.22 * draw * (1 - fill);
    if (glassA > 0) {
      canvas.drawPath(
        VisionLinkMark.solid,
        Paint()..color = _cyan.withValues(alpha: glassA),
      );
    }

    VisionLinkMark.paintSolid(canvas, opacity: fill);

    if (outlineA > 0) {
      canvas.drawPath(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7 * px
          ..blendMode = BlendMode.plus
          ..color = _cyan.withValues(alpha: 0.8 * outlineA)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 5 * px),
      );
      canvas.drawPath(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 * px
          ..strokeCap = StrokeCap.round
          ..color = _ice.withValues(alpha: outlineA),
      );
    }

    for (final h in heads) {
      canvas.drawCircle(
        h,
        9 * px,
        Paint()
          ..blendMode = BlendMode.plus
          ..color = Colors.white
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * px),
      );
      canvas.drawCircle(h, 2.2 * px, Paint()..color = Colors.white);
    }

    // A diagonal shine passing across the solid emblem.
    final sh = _seg(t, 3.0, 3.8);
    if (sh > 0 && sh < 1) {
      const b = VisionLinkMark.bounds;
      final x = b.left - 400 + (b.width + 800) * _inOut(sh);
      canvas.save();
      canvas.clipPath(VisionLinkMark.solid);
      canvas.drawRect(
        b.inflate(20),
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.linear(
            Offset(x - 160, b.top),
            Offset(x + 40, b.bottom),
            [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: 0.55),
              Colors.white.withValues(alpha: 0),
            ],
            [0, 0.5, 1],
          ),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  // Stage 3: glowing triangular shards bursting out from the emblem.
  void _shards(Canvas canvas, Size size, Offset c, double w) {
    for (final sh in fx.shards) {
      final u = _seg(t, 1.5 + sh.delay, 2.9 + sh.delay);
      if (u <= 0 || u >= 1) continue;
      final r = w * (sh.start + sh.speed * _out(u));
      final p = c +
          Offset(math.cos(sh.angle) * r, math.sin(sh.angle) * r * 0.62);
      final a = math.sin(u * math.pi) * 0.85;
      final rot = sh.angle + sh.spin * u;
      final z = sh.size * (0.6 + 0.6 * u);
      final tri = Path()
        ..moveTo(p.dx + math.cos(rot) * z, p.dy + math.sin(rot) * z)
        ..lineTo(p.dx + math.cos(rot + 2.3) * z * 0.7,
            p.dy + math.sin(rot + 2.3) * z * 0.7)
        ..lineTo(p.dx + math.cos(rot + 3.9) * z * 0.55,
            p.dy + math.sin(rot + 3.9) * z * 0.55)
        ..close();
      canvas.drawPath(
        tri,
        Paint()
          ..shader = ui.Gradient.linear(
            tri.getBounds().topLeft,
            tri.getBounds().bottomRight,
            [
              const Color(0xFF7FE6FF).withValues(alpha: a),
              const Color(0xFF1A7FD6).withValues(alpha: a * 0.7),
            ],
          ),
      );
    }
  }

  // Floating sparkle dust that lingers behind everything.
  void _dust(Canvas canvas, Size size, Offset c, double w) {
    final env = _seg(t, 1.2, 2.2) * (1 - 0.6 * _seg(t, 3.5, 4.5));
    if (env <= 0) return;
    final paint = Paint()..blendMode = BlendMode.plus;
    for (final d in fx.dust) {
      final p = Offset(
        c.dx + (d.pos.dx + d.drift * t) * size.width * 0.55,
        c.dy + (d.pos.dy - d.drift.abs() * t * 0.8) * w * 0.55,
      );
      final tw = 0.5 + 0.5 * math.sin(t * 3 + d.phase);
      paint.color = _ice.withValues(alpha: env * 0.55 * tw);
      canvas.drawCircle(p, d.radius, paint);
    }
  }

  // Stages 4-6: HUD rings and side ticks, settling into two brackets.
  void _hudRings(Canvas canvas, Size size, Offset c, double ringR) {
    final inA = _out(_seg(t, 2.2, 3.2));
    if (inA <= 0) return;
    final settle = _inOut(_seg(t, 3.9, 4.8));
    final r = ringR * (0.85 + 0.15 * inA);
    final spin = (t - 2.2) * 0.12;

    final faint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = _cyan.withValues(alpha: 0.10 * inA * (1 - 0.7 * settle));
    canvas.drawCircle(c, r * 1.18, faint);
    canvas.drawCircle(c, r * 0.98, faint);

    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..blendMode = BlendMode.plus;
    final rect = Rect.fromCircle(center: c, radius: r * 1.08);
    // Bright arcs on both sides, shrinking into "( )" brackets.
    final sweep = ui.lerpDouble(1.3, 0.75, settle)! * inA;
    for (final mid in [math.pi, 0.0]) {
      final m = mid + spin * (1 - settle) * (mid == 0 ? 1 : -1);
      arc
        ..strokeWidth = ui.lerpDouble(1.4, 2.4, settle)!
        ..shader = null
        ..color = _cyan.withValues(alpha: 0.65 * inA);
      canvas.drawArc(rect, m - sweep / 2, sweep, false, arc);
      arc
        ..strokeWidth = 6
        ..color = _cyan.withValues(alpha: 0.12 * inA)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
      canvas.drawArc(rect, m - sweep / 2, sweep, false, arc);
      arc.maskFilter = null;
    }
    // Thin broken outer ring segments (fade away when settling).
    final segA = 0.35 * inA * (1 - settle);
    if (segA > 0) {
      final outer = Rect.fromCircle(center: c, radius: r * 1.3);
      arc
        ..strokeWidth = 1.2
        ..color = _cyan.withValues(alpha: segA);
      for (var i = 0; i < 6; i++) {
        final a0 = spin * 1.6 + i * math.pi / 3;
        canvas.drawArc(outer, a0, 0.32, false, arc);
      }
    }

    // Side tick dashes pointing at the logo.
    final tickA = _seg(t, 2.6, 3.4);
    if (tickA > 0) {
      for (final dir in [-1.0, 1.0]) {
        final x = c.dx + dir * r * 1.08;
        final len = 22.0 + 30 * settle;
        final p = Paint()
          ..strokeWidth = 2
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.linear(
            Offset(x, c.dy),
            Offset(x + dir * len, c.dy),
            [
              Colors.white.withValues(alpha: 0.9 * tickA),
              _cyan.withValues(alpha: 0),
            ],
          );
        canvas.drawLine(Offset(x, c.dy), Offset(x + dir * len, c.dy), p);
        final inner = Paint()
          ..strokeWidth = 2
          ..color = _cyan.withValues(alpha: 0.8 * tickA * (1 - settle));
        canvas.drawLine(Offset(x - dir * 34, c.dy),
            Offset(x - dir * 18, c.dy), inner);
      }
    }
  }

  // Stages 4-5: wordmark wipes in, shimmers, then gets a floor reflection.
  void _wordmark(Canvas canvas, Size size, double cx, double top, double fs) {
    final wipe = _out(_seg(t, 2.55, 3.4));
    if (wipe <= 0) return;
    final tp = TextPainter(
      text: visionLinkWordmark(fs),
      textDirection: TextDirection.ltr,
    )..layout();
    final rise = (1 - wipe) * 10;
    final origin = Offset(cx - tp.width / 2, top + rise);
    final box = origin & tp.size;

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(
        box.left - 4, box.top - 20, box.left + box.width * wipe, box.bottom + 20));
    canvas.saveLayer(box.inflate(20), Paint());
    tp.paint(canvas, origin);
    final sh = _seg(t, 3.5, 4.3);
    if (sh > 0 && sh < 1) {
      final x = box.left - 120 + (box.width + 240) * _inOut(sh);
      canvas.drawRect(
        box.inflate(10),
        Paint()
          ..blendMode = BlendMode.srcATop
          ..shader = ui.Gradient.linear(
            Offset(x - 70, box.top),
            Offset(x + 30, box.bottom),
            [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: 0.8),
              Colors.white.withValues(alpha: 0),
            ],
            [0, 0.5, 1],
          ),
      );
    }
    canvas.restore();
    canvas.restore();

    // Glowing wipe edge.
    if (wipe < 1) {
      final x = box.left + box.width * wipe;
      canvas.drawLine(
        Offset(x, box.top - 6),
        Offset(x, box.bottom + 6),
        Paint()
          ..blendMode = BlendMode.plus
          ..strokeWidth = 3
          ..color = _ice.withValues(alpha: 0.9)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
    }

    // Floor reflection + light pool.
    final refl = _out(_seg(t, 3.2, 4.2));
    if (refl <= 0) {
      tp.dispose();
      return;
    }
    final floorY = box.top +
        tp.computeDistanceToActualBaseline(TextBaseline.alphabetic) +
        fs * 0.04;
    canvas.drawOval(
      Rect.fromCenter(
          center: Offset(cx, floorY), width: box.width * 1.3, height: fs * 0.35),
      Paint()
        ..blendMode = BlendMode.plus
        ..color = _cyan.withValues(alpha: 0.13 * refl)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, fs * 0.25),
    );
    canvas.drawLine(
      Offset(cx - box.width * 0.55, floorY),
      Offset(cx + box.width * 0.55, floorY),
      Paint()
        ..strokeWidth = 1
        ..shader = ui.Gradient.linear(
          Offset(cx - box.width * 0.55, floorY),
          Offset(cx + box.width * 0.55, floorY),
          [
            _cyan.withValues(alpha: 0),
            _cyan.withValues(alpha: 0.6 * refl),
            _cyan.withValues(alpha: 0),
          ],
          [0, 0.5, 1],
        ),
    );
    final rBox = Rect.fromLTWH(box.left, floorY, box.width, fs * 0.7);
    canvas.saveLayer(rBox.inflate(4), Paint());
    canvas.save();
    canvas.translate(0, floorY * 2);
    canvas.scale(1, -1);
    tp.paint(canvas, box.topLeft);
    canvas.restore();
    canvas.drawRect(
      rBox.inflate(4),
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ui.Gradient.linear(rBox.topCenter, rBox.bottomCenter, [
          Colors.white.withValues(alpha: 0.32 * refl),
          Colors.white.withValues(alpha: 0),
        ]),
    );
    canvas.restore();
    tp.dispose();
  }

  @override
  bool shouldRepaint(_IntroPainter old) => old.t != t;
}
