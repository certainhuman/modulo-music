import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// What the server keeps of what nobody saved, and the limits it keeps to
/// (docs/persistence.md): how long the audio of a song streamed is kept,
/// and how much room it and pictures may take. Each limit is stepped where
/// it is, and saved as it changes.
class CacheCard extends ConsumerStatefulWidget {
  const CacheCard({super.key});

  @override
  ConsumerState<CacheCard> createState() => _CacheCardState();
}

class _CacheCardState extends ConsumerState<CacheCard> {
  /// What was last asked for, shown until the server answers.
  ServerLimits? _asked;
  String? _error;

  Future<void> _save(ServerLimits limits) async {
    setState(() {
      _asked = limits;
      _error = null;
    });
    try {
      await ref.read(serverApiProvider).setLimits(limits);
      ref
        ..invalidate(adminLimitsProvider)
        ..invalidate(adminStorageProvider);
    } on ServerException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _asked = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final storage = ref.watch(adminStorageProvider).value;
    return SettingsGroup(
      title: 'Cache',
      children: cardContent(
        context,
        ref.watch(adminLimitsProvider),
        rows: 4,
        onRetry: () => ref.invalidate(adminLimitsProvider),
        data: (found) {
          final limits = _asked ?? found;
          final cached = storage?.cachedAudio;
          final budget = limits.streamBudgetGb * 1024 * 1024 * 1024;
          return [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.xs,
                Space.lg,
                Space.xs,
              ),
              child: Text(
                'Songs streamed and not saved, and pictures nothing saved '
                'needs. What is saved is never let go.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
            if (cached != null)
              Meter(
                label: 'Streamed songs kept',
                figure: '${formatBytes(cached)} of ${limits.streamBudgetGb} GB',
                value: budget == 0 ? 0 : (cached / budget).clamp(0, 1),
              ),
            LimitRow(
              label: 'Keep a streamed song',
              value: limits.streamKeepHours,
              choices: const [1, 3, 6, 12, 24, 48, 72, 168],
              show: (hours) => hours < 24
                  ? '$hours ${hours == 1 ? 'hour' : 'hours'}'
                  : '${hours ~/ 24} ${hours == 24 ? 'day' : 'days'}',
              onChanged: (value) =>
                  _save(limits.copyWith(streamKeepHours: value)),
            ),
            LimitRow(
              label: 'Keep one played often',
              value: limits.popularKeepDays,
              choices: const [7, 14, 30, 60, 90, 180, 365],
              show: (days) => '$days days',
              onChanged: (value) =>
                  _save(limits.copyWith(popularKeepDays: value)),
            ),
            LimitRow(
              label: 'Room for streamed songs',
              value: limits.streamBudgetGb,
              choices: const [5, 10, 20, 50, 100, 200, 500, 1000],
              show: (gb) => '$gb GB',
              onChanged: (value) =>
                  _save(limits.copyWith(streamBudgetGb: value)),
            ),
            LimitRow(
              label: 'Room for pictures',
              value: limits.pictureBudgetGb,
              choices: const [1, 2, 5, 10, 20, 50],
              show: (gb) => '$gb GB',
              onChanged: (value) =>
                  _save(limits.copyWith(pictureBudgetGb: value)),
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  0,
                  Space.lg,
                  Space.sm,
                ),
                child: Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ];
        },
      ),
    );
  }
}

/// A limit, stepped to the next of its [choices] down or up where it is.
/// A value the server holds that is not among them is stepped from too.
class LimitRow extends StatelessWidget {
  const LimitRow({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.show,
    required this.onChanged,
  });

  final String label;
  final int value;
  final List<int> choices;
  final String Function(int) show;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final below = choices.where((choice) => choice < value).lastOrNull;
    final above = choices.where((choice) => choice > value).firstOrNull;
    final shown = show(value);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(left: Space.lg, right: Space.sm),
        child: Row(
          children: [
            Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
            IconButton(
              tooltip: below == null ? null : 'Less: ${show(below)}',
              icon: const Icon(Icons.remove),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: below == null ? null : () => onChanged(below),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 64),
              child: Text(
                shown,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: above == null ? null : 'More: ${show(above)}',
              icon: const Icon(Icons.add),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: above == null ? null : () => onChanged(above),
            ),
          ],
        ),
      ),
    );
  }
}
