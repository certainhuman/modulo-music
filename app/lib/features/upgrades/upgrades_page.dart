import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/widgets/skeleton.dart';

/// Which upgrade is unfolded on the Upgrades page, by its track: one at a
/// time, so only one is asked about in full. Whoever signs in next starts
/// with all of them folded.
class UnfoldedUpgrade extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return null;
  }

  void toggle(String trackId) => state = state == trackId ? null : trackId;

  void show(String trackId) => state = trackId;
}

final unfoldedUpgradeProvider = NotifierProvider<UnfoldedUpgrade, String?>(
  UnfoldedUpgrade.new,
);

/// Opens the upgrades the signed-in person asked for, over the section on
/// screen; with [trackId], that track's unfolded.
void openUpgrades(WidgetRef ref, {String? trackId}) {
  if (trackId != null) ref.read(unfoldedUpgradeProvider.notifier).show(trackId);
  openPlace(ref, const UpgradesPlace());
}

/// The upgrades the signed-in person asked for: those under way and those
/// waiting, in the order they will be dealt with, then those that ended
/// today. Those that ended earlier in the week are folded away. Each row
/// unfolds, where it is, into its steps, the copies found for it, and what
/// can be done about it.
class UpgradesPage extends ConsumerStatefulWidget {
  const UpgradesPage({super.key});

  @override
  ConsumerState<UpgradesPage> createState() => _UpgradesPageState();
}

class _UpgradesPageState extends ConsumerState<UpgradesPage> {
  /// Whether those that ended before today are shown.
  bool _earlier = false;

  static bool _underWay(UpgradeItem item) =>
      item.status.isBusy &&
      switch (item.status.stage?.step) {
        UpgradeStep.searching ||
        UpgradeStep.fetching ||
        UpgradeStep.checking => true,
        _ => false,
      };

