import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/features/upgrades/upgrades_sheet.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/tokens.dart';

/// A line by the player while upgrades the signed-in person asked for wait
/// or are under way: how many, and how the one furthest along is going,
/// "Upgrading 4 · Airbag 42%". It opens the list of them. Where a thumb
/// rests on a phone, beside the line about devices, and takes no room when
/// there is nothing to say, nor on a phone on its side, which has no height
/// to spare; the account menu has the list too.
///
/// It also says, in a note at the bottom, when they have all ended: one by
/// name, several counted, and never one the person stopped themselves.
class UpgradesLine extends ConsumerStatefulWidget {
  const UpgradesLine({super.key});

  /// High enough for a thumb.
  static const height = 48.0;

  /// Lower than this is a phone on its side.
  static const _short = 480.0;

  @override
  ConsumerState<UpgradesLine> createState() => _UpgradesLineState();
}

class _UpgradesLineState extends ConsumerState<UpgradesLine> {
  /// Tracks seen waiting or under way, and how each ended since the last
  /// note, by track.
  final _watched = <String>{};
  final _ended = <String, UpgradeItem>{};

  void _heard(Upgrades upgrades) {
    for (final item in upgrades.items) {
      final id = item.listed.track.id;
      if (item.status.isBusy) {
        _watched.add(id);
      } else if (_watched.remove(id) &&
          item.status.state != UpgradeState.stopped) {
        _ended[id] = item;
      }
    }
    if (upgrades.busy.isNotEmpty || _ended.isEmpty) return;
    final ended = _ended.values.toList();
    _ended.clear();
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(endedNote(ended)),
        action: SnackBarAction(
          label: 'Show',
          onPressed: () {
            if (mounted) showUpgradesSheet(context);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(upgradesProvider, (_, next) {
      if (next.value case final upgrades?) _heard(upgrades);
    });
    final busy = [...?ref.watch(upgradesProvider).value?.busy];
    if (busy.isEmpty ||
        MediaQuery.sizeOf(context).height < UpgradesLine._short) {
      return const SizedBox.shrink();
    }
    // The one furthest along speaks for them all; among equals, the one
    // asked for first.
    final lead = busy.reversed.reduce(
      (best, item) =>
          howFarAlong(item.status) > howFarAlong(best.status) ? item : best,
    );
    final title = lead.listed.track.title;
    final how = briefly(lead.status.stage);
    final text = busy.length == 1
        ? 'Upgrading $title · $how'
        : 'Upgrading ${busy.length} · $title $how';
    final fraction = lead.status.stage?.transfer?.fraction;

    final theme = Theme.of(context);
    final color = theme.colorScheme.onPrimaryContainer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
      child: Material(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          container: true,
          button: true,
          label: '$text. Show upgrades',
          onTap: () => showUpgradesSheet(context),
          excludeSemantics: true,
          child: InkWell(
            onTap: () => showUpgradesSheet(context),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: UpgradesLine.height),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.xs,
                ),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 16,
                      child: fraction == null
                          ? Icon(Icons.upgrade, size: 16, color: color)
                          : CircularProgressIndicator(
                              value: fraction,
                              strokeWidth: 2.5,
                              color: color,
                              backgroundColor: color.withValues(alpha: 0.25),
                            ),
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                    Icon(Icons.expand_less, size: 20, color: color),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
