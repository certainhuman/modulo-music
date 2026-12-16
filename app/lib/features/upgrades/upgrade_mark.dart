// How an upgrade is shown where a track's availability mark is: a small
// picture of its own for each step, in the accent's shades. An hourglass
// while it waits its turn, a radar sweep while the sources are asked,
// arrows coming down a line once a copy is chosen, a glass that fills as
// the download arrives, a line reading across the sound while it is
// checked, and a star when better audio has arrived. Words only where
// there is room, and in what the mark says when pointed at or read aloud.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/motion.dart';

/// How an upgrade is drawn, by where it has got to.
enum UpgradeLook {
  /// Waiting for its turn to search.
  inLine,

  /// Asking the sources what they have.
  searching,

  /// A copy is chosen and has not started to arrive: waiting its turn, in
  /// someone's queue, or finding out what a torrent holds.
  queued,

  /// Arriving.
  downloading,

  /// Arriving no more, for now: nobody who has it can be reached.
  stalled,

  /// Reading what arrived and putting it in place.
  checking,

  /// Better audio arrived.
  upgraded,

  /// Nothing better this time.
  failed,

  /// Someone stopped it.
  stopped;

  /// Whether it moves, where things may.
  bool get moves => switch (this) {
    inLine || searching || queued || downloading || checking => true,
    stalled || upgraded || failed || stopped => false,
  };
}

/// How [status] is drawn, or `null` if nobody asked.
UpgradeLook? upgradeLook(UpgradeStatus status) {
  final state = status.state;
  if (state == null) return null;
  if (status.isBusy) {
    final stage = status.stage;
    return switch (stage?.step) {
      null when state == UpgradeState.queued => UpgradeLook.inLine,
      null => UpgradeLook.searching,
      UpgradeStep.waiting => UpgradeLook.inLine,
      UpgradeStep.searching => UpgradeLook.searching,
      UpgradeStep.found => UpgradeLook.queued,
      UpgradeStep.checking => UpgradeLook.checking,
      UpgradeStep.fetching => switch (stage!.transfer?.state) {
        TransferState.downloading => UpgradeLook.downloading,
        TransferState.stalled => UpgradeLook.stalled,
        _ => UpgradeLook.queued,
      },
    };
  }
  return switch (state) {
    UpgradeState.done => UpgradeLook.upgraded,
    UpgradeState.failed => UpgradeLook.failed,
    UpgradeState.stopped => UpgradeLook.stopped,
    UpgradeState.queued || UpgradeState.running => null,
  };
}

/// What a track's row shows of its upgrade in place of where its audio is:
/// while it waits or is under way, and for a while after better audio
/// arrived. One that failed or was stopped leaves the row as it was, as
/// the track plays as it did. [audio] is the track's best audio now.
Widget? rowUpgradeMark(
  UpgradeStatus status, {
  required DateTime now,
  String? audio,
}) {
  if (status.state case UpgradeState.failed || UpgradeState.stopped) {
    return null;
  }
  final words = upgradeWords(
    status,
    now: now,
    audio: audio,
    endedFor: endedShownOnRows,
  );
  if (words == null) return null;
  return UpgradeMark(status: status, message: words.text);
}

/// How far an upgrade's download has got, for a row with room for it, or
/// `null` while nothing is arriving.
Widget? rowUpgradeProgress(UpgradeStatus status) {
  final transfer = status.isBusy ? status.stage?.transfer : null;
  if (transfer == null || transfer.state != TransferState.downloading) {
    return null;
  }
  if (transfer.fraction == null) return null;
  return UpgradeProgress(transfer: transfer);
}

/// The mark for how an upgrade stands: a small picture for its step, which
/// moves while the step is under way and stands still where as little as
/// can be is to move. [message] is what it says when pointed at, and to a
/// screen reader.
class UpgradeMark extends StatefulWidget {
  const UpgradeMark({
    super.key,
    required this.status,
    required this.message,
    this.size = 22,
  });

  final UpgradeStatus status;
  final String message;

