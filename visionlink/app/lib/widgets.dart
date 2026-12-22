import 'package:flutter/material.dart';

import 'theme.dart';

/// Runs [action] and shows any error (or [success]) in a snack bar.
Future<void> runWithToast(
  BuildContext context,
  Future<void> Function() action, {
  String? success,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
    if (success != null) messenger.showSnackBar(SnackBar(content: Text(success)));
  } catch (e) {
    final message = '$e'.replaceFirst(RegExp(r'^(Exception|Bad state): '), '');
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// "just now", "5 min ago", "2 h ago", or the clock time for older moments.
String timeAgo(BuildContext context, DateTime at) {
  final age = DateTime.now().difference(at);
  if (age.inMinutes < 1) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes} min ago';
  if (age.inHours < 12) return '${age.inHours} h ago';
  return clockTime(context, at);
}

String clockTime(BuildContext context, DateTime at) =>
    MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(at));

/// "Today", "Yesterday", or a date.
String dayLabel(BuildContext context, DateTime at) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(at.year, at.month, at.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return MaterialLocalizations.of(context).formatMediumDate(at);
}

/// The big title at the top of each tab.
class PageHeader extends StatelessWidget {
  const PageHeader(this.title, {super.key, this.eyebrow, this.trailing});

  final String title;
  final String? eyebrow;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
      child: Row(children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (eyebrow != null) Text(eyebrow!, style: bodyFont(size: 13, color: VL.muted)),
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: displayFont(size: 26, weight: FontWeight.w700, letterSpacing: -0.5),
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// Small grey heading above a group of controls.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
      child: Semantics(
        header: true,
        child: Text(text, style: bodyFont(size: 13, weight: FontWeight.w600, color: VL.muted)),
      ),
    );
  }
}

/// A rounded navy block. Several [children] are separated by thin lines.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.children,
    this.radius = 20,
    this.bordered = false,
    this.padding = EdgeInsets.zero,
  });

  final List<Widget> children;
  final double radius;
  final bool bordered;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: VL.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: bordered ? const BorderSide(color: VL.border) : BorderSide.none,
      ),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const Divider(),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// One row inside a [Panel]: a label on the left, a control on the right.
class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.label,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.color = VL.text,
  });

  final String label;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null || trailing != null;
    return MergeSemantics(
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label, style: bodyFont(color: enabled ? color : VL.muted)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: bodyFont(size: 12, color: VL.muted)),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 12), Flexible(child: trailing!)],
            ]),
          ),
        ),
      ),
    );
  }
}

/// A row of pill buttons where one is picked, like the history filters.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.options,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.expand = false,
    this.radius = 999,
    this.fontSize,
  });

  final List<T> options;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;

  /// Share the width equally instead of sizing each button to its label.
  final bool expand;
  final double radius;
  final double Function(T)? fontSize;

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[];
    for (final o in options) {
      final on = o == selected;
      final button = Semantics(
        selected: on,
        child: TextButton(
          onPressed: () => onSelected(o),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            backgroundColor: on ? VL.accent : (expand ? VL.background : Colors.transparent),
            foregroundColor: on ? VL.onAccent : VL.text,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
              side: on ? BorderSide.none : const BorderSide(color: VL.border),
            ),
            textStyle: bodyFont(size: fontSize?.call(o) ?? 13, weight: FontWeight.w600),
          ),
          child: Text(label(o)),
        ),
      );
      if (buttons.isNotEmpty) buttons.add(const SizedBox(width: 8));
      buttons.add(expand ? Expanded(child: button) : button);
    }
    return Row(children: buttons);
  }
}

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// The glasses icon from the design, drawn in the current [IconTheme].
class GlassesIcon extends StatelessWidget {
  const GlassesIcon({super.key, this.size});

  final double? size;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return SizedBox.square(
      dimension: size ?? theme.size ?? 24,
      child: CustomPaint(painter: _GlassesIconPainter(theme.color ?? VL.text)),
    );
  }
}

