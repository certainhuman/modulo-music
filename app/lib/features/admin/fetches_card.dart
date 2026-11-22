import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// The fetcher's two queues, counted, and what failed lately.
class FetchesCard extends ConsumerStatefulWidget {
  const FetchesCard({super.key});

  @override
  ConsumerState<FetchesCard> createState() => _FetchesCardState();
}

class _FetchesCardState extends ConsumerState<FetchesCard> {
  /// How many failures show until all are asked for.
  static const _few = 4;

  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(adminStatusProvider);
    final failures = ref.watch(adminFailuresProvider);
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: ModuloColors.of(context).textSecondary,
    );
    return SettingsGroup(
      title: 'Fetches and upgrades',
      description:
          'Songs waiting are only counted. A failed one is named, and can '
          'be one someone streamed or favourited. Who asked is never shown.',
      children: [
        ...cardContent(
          context,
          status,
          rows: 2,
          onRetry: () => ref.invalidate(adminStatusProvider),
          data: (status) => [
            _QueueTile(
              icon: Icons.download_outlined,
              title: 'Missing audio',
              queue: status.fill,
            ),
            _QueueTile(
              icon: Icons.upgrade,
              title: 'Better audio',
              queue: status.upgrade,
            ),
          ],
        ),
        const Divider(indent: Space.lg, endIndent: Space.lg),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
          child: Semantics(
            header: true,
            child: Text('Recent failures', style: theme.textTheme.titleSmall),
          ),
        ),
        ...cardContent(
          context,
          failures,
          rows: 1,
          onRetry: () => ref.invalidate(adminFailuresProvider),
          data: (failures) => [
            if (failures.isEmpty)
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Text('None', style: secondary),
              ),
            for (final failure in _all ? failures : failures.take(_few))
              _FailureTile(failure: failure),
            if (failures.length > _few)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                  child: TextButton(
                    onPressed: () => setState(() => _all = !_all),
                    child: Text(
                      _all ? 'Show fewer' : 'Show all ${failures.length}',
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({
    required this.icon,
    required this.title,
    required this.queue,
  });

  final IconData icon;
  final String title;
  final QueueCounts queue;

  @override
  Widget build(BuildContext context) {
    final words = [
      if (queue.running > 0) '${formatCount(queue.running)} under way',
      if (queue.waiting > 0) '${formatCount(queue.waiting)} waiting',
    ];
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(words.isEmpty ? 'Nothing waiting' : words.join(' · ')),
    );
  }
}

class _FailureTile extends StatelessWidget {
  const _FailureTile({required this.failure});

  final FetchFailure failure;

  @override
  Widget build(BuildContext context) {
    final about = [
      ?failure.artist,
      failure.isUpgrade ? 'Upgrade' : 'Fetch',
      if (failure.failedAt case final at?) formatAgo(at, DateTime.now()),
    ].join(' · ');
    return ListTile(
      title: Text(failure.title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(about), Text(failure.error)],
      ),
    );
  }
}