  /// How wide the picture is.
  final double size;

  @override
  State<UpgradeMark> createState() => _UpgradeMarkState();
}

class _UpgradeMarkState extends State<UpgradeMark>
    with SingleTickerProviderStateMixin {
  /// The star turning into place, once, when better audio arrives while
  /// the mark is there to see it: one already arrived stands as it ends.
  late final _arrival = AnimationController(
    vsync: this,
    duration: _Star.takes,
    value: 1,
  );

  UpgradeLook? get _look => upgradeLook(widget.status);

  @override
  void didUpdateWidget(UpgradeMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_look == UpgradeLook.upgraded &&
        upgradeLook(oldWidget.status) != UpgradeLook.upgraded &&
        !Motion.reduced(context)) {
      _arrival.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _arrival.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = _look;
    if (look == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final shades = Shades.of(theme.colorScheme.primary);
    final size = widget.size;

    final Widget drawn = switch (look) {
      // Those that ended with nothing better have no picture: an icon the
      // size of the marks for where a track's audio is.
      UpgradeLook.failed => Icon(
        Icons.close,
        size: 18,
        color: colors.textMuted,
      ),
      UpgradeLook.stopped => Icon(
        Icons.remove_circle_outline,
        size: 18,
        color: colors.textMuted,
      ),
      UpgradeLook.upgraded => CustomPaint(
        size: Size.square(size),
        painter: _Star(_arrival, shades),
      ),
      _ => Ticking(
        running: look.moves,
        rest: _Scene.still,
        builder: (context, seconds) => CustomPaint(
          size: Size.square(size),
          painter: _Scene(
            seconds,
            look: look,
            fraction: widget.status.stage?.transfer?.fraction,
            shades: shades,
            text: theme.colorScheme.onSurface,
            soft: colors.textSecondary,
            muted: colors.textMuted,
            calm: Motion.reduced(context),
          ),
        ),
      ),
    };

    // The tooltip is what a screen reader says of it, too, as it is of the
    // mark it stands in for.
    return Tooltip(
      message: widget.message,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: Center(child: drawn),
        ),
      ),
    );
  }
}

/// The picture for a step that is under way, or stalled.
class _Scene extends CustomPainter {
  _Scene(
    this.seconds, {
    required this.look,
    required this.fraction,
    required this.shades,
    required this.text,
    required this.soft,
    required this.muted,
    required this.calm,
  }) : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final UpgradeLook look;

  /// How much of a download has arrived, where that is known.
  final double? fraction;
  final Shades shades;
  final Color text;
  final Color soft;
  final Color muted;

  /// Without what only moves: the swell on what fills.
  final bool calm;

