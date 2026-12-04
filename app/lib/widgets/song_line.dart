import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart' show accentOf;
import 'package:modulo/widgets/motion.dart';

/// Draws how far along a song is, on [line]: faint all the way, and what
/// has played, [progress] of it, in [shades], deep where the song began
/// and pale at its head. The head is a point with a glow about it, by
/// [glow]: from 0, paused, to 1.
void paintSongLine(
  Canvas canvas,
  Path line,
  double progress, {
  required Shades shades,
  required double glow,
  double thickness = 2,
  Color track = const Color(0x33FFFFFF),
}) {
  Paint stroke() => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = thickness
    ..strokeCap = StrokeCap.round;
  canvas.drawPath(line, stroke()..color = track);
  if (progress <= 0) return;
  for (final measure in line.computeMetrics()) {
    final far = measure.length * progress.clamp(0.0, 1.0);
    final played = measure.extractPath(0, far);
    final bounds = played.getBounds();
    canvas.drawPath(
      played,
      stroke()
        ..shader =
            LinearGradient(
              colors: [shades.deep, shades.base, shades.bright],
              stops: const [0, 0.6, 1],
            ).createShader(
              Rect.fromLTRB(
                bounds.left,
                bounds.top - thickness,
                math.max(bounds.left + 1, bounds.right),
                bounds.bottom + thickness,
              ),
            ),
    );
    final head = measure.getTangentForOffset(far)?.position;
    if (head == null) continue;
    fillDot(
      canvas,
      head,
      thickness * 3,
      shades.bright.withValues(alpha: 0.24 * glow),
    );
    fillDot(
      canvas,
      head,
      thickness * 0.8,
      Color.lerp(shades.base, shades.glow, glow)!,
    );
  }
}

/// How far along the song is, as a thin straight line: see
/// [paintSongLine]. In the shades of the cover's color where it is by one.
class SongLine extends StatelessWidget {
  const SongLine({
    super.key,
    required this.progress,
    required this.playing,
    this.thickness = 2,
  });

  /// From 0 to 1.
  final double progress;

  /// Playing, rather than paused: its head glows.
  final bool playing;
  final double thickness;

  @override
  Widget build(BuildContext context) => SizedBox(
    // As wide as there is room for.
    width: double.infinity,
    height: thickness,
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: playing ? 1 : 0),
      duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
      builder: (context, glow, _) => CustomPaint(
        painter: _Straight(
          progress,
          Shades.of(accentOf(context)),
          glow: glow,
          thickness: thickness,
        ),
      ),
    ),
  );
}

class _Straight extends CustomPainter {
  const _Straight(
    this.progress,
    this.shades, {
    required this.glow,
    required this.thickness,
  });

  final double progress;
  final Shades shades;
  final double glow;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final half = thickness / 2;
    if (size.width <= thickness) return;
    paintSongLine(
      canvas,
      Path()
        ..moveTo(half, size.height / 2)
        ..lineTo(size.width - half, size.height / 2),
      progress,
      shades: shades,
      glow: glow,
      thickness: thickness,
    );
  }

  @override
  bool shouldRepaint(_Straight old) =>
      old.progress != progress ||
      old.shades != shades ||
      old.glow != glow ||
      old.thickness != thickness;
}
