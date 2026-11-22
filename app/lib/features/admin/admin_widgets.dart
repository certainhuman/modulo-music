import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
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

/// A part against its whole: what it is, the figures, and a bar of how
/// much, in the colour of danger when that is bad, which [detail] says in
/// words as well.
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
              child: LinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                minHeight: Space.sm,
                borderRadius: BorderRadius.circular(Space.xs),
                color: danger ? scheme.error : scheme.primary,
                backgroundColor: danger
                    ? scheme.errorContainer
                    : scheme.primaryContainer,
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
