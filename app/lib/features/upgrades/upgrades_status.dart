import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// The upgrades the signed-in person asked for that wait or are under way,
/// summed up: how many, and how the one furthest along is going.
typedef UpgradesSummary = ({
  int count,

  /// The track furthest along, how it is going in a word or two, and how
  /// much of its download has arrived, where that is known.
  String title,
  String how,
  double? fraction,
});

/// `null` while none waits or is under way.
final upgradesSummaryProvider = Provider<UpgradesSummary?>((ref) {
  final busy = [...?ref.watch(upgradesProvider).value?.busy];
  if (busy.isEmpty) return null;
  // The one furthest along speaks for them all; among equals, the one
  // asked for first.
  final lead = busy.reversed.reduce(
    (best, item) =>
        howFarAlong(item.status) > howFarAlong(best.status) ? item : best,
  );
  return (
    count: busy.length,
    title: lead.listed.track.title,
    how: briefly(lead.status.stage),
    fraction: lead.status.stage?.transfer?.fraction,
  );
});

extension UpgradesSummaryWords on UpgradesSummary {
  /// In a line, as assistive technology is told: "Upgrading 4 · Airbag
  /// 42%".
  String get said =>
      count == 1 ? 'Upgrading $title · $how' : 'Upgrading $count · $title $how';

  /// In a word or two, beside what leads to them: "42%", "4 · 42%".
  String get brief => count == 1 ? how : '$count · $how';
}

/// Marks what leads to the upgrades, the account button, while any the
/// signed-in person asked for waits or is under way: a ring round it that
/// fills as the one furthest along downloads, and how many there are. It
/// takes no room of its own, and is not there with nothing under way.
class UpgradesMark extends ConsumerWidget {
  const UpgradesMark({super.key, required this.child});

  /// What it is drawn round: a circle with room about it for the ring.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(upgradesSummaryProvider);
    if (summary == null) return child;
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface;
    return Semantics(
      label: summary.said,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          child,
          // To look at: what it is round is what is pressed.
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  // Still, until how far along is known: it marks that
                  // something is under way, and need not turn to say so.
                  child: CircularProgressIndicator(
                    value: summary.fraction ?? 0,
                    strokeWidth: 2,
                    color: color,
                    backgroundColor: color.withValues(alpha: 0.25),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: -3,
            right: -3,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: color,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 16,
                      minHeight: 16,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          '${summary.count}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: ModuloColors.of(context).canvas,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Says, in a note at the bottom, when the upgrades the signed-in person
/// asked for have all ended: one by name, several counted, and never one
/// the person stopped themselves. It shows nothing itself, and is kept in
/// the shell so that it hears of them on whatever page.
class UpgradesNotes extends ConsumerStatefulWidget {
  const UpgradesNotes({super.key});

  @override
  ConsumerState<UpgradesNotes> createState() => _UpgradesNotesState();
}

class _UpgradesNotesState extends ConsumerState<UpgradesNotes> {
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
            if (mounted) openUpgrades(ref);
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
    return const SizedBox.shrink();
  }
}
