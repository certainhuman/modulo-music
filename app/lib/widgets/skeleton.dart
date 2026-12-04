import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/motion.dart';
import 'package:modulo/widgets/settling_width.dart';

/// Gray shapes where something will be once it has loaded, which light in
/// turn, in the accent's shades, as a slow wave crosses the screen from
/// its top corner down; still where the system asks for little movement.
///
/// The shapes are [SkeletonBox]es, laid out like what they stand for, so
/// the page does not jump when it arrives.
class Skeleton extends StatelessWidget {
  const Skeleton({super.key, required this.child, this.label = 'Loading'});

  final Widget child;

  /// What screen readers are told is happening.
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: label,
    // In the time of the frames themselves, so that every placeholder on
    // screen is part of the one wave.
    child: Ticking(
      together: true,
      builder: (context, seconds) => _SkeletonLight(
        seconds: Motion.reduced(context) ? null : seconds,
        shades: Shades.of(Theme.of(context).colorScheme.primary),
        child: ExcludeSemantics(child: child),
      ),
    ),
  );
}

const _base = Color(0xFF242424);
const _shine = Color(0xFF333333);

/// What the shapes of a [Skeleton] are lit by: the time, and the shades.
class _SkeletonLight extends InheritedWidget {
  const _SkeletonLight({
    required this.seconds,
    required this.shades,
    required super.child,
  });

  /// `null` where nothing may move.
  final ValueListenable<double>? seconds;
  final Shades shades;

  @override
  bool updateShouldNotify(_SkeletonLight old) =>
      old.seconds != seconds || old.shades != shades;
}

/// One gray shape in a [Skeleton].
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    this.height = 12,
    this.radius = 4,
    this.circle = false,
  });

  /// As wide as there is room for when `null`.
  final double? width;
  final double height;
  final double radius;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final light = context.dependOnInheritedWidgetOfExactType<_SkeletonLight>();
    return SizedBox(
      width: width,
      height: height,
      child: _Lit(
        seconds: light?.seconds,
        shades: light?.shades,
        radius: circle ? null : radius,
      ),
    );
  }
}

/// A shape that lights as the wave reaches where it is on the screen.
class _Lit extends LeafRenderObjectWidget {
  const _Lit({required this.seconds, required this.shades, this.radius});

  final ValueListenable<double>? seconds;
  final Shades? shades;

  /// `null` for a circle.
  final double? radius;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLit(seconds, shades, radius);

  @override
  void updateRenderObject(BuildContext context, _RenderLit renderObject) {
    renderObject
      ..seconds = seconds
      ..shades = shades
      ..radius = radius;
  }
}

class _RenderLit extends RenderBox {
  _RenderLit(this._seconds, this._shades, this._radius);

  /// How far apart the waves are, across the screen and down it, and how
  /// far they go in a second.
  static const _apart = 700.0;
  static const _speed = 304.0;

  ValueListenable<double>? _seconds;
  set seconds(ValueListenable<double>? value) {
    if (value == _seconds) return;
    if (attached) _seconds?.removeListener(markNeedsPaint);
    _seconds = value;
    if (attached) value?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  Shades? _shades;
  set shades(Shades? value) {
    if (value == _shades) return;
    _shades = value;
    markNeedsPaint();
  }

  double? _radius;
  set radius(double? value) {
    if (value == _radius) return;
    _radius = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _seconds?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _seconds?.removeListener(markNeedsPaint);
    super.detach();
  }

  // As a box with nothing in it is: as small as it may be.
  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.smallest;

  @override
  void paint(PaintingContext context, Offset offset) {
    var color = _base;
    final seconds = _seconds;
    final shades = _shades;
    if (seconds != null && shades != null) {
      // By where it is on the screen, so that one wave crosses them all.
      final at = localToGlobal(size.center(Offset.zero));
      final ahead =
          (at.dx * 0.75 + at.dy * 1.1 - _speed * seconds.value) % _apart;
      final from = math.min(ahead, _apart - ahead);
      final lit = math.exp(-from * from / 5200);
      color = Color.lerp(
        _base,
        Color.lerp(_shine, shades.at(0.2 + 0.5 * lit), 0.55),
        lit,
      )!;
    }
    final rect = offset & size;
    final paint = Paint()..color = color;
    if (_radius case final radius?) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        paint,
      );
    } else {
      context.canvas.drawOval(rect, paint);
    }
  }
}

/// A bar a [fraction] of the width there is, for a line of text.
class _Bar extends StatelessWidget {
  const _Bar(this.fraction, {this.height = 12});

