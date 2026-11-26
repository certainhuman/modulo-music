import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/settling_width.dart';

/// Gray shapes where something will be once it has loaded, with a light
/// passing over them, still where the system asks for little movement.
///
/// The shapes are [SkeletonBox]es, laid out like what they stand for, so
/// the page does not jump when it arrives.
class Skeleton extends StatefulWidget {
  const Skeleton({super.key, required this.child, this.label = 'Loading'});

  final Widget child;

  /// What screen readers are told is happening.
  final String label;

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shapes = ExcludeSemantics(child: widget.child);
    return Semantics(
      container: true,
      label: widget.label,
      child: Motion.reduced(context)
          ? shapes
          : AnimatedBuilder(
              animation: _controller,
              child: shapes,
              builder: (context, child) => ShaderMask(
                blendMode: BlendMode.srcATop,
                shaderCallback: (bounds) => LinearGradient(
                  colors: const [_base, _shine, _base],
                  stops: const [0.35, 0.5, 0.65],
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  transform: _Sweep(_controller.value),
                ).createShader(bounds),
                child: child,
              ),
            ),
    );
  }
}

const _base = Color(0xFF242424);
const _shine = Color(0xFF333333);

/// Moves the light from off the left edge to off the right.
class _Sweep extends GradientTransform {
  const _Sweep(this.progress);

  final double progress;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * (progress * 2 - 1), 0, 0);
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
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: _base,
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(radius),
      ),
    ),
  );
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
