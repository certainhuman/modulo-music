import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/motion.dart';
import 'package:modulo/widgets/play_button.dart' show ArtColorsScope;

/// The color what moves is drawn in the shades of: the cover's, on a page
/// or in a player that is about one, and otherwise the app's.
Color accentOf(BuildContext context) =>
    ArtColorsScope.of(context)?.accent ?? Theme.of(context).colorScheme.primary;

/// A small spinner, for something under way beside a label or in a row:
/// six dots that open into a ring and close to a bright core, turning a
/// petal on each breath. Where how far along is known, a glass that fills.
/// With motion reduced the ring stands open, and the glass is level.
class SmallSpinner extends StatelessWidget {
  const SmallSpinner({super.key, this.size = 20, this.value, this.label});

  final double size;

  /// How far along, when that is known.
  final double? value;

  /// What is under way, for screen readers.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final shades = Shades.of(accentOf(context));
    final value = this.value;
    final still = Motion.reduced(context);
    return Semantics(
      label: label,
      value: value == null ? null : '${(value * 100).round()}%',
      child: SizedBox.square(
        dimension: size,
        child: Ticking(
          rest: _Bloom.open,
          builder: (context, seconds) => value == null
              ? CustomPaint(painter: _Bloom(seconds, shades))
              : TweenAnimationBuilder<double>(
                  tween: Tween(end: value.clamp(0.0, 1.0)),
                  duration: still ? Duration.zero : Motion.tint,
                  builder: (context, full, _) => CustomPaint(
                    painter: _Fill(seconds, shades, full: full, calm: still),
                  ),
                ),
        ),
      ),
    );
  }
}

class _Bloom extends CustomPainter {
  _Bloom(this.seconds, this.shades) : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Shades shades;

  /// A moment at which the ring stands open.
  static const open = 0.85;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final breaths = seconds.value / 1.7;
    final opened = easeInOut(0.5 - 0.5 * math.cos(tau * breaths));
    final turned =
        (breaths.floorToDouble() + easeInOut(frac(breaths))) * tau / 6;
    for (var k = 0; k < 6; k++) {
      final small = k.isOdd;
      fillDot(
        canvas,
        around(c, s * mix(0.09, 0.39, opened), turned + tau * k / 6 - tau / 4),
        s * mix(0.085, small ? 0.055 : 0.085, opened),
        shades
            .at(small ? mix(0.35, 0.15, opened) : mix(0.6, 0.95, opened))
            .withValues(alpha: mix(0.8, 1, opened)),
      );
    }
    fillDot(canvas, c, s * 0.1 * (1 - opened), shades.glow);
  }

  @override
  bool shouldRepaint(_Bloom old) =>
      old.seconds != seconds || old.shades != shades;
}

class _Fill extends CustomPainter {
  _Fill(this.seconds, this.shades, {required this.full, required this.calm})
    : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Shades shades;

  /// How full, from 0 to 1.
  final double full;

  /// Level, without a swell.
  final bool calm;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final r = s * 0.44;
    final t = seconds.value;
    final done = full >= 0.999;
    canvas
      ..save()
      ..clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)))
      ..drawRect(Offset.zero & size, Paint()..color = shades.well);
    final level = c.dy + r - 2 * r * full;
    // Calmer as it empties and as it tops up.
    final swell = calm ? 0.0 : s * (0.012 + 0.05 * math.sin(math.pi * full));
    Path water(double phase, double waves, double height) {
      final path = Path()..moveTo(0, s);
      for (var i = 0; i <= 24; i++) {
        path.lineTo(
          s * i / 24,
          level + height * math.sin(tau * waves * i / 24 + phase),
        );
      }
      return path
        ..lineTo(s, s)
        ..close();
    }

    if (full > 0) {
      canvas
        ..drawPath(
          water(-t * 2.3, 1.1, swell * 1.3),
          Paint()..color = shades.dim,
        )
        ..drawPath(
          water(t * 3.1 + 1, 1.45, swell),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                shades.bright,
                shades.base,
                Color.lerp(shades.base, shades.dim, 0.5)!,
              ],
            ).createShader(Rect.fromLTRB(0, level - swell, s, s)),
        );
    }
    canvas.restore();
    strokeArc(
      canvas,
      c,
      r,
      0,
      tau,
      s * 0.05,
      done ? shades.bright : shades.dim,
    );
    if (done) {
      final k = s * 0.6;
      canvas.drawPath(
        Path()
          ..moveTo(c.dx - 0.26 * k, c.dy + 0.02 * k)
          ..lineTo(c.dx - 0.07 * k, c.dy + 0.2 * k)
          ..lineTo(c.dx + 0.28 * k, c.dy - 0.18 * k),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.12
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = shades.ink,
      );
    }
  }

  @override
  bool shouldRepaint(_Fill old) =>
      old.seconds != seconds ||
      old.shades != shades ||
      old.full != full ||
      old.calm != calm;
}