  /// A moment at which each picture reads as what it is, for where they
  /// stand still.
  static const still = 1.2;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final t = seconds.value;
    switch (look) {
      case UpgradeLook.inLine:
        _hourglass(canvas, s, t);
      case UpgradeLook.searching:
        _radar(canvas, s, t);
      case UpgradeLook.queued:
        _arrows(canvas, s, t);
      case UpgradeLook.downloading:
        // With no telling how much, they simply come faster.
        if (fraction case final fraction?) {
          _glass(canvas, s, t, fraction.clamp(0.0, 1.0));
        } else {
          _arrows(canvas, s, t * 2);
        }
      case UpgradeLook.stalled:
        _stalled(canvas, s, (fraction ?? 0).clamp(0.0, 1.0));
      case UpgradeLook.checking:
        _reading(canvas, s, t);
      case UpgradeLook.upgraded || UpgradeLook.failed || UpgradeLook.stopped:
        break;
    }
  }

  Path _shape(double s, List<(double, double)> points) {
    final path = Path()..moveTo(s * points.first.$1, s * points.first.$2);
    for (final (x, y) in points.skip(1)) {
      path.lineTo(s * x, s * y);
    }
    return path..close();
  }

  /// Sand running down, and the glass turning over.
  void _hourglass(Canvas canvas, double s, double t) {
    final c = s / 2;
    final u = frac(t / 3.6) * 3.6;
    final run = span(u, 0, 2.8);
    final over = easeInOut(span(u, 2.9, 3.6));
    canvas
      ..save()
      ..translate(c, c)
      ..rotate(math.pi * over)
      ..translate(-c, -c);
    // What is left above, the heap below, and the thread between them.
    final left = math.sqrt(1 - run);
    final top = 0.47 - 0.3 * left;
    final heap = 0.53 + 0.3 * left;
    if (run < 1) {
      canvas.drawPath(
        _shape(s, [
          (0.5 - 0.2 * left, top),
          (0.5 + 0.2 * left, top),
          (0.5, 0.47),
        ]),
        Paint()..color = shades.dim,
      );
    }
    if (run > 0) {
      canvas.drawPath(
        _shape(s, [
          (0.3, 0.83),
          (0.7, 0.83),
          (0.5 + 0.2 * left, heap),
          (0.5 - 0.2 * left, heap),
        ]),
        Paint()..color = Color.lerp(shades.base, shades.dim, over)!,
      );
    }
    if (run > 0 && run < 1) {
      strokeLine(
        canvas,
        Offset(c, s * 0.47),
        Offset(c, s * heap),
        s * 0.045,
        shades.bright,
      );
    }
    canvas
      ..drawPath(
        _shape(s, [
          (0.24, 0.12),
          (0.76, 0.12),
          (0.55, 0.5),
          (0.76, 0.88),
          (0.24, 0.88),
          (0.45, 0.5),
        ]),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.07
          ..strokeJoin = StrokeJoin.round
          ..color = muted,
      )
      ..restore();
  }

  /// A sweep going round, and blips that light as it passes them.
  void _radar(Canvas canvas, double s, double t) {
    final c = Offset(s / 2, s / 2);
    final angle = tau * t / 1.8;
    final within = Rect.fromCircle(center: c, radius: s * 0.42);
    canvas.drawCircle(
      c,
      s * 0.42,
      Paint()
        ..shader = SweepGradient(
          colors: [
            shades.base.withValues(alpha: 0),
            shades.deep.withValues(alpha: 0),
            shades.base.withValues(alpha: 0.6),
          ],
          stops: const [0, 0.55, 1],
          transform: GradientRotation(angle % tau),
        ).createShader(within),
    );
    strokeArc(canvas, c, s * 0.44, 0, tau, s * 0.055, shades.dim);
    strokeLine(canvas, c, around(c, s * 0.41, angle), s * 0.055, shades.glow);
    for (final (at, far) in const [(0.7, 0.26), (3.4, 0.17), (5.1, 0.3)]) {
      final since = ((angle - at) % tau) / tau;
      fillDot(
        canvas,
        around(c, s * far, at),
        s * 0.055,
        shades.glow.withValues(alpha: math.exp(-4.5 * since)),
      );
    }
  }

  /// Arrows coming down a line, one after another.
  void _arrows(Canvas canvas, double s, double t) {
    final c = s / 2;
    for (var k = 0; k < 3; k++) {
      final down = frac(t / 1.6 + k / 3);
      final y = s * mix(0.1, 0.9, down);
      final seen = math.sin(math.pi * down);
      canvas.drawPath(
        Path()
          ..moveTo(c - s * 0.25, y - s * 0.1)
          ..lineTo(c, y + s * 0.1)
          ..lineTo(c + s * 0.25, y - s * 0.1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.11
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = shades.at(0.1 + 0.9 * seen).withValues(alpha: seen),
      );
    }
  }

  void _arrow(Canvas canvas, double s, Color color) {
    final c = s / 2;
    final k = s * 0.5;
    canvas.drawPath(
      Path()
        ..moveTo(c, c - 0.38 * k)
        ..lineTo(c, c + 0.34 * k)
        ..moveTo(c - 0.27 * k, c + 0.07 * k)
        ..lineTo(c, c + 0.34 * k)
        ..lineTo(c + 0.27 * k, c + 0.07 * k),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.14 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
  }

  /// The top of what fills a glass [full], as far as the glass's foot:
  /// level, or with a swell of [height] running along it.
  Path _surface(
    double s,
    double full,
    double phase,
    double waves,
    double height,
  ) {
    final level = s / 2 + s * 0.45 - 2 * s * 0.45 * full;
    final path = Path()..moveTo(0, s);
    for (var i = 0; i <= 20; i++) {
      path.lineTo(
        s * i / 20,
        level + height * math.sin(tau * waves * i / 20 + phase),
      );
    }
    return path
      ..lineTo(s, s)
      ..close();
  }

  /// A glass that fills, with an arrow that is pale above the surface and
  /// ink below it.
  void _glass(Canvas canvas, double s, double t, double full) {
    final c = Offset(s / 2, s / 2);
    final r = s * 0.45;
    final swell = calm ? 0.0 : s * (0.01 + 0.04 * math.sin(math.pi * full));
    final front = _surface(s, full, t * 3.1 + 1, 1.4, swell);
    canvas
      ..save()
      ..clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)))
      ..drawRect(Rect.fromLTWH(0, 0, s, s), Paint()..color = shades.well);
    if (full > 0) {
      canvas
        ..drawPath(
          _surface(s, full, -t * 2.3, 1.1, swell * 1.3),
          Paint()..color = shades.dim,
        )
        ..drawPath(
          front,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [shades.bright, shades.base],
            ).createShader(Rect.fromLTRB(0, c.dy + r - 2 * r * full, s, s)),
        );
    }
    _arrow(canvas, s, text);
    if (full > 0) {
      canvas
        ..save()
        ..clipPath(front);
      _arrow(canvas, s, shades.ink);
      canvas.restore();
    }
    canvas.restore();
    strokeArc(canvas, c, r, 0, tau, s * 0.05, shades.dim);
  }

  /// The glass where it stopped, gray and level, and the pause sign.
  void _stalled(Canvas canvas, double s, double full) {
    final c = Offset(s / 2, s / 2);
    final r = s * 0.45;
    canvas
      ..save()
      ..clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)))
      ..drawRect(
        Rect.fromLTWH(0, 0, s, s),
        Paint()..color = const Color(0xFF1E1E1E),
      );
    if (full > 0) {
      canvas.drawPath(
        _surface(s, full, 0, 1, 0),
        Paint()..color = const Color(0xFF4E4E4E),
      );
    }
    canvas.restore();
    strokeArc(canvas, c, r, 0, tau, s * 0.05, muted.withValues(alpha: 0.7));
    final k = s * 0.5;
    for (final left in [c.dx - 0.27 * k, c.dx + 0.09 * k]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, c.dy - 0.32 * k, 0.18 * k, 0.64 * k),
          Radius.circular(0.05 * k),
        ),
        Paint()..color = soft,
      );
    }
  }

  /// A line reading across the sound, which lights under it.
  void _reading(Canvas canvas, double s, double t) {
    final c = s / 2;
    final x = s * mix(0.08, 0.92, 0.5 - 0.5 * math.cos(tau * t / 1.9));
    const heights = [0.34, 0.62, 0.46, 0.76, 0.4];
    for (var i = 0; i < heights.length; i++) {
      final at = s * (0.14 + 0.18 * i);
      final near = math.exp(-math.pow((at - x) / (s * 0.17), 2));
      final tall = s * heights[i] * (0.8 + 0.3 * near);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(at - s * 0.055, c - tall / 2, s * 0.11, tall),
          Radius.circular(s * 0.05),
        ),
        Paint()..color = shades.at(0.12 + 0.88 * near),
      );
    }
    strokeLine(
      canvas,
      Offset(x, s * 0.05),
      Offset(x, s * 0.95),
      s * 0.045,
      shades.glow.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(_Scene old) =>
      old.seconds != seconds ||
      old.look != look ||
      old.fraction != fraction ||
      old.shades != shades ||
      old.text != text ||
      old.soft != soft ||
      old.muted != muted ||
      old.calm != calm;
}

