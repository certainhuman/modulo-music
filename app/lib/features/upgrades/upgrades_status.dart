import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/shades.dart';
import 'package:modulo/widgets/motion.dart';

/// The upgrades the signed-in person asked for that wait or are under way,
/// summed up: how many, and how the one furthest along is going.
typedef UpgradesSummary = ({
  int count,

  /// The track furthest along, how it is going in a word or two, and how
  /// much of its download has arrived, where that is known.
  String title,
  String how,
  double? fraction,

  /// How much of each one's download has arrived, from 0 to 1, in the
  /// order they were asked for: nothing until it starts to arrive, and
  /// all of it once what arrived is being checked.
  List<double> parts,
});

/// How much of an upgrade's download is there, from 0 to 1.
double _arrived(UpgradeStatus status) => switch (status.stage?.step) {
  UpgradeStep.checking => 1,
  UpgradeStep.fetching => (status.stage!.transfer?.fraction ?? 0).clamp(
    0.0,
    1.0,
  ),
  _ => 0,
};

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
    parts: [for (final item in busy) _arrived(item.status)],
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
/// signed-in person asked for waits or is under way: a ring round it in as
/// many pieces as there are upgrades, each filling as its own download
/// arrives, and how many there are. Once they have all ended, a whole ring
/// and a tick, or a cross where none got better audio, until the person
/// looks at them. It takes no room of its own, and is not there with
/// nothing to say.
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
    // While some are under way, as the rest of the screen is, which tells
    // it from the button it is round; once they ended, in color where
    // better audio arrived.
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
                      // Still, until something arrives: it marks that
                      // something is under way, and need not turn to say
                      // so.
                      ? UpgradesRing(parts: summary.parts, color: color)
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

/// The ring round what leads to the upgrades while some are under way: a
/// piece for each, in a shade of its own, filling as its download arrives.
/// It moves only as they do: it is there on every page for as long as they
/// take, and need not stir to say that something is under way.
class UpgradesRing extends StatelessWidget {
  const UpgradesRing({super.key, required this.parts, required this.color});

  /// How much of each upgrade's download has arrived, from 0 to 1.
  final List<double> parts;

  /// It is drawn in shades of this.
  final Color color;

  /// More pieces than this are too small to tell apart: of more upgrades,
  /// those furthest along are shown.
  static const most = 8;

  @override
  Widget build(BuildContext context) {
    final shown = parts.length <= most
        ? parts
        : ([...parts]..sort((a, b) => b.compareTo(a))).sublist(0, most);
    return CustomPaint(painter: _Pieces(shown, Shades.of(color)));
  }
}

class _Pieces extends CustomPainter {
  const _Pieces(this.parts, this.shades);

  final List<double> parts;
  final Shades shades;

  static const _width = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - _width) / 2;
    final count = math.max(1, parts.length);
    final each = tau / count;
    // Room between pieces for their round ends, and a little more.
    final gap = count == 1 ? 0.0 : math.min(0.3, each * 0.3);
    for (var k = 0; k < count; k++) {
      final from = -tau / 4 + each * k + gap / 2;
      final long = each - gap;
      strokeArc(
        canvas,
        center,
        radius,
        from,
        from + long,
        _width,
        const Color(0x24FFFFFF),
      );
      final part = k < parts.length ? parts[k] : 0.0;
      if (part <= 0.01) continue;
      // Deeper to paler round the ring, so that neighbors can be told
      // apart.
      final shade = count == 1
          ? shades.base
          : shades.at(0.25 + 0.5 * k / (count - 1));
      strokeArc(
        canvas,
        center,
        radius,
        from,
        from + long * part,
        _width,
        shade,
      );
    }
  }

  @override
  bool shouldRepaint(_Pieces old) =>
      !listEquals(old.parts, parts) || old.shades != shades;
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
