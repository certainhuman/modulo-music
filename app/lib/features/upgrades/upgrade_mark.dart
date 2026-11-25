// How an upgrade is shown where a track's availability mark is: an icon for
// its step, in a ring that turns while it is at it and fills as a download
// arrives. Words only where there is room, and in what the mark says when
// pointed at or read aloud.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';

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

/// The mark for how an upgrade stands: an icon for its step, in a ring
/// that turns while it waits or searches and fills as its download
/// arrives. [message] is what it says when pointed at, and to a screen
/// reader.
class UpgradeMark extends StatefulWidget {
  const UpgradeMark({
    super.key,
    required this.status,
    required this.message,
    this.size = 22,
  });

  final UpgradeStatus status;
  final String message;

  /// How wide the ring is.
  final double size;

  @override
  State<UpgradeMark> createState() => _UpgradeMarkState();
}

class _UpgradeMarkState extends State<UpgradeMark>
    with SingleTickerProviderStateMixin {
  /// A turn of the slow ring; the quick one turns [_quick] times in it.
  static const _turn = Duration(milliseconds: 7200);
  static const _quick = 6;

  late final _motion = AnimationController(vsync: this, duration: _turn);

  UpgradeLook? get _look => upgradeLook(widget.status);

  void _keepMoving() {
    final moves = (_look?.moves ?? false) && !Motion.reduced(context);
    if (moves && !_motion.isAnimating) {
      _motion.repeat();
    } else if (!moves && _motion.isAnimating) {
      _motion.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keepMoving();
  }

  @override
  void didUpdateWidget(UpgradeMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    _keepMoving();
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = _look;
    if (look == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = theme.colorScheme.primary;
    final size = widget.size;
    final small = size * 0.6;
    final fraction = widget.status.stage?.transfer?.fraction;
    // Round all of the ring, faint on whatever row it is on.
    final track = colors.textMuted.withValues(alpha: 0.35);

    // Those that ended have no ring: an icon the size of the marks for
    // where a track's audio is.
    final Widget drawn = switch (look) {
      UpgradeLook.upgraded => Icon(Icons.auto_awesome, size: 18, color: accent),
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
      _ => AnimatedBuilder(
        animation: _motion,
        builder: (context, _) {
          final slow = _motion.value;
          final quick = (slow * _quick) % 1;
          // Breathing and bobbing, once a quick turn.
          final wave = math.sin(quick * 2 * math.pi);
          final (icon, iconColor) = switch (look) {
            UpgradeLook.inLine => (Icons.hourglass_empty, colors.textMuted),
            UpgradeLook.searching => (Icons.search, colors.textSecondary),
            UpgradeLook.queued => (Icons.arrow_downward, colors.textSecondary),
            UpgradeLook.downloading => (
              Icons.arrow_downward,
              theme.colorScheme.onSurface,
            ),
            UpgradeLook.stalled => (Icons.pause, colors.textMuted),
            _ => (Icons.graphic_eq, colors.textSecondary),
          };
          final ring = switch (look) {
            UpgradeLook.inLine || UpgradeLook.queued => _Ring(
              color: look == UpgradeLook.inLine
                  ? colors.textMuted.withValues(alpha: 0.6)
                  : colors.textMuted,
              dotted: true,
              turned: slow,
            ),
            UpgradeLook.downloading when fraction != null => _Ring(
              color: accent,
              track: track,
              sweep: fraction,
            ),
            UpgradeLook.stalled => _Ring(
              color: colors.textMuted,
              track: track,
              sweep: fraction ?? 0,
            ),
            // Searching, checking, or arriving with no telling how much.
            _ => _Ring(color: accent, track: track, sweep: 0.25, turned: quick),
          };
          Widget glyph = Icon(icon, size: small, color: iconColor);
          if (_motion.isAnimating) {
            glyph = switch (look) {
              UpgradeLook.downloading => Transform.translate(
                offset: Offset(0, wave * size * 0.06),
                child: glyph,
              ),
              UpgradeLook.searching || UpgradeLook.checking => Opacity(
                opacity: 0.7 + 0.3 * wave,
                child: glyph,
              ),
              _ => glyph,
            };
          }
          return CustomPaint(
            painter: ring,
            child: SizedBox.square(
              dimension: size,
              child: Center(child: glyph),
            ),
          );
        },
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

/// A ring round a step's icon: [sweep] of it drawn from the top, over a
/// [track] round all of it, and turned by [turned] of a turn; or, [dotted],
/// dots all round.
class _Ring extends CustomPainter {
  const _Ring({
    required this.color,
    this.track,
    this.sweep = 1,
    this.turned = 0,
    this.dotted = false,
  });

  final Color color;
  final Color? track;
  final double sweep;
  final double turned;
  final bool dotted;

  static const _stroke = 2.0;
  static const _dots = 10;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = (size.shortestSide - _stroke) / 2;
    final start = -math.pi / 2 + turned * 2 * math.pi;
    if (dotted) {
      final dot = Paint()..color = color;
      for (var i = 0; i < _dots; i++) {
        final angle = start + i * 2 * math.pi / _dots;
        canvas.drawCircle(
          centre + Offset(math.cos(angle), math.sin(angle)) * radius,
          _stroke / 2,
          dot,
        );
      }
      return;
    }
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke;
    if (track case final track?) {
      canvas.drawCircle(centre, radius, line..color = track);
    }
    if (sweep <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      start,
      sweep.clamp(0, 1) * 2 * math.pi,
      false,
      line
        ..color = color
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Ring old) =>
      old.color != color ||
      old.track != track ||
      old.sweep != sweep ||
      old.turned != turned ||
      old.dotted != dotted;
}

/// How far a download has got, in words, where a row has room: how fast it
/// comes, or else how much is there; [wide] says both. The ring of the mark
/// beside it fills as it arrives.
class UpgradeProgress extends StatelessWidget {
  const UpgradeProgress({super.key, required this.transfer, this.wide = false});

  final UpgradeTransfer transfer;
  final bool wide;

  /// How wide it is in a row.
  static const width = 72.0;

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
    );
    // Said by the mark beside it.
    return ExcludeSemantics(
      child: wide ? text : SizedBox(width: width, child: text),
    );
  }
}