class _GlassesIconPainter extends CustomPainter {
  _GlassesIconPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(const Offset(6, 14) * k, 4 * k, p);
    canvas.drawCircle(const Offset(18, 14) * k, 4 * k, p);
    canvas.drawLine(const Offset(10, 14) * k, const Offset(14, 14) * k, p);
    canvas.drawPath(
      Path()
        ..moveTo(2 * k, 14 * k)
        ..lineTo(3 * k, 8 * k)
        ..lineTo(5 * k, 8 * k),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(22 * k, 14 * k)
        ..lineTo(21 * k, 8 * k)
        ..lineTo(19 * k, 8 * k),
      p,
    );
  }

  @override
  bool shouldRepaint(_GlassesIconPainter old) => old.color != color;
}

/// The larger glasses drawing on the Glasses tab.
class GlassesArt extends StatelessWidget {
  const GlassesArt({super.key, this.color = VL.accent});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: 'Smart glasses',
      child: SizedBox(
        width: 150,
        height: 60,
        child: CustomPaint(painter: _GlassesArtPainter(color)),
      ),
    );
  }
}

class _GlassesArtPainter extends CustomPainter {
  _GlassesArtPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 150, size.height / 60);
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    const lens = Radius.circular(14);
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(8, 14, 56, 36), lens), p);
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(86, 14, 56, 36), lens), p);
    canvas.drawPath(
        Path()
          ..moveTo(64, 26)
          ..cubicTo(68, 21, 82, 21, 86, 26),
        p);
    canvas.drawLine(const Offset(8, 22), const Offset(2, 22), p);
    canvas.drawLine(const Offset(142, 22), const Offset(148, 22), p);
    canvas.drawCircle(const Offset(118, 14), 3, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GlassesArtPainter old) => old.color != color;
}

/// A short message with an icon, tinted by [color] and [background].
class InfoBanner extends StatelessWidget {
  const InfoBanner({
    super.key,
    required this.icon,
    required this.message,
    this.color = VL.text,
    this.background = VL.background,
  });

  final IconData icon;
  final String message;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: bodyFont(size: 14, color: color))),
        ],
      ),
    );
  }
}

/// The steps the camera goes through before the live view appears.
class SetupSteps extends StatelessWidget {
  const SetupSteps({super.key, required this.current, required this.detail});

  /// Index of the step in progress.
  final int current;

  /// Extra text shown under the step in progress.
  final String detail;

