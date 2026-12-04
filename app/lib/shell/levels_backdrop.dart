import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/play_button.dart';

/// Soft bars along the foot of the mini player's card that rise and fall
/// with the music: bass on the left, treble on the right, in a deeper shade
/// of the card's color, so the card's light text over them reads better,
/// if anything, than it does without them.
///
/// They move only while music plays and its levels are known, and not at
/// all where the system asks for less motion, or when turned off in
/// settings. Paused, they settle and stop.
///
/// Behind a wide window's player in its theater they are the same bars
/// larger, [bar] wide and [space] apart, in a [color] of its own.
class LevelsBackdrop extends ConsumerWidget {
  const LevelsBackdrop({
    super.key,
    this.color,
    this.bar = barWidth,
    this.space = gap,
    this.reach = tallest,
  });

  /// The bars' color, where it is not a deeper shade of the card's.
  final Color? color;

  /// How wide a bar is, how far apart they are, and how much of the height
  /// the loudest takes up.
  final double bar;
  final double space;
  final double reach;

  /// How much darker the bars are than the card, in tone: from 0 for black
  /// to 100 for white.
  ///
  /// Darker, not lighter: the card's text is light, and the tone of a card
  /// is chosen to leave the artist's name only just as readable as it must
  /// be. Bars in the cover's light accent would take that away even when
  /// too faint to be seen.
  static const depth = 12.0;

  /// The bars' color on a card of [card]: the same hue, deeper.
  static Color colorOn(Color card) {
    final hct = Hct.fromInt(card.toARGB32());
    return Color(
      Hct.from(hct.hue, hct.chroma, math.max(0, hct.tone - depth)).toInt(),
    );
  }

  /// How much of the card's height the loudest bar takes up.
  static const tallest = 0.7;

  static const barWidth = 4.0;
  static const gap = 3.0;

  /// How long the bars take to settle once the music pauses.
  static const settle = Duration(milliseconds: 400);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(visualizerProvider) || Motion.reduced(context)) {
      return const SizedBox.shrink();
    }
    final key = ref.watch(currentLevelsKeyProvider);
    final levels = key == null ? null : ref.watch(levelsProvider(key)).value;
    return RepaintBoundary(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _Bars(
            levels: levels,
            playing: ref.watch(
              playbackProvider.select((state) => state.playing),
            ),
            clock: ref.watch(playbackClockProvider),
            now: ref.watch(steadyClockProvider),
            // The card's color, as the mini player sets it.
            color:
                color ??
                colorOn(
                  ArtColorsScope.of(context)?.tint ??
                      ModuloColors.of(context).selected,
                ),
            bar: bar,
            space: space,
            reach: reach,
          ),
        ),
      ),
    );
  }
}

class _Bars extends StatefulWidget {
  const _Bars({
    required this.levels,
    required this.playing,
    required this.clock,
    required this.now,
    required this.color,
    required this.bar,
    required this.space,
    required this.reach,
  });

  final double bar;
  final double space;
  final double reach;
  final Levels? levels;
  final bool playing;
  final PlaybackClock clock;
  final Duration Function() now;
  final Color color;

  @override
  State<_Bars> createState() => _BarsState();
}

class _BarsState extends State<_Bars> with SingleTickerProviderStateMixin {
  late final _ticker = createTicker(_tick);
  final _shown = _Shown();

  /// How far up the bars are, from 0 (at rest, not drawn) to 1 (as high as
  /// the music has them), moving evenly; drawn eased.
  late double _up = _live ? 1 : 0;

  /// The moment of the song last drawn: frozen once the music pauses, or
  /// its levels go, while the bars settle.
  LevelsFrame? _frame;

  /// The ticker's time at the frame before, and when the bars were last
  /// drawn.
  Duration? _then;
  Duration? _drawn;

  /// No more often than this while the bars follow the music: they come
  /// twenty times a second, and a screen may refresh 240 times.
  static const _drawEvery = Duration(milliseconds: 12);

  bool get _live => widget.playing && widget.levels != null;

  @override
  void initState() {
    super.initState();
    _follow();
    _show();
    _update();
  }

