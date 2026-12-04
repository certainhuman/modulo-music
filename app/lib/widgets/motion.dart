// What the app's small moving marks are drawn with: a clock that keeps
// time with the screen, and the arithmetic of easing.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';

/// A whole turn.
const tau = 2 * math.pi;

/// From [a] to [b], [t] of the way.
double mix(double a, double b, double t) => a + (b - a) * t;

/// [x], kept from 0 to 1.
double unit(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);

/// How far [x] is from [from] to [to], from 0 to 1.
double span(double x, double from, double to) => unit((x - from) / (to - from));

/// What is left of [x] over the whole number under it.
double frac(double x) => x - x.floorToDouble();

/// Slow away, quick through the middle, slow home.
double easeInOut(double x) {
  final t = unit(x);
  return t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3) / 2;
}

/// Quick away, slow home.
double easeOut(double x) => 1 - math.pow(1 - unit(x), 3).toDouble();

/// Slow away, quick home.
double easeIn(double x) => math.pow(unit(x), 3).toDouble();

/// Home a little past where it is going, and back.
double easeBack(double x) {
  final t = unit(x) - 1;
  return 1 + 2.70158 * t * t * t + 1.70158 * t * t;
}

/// A level that wanders as music does, from 0 to 1: at [t] seconds, for
/// the [k]th of several that should not move together.
double wander(double t, double k) => unit(
  0.5 +
      0.26 * math.sin(t * 2.3 + k * 1.7) +
      0.16 * math.sin(t * 3.9 + k * 2.9) +
      0.1 * math.sin(t * 6.1 + k * 4.3),
);

/// Seconds that pass while something moves, for a painter to draw by: it
/// keeps time with the screen's own frames, however many a second those
/// are, for as long as it is [running] and on a page that shows. Where
/// the system asks for as little movement as can be it stands at [rest].
class Ticking extends StatefulWidget {
  const Ticking({
    super.key,
    required this.builder,
    this.running = true,
    this.rest = 0,
    this.together = false,
  });

  /// Builds what moves. The seconds are for a painter to repaint by, and
  /// change at every frame: nothing should rebuild for them.
  final Widget Function(BuildContext context, ValueListenable<double> seconds)
  builder;

  /// Whether time passes. Stopped, it stays where it had got to.
  final bool running;

  /// The moment shown where nothing may move.
  final double rest;

  /// Whether it keeps the time of the frames themselves, the same for
  /// every clock that does, so that several things on screen move as one.
  final bool together;

  @override
  State<Ticking> createState() => _TickingState();
}

class _TickingState extends State<Ticking> with SingleTickerProviderStateMixin {
  late final _ticker = createTicker(_tick);
  late final _seconds = ValueNotifier<double>(widget.rest);
  Duration? _then;

  void _tick(Duration elapsed) {
    if (widget.together) {
      final frame = WidgetsBinding.instance.currentFrameTimeStamp;
      _seconds.value = frame.inMicroseconds / Duration.microsecondsPerSecond;
      return;
    }
    final step = elapsed - (_then ?? elapsed);
    _then = elapsed;
    _seconds.value += step.inMicroseconds / Duration.microsecondsPerSecond;
  }

  void _update() {
    final still = Motion.reduced(context);
    final moving = widget.running && !still;
    if (moving && !_ticker.isActive) {
      // A ticker counts from zero each time it starts.
      _then = null;
      _ticker.start();
    } else if (!moving && _ticker.isActive) {
      _ticker.stop();
    }
    if (still) _seconds.value = widget.rest;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(Ticking oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _seconds);
}

/// A stroke along part of a circle about [center], from [from] to [to]
/// radians, clockwise from three o'clock.
void strokeArc(
  Canvas canvas,
  Offset center,
  double radius,
  double from,
  double to,
  double width,
  Color color, {
  StrokeCap cap = StrokeCap.round,
}) {
  if (radius <= 0 || width <= 0) return;
  canvas.drawArc(
    Rect.fromCircle(center: center, radius: radius),
    math.min(from, to),
    (to - from).abs(),
    false,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = cap
      ..color = color,
  );
}

/// A straight stroke.
void strokeLine(
  Canvas canvas,
  Offset from,
  Offset to,
  double width,
  Color color, {
  StrokeCap cap = StrokeCap.round,
}) {
  if (width <= 0) return;
  canvas.drawLine(
    from,
    to,
    Paint()
      ..strokeWidth = width
      ..strokeCap = cap
      ..color = color,
  );
}

/// A filled circle; nothing, at no size.
void fillDot(Canvas canvas, Offset center, double radius, Color color) {
  if (radius <= 0) return;
  canvas.drawCircle(center, radius, Paint()..color = color);
}

/// The point [radius] from [center] at [angle] radians.
Offset around(Offset center, double radius, double angle) =>
    center + Offset(math.cos(angle), math.sin(angle)) * radius;
