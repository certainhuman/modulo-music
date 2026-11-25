import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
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
/// fills as the one furthest along downloads, and how many there are. Once
/// they have all ended, a whole ring and a tick, or a cross where none got
/// better audio, until the person looks at them. It takes no room of its
/// own, and is not there with nothing to say.
class UpgradesMark extends ConsumerWidget {
  const UpgradesMark({super.key, required this.child});

  /// What it is drawn round: a circle with room about it for the ring.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(upgradesSummaryProvider);
    final ended = ref.watch(endedUnseenProvider);
    if (summary == null && ended.isEmpty) return child;
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final upgraded = ended.any(
      (item) => item.status.state == UpgradeState.done,
    );
    // While some are under way, as the rest of the screen is; once they
    // ended, in colour where better audio arrived.
    final color = summary != null
        ? theme.colorScheme.onSurface
        : upgraded
        ? colors.accent
        : colors.textMuted;
    final onColor = summary != null || upgraded
        ? colors.canvas
        : theme.colorScheme.surface;
    return Semantics(
      label: summary?.said ?? endedNote(ended),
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
                  child: summary != null
                      // Still, until how far along is known: it marks that
                      // something is under way, and need not turn to say
                      // so.
                      ? CircularProgressIndicator(
                          value: summary.fraction ?? 0,
                          strokeWidth: 2,
                          color: color,
                          backgroundColor: color.withValues(alpha: 0.25),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: color, width: 2),
                          ),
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
                      padding: EdgeInsets.symmetric(
                        horizontal: summary != null ? 4 : 0,
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: summary != null
                            ? Text(
                                '${summary.count}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: onColor,
                                  height: 1,
                                ),
                              )
                            : Icon(
                                upgraded ? Icons.check : Icons.close,
                                size: 12,
                                color: onColor,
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

/// The upgrades the signed-in person asked for that ended since they last
/// looked at the Upgrades page, newest last: never one they stopped
/// themselves. Whoever signs in next starts with none.
class EndedUnseen extends Notifier<List<UpgradeItem>> {
  @override
  List<UpgradeItem> build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return const [];
  }

  void heard(UpgradeItem item) => state = [
    for (final seen in state)
      if (seen.listed.track.id != item.listed.track.id) seen,
    item,
  ];

  /// The Upgrades page showed them.
  void seen() {
    if (state.isNotEmpty) state = const [];
  }
}

final endedUnseenProvider = NotifierProvider<EndedUnseen, List<UpgradeItem>>(
  EndedUnseen.new,
);

/// Hears of the upgrades the signed-in person asked for ending, on whatever
/// page, for the account button to mark: kept in the shell, and showing
/// nothing itself. Nothing is laid over the page to say so.
class UpgradesNotes extends ConsumerStatefulWidget {
  const UpgradesNotes({super.key});

  @override
  ConsumerState<UpgradesNotes> createState() => _UpgradesNotesState();
}

class _UpgradesNotesState extends ConsumerState<UpgradesNotes> {
  /// Tracks seen waiting or under way.
  final _watched = <String>{};

  void _heard(Upgrades upgrades) {
    for (final item in upgrades.items) {
      final id = item.listed.track.id;
      if (item.status.isBusy) {
        _watched.add(id);
      } else if (_watched.remove(id) &&
          item.status.state != UpgradeState.stopped) {
        ref.read(endedUnseenProvider.notifier).heard(item);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(upgradesProvider, (_, next) {
      if (next.value case final upgrades?) _heard(upgrades);
    });
    return const SizedBox.shrink();
  }
}