/// Better audio arrived: a star turns into place, a light crosses it, and
/// two small ones come out beside it. At the end of [arrival] it is as it
/// stays.
class _Star extends CustomPainter {
  _Star(this.arrival, this.shades) : super(repaint: arrival);

  final Animation<double> arrival;
  final Shades shades;

  /// How long it takes to arrive.
  static const takes = Duration(milliseconds: 1300);

  Path _points(Offset at, double r) {
    final b = r * 0.16;
    return Path()
      ..moveTo(at.dx, at.dy - r)
      ..quadraticBezierTo(at.dx + b, at.dy - b, at.dx + r, at.dy)
      ..quadraticBezierTo(at.dx + b, at.dy + b, at.dx, at.dy + r)
      ..quadraticBezierTo(at.dx - b, at.dy + b, at.dx - r, at.dy)
      ..quadraticBezierTo(at.dx - b, at.dy - b, at.dx, at.dy - r)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = s / 2;
    // Seconds since it began to arrive.
    final u = arrival.value * takes.inMilliseconds / 1000;
    final r = s * 0.43 * easeBack(span(u, 0, 0.5));
    if (r > 0) {
      canvas
        ..save()
        ..translate(c, c)
        ..rotate(-0.9 * (1 - easeOut(span(u, 0, 0.6))));
      final star = _points(Offset.zero, r);
      canvas.drawPath(star, Paint()..color = shades.base);
      final across = span(u, 0.45, 1.2);
      if (across > 0 && across < 1) {
        final x = s * mix(-0.7, 0.7, across);
        canvas
          ..clipPath(star)
          ..drawRect(
            Rect.fromLTWH(-c, -c, s, s),
            Paint()
              ..shader = LinearGradient(
                colors: [
                  shades.glow.withValues(alpha: 0),
                  shades.glow.withValues(alpha: 0.95),
                  shades.glow.withValues(alpha: 0),
                ],
              ).createShader(Rect.fromLTRB(x - s * 0.22, -c, x + s * 0.22, c)),
          );
      }
      canvas.restore();
    }
    final first = s * 0.12 * easeBack(span(u, 0.5, 0.9));
    if (first > 0) {
      canvas.drawPath(
        _points(Offset(c + s * 0.31, c - s * 0.3), first),
        Paint()..color = shades.glow,
      );
    }
    final second = s * 0.09 * easeBack(span(u, 0.65, 1.05));
    if (second > 0) {
      canvas.drawPath(
        _points(Offset(c - s * 0.32, c + s * 0.27), second),
        Paint()..color = shades.bright,
      );
    }
  }

  @override
  bool shouldRepaint(_Star old) =>
      old.arrival != arrival || old.shades != shades;
}

/// How far a download has got, in words, where a row has room: how fast it
/// comes, or else how much is there; [wide] says both. The glass of the
/// mark beside it fills as it arrives. In a row it stands against the mark,
/// as the format it stands in for does, clear of a count before it.
class UpgradeProgress extends StatelessWidget {
  const UpgradeProgress({super.key, required this.transfer, this.wide = false});

  final UpgradeTransfer transfer;
  final bool wide;

  /// How wide it is in a row: the room a row keeps for what it says of its
  /// audio, less the gap before the mark.
  static const width = 64.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final fraction = transfer.fraction;
    final rate = transfer.bytesPerSecond;
    final words = [
      if (fraction != null && (wide || rate == null)) percent(fraction),
      if (rate != null) speed(rate),
    ].join(' · ');
    final text = Text(
      words,
      style: theme.textTheme.labelSmall?.copyWith(
        color: colors.textSecondary,
        fontFeatures: tabularFigures,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: wide ? null : TextAlign.end,
    );
    // Said by the mark beside it.
    return ExcludeSemantics(
      child: wide ? text : SizedBox(width: width, child: text),
    );
  }
}