/// The app's own sign, moving, for when it is all there is to look at:
/// connecting, before there is anything to sign in to. The two dots of the
/// % change places round the slash, which ducks to let them by. With
/// motion reduced it is the sign, still.
class ConnectingMark extends StatelessWidget {
  const ConnectingMark({super.key, this.size = 28, this.label});

  final double size;

  /// What is waited for, for screen readers.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final shades = Shades.of(Theme.of(context).colorScheme.primary);
    return Semantics(
      label: label,
      child: SizedBox.square(
        dimension: size,
        child: Ticking(
          builder: (context, seconds) => CustomPaint(
            painter: _Swap(
              seconds,
              shades,
              Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _Swap extends CustomPainter {
  _Swap(this.seconds, this.shades, this.slash) : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Shades shades;
  final Color slash;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final beats = seconds.value / 1.25;
    final across = easeInOut(span(frac(beats), 0, 0.62));
    // Half a turn each time, the long way round.
    final turned = math.pi * (beats.floorToDouble() + across);
    final swing = math.sin(math.pi * across);
    // The slash, as the app's icon has it, shorter along its own length
    // while the dots pass its ends.
    const lean = 0.4124;
    canvas
      ..save()
      ..translate(c.dx, c.dy)
      ..rotate(lean)
      ..scale(1, 1 - 0.42 * swing)
      ..rotate(-lean)
      ..drawPath(
        Path()
          ..moveTo(0.085 * s, -0.4 * s)
          ..lineTo(0.265 * s, -0.4 * s)
          ..lineTo(-0.085 * s, 0.4 * s)
          ..lineTo(-0.265 * s, 0.4 * s)
          ..close(),
        Paint()..color = slash,
      )
      ..restore();
    for (var i = 0; i < 2; i++) {
      final head = turned + math.pi * i - 2.352;
      final color = i == 0 ? shades.glow : shades.base;
      final width = s * 0.24;
      // A tail while it moves, thinning and fading behind it.
      const pieces = 18;
      final long = 1.5 * swing;
      for (var k = 0; k < pieces; k++) {
        final along = (k + 1) / pieces;
        strokeArc(
          canvas,
          c,
          s * 0.394,
          head - long * (1 - k / pieces),
          head - long * (1 - along) + 0.012,
          width * mix(0.2, 1, along),
          color.withValues(alpha: math.pow(along, 1.6).toDouble()),
          cap: StrokeCap.butt,
        );
      }
      fillDot(canvas, around(c, s * 0.394, head), width / 2, color);
    }
  }

  @override
  bool shouldRepaint(_Swap old) =>
      old.seconds != seconds || old.shades != shades || old.slash != slash;
}

/// What a [WaitingMark] waits for.
enum WaitsFor {
  /// A device, or the server, to answer.
  answer,

  /// Music on its way from one device to another.
  move,
}

/// That something is waited for. An answer: three arcs lighting outward in
/// turn, like a call going out. Music on the move: a spark that arcs from
/// one device to the other, which lights as it lands. Where as little as
/// can be is to move, an hourglass, still.
class WaitingMark extends StatelessWidget {
  const WaitingMark({
    super.key,
    required this.color,
    this.waitsFor = WaitsFor.answer,
    this.toHere = false,
    this.label,
    this.size = 16,
  });

  /// It is drawn in shades of this.
  final Color color;
  final WaitsFor waitsFor;

  /// For music on the move: whether it comes to this device, and so the
  /// other way across.
  final bool toHere;
  final double size;

  /// What is waited for, where nothing beside it says.
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context)) {
      return Icon(
        Icons.hourglass_top,
        size: size,
        color: color,
        semanticLabel: label,
      );
    }
    final shades = Shades.of(color);
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: Ticking(
            builder: (context, seconds) => CustomPaint(
              painter: switch (waitsFor) {
                WaitsFor.answer => _Signal(seconds, shades),
                WaitsFor.move => _Handoff(seconds, shades, toHere: toHere),
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Signal extends CustomPainter {
  _Signal(this.seconds, this.shades) : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Shades shades;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final from = Offset(s * 0.15, s * 0.85);
    final out = frac(seconds.value / 1.6);
    fillDot(canvas, from, s * 0.1, shades.glow);
    for (var k = 0; k < 3; k++) {
      final lit = math.exp(-math.pow(out * 4.4 - k - 0.7, 2) / 0.55);
      strokeArc(
        canvas,
        from,
        s * (0.31 + 0.22 * k),
        -tau / 4,
        0,
        s * 0.11,
        shades.at(0.12 + 0.88 * lit).withValues(alpha: 0.4 + 0.6 * lit),
      );
    }
  }

  @override
  bool shouldRepaint(_Signal old) =>
      old.seconds != seconds || old.shades != shades;
}

class _Handoff extends CustomPainter {
  _Handoff(this.seconds, this.shades, {required this.toHere})
    : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Shades shades;
  final bool toHere;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final middle = s / 2;
    final u = frac(seconds.value / 1.5);
    final gone = easeInOut(span(u, 0.04, 0.6));
    final left = s * 0.17;
    final right = s * 0.83;
    final r = s * 0.13;
    final landed = span(u, 0.56, 0.62) * math.exp(-5 * math.max(0, u - 0.6));
    final after = span(u, 0.6, 1);
    canvas.save();
    if (toHere) {
      canvas
        ..translate(s, 0)
        ..scale(-1, 1);
    }
    final far = Offset(right, middle);
    if (after > 0) {
      strokeArc(
        canvas,
        far,
        r * (1 + 1.25 * easeOut(after)),
        0,
        tau,
        s * 0.05 * (1 - after),
        shades.bright.withValues(alpha: 1 - after),
      );
    }
    fillDot(canvas, Offset(left, middle), r, shades.dim);
    fillDot(
      canvas,
      far,
      r * (1 + 0.25 * landed),
      Color.lerp(shades.dim, shades.glow, landed)!,
    );
    if (u < 0.61 && gone > 0) {
      // Longer in flight, round where it leaves and where it lands.
      final reach = math.sin(math.pi * gone);
      final stretch = 1 + 1.1 * reach;
      canvas
        ..save()
        ..translate(mix(left, right, gone), middle - s * 0.24 * reach)
        ..rotate(
          math.atan2(
            -s * 0.24 * math.pi * math.cos(math.pi * gone),
            right - left,
          ),
        )
        ..scale(stretch, 1 / math.sqrt(stretch));
      fillDot(canvas, Offset.zero, s * 0.085, shades.glow);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Handoff old) =>
      old.seconds != seconds || old.shades != shades || old.toHere != toHere;
}

/// What a row is dragged by, where rows can be put in another order.
class DragHandle extends StatelessWidget {
  const DragHandle({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) => ReorderableDragStartListener(
    index: index,
    child: const Tooltip(
      message: 'Drag to reorder',
      child: Padding(
        padding: EdgeInsets.all(8),
        child: Icon(Icons.drag_handle),
      ),
    ),
  );
}

/// What marks whatever is playing, wherever it shows: ten rays about a
/// middle, each at its own level, as the sound has them. Paused, they draw
/// in to a ring of points and the middle dims. With motion reduced, the
/// rays stand still while it plays.
class PlayingMark extends StatefulWidget {
  const PlayingMark({
    super.key,
    required this.playing,
    this.size = 16,
    this.color,
  });

  /// Playing, rather than paused.
  final bool playing;
  final double size;

  /// It is drawn in shades of this: of the theme's accent unless given.
  final Color? color;

  @override
  State<PlayingMark> createState() => _PlayingMarkState();
}

class _PlayingMarkState extends State<PlayingMark>
    with SingleTickerProviderStateMixin {
  late final _ticker = createTicker(_tick);
  late final _music = _Music(widget.playing ? 1 : 0);

  /// How much it plays, from 0 (paused, at rest) to 1, moving evenly;
  /// drawn eased.
  late double _level = widget.playing ? 1 : 0;
  Duration? _then;

  /// How long the rays take to draw in, or to come out again.
  static const _settle = Duration(milliseconds: 400);

  void _tick(Duration elapsed) {
    final step =
        (elapsed - (_then ?? elapsed)).inMicroseconds /
        Duration.microsecondsPerSecond;
    _then = elapsed;
    final target = widget.playing ? 1.0 : 0.0;
    if (_level != target) {
      final by = step * Duration.microsecondsPerSecond / _settle.inMicroseconds;
      _level = target > _level
          ? math.min(target, _level + by)
          : math.max(target, _level - by);
    }
    final playing = easeInOut(_level);
    // The music's own time, which stops while it is paused.
    _music.show(_music.played + step * playing, playing);
    if (!widget.playing && _level == 0) _ticker.stop();
  }

  void _update() {
    if (Motion.reduced(context)) {
      if (_ticker.isActive) _ticker.stop();
      _level = widget.playing ? 1 : 0;
      _music.show(_Burst.still, _level);
      return;
    }
    final resting = !widget.playing && _level == 0;
    if (!resting && !_ticker.isActive) {
      // A ticker counts from zero each time it starts.
      _then = null;
      _ticker.start();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(PlayingMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _music.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    return Semantics(
      label: widget.playing ? 'Playing' : 'Paused',
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(painter: _Burst(_music, Shades.of(color))),
      ),
    );
  }
}

/// What the playing mark shows: how long the music has played, by which
/// its rays move, and how much it is playing, from 0 to 1.
class _Music extends ChangeNotifier {
  _Music(this.playing);

  double played = 0;
  double playing;

  void show(double played, double playing) {
    if (played == this.played && playing == this.playing) return;
    this.played = played;
    this.playing = playing;
    notifyListeners();
  }
}

class _Burst extends CustomPainter {
  _Burst(this.music, this.shades) : super(repaint: music);

  final _Music music;
  final Shades shades;

  /// A moment at which the rays look like music, for where they stand
  /// still.
  static const still = 1.3;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final t = music.played;
    final playing = music.playing;
    for (var k = 0; k < 10; k++) {
      final level = wander(t * 2.3, k * 2.3) * playing;
      final angle = tau * k / 10 - tau / 4 + t * 0.35;
      strokeLine(
        canvas,
        around(c, s * 0.22, angle),
        around(c, s * (0.225 + 0.25 * level), angle),
        s * 0.085,
        shades.at(0.15 + 0.85 * level),
      );
    }
    fillDot(
      canvas,
      c,
      s * (0.085 + 0.02 * math.sin(t * 5.8) * playing),
      Color.lerp(shades.dim, shades.bright, playing)!,
    );
  }

  @override
  bool shouldRepaint(_Burst old) => old.music != music || old.shades != shades;
}

/// Whether the app is laid out for a phone: narrow, on a touch platform.
/// Rows and covers carry less there. Holding a finger on one opens its menu,
/// as it does everywhere on a phone, so it has no button for that; a
/// narrow window on a desktop keeps them, for a mouse and a keyboard.
bool isPhone(BuildContext context) =>
    MediaQuery.sizeOf(context).width < desktopBreakpoint &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };

/// The middle of [context]'s widget, on screen: where a menu opened by a
/// long press goes.
Offset centerOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(box.size.center(Offset.zero));
}
