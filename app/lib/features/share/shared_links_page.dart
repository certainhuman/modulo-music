import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/skeleton.dart';

/// Whether an administrator is looking at everyone's links rather than
/// their own.
class EveryonesLinks extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return false;
  }

  void set(bool everyone) => state = everyone;
}

final everyonesLinksProvider = NotifierProvider<EveryonesLinks, bool>(
  EveryonesLinks.new,
);

/// The share links the signed-in person made, newest first, and for an
/// administrator everyone's. On a phone each row unfolds, where it is, into
/// how long it lasts and taking it back; on a desktop each has a menu of
/// the same, as the app's other rows do. A link is copied when it is made:
/// the server keeps none, so one cannot be copied again here.
class SharedLinksPage extends ConsumerWidget {
  const SharedLinksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final online = ref.watch(onlineProvider);
    final isAdmin =
        ref.watch(sessionProvider.select((s) => s.value?.user.isAdmin)) ??
        false;
    final everyone = isAdmin && ref.watch(everyonesLinksProvider);
    final links = ref.watch(shareLinksProvider(everyone));
    final items = links.value;

    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.textSecondary,
        ),
      ),
    );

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
                            'Shared links',
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ),
                      if (isAdmin)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Space.xs),
                          child: FilterChips<bool>(
                            values: const [false, true],
                            selected: everyone,
                            label: (all) => all ? 'Everyone' : 'Mine',
                            onSelected: (all) => ref
                                .read(everyonesLinksProvider.notifier)
                                .set(all),
                          ),
                        ),
                      if (!online)
                        note(
                          'Links live on the server. They show here once '
                          "it's reachable.",
                        )
                      else if (items == null)
                        switch (links) {
                          AsyncError(:final error) => note('$error'),
                          _ => const Padding(
                            padding: EdgeInsets.only(top: Space.lg),
                            child: SkeletonRows(count: 3),
                          ),
                        }
                      else if (items.isEmpty)
                        note(
                          'No links yet. Share a song, album or playlist '
                          'from its menu; anyone with the link can listen.',
                        )
                      else
                        for (final link in items)
                          _LinkRow(
                            key: ValueKey(link.id),
                            link: link,
                            everyone: everyone,
                          ),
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

/// A link in the list: what it is to, how long it has left, and how often
/// it was opened. Pressed on a phone, it unfolds into how long it lasts and
/// taking it back, and folds again; on a desktop, pressed or right-clicked,
/// its menu opens where it was pressed, as from its "…".
///
/// Unfolded on a desktop, as the link just made is, it is only lit.
class _LinkRow extends ConsumerStatefulWidget {
  const _LinkRow({super.key, required this.link, required this.everyone});

  final ShareLink link;
  final bool everyone;

  @override
  ConsumerState<_LinkRow> createState() => _LinkRowState();
}

class _LinkRowState extends ConsumerState<_LinkRow> {
  static const _cover = 40.0;

  /// The page narrower than this, the rest starts at the row's edge rather
  /// than under the name.
  static const _indentFrom = 520.0;

  bool _busy = false;

  /// The length just chosen, shown until the server's answer comes.
  ShareLength? _picked;

  /// Where a press began, for its menu to open there.
  Offset? _pressedAt;

  ShareLink get _link => widget.link;