  /// What ended is seen once this page shows it.
  void _seen() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) ref.read(endedUnseenProvider.notifier).seen();
  });

  @override
  void initState() {
    super.initState();
    _seen();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    ref.listen(endedUnseenProvider, (_, ended) {
      if (ended.isNotEmpty) _seen();
    });
    final online = ref.watch(onlineProvider);
    final upgrades = ref.watch(upgradesProvider);
    final items = upgrades.value?.items;
    final unfolded = ref.watch(unfoldedUpgradeProvider);
    final now = ref.read(clockProvider)();
    // Today, or later still by a server's clock ahead of this device's.
    final startOfToday = DateUtils.dateOnly(now.toLocal());
    bool today(UpgradeItem item) => switch (item.status.finishedAt) {
      final at? => !at.toLocal().isBefore(startOfToday),
      null => true,
    };
    final underWay = [...?items?.where(_underWay)];
    final waiting = [
      ...?items?.where((item) => item.status.isBusy && !_underWay(item)),
    ];
    // Waiting ones in the order they will be dealt with.
    waiting.sort(
      (a, b) =>
          (a.status.stage?.ahead ?? 0).compareTo(b.status.stage?.ahead ?? 0),
    );
    final ended = [...?items?.where((item) => !item.status.isBusy)];
    final endedToday = ended.where(today).toList();
    final endedEarlier = ended.where((item) => !today(item)).toList();
    // Opened for one of them, as from its track's menu, they show.
    final earlierShown =
        _earlier ||
        endedEarlier.any((item) => item.listed.track.id == unfolded);

    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.textSecondary,
        ),
      ),
    );

    Widget heading(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 2),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            color: colors.textSecondary,
          ),
        ),
      ),
    );

    List<Widget> rows(List<UpgradeItem> items) => [
      for (final item in items)
        _UpgradeRow(key: ValueKey(item.listed.track.id), item: item),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.lg,
                          0,
                          Space.lg,
                          Space.xs,
                        ),
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Upgrades',
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ),
                      if (!online)
                        note(
                          'Upgrades run on the server. They show here once '
                          "it's reachable.",
                        )
                      else if (items == null)
                        switch (upgrades) {
                          AsyncError(:final error) => note('$error'),
                          _ => const Padding(
                            padding: EdgeInsets.only(top: Space.lg),
                            child: SkeletonRows(count: 3),
                          ),
                        }
                      else ...[
                        if (!upgrades.value!.isAvailable) note(nowhereToLook),
                        if (items.isEmpty)
                          note(
                            'None this week. Find better audio from a '
                            "song's or album's menu.",
                          ),
                        ...rows(underWay),
                        ...rows(waiting),
                        if (endedToday.isNotEmpty) ...[
                          heading('Today'),
                          ...rows(endedToday),
                        ],
                        if (endedEarlier.isNotEmpty) ...[
                          _FoldHeading(
                            title: 'Earlier this week · ${endedEarlier.length}',
                            unfolded: earlierShown,
                            onPressed: () =>
                                setState(() => _earlier = !earlierShown),
                          ),
                          if (earlierShown) ...rows(endedEarlier),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Over rows that are folded away: what they are and how many, and pressed,
/// them.
class _FoldHeading extends StatelessWidget {
  const _FoldHeading({
    required this.title,
    required this.unfolded,
    required this.onPressed,
  });

  final String title;
  final bool unfolded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final still = Motion.reduced(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, Space.xs, Space.sm, 0),
      child: Semantics(
        button: true,
        expanded: unfolded,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(Radii.card),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Row(
                children: [
                  AnimatedRotation(
                    turns: unfolded ? 0.5 : 0,
                    duration: still ? Duration.zero : Motion.page,
                    curve: Motion.enter,
                    child: Icon(
                      Icons.expand_more,
                      size: 18,
                      color: colors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: Space.xs),
                  Text(
                    title,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An upgrade in the list: the track, and the mark for how its upgrade
/// stands, with a word or two beside it where there is room. Pressed, it
/// unfolds into the rest, and folds again.
class _UpgradeRow extends ConsumerStatefulWidget {
  const _UpgradeRow({super.key, required this.item});

  final UpgradeItem item;

  @override
  ConsumerState<_UpgradeRow> createState() => _UpgradeRowState();
}

class _UpgradeRowState extends ConsumerState<_UpgradeRow> {
  /// How large the track's cover is: a little smaller than in a list of
  /// songs, in a row that is about something else.
  static const _cover = 40.0;

  /// The page narrower than this, the rest starts at the row's edge rather
  /// than under the track's name.
  static const _indentFrom = 520.0;

  String get _trackId => widget.item.listed.track.id;

  /// Brings the row into view, once it has been laid out unfolded.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.1,
      duration: Motion.reduced(context) ? Duration.zero : Motion.page,
      curve: Motion.enter,
      alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
    );
  });

  @override
  void initState() {
    super.initState();
    // Opened for this one, as from its track's menu.
    if (ref.read(unfoldedUpgradeProvider) == _trackId) _reveal();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final item = widget.item;
    final listed = item.listed;
    final status = item.status;
    final unfolded = ref.watch(
      unfoldedUpgradeProvider.select((id) => id == _trackId),
    );
    // Asked for from elsewhere while the page is open under something.
    ref.listen(unfoldedUpgradeProvider, (before, now) {
      if (now == _trackId && before != _trackId) _reveal();
    });
    final words = upgradeWords(
      status,
      now: ref.read(clockProvider)(),
      audio: item.audio,
      quietToo: true,
    );
    final still = Motion.reduced(context);

    // Beside the mark, where there is room: how far along a download is and
    // how fast, or else a word or two. The mark says it all to a screen reader.
    Widget? brief() {
      final transfer = status.isBusy ? status.stage?.transfer : null;
      if (transfer != null &&
          transfer.state == TransferState.downloading &&
          transfer.fraction != null) {
        return UpgradeProgress(transfer: transfer, wide: true);
      }
      final text = upgradeBrief(status, audio: item.audio);
      if (text == null) return null;
      final waiting =
          words?.tone == UpgradeTone.waiting ||
          words?.tone == UpgradeTone.quiet ||
          words?.tone == UpgradeTone.failed;
      return ExcludeSemantics(
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: waiting ? colors.textMuted : colors.textSecondary,
          ),
        ),
      );
    }

    final header = LayoutBuilder(
      builder: (context, constraints) {
        final aside = settledWidth(context, constraints.maxWidth) >= _indentFrom
            ? brief()
            : null;
        return InkWell(
          onTap: () =>
              ref.read(unfoldedUpgradeProvider.notifier).toggle(_trackId),
          borderRadius: BorderRadius.circular(Radii.card),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.sm,
              vertical: Space.xs,
            ),
            child: Row(
              children: [
                ArtImage(
                  source: listed.art,
                  size: _cover,
                  icon: Icons.music_note,
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        listed.track.title,
                        style: theme.textTheme.titleSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (listed.track.artist.isNotEmpty)
                        Text(
                          listed.track.artist,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                // Beside the mark, at the row's end, as long as it needs
                // to be and no longer.
                if (aside != null) ...[
                  const SizedBox(width: Space.md),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: aside,
                  ),
                ],
                const SizedBox(width: Space.md),
                if (words != null)
                  UpgradeMark(status: status, message: words.text),
                const SizedBox(width: Space.xs),
              ],
            ),
          ),
        );
      },
    );

    final rest = !unfolded
        ? const SizedBox(width: double.infinity)
        : LayoutBuilder(
            builder: (context, constraints) => Padding(
              padding: EdgeInsets.fromLTRB(
                settledWidth(context, constraints.maxWidth) >= _indentFrom
                    ? Space.sm + _cover + Space.md
                    : Space.sm,
                0,
                Space.sm,
                Space.sm,
              ),
              child: UpgradeDetail(listed: listed),
            ),
          );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      // Unfolded, the row and the rest of it are one thing, set apart.
      child: Material(
        color: unfolded ? colors.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Its track's menu, from a right click or held.
            ContextMenuArea(
              entries: (context) => TrackMenu.entries(context, ref, listed),
              subject: MenuSubject(
                title: listed.track.title,
                detail: Text(listed.track.artist),
                art: ArtImage(
                  source: listed.art,
                  size: 44,
                  icon: Icons.music_note,
                ),
              ),
              // Said as one thing, with whether it is unfolded.
              child: MergeSemantics(
                child: Semantics(expanded: unfolded, child: header),
              ),
            ),
            // With as little as can be to move, the rest is simply there.
            if (still)
              rest
            else
              AnimatedSize(
                duration: Motion.page,
                curve: Motion.enter,
                alignment: Alignment.topCenter,
                child: rest,
              ),
          ],
        ),
      ),
    );
  }
}