  final double fraction;
  final double height;

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    alignment: AlignmentDirectional.centerStart,
    widthFactor: fraction,
    child: SkeletonBox(height: height),
  );
}

// How long each placeholder line is, so a list of them looks like text
// rather than stripes.
const _lengths = [0.62, 0.45, 0.7, 0.52, 0.38, 0.66, 0.48, 0.58];

double _length(int index) => _lengths[index % _lengths.length];

/// What starts a row of [SkeletonRows].
enum SkeletonLeading {
  /// A small cover, as in a list of songs from many albums.
  cover,

  /// A round photo, as in a list of artists.
  photo,

  /// A track number, as on an album.
  number,
}

/// Rows of a list while it loads: a cover or number, a title, a line under
/// it, and a time at the end.
class SkeletonRows extends StatelessWidget {
  const SkeletonRows({
    super.key,
    this.count = 8,
    this.leading = SkeletonLeading.cover,
    this.trailing = true,
  });

  final int count;
  final SkeletonLeading leading;

  /// Whether rows end with something short, such as a duration.
  final bool trailing;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < count; index++)
          SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: Row(
                children: [
                  switch (leading) {
                    SkeletonLeading.cover => const SkeletonBox(
                      width: 44,
                      height: 44,
                    ),
                    SkeletonLeading.photo => const SkeletonBox(
                      width: 44,
                      height: 44,
                      circle: true,
                    ),
                    SkeletonLeading.number => const SizedBox(
                      width: 28,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SkeletonBox(width: 12),
                      ),
                    ),
                  },
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Bar(_length(index)),
                        const SizedBox(height: Space.sm),
                        _Bar(_length(index + 3) * 0.6, height: 10),
                      ],
                    ),
                  ),
                  if (trailing) ...[
                    const SizedBox(width: Space.lg),
                    const SkeletonBox(width: 32, height: 10),
                  ],
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

/// Covers in a grid while they load, each with its title and a line under
/// it.
class SkeletonGrid extends StatelessWidget {
  const SkeletonGrid({super.key, this.count = 12, this.round = false});

  final int count;

  /// Round, for photos of artists.
  final bool round;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: LayoutBuilder(
      builder: (context, constraints) {
        const gap = Space.lg;
        final across =
            ((settledWidth(context, constraints.maxWidth) - gap) / (180 + gap))
                .ceil()
                .clamp(2, 8);
        final width = (constraints.maxWidth - gap * (across + 1)) / across;
        return Padding(
          padding: const EdgeInsets.all(gap),
          child: Wrap(
            spacing: gap,
            runSpacing: Space.xl,
            children: [
              for (var index = 0; index < count; index++)
                SizedBox(
                  width: width,
                  child: _CoverPlaceholder(
                    size: width,
                    round: round,
                    index: index,
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder({
    required this.size,
    required this.round,
    required this.index,
  });

  final double size;
  final bool round;
  final int index;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: round
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      SkeletonBox(width: size, height: size, radius: Radii.card, circle: round),
      const SizedBox(height: Space.md),
      SizedBox(width: size, child: _Bar(_length(index))),
      const SizedBox(height: Space.sm),
      SizedBox(width: size, child: _Bar(_length(index + 2) * 0.6, height: 10)),
    ],
  );
}

/// Shelves while they load: a title, and covers running off the side.
class SkeletonShelves extends StatelessWidget {
  const SkeletonShelves({super.key, this.count = 3});

  final int count;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var shelf = 0; shelf < count; shelf++) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.xl,
              Space.lg,
              Space.md,
            ),
            child: SizedBox(
              width: 160 + 40.0 * (shelf % 2),
              child: _Bar(1, height: 18),
            ),
          ),
          SizedBox(
            height: 210,
            child: ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.topStart,
                maxWidth: double.infinity,
                child: Row(
                  children: [
                    for (var index = 0; index < 8; index++)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: Space.lg,
                        ),
                        child: SizedBox(
                          width: 150,
                          child: _CoverPlaceholder(
                            size: 150,
                            round: false,
                            index: index + shelf,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// Lines of lyrics while they load.
class SkeletonLines extends StatelessWidget {
  const SkeletonLines({super.key, this.count = 6, this.lineHeight = 26});

  final int count;
  final double lineHeight;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.xl,
        vertical: Space.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < count; index++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.md),
              child: _Bar(_length(index) + 0.15, height: lineHeight),
            ),
        ],
      ),
    ),
  );
}

/// Fills the space it is given with [child], cut off at the bottom rather
/// than overflowing: for placeholders in a box of a fixed height.
class SkeletonFill extends StatelessWidget {
  const SkeletonFill({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: child,
    ),
  );
}
