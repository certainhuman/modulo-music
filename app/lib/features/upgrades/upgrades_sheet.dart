import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/upgrades/upgrade_parts.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/track_row.dart';

/// Shows the upgrades the signed-in person asked for: those under way,
/// those waiting, and those that ended in the last week.
Future<void> showUpgradesSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const UpgradesSheet(),
    );

class UpgradesSheet extends ConsumerWidget {
  const UpgradesSheet({super.key});

  static bool _underWay(UpgradeItem item) =>
      item.status.isBusy &&
      switch (item.status.stage?.step) {
        UpgradeStep.searching ||
        UpgradeStep.fetching ||
        UpgradeStep.checking => true,
        _ => false,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final upgrades = ref.watch(upgradesProvider);
    final items = upgrades.value?.items;
    final underWay = [...?items?.where(_underWay)];
    final waiting = [
      ...?items?.where((item) => item.status.isBusy && !_underWay(item)),
    ];
    final ended = [...?items?.where((item) => !item.status.isBusy)];
    // Waiting ones in the order they will be dealt with.
    waiting.sort(
      (a, b) =>
          (a.status.stage?.ahead ?? 0).compareTo(b.status.stage?.ahead ?? 0),
    );

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(text, style: theme.textTheme.titleSmall),
    );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: items == null
            ? const Padding(
                padding: EdgeInsets.only(bottom: Space.xl),
                child: SkeletonRows(count: 3),
              )
            : ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: Space.lg),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                    child: Text('Upgrades', style: theme.textTheme.titleLarge),
                  ),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Text(
                        'None in the last week. Find better audio for a '
                        "song from its menu, or for an album from its page's "
                        'menu.',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  if (underWay.isNotEmpty) ...[
                    heading('Under way'),
                    for (final item in underWay) _UpgradeTile(item: item),
                  ],
                  if (waiting.isNotEmpty) ...[
                    heading('Waiting'),
                    for (final item in waiting) _UpgradeTile(item: item),
                  ],
                  if (ended.isNotEmpty) ...[
                    heading('Ended this week'),
                    for (final item in ended) _UpgradeTile(item: item),
                  ],
                ],
              ),
      ),
    );
  }
}

class _UpgradeTile extends ConsumerWidget {
  const _UpgradeTile({required this.item});

  final UpgradeItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final listed = item.listed;
    final words = upgradeWords(
      item.status,
      now: ref.read(clockProvider)(),
      audio: listed.track.renditions.firstOrNull?.description,
      quietToo: true,
    );
    final fraction = item.status.isBusy
        ? item.status.stage?.transfer?.fraction
        : null;
    return ListTile(
      leading: ArtImage(
        source: listed.art,
        size: TrackCover.size,
        icon: Icons.music_note,
      ),
      title: Text(
        listed.track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (words != null) UpgradeWordsText(words, maxLines: 2),
          if (fraction != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 3,
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
            ),
        ],
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => showUpgradeSheet(context, listed),
    );
  }
}
