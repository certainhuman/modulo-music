import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/motion.dart';
import 'package:modulo/widgets/skeleton.dart';

/// What a card has in it: what was last found out, for as long as there is
/// something, so that asking again every few seconds neither blanks the
/// card nor shows a passing failure in its place; failing that, why it
/// could not load, for as long as asking again keeps failing; failing that,
/// rows where it will be.
List<Widget> cardContent<T extends Object>(
  BuildContext context,
  AsyncValue<T> value, {
  required List<Widget> Function(T) data,
  required VoidCallback onRetry,
  int rows = 3,
}) {
  final found = value.value;
  if (found != null) return data(found);
  // Without the server there is nothing to say but that: the banner says
  // it, and offers to try again.
  if (value.error is ServerUnreachableException) {
    return [const NeedsServerTile()];
  }
  if (value.hasError) {
    return [
      ListTile(
        leading: Icon(
          Icons.error_outline,
          color: Theme.of(context).colorScheme.error,
        ),
        title: Text('${value.error}'),
        trailing: IconButton(
          tooltip: 'Try again',
          icon: const Icon(Icons.refresh),
          onPressed: onRetry,
        ),
      ),
    ];
  }
  return [SkeletonRows(count: rows, trailing: false)];
}

/// What a card has in it while the server cannot be reached and nothing
/// of it was found out before: only that. The banner says why, and offers
/// to try again.
class NeedsServerTile extends StatelessWidget {
  const NeedsServerTile({super.key});

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(Icons.cloud_off, color: ModuloColors.of(context).textMuted),
    title: const Text('Shows here once your server is back.'),
  );
}

/// A headline number and what it counts.
class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: ModuloColors.of(context).textSecondary,
            ),
          ),
          Text(value, style: theme.textTheme.headlineSmall),
        ],
      ),
    );
  }
}

/// A part against its whole: what it is, the figures, and a rule of how
/// much, its marks standing taller and lit as far as the part goes, in
/// the color of danger when that is bad, which [detail] says in words as
/// well.
class Meter extends StatelessWidget {
  const Meter({
    super.key,
    required this.label,
    required this.figure,
    required this.value,
    this.detail,
    this.danger = false,
  });

  final String label;
  final String figure;

  /// From 0 to 1.
  final double value;
  final String? detail;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: ModuloColors.of(context).textSecondary,
    );
    final detail = this.detail;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Side by side where there is room, and one above the other
            // where there is not.
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: Space.md,
              children: [
                Text(label, style: theme.textTheme.bodyMedium),
                Text(figure, style: secondary),
              ],
            ),
            const SizedBox(height: Space.xs + 2),
            ExcludeSemantics(
              child: SizedBox(
                height: Space.md,
                // It fills as the page opens, and moves to what changes.
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: value.clamp(0.0, 1.0)),
                  duration: Motion.reduced(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 1400),
                  curve: Motion.enter,
                  builder: (context, shown, _) => CustomPaint(
                    painter: _Rule(
                      shown,
                      Shades.of(danger ? scheme.error : scheme.primary),
                    ),
                  ),
                ),
              ),
            ),
            if (detail != null) ...[
              const SizedBox(height: Space.xs),
              Text(detail, style: secondary),
            ],
          ],
        ),
      ),
    );
  }
}

/// Marks along a rule, as on a tape measure: every fifth a little taller,
/// and those up to [value] taller still and in [shades], from deep at the
/// start to pale where it has got to.
class _Rule extends CustomPainter {
  const _Rule(this.value, this.shades);

  /// From 0 to 1.
  final double value;
  final Shades shades;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12) return;
    // A mark every six pixels or so, ending on a taller one.
    final count = math.max(2, ((size.width - 2) / 6 / 5).round()) * 5 + 1;
    final foot = size.height - 0.5;
    for (var i = 0; i < count; i++) {
      final x = 1 + (size.width - 2) * i / (count - 1);
      final lit = unit(value * (count - 1) - i + 1);
      final fifth = i % 5 == 0;
      final tall = mix(fifth ? 5 : 3, fifth ? 11 : 8, lit);
      strokeLine(
        canvas,
        Offset(x, foot - tall),
        Offset(x, foot),
        2,
        lit > 0
            ? Color.lerp(
                const Color(0xFF5A5A5A),
                shades.at(0.1 + 0.8 * i / math.max(1, value * (count - 1))),
                lit,
              )!
            : const Color(0x33FFFFFF),
        cap: StrokeCap.butt,
      );
    }
  }

  @override
  bool shouldRepaint(_Rule old) => old.value != value || old.shades != shades;
}

/// A name at one end and its figure at the other.
class FigureRow extends StatelessWidget {
  const FigureRow({super.key, required this.label, required this.figure});

  final String label;
  final String figure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.sm,
        ),
        child: Row(
          children: [
            Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
            const SizedBox(width: Space.md),
            Text(figure, style: theme.textTheme.titleSmall),
          ],
        ),
      ),
    );
  }
}

/// A moment as a time of day, the way the device has it: "3:42 PM", "15:42".
String clockTime(BuildContext context, DateTime moment) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(moment),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
