import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/upgrade.dart';
import 'package:modulo/features/upgrades/upgrade_parts.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/collection_page.dart';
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

/// The upgrades the signed-in person asked for: those under way, those
/// waiting, and those that ended in the last week. Each unfolds, where it
/// is, into its steps, the copies found for it, and what can be done about
/// it.
class UpgradesPage extends ConsumerWidget {
  const UpgradesPage({super.key});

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
    final colors = ModuloColors.of(context);
    final online = ref.watch(onlineProvider);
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

    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.textSecondary,
        ),
      ),
    );

    // A few words over the rows they are about, and the rows as they are:
    // a list, not cards.
    List<Widget> group(String title, List<UpgradeItem> items) => [
      Padding(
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
      ),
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.lg,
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
                          'Looking for better audio is the server\'s doing. '
                          'What you asked for shows here once it can be '
                          'reached.',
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
                            'None in the last week. Find better audio for a '
                            "song from its menu, or for an album from its "
                            "page's menu.",
                          ),
                        if (underWay.isNotEmpty)
                          ...group('Under way', underWay),
                        if (waiting.isNotEmpty) ...group('Waiting', waiting),
                        if (ended.isNotEmpty)
                          ...group('Ended this week', ended),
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

/// An upgrade in the list: the track, and in a line how its upgrade
/// stands. Pressed, it unfolds into the rest, and folds again.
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
    final unfolded = ref.watch(
      unfoldedUpgradeProvider.select((id) => id == _trackId),
    );
    // Asked for from elsewhere while the page is open under something.
    ref.listen(unfoldedUpgradeProvider, (before, now) {
      if (now == _trackId && before != _trackId) _reveal();
    });
    final words = upgradeWords(
      item.status,
      now: ref.read(clockProvider)(),
      audio: item.audio,
      quietToo: true,
    );
    final fraction = item.status.isBusy
        ? item.status.stage?.transfer?.fraction
        : null;
    final still = Motion.reduced(context);

    final header = InkWell(
      onTap: () => ref.read(unfoldedUpgradeProvider.notifier).toggle(_trackId),
      borderRadius: BorderRadius.circular(Radii.card),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.sm,
          vertical: Space.xs,
        ),
        child: Row(
          children: [
            ArtImage(source: listed.art, size: _cover, icon: Icons.music_note),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.rich(
                    TextSpan(
                      text: listed.track.title,
                      children: [
                        if (listed.track.artist.isNotEmpty)
                          TextSpan(
                            text: '  ${listed.track.artist}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    style: theme.textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (words != null) UpgradeWordsText(words),
                  if (fraction != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: LinearProgressIndicator(
                        value: fraction,
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: Space.sm),
            AnimatedRotation(
              turns: unfolded ? 0.5 : 0,
              duration: still ? Duration.zero : Motion.page,
              curve: Motion.enter,
              child: Icon(
                Icons.expand_more,
                size: 20,
                color: colors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );

    final rest = !unfolded
        ? const SizedBox(width: double.infinity)
        : LayoutBuilder(
            builder: (context, constraints) => Padding(
              padding: EdgeInsets.fromLTRB(
                constraints.maxWidth >= _indentFrom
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
            // Said as one thing, with whether it is unfolded.
            MergeSemantics(
              child: Semantics(expanded: unfolded, child: header),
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