  @override
  void didUpdateWidget(_LinkRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.link.expiresAt != widget.link.expiresAt) _picked = null;
  }

  Future<void> _change(ShareLength length) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _picked = length;
    });
    try {
      await ref.read(serverApiProvider).changeShareLink(_link.id, length);
    } on ServerException catch (error) {
      sayRefusal(messenger, error);
      if (mounted) setState(() => _picked = null);
    }
    ref.invalidate(shareLinksProvider);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _revoke() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await ref.read(serverApiProvider).revokeShareLink(_link.id);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('"${_link.title}" is no longer shared')),
        );
    } on ServerException catch (error) {
      sayRefusal(messenger, error);
    }
    ref.invalidate(shareLinksProvider);
    if (mounted) setState(() => _busy = false);
  }

  /// How long the link lasts: the length just chosen, or what it was last
  /// made to last, as near as can be told.
  ShareLength _length(DateTime now) => _picked ?? lengthOf(_link, now);

  /// What the link is to, in the app: its album, the song's album, or its
  /// playlist where it is one's own to look at.
  Place? get _place => switch (_link.kind) {
    ShareKind.album => AlbumPlace(catalogId: _link.itemId),
    ShareKind.song => switch ((_link.albumId, _link.releaseGroupId)) {
      (final album?, _) => AlbumPlace(catalogId: album),
      (null, final group?) => AlbumPlace(musicbrainzId: group),
      _ => null,
    },
    ShareKind.playlist => widget.everyone ? null : PlaylistPlace(_link.itemId),
  };

  /// The link's menu on a desktop: how long it lasts, beside it; going to
  /// what it is to; and turning it off.
  List<MenuEntry> _entries(BuildContext context) {
    final online = ref.read(onlineProvider);
    final isAdmin = ref.read(sessionProvider).value?.user.isAdmin ?? false;
    final now = ref.read(clockProvider)();
    final place = _place;
    return [
      MenuChooser(
        'Lasts',
        icon: Icons.schedule,
        enabled: online && !_busy,
        // Only a desktop has this menu.
        run: () {},
        flush: true,
        chooser: (context, close) => ShareLengthChooser(
          lengths: shareLengths(isAdmin: isAdmin),
          current: _length(now),
          onChosen: (length) {
            close();
            if (length != _length(ref.read(clockProvider)())) _change(length);
          },
        ),
      ),
      if (place != null)
        MenuAction(
          _link.kind == ShareKind.playlist ? 'Go to playlist' : 'Go to album',
          () => openPlace(ref, place),
          icon: _link.kind == ShareKind.playlist
              ? Icons.queue_music
              : Icons.album_outlined,
        ),
      const MenuDivider(),
      MenuAction(
        'Turn off',
        _revoke,
        icon: Icons.link_off,
        enabled: online && !_busy,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final link = _link;
    final unfolded = ref.watch(
      unfoldedShareLinkProvider.select((id) => id == link.id),
    );
    final online = ref.watch(onlineProvider);
    final isAdmin =
        ref.watch(sessionProvider.select((s) => s.value?.user.isAdmin)) ??
        false;
    final now = ref.read(clockProvider)();
    final kind = switch (link.kind) {
      ShareKind.song => 'Song',
      ShareKind.album => 'Album',
      ShareKind.playlist => 'Playlist',
    };
    final opened = switch (link.openedCount) {
      0 => null,
      1 => 'opened once',
      final n => 'opened $n times',
    };
    final line = [
      if (widget.everyone && link.owner != null) link.owner!,
      kind,
      if (link.artist case final artist? when artist.isNotEmpty) artist,
      ?opened,
    ].join(' · ');
    final left = timeLeft(link, now);
    final still = Motion.reduced(context);
    final desktop = !isPhone(context);

    final header = InkWell(
      onTapDown: desktop
          ? (details) => _pressedAt = details.globalPosition
          : null,
      onTap: desktop
          ? () {
              showMenuAt(context, _pressedAt ?? centerOf(context), _entries);
              _pressedAt = null;
            }
          : () => ref.read(unfoldedShareLinkProvider.notifier).toggle(link.id),
      onSecondaryTapUp: desktop
          ? (details) => showMenuAt(context, details.globalPosition, _entries)
          : null,
      borderRadius: BorderRadius.circular(Radii.card),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          Space.sm,
          Space.xs,
          desktop ? 0 : Space.sm,
          Space.xs,
        ),
        child: Row(
          children: [
            ArtImage(
              source: link.art,
              size: _cover,
              icon: link.kind == ShareKind.playlist
                  ? Icons.queue_music
                  : Icons.music_note,
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    link.title,
                    style: theme.textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    line,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            Text(
              left,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(width: Space.xs),
          ],
        ),
      ),
    );

    final rest = !unfolded || desktop
        ? const SizedBox(width: double.infinity)
        : LayoutBuilder(
            builder: (context, constraints) => Padding(
              padding: EdgeInsets.fromLTRB(
                settledWidth(context, constraints.maxWidth) >= _indentFrom
                    ? Space.sm + _cover + Space.md - Space.lg
                    : 0,
                0,
                Space.sm,
                Space.sm,
              ),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  FilterChips<ShareLength>(
                    values: [
                      ShareLength.day,
                      ShareLength.week,
                      ShareLength.month,
                      if (isAdmin) ShareLength.forever,
                    ],
                    selected: _length(now),
                    label: (length) => length.label,
                    onSelected: (length) {
                      if (!_busy && online) _change(length);
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: Space.lg),
                    child: Tooltip(
                      message: 'Turn off this link for everyone',
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _busy || !online ? null : _revoke,
                        child: const Text('Turn off'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      child: Material(
        color: unfolded ? colors.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (desktop)
              // Its menu from the keyboard too, as on Windows.
              CallbackShortcuts(
                bindings: {
                  for (final key in contextMenuKeys)
                    key: () => showMenuAt(context, centerOf(context), _entries),
                },
                child: Row(
                  children: [
                    Expanded(child: MergeSemantics(child: header)),
                    MoreButton(
                      entries: _entries,
                      tooltip: 'Link options',
                      compact: true,
                    ),
                    const SizedBox(width: Space.xs),
                  ],
                ),
              )
            else
              MergeSemantics(
                child: Semantics(expanded: unfolded, child: header),
              ),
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