  @override
  void didUpdateWidget(_Bars oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shown.dispose();
    super.dispose();
  }

  /// Starts the ticker while there is anything to move, and stops it once
  /// the bars are at rest.
  void _update() {
    final resting = !_live && _up == 0;
    if (!resting && !_ticker.isActive) {
      // A new ticker counts from zero.
      _then = null;
      _drawn = null;
      _ticker.start();
    } else if (resting && _ticker.isActive) {
      _ticker.stop();
    }
  }

  /// Takes the moment of the song playing now.
  void _follow() {
    if (widget.levels case final levels? when widget.playing) {
      _frame = LevelsFrame.at(levels, widget.clock.positionAt(widget.now()));
    }
  }

  void _show() => _shown.show(_frame, Curves.easeInOut.transform(_up));

  void _tick(Duration elapsed) {
    final step = elapsed - (_then ?? elapsed);
    _then = elapsed;
    final target = _live ? 1.0 : 0.0;
    final moving = _up != target;
    if (moving) {
      final span = target > _up ? Motion.tint : LevelsBackdrop.settle;
      final by = step.inMicroseconds / span.inMicroseconds;
      _up = target > _up
          ? math.min(target, _up + by)
          : math.max(target, _up - by);
    }
    if (!_live && _up == 0) {
      // At rest: nothing more to draw until the music moves them.
      _show();
      _ticker.stop();
      return;
    }
    if (!moving && elapsed - (_drawn ?? -_drawEvery) < _drawEvery) return;
    _drawn = elapsed;
    _follow();
    _show();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _BarsPainter(
      shown: _shown,
      color: widget.color,
      bar: widget.bar,
      space: widget.space,
      reach: widget.reach,
    ),
  );
}

/// What the bars show: a moment of the song, and how far up they are.
class _Shown extends ChangeNotifier {
  LevelsFrame? frame;
  double up = 0;

  void show(LevelsFrame? frame, double up) {
    if (identical(frame, this.frame) && up == this.up) return;
    this.frame = frame;
    this.up = up;
    notifyListeners();
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.shown,
    required this.color,
    required this.bar,
    required this.space,
    required this.reach,
  }) : super(repaint: shown);

  final _Shown shown;
  final Color color;
  final double bar;
  final double space;
  final double reach;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = shown.frame;
    final up = shown.up;
    if (frame == null || up <= 0 || frame.bands == 0) return;
    final step = bar + space;
    final count = ((size.width + space) / step).floor();
    if (count <= 0) return;
    final left = (size.width - (count * step - space)) / 2;
    final tallest = size.height * reach * up;
    final paint = Paint()..color = color.withValues(alpha: color.a * up);
    final radius = Radius.circular(math.min(bar / 2, 4));
    for (var index = 0; index < count; index++) {
      final x = left + index * step;
      final height = tallest * heightAt(frame, (x + bar / 2) / size.width);
      if (height < 0.5) continue;
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          x,
          size.height - height,
          x + bar,
          size.height,
          topLeft: radius,
          topRight: radius,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.shown != shown ||
      old.color != color ||
      old.bar != bar ||
      old.space != space ||
      old.reach != reach;

  // There is nothing to say about them.
  @override
  bool shouldRebuildSemantics(_BarsPainter old) => false;
}

/// How high the bars stand [across] the card, from 0 at its left edge to 1
/// at its right: a smooth curve through the bands, each at the middle of
/// its share of the width, lowest on the left.
@visibleForTesting
double heightAt(LevelsFrame frame, double across) {
  final values = frame.values;
  final last = values.length - 1;
  final at = across * values.length - 0.5;
  final before = at.floor();
  final t = at - before;
  double value(int band) => values[band.clamp(0, last)];
  final p0 = value(before - 1);
  final p1 = value(before);
  final p2 = value(before + 1);
  final p3 = value(before + 2);
  // Catmull-Rom: through each band's value, without corners.
  final height =
      0.5 *
      (2 * p1 +
          (p2 - p0) * t +
          (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t +
          (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);
  return height.clamp(0.0, 1.0);
}