  static const _steps = ['Turn on the glasses camera', 'Join the glasses Wi-Fi'];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < _steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: 24,
                  child: i < current
                      ? const Icon(Icons.check_circle, color: VL.accent)
                      : i == current
                          ? const Padding(
                              padding: EdgeInsets.all(3),
                              child: CircularProgressIndicator(strokeWidth: 2.5),
                            )
                          : const Icon(Icons.circle_outlined, color: VL.border),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _steps[i],
                        style: bodyFont(
                          weight: FontWeight.w600,
                          color: i > current ? VL.muted : VL.text,
                        ),
                      ),
                      if (i == current && detail.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(detail, style: bodyFont(size: 13, color: VL.muted)),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Shows text read by the camera next to its translation.
class TranslationCard extends StatelessWidget {
  const TranslationCard({
    super.key,
    required this.original,
    required this.translated,
    required this.onClose,
  });

  final String original;
  final String translated;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ConstrainedBox(
        // Long text scrolls inside the card so the live view stays visible.
        constraints: const BoxConstraints(maxHeight: 240),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                const Icon(Icons.translate, size: 16, color: VL.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'TRANSLATION',
                    style: bodyFont(
                      size: 12,
                      weight: FontWeight.w600,
                      color: VL.accent,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: onClose,
                  icon: const Icon(Icons.close, color: VL.muted),
                  tooltip: 'Close',
                ),
              ]),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(translated, style: displayFont(size: 24, height: 1.2)),
                      const SizedBox(height: 10),
                      Text(original, style: bodyFont(size: 14, color: VL.muted)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small dropdown that sits at the end of a settings row.
class CompactDropdown<T> extends StatelessWidget {
  const CompactDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final T value;
  final Map<T, String> items;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 40, maxWidth: 180),
      padding: const EdgeInsets.only(left: 12, right: 4),
      decoration: BoxDecoration(
        color: VL.background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          // Fills the room its row gives it (at most maxWidth), so long names
          // shorten with an ellipsis instead of overflowing.
          isExpanded: true,
          isDense: true,
          dropdownColor: VL.surface,
          borderRadius: BorderRadius.circular(14),
          menuMaxHeight: 420,
          iconEnabledColor: VL.muted,
          iconDisabledColor: VL.border,
          style: bodyFont(size: 14),
          items: [
            for (final e in items.entries)
              DropdownMenuItem(
                value: e.key,
                child: Text(e.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged == null ? null : (v) => v == null ? null : onChanged!(v),
        ),
      ),
    );
  }
}

/// Words the camera reads, shown like film subtitles: large white text on a
/// dark strip, with an optional translation line under it. Screen readers
/// announce each change.
class SubtitleView extends StatelessWidget {
  const SubtitleView({
    super.key,
    required this.text,
    this.translation,
    this.scale = 1,
    this.maxHeight = 240,
  });

  final String text;
  final String? translation;
  final double scale;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: translation == null ? text : '$text. Translation: $translation',
      excludeSemantics: true,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: const Color(0xD9000000),
          borderRadius: BorderRadius.circular(14),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text,
                textAlign: TextAlign.center,
                style: bodyFont(
                  size: 22 * scale,
                  weight: FontWeight.w600,
                  color: Colors.white,
                  height: 1.3,
                ),
              ),
              if (translation != null && translation!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  translation!,
                  textAlign: TextAlign.center,
                  style: bodyFont(
                    size: 18 * scale,
                    weight: FontWeight.w500,
                    color: VL.accent,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// At or below this, the glasses' battery is shown in red.
const lowBatteryPercent = 20;

/// A battery icon that shows how full [percent] is (or a plug while charging).
IconData batteryIcon(int? percent, {bool? charging}) {
  if (percent == null) return Icons.battery_unknown;
  if (charging == true) return Icons.battery_charging_full;
  if (percent <= 10) return Icons.battery_alert;
  if (percent >= 95) return Icons.battery_full;
  const bars = [
    Icons.battery_0_bar,
    Icons.battery_1_bar,
    Icons.battery_2_bar,
    Icons.battery_3_bar,
    Icons.battery_4_bar,
    Icons.battery_5_bar,
    Icons.battery_6_bar,
  ];
  return bars[(percent * 7 ~/ 100).clamp(0, 6)];
}

/// Red when low and not charging, the accent colour while charging.
Color batteryColor(int? percent, {bool? charging, Color normal = VL.text}) {
  if (charging == true) return VL.accent;
  if (percent != null && percent <= lowBatteryPercent) return VL.danger;
  return normal;
}

/// "87%" with a battery icon, in a dark pill for the top of the camera view.
/// [percent] null shows "—" (glasses not connected, or no battery reading).
class BatteryBadge extends StatelessWidget {
  const BatteryBadge({super.key, required this.percent, this.charging, this.onTap});

  final int? percent;
  final bool? charging;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final percent = this.percent;
    final color = percent == null
        ? Colors.white70
        : batteryColor(percent, charging: charging, normal: Colors.white);
    return Semantics(
      label: percent == null
          ? 'Glasses battery unknown'
          : 'Glasses battery $percent percent${charging == true ? ', charging' : ''}',
      button: onTap != null,
      child: ExcludeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: const Color(0x99000000),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(batteryIcon(percent, charging: charging), size: 18, color: color),
              const SizedBox(width: 4),
              Text(percent == null ? '—' : '$percent%',
                  style: bodyFont(size: 14, color: color, weight: FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );
  }
}
