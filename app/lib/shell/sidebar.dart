import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/wordmark.dart';
import 'package:modulo/widgets/art_image.dart' show artCorner;
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/track_row.dart' show CoverMark;

/// Which of the library the sidebar lists; everything when none is chosen.
enum SidebarShows {
  playlists('Playlists'),
  albums('Albums'),
  artists('Artists'),

  /// Albums downloaded to this device.
  downloaded('Downloaded');

  const SidebarShows(this.label);

  final String label;
}

/// How the sidebar's list is put in order.
enum SidebarOrder {
  recent('Recently added'),
  alphabetical('Alphabetical');

  const SidebarOrder(this.label);

  final String label;
}

/// How the sidebar is laid out, as the person left it on this device.
@immutable
class SidebarLayout {
  const SidebarLayout({
    this.width = defaultWidth,
    this.collapsed = false,
    this.order = SidebarOrder.recent,
  });

  static const defaultWidth = 300.0;
  static const narrowest = 240.0;
  static const widest = 440.0;

  /// The width when collapsed to covers.
  static const collapsedWidth = 72.0;

  /// Its edge dragged narrower than this, the sidebar folds to covers:
  /// halfway between folded and [narrowest], so it takes whichever of the
  /// two the pointer is nearer.
  static const foldAt = (collapsedWidth + narrowest) / 2;

  final double width;
  final bool collapsed;
  final SidebarOrder order;

  SidebarLayout copyWith({
    double? width,
    bool? collapsed,
    SidebarOrder? order,
  }) => SidebarLayout(
    width: width ?? this.width,
    collapsed: collapsed ?? this.collapsed,
    order: order ?? this.order,
  );
}

class SidebarLayoutNotifier extends Notifier<SidebarLayout> {
  static const _width = 'sidebar_width';
  static const _collapsed = 'sidebar_collapsed';
  static const _order = 'sidebar_order';

  @override
  SidebarLayout build() {
    final preferences = ref.read(sharedPreferencesProvider);
    return SidebarLayout(
      width: (preferences.getDouble(_width) ?? SidebarLayout.defaultWidth)
          .clamp(SidebarLayout.narrowest, SidebarLayout.widest),
      collapsed: preferences.getBool(_collapsed) ?? false,
      order:
          SidebarOrder.values.asNameMap()[preferences.getString(_order)] ??
          SidebarOrder.recent,
    );
  }

  /// While its edge is dragged to [wanted] from the sidebar's left: folded
  /// short of [SidebarLayout.foldAt], else that wide as far as it goes. Not
  /// saved until [save].
  void drag(double wanted) => state = wanted < SidebarLayout.foldAt
      ? state.copyWith(collapsed: true)
      : state.copyWith(
          collapsed: false,
          width: wanted.clamp(SidebarLayout.narrowest, SidebarLayout.widest),
        );

  /// Saves where a drag left it. Left folded, it unfolds again to
  /// [widthBefore], the width it had before the drag.
  void save({required double widthBefore}) {
    if (state.collapsed) state = state.copyWith(width: widthBefore);
    final preferences = ref.read(sharedPreferencesProvider);
    unawaited(preferences.setDouble(_width, state.width));
    unawaited(preferences.setBool(_collapsed, state.collapsed));
  }

  void collapse({required bool collapsed}) {
    state = state.copyWith(collapsed: collapsed);
    unawaited(
      ref.read(sharedPreferencesProvider).setBool(_collapsed, collapsed),
    );
  }

  void order(SidebarOrder order) {
    state = state.copyWith(order: order);
    unawaited(
      ref.read(sharedPreferencesProvider).setString(_order, order.name),
    );
  }
}

final sidebarLayoutProvider =
    NotifierProvider<SidebarLayoutNotifier, SidebarLayout>(
      SidebarLayoutNotifier.new,
    );

/// One thing in the library, as the sidebar lists it.
class _Item {
  const _Item({
    required this.title,
    required this.detail,
    required this.art,
    required this.place,
    required this.kind,
    this.added,
    this.pinned = false,
  });

  final String title;
  final String detail;
  final CollectionArt art;
  final Place place;
  final SidebarShows kind;
  final DateTime? added;

  /// Favourite songs, which stay at the top.
  final bool pinned;
}

/// The desktop's left side: where to go, and the library itself, always at
/// hand.
class Sidebar extends ConsumerStatefulWidget {
  const Sidebar({
    super.key,
    required this.selected,
    required this.onSelected,
    this.account = false,
  });

  /// Whether the account button is at its top, by the app's name: where
  /// the window's own buttons have the page's corner.
  final bool account;

  /// The window width below which the sidebar shows covers only.
  static const foldBelow = 1000.0;

  final Destination selected;
  final ValueChanged<Destination> onSelected;

  @override
  ConsumerState<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends ConsumerState<Sidebar> {
  SidebarShows? _shows;
  final _filter = TextEditingController();
  bool _filtering = false;

  /// While its edge is dragged: where the pointer would be with the sidebar
  /// at no width, so that the edge keeps to the point grabbed. Worked out
  /// from where the pointer is rather than added up from its moves, which
  /// lose what falls between frames or past the narrowest and widest.
  double? _dragOrigin;
  double _widthBefore = SidebarLayout.defaultWidth;

  void _startDrag(DragStartDetails details) {
    final shown = (context.findRenderObject()! as RenderBox).size.width;
    _dragOrigin = details.globalPosition.dx - shown;
    _widthBefore = ref.read(sidebarLayoutProvider).width;
  }

  void _drag(DragUpdateDetails details) {
    if (_dragOrigin case final origin?) {
      ref
          .read(sidebarLayoutProvider.notifier)
          .drag(details.globalPosition.dx - origin);
    }
  }

  void _endDrag() {
    if (_dragOrigin == null) return;
    _dragOrigin = null;
    ref.read(sidebarLayoutProvider.notifier).save(widthBefore: _widthBefore);
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  List<_Item> _items() {
    final favourites = ref.watch(favouritesProvider).value;
    final playlists = ref.watch(playlistsProvider).value ?? const [];
    final albums = ref.watch(albumsProvider).value ?? const [];
    final artists = ref.watch(libraryArtistsProvider).value ?? const [];
    final shows = _shows;
    // What is saved, not how a download is coming along, which would make
    // the whole list again each time it moved on.
    final saved = shows == SidebarShows.downloaded
        ? ref.watch(
            downloadsProvider.select((downloads) => downloads.savedAudio),
          )
        : null;
    bool showing(SidebarShows kind) => shows == null || shows == kind;

    final items = <_Item>[
      if (showing(SidebarShows.playlists))
        _Item(
          title: 'Favourite songs',
          detail: favourites == null
              ? 'Playlist'
              : 'Playlist · ${trackCount(favourites.length)}',
          art: const FavouritesArt(),
          place: const FavouritesPlace(),
          kind: SidebarShows.playlists,
          pinned: true,
        ),
      for (final playlist in playlists)
        if (showing(SidebarShows.playlists) ||
            (saved != null && saved.hasAllOfPlaylist(playlist.id)))
          _Item(
            title: playlist.name,
            detail: playlist.isOwner
                ? 'Playlist'
                : 'Playlist · ${playlist.owner}',
            art: playlist.art,
            place: PlaylistPlace(playlist.id),
            kind: SidebarShows.playlists,
          ),
      for (final album in albums)
        if (showing(SidebarShows.albums) ||
            (saved != null && saved.hasAllOf(album.id)))
          _Item(
            title: album.title,
            detail: 'Album · ${album.artist}',
            art: CoverArt(ArtSource.album(album.id)),
            place: AlbumPlace(
              catalogId: album.id,
              musicbrainzId: album.musicbrainzId,
            ),
            kind: SidebarShows.albums,
            added: album.addedAt,
          ),
      if (showing(SidebarShows.artists))
        for (final artist in artists)
          if (artist.following)
            _Item(
              title: artist.name,
              detail: 'Artist',
              art: PhotoArt(switch (artist.musicbrainzId) {
                final id? => ArtSource.artist(id),
                null => null,
              }),
              place: ArtistPlace(
                name: artist.name,
                catalogId: artist.id,
                musicbrainzId: artist.musicbrainzId,
              ),
              kind: SidebarShows.artists,
            ),
    ];

    final words = _filter.text.trim().toLowerCase();
    final shown = [
      for (final item in items)
        if (words.isEmpty ||
            item.title.toLowerCase().contains(words) ||
            item.detail.toLowerCase().contains(words))
          item,
    ];
    final pinned = [
      for (final item in shown)
        if (item.pinned) item,
    ];
    final rest = [
      for (final item in shown)
        if (!item.pinned) item,
    ];
    switch (ref.watch(sidebarLayoutProvider).order) {
      case SidebarOrder.alphabetical:
        rest.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      case SidebarOrder.recent:
        // Playlists as the server lists them, then albums newest first,
        // then artists.
        rest.sort((a, b) {
          if (a.kind != b.kind) return a.kind.index.compareTo(b.kind.index);
          return (b.added ?? DateTime(0)).compareTo(a.added ?? DateTime(0));
        });
    }
    return [...pinned, ...rest];
  }

  @override
  Widget build(BuildContext context) {
    final layout = ref.watch(sidebarLayoutProvider);
    final change = ref.read(sidebarLayoutProvider.notifier);
    // In a narrow window it folds to covers whatever was chosen, leaving the
    // page room.
    final narrow = MediaQuery.sizeOf(context).width < Sidebar.foldBelow;
    final collapsed = layout.collapsed || narrow;
    final width = collapsed ? SidebarLayout.collapsedWidth : layout.width;
    return SizedBox(
      width: width,
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // At the top of the window, where nothing is pressed,
                    // it moves the window.
                    if (widget.account && collapsed)
                      const WindowDragArea(
                        child: Padding(
                          padding: EdgeInsets.only(top: Space.sm),
                          child: Center(child: AccountButton()),
                        ),
                      )
                    else if (widget.account)
                      const WindowDragArea(
                        child: Row(
                          children: [
                            Expanded(child: _Wordmark()),
                            Padding(
                              padding: EdgeInsets.only(
                                top: Space.xs,
                                right: Space.md,
                              ),
                              child: AccountButton(size: 28),
                            ),
                          ],
                        ),
                      )
                    else if (!collapsed)
                      const _Wordmark(),
                    // Each answers to the panel's edges, with no gap.
                    _NavItem(
                      destination: Destination.home,
                      selected: widget.selected == Destination.home,
                      collapsed: collapsed,
                      above: collapsed ? Space.sm : 0,
                      onTap: () => widget.onSelected(Destination.home),
                    ),
                    _NavItem(
                      destination: Destination.search,
                      selected: widget.selected == Destination.search,
                      collapsed: collapsed,
                      below: Space.sm,
                      onTap: () => widget.onSelected(Destination.search),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Space.sm),
              Expanded(
                child: _Panel(
                  child: _Library(
                    collapsed: collapsed,
                    selected: widget.selected == Destination.library,
                    onLibrary: () => widget.onSelected(Destination.library),
                    onCollapse: narrow
                        ? null
                        : () => change.collapse(collapsed: !collapsed),
                    shows: _shows,
                    onShows: (shows) =>
                        setState(() => _shows = shows == _shows ? null : shows),
                    filter: _filter,
                    filtering: _filtering,
                    onFiltering: () => setState(() {
                      _filtering = !_filtering;
                      if (!_filtering) _filter.clear();
                    }),
                    onFilterChanged: () => setState(() {}),
                    items: _items(),
                  ),
                ),
              ),
            ],
          ),
          // Folded or not, so that a drag goes on across the fold: dragged
          // in past halfway to covers it folds, and back out it unfolds.
          if (!narrow)
            Positioned(
              top: 0,
              bottom: 0,
              right: -4,
              width: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  // From where the button went down, not where the drag
                  // was recognised a pixel or two on.
                  dragStartBehavior: DragStartBehavior.down,
                  onHorizontalDragStart: _startDrag,
                  onHorizontalDragUpdate: _drag,
                  onHorizontalDragEnd: (_) => _endDrag(),
                  onHorizontalDragCancel: _endDrag,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A rounded panel, as the sidebar's parts and the page sit in.
class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: ModuloColors.of(context).panel,
    borderRadius: BorderRadius.circular(Radii.panel),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 6 + Space.sm, 16, 10),
    // Not pressed, so that the window is moved from it.
    child: const IgnorePointer(child: ExcludeSemantics(child: Wordmark())),
  );
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.collapsed,
    required this.onTap,
    this.above = 0,
    this.below = 0,
  });

  final Destination destination;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;

  /// Room above and below, inside it: at the panel's edge it reaches the
  /// edge, where the panel rounds its corners.
  final double above;
  final double below;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final color = selected ? theme.colorScheme.onSurface : colors.textSecondary;
    final icon = Icon(
      selected ? destination.selectedIcon : destination.icon,
      color: color,
      size: 26,
    );
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            collapsed ? 0 : 20,
            10 + above,
            collapsed ? 0 : 20,
            10 + below,
          ),
          child: collapsed
              ? Tooltip(
                  message: destination.label,
                  child: Center(child: icon),
                )
              : Row(
                  children: [
                    icon,
                    const SizedBox(width: Space.lg),
                    Text(
                      destination.label,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: color,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// How tall a cover's row is in the folded sidebar, and the library's above
/// them.
const _foldedRow = 48 + 2 * Space.sm;

/// The library, in the sidebar: what to show of it, and the list.
class _Library extends ConsumerWidget {
  const _Library({
    required this.collapsed,
    required this.selected,
    required this.onLibrary,
    required this.onCollapse,
    required this.shows,
    required this.onShows,
    required this.filter,
    required this.filtering,
    required this.onFiltering,
    required this.onFilterChanged,
    required this.items,
  });

  final bool collapsed;

  /// Whether the library's own page is on screen.
  final bool selected;
  final VoidCallback onLibrary;

  /// Folds the library away or back; `null` where the window is too
  /// narrow to unfold it.
  final VoidCallback? onCollapse;
  final SidebarShows? shows;
  final ValueChanged<SidebarShows> onShows;
  final TextEditingController filter;
  final bool filtering;
  final VoidCallback onFiltering;
  final VoidCallback onFilterChanged;
  final List<_Item> items;

  Future<void> _newPlaylist(BuildContext context, WidgetRef ref) async {
    final name = await askPlaylistName(
      context,
      title: 'New playlist',
      action: 'Create',
    );
    if (name == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final playlist = await ref.read(playlistEditorProvider).create(name);
      openInLibrary(ref, PlaylistPlace(playlist.id));
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final (current, playing) = ref.watch(
      playbackProvider.select((state) => (state.current, state.playing)),
    );
    // Whether what is playing is from [item], and if so, whether it plays
    // or is paused.
    bool? markOf(_Item item) =>
        current != null && isPlayedFrom(current, item.place) ? playing : null;
    // Nothing is saved where nothing can be, as in a web browser.
    final downloadsAvailable = ref.watch(downloadsAvailableProvider);
    final order = ref.watch(sidebarLayoutProvider).order;
    final libraryIcon = Icon(
      selected ? Icons.library_music : Icons.library_music_outlined,
      color: selected ? theme.colorScheme.onSurface : colors.textSecondary,
    );
    // The icon leads to the library's page, folded or not, as Home's and
    // Search's do to theirs; the chevron folds and unfolds.
    if (collapsed) {
      // Across the whole column and rounded, as the covers below are.
      Widget tile({
        required String tooltip,
        required double height,
        required VoidCallback onTap,
        required Widget icon,
        bool? selected,
      }) => Semantics(
        button: true,
        selected: selected,
        child: Tooltip(
          message: tooltip,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(Radii.cover),
            child: SizedBox(
              height: height,
              child: Center(child: icon),
            ),
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tile(
            tooltip: 'Your library',
            height: _foldedRow,
            onTap: onLibrary,
            icon: libraryIcon,
            selected: selected,
          ),
          if (onCollapse case final unfold?)
            tile(
              tooltip: 'Show your library',
              height: 40,
              onTap: unfold,
              icon: Icon(
                Icons.chevron_right,
                size: 20,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          // Every cover, scrolled by the wheel or a finger, with no scroll
          // bar: there is no room for one beside them.
          Expanded(
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context)
                  .copyWith(scrollbars: false),
              child: ListView(
                padding: const EdgeInsets.only(bottom: Space.sm),
                children: [
                  for (final item in items)
                    Tooltip(
                      message: item.title,
                      child: InkWell(
                        onTap: () => openInLibrary(ref, item.place),
                        borderRadius: BorderRadius.circular(Radii.cover),
                        child: SizedBox(
                          height: _foldedRow,
                          child: Center(
                            child: _MarkedArt(
                              art: item.art,
                              playing: markOf(item),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    final heading = Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onLibrary,
            borderRadius: BorderRadius.circular(Radii.cover),
            child: Row(
              children: [
                Padding(padding: const EdgeInsets.all(12), child: libraryIcon),
                Expanded(
                  child: Text(
                    'Your library',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: selected
                          ? theme.colorScheme.onSurface
                          : colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Playlists and music from links are kept on the server.
        PopupMenuButton<VoidCallback>(
          tooltip: 'Add to your library',
          enabled: ref.watch(onlineProvider),
          icon: const Icon(Icons.add),
          onSelected: (run) => run(),
          itemBuilder: (context) => [
            PopupMenuItem(
              value: () => _newPlaylist(context, ref),
              child: const Text('New playlist'),
            ),
            PopupMenuItem(
              value: () => showAddFromLink(context),
              child: const Text('Add from a link'),
            ),
          ],
        ),
        IconButton(
          tooltip: 'Fold your library away',
          iconSize: 20,
          onPressed: onCollapse,
          icon: const Icon(Icons.chevron_left),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
          child: heading,
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
            horizontal: Space.lg,
            vertical: Space.sm,
          ),
          child: Row(
            children: [
              for (final kind in SidebarShows.values)
                if (kind != SidebarShows.downloaded || downloadsAvailable) ...[
                  ChoiceChip(
                    label: Text(kind.label),
                    selected: shows == kind,
                    labelStyle: theme.textTheme.labelMedium?.copyWith(
                      fontSize: 13,
                      color: shows == kind ? Palette.panel : Palette.text,
                    ),
                    selectedColor: Palette.text,
                    backgroundColor: Palette.selected,
                    onSelected: (_) => onShows(kind),
                  ),
                  const SizedBox(width: Space.sm),
                ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: filtering ? 'Stop filtering' : 'Filter your library',
                isSelected: filtering,
                iconSize: 20,
                onPressed: onFiltering,
                icon: const Icon(Icons.search),
                selectedIcon: const Icon(Icons.search_off),
              ),
              if (filtering)
                Expanded(
                  child: Shortcuts(
                    shortcuts: const {
                      SingleActivator(LogicalKeyboardKey.escape):
                          DismissIntent(),
                    },
                    child: Actions(
                      actions: {
                        DismissIntent: CallbackAction<DismissIntent>(
                          onInvoke: (_) {
                            onFiltering();
                            return null;
                          },
                        ),
                      },
                      child: TextField(
                        controller: filter,
                        autofocus: true,
                        onChanged: (_) => onFilterChanged(),
                        style: theme.textTheme.bodyMedium,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Filter your library',
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: Space.md,
                            vertical: Space.sm,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // Beside the filter, only its icon; otherwise its words give
              // way, in a narrow sidebar or large text.
              Flexible(
                flex: filtering ? 0 : 1,
                child: PopupMenuButton<SidebarOrder>(
                  tooltip: 'Order your library',
                  initialValue: order,
                  onSelected: ref.read(sidebarLayoutProvider.notifier).order,
                  itemBuilder: (context) => [
                    for (final option in SidebarOrder.values)
                      CheckedPopupMenuItem(
                        value: option,
                        checked: option == order,
                        child: Text(option.label),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!filtering)
                          Flexible(
                            child: Text(
                              order.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        const SizedBox(width: Space.xs),
                        Icon(Icons.sort, size: 18, color: colors.textSecondary),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(Space.lg),
                  child: Text(
                    filter.text.isEmpty
                        ? 'Nothing here yet. Albums you add, playlists you '
                              'make and artists you follow are listed here.'
                        : 'Nothing in your library matches.',
                    style: theme.textTheme.bodySmall,
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(
                    Space.sm,
                    0,
                    Space.sm,
                    Space.sm,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, index) => _LibraryRow(
                    item: items[index],
                    playing: markOf(items[index]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _LibraryRow extends ConsumerWidget {
  const _LibraryRow({required this.item, required this.playing});

  final _Item item;

  /// Whether what is playing is from it, and if so, whether it plays or
  /// is paused; `null` if it is not.
  final bool? playing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return InkWell(
      onTap: () => openInLibrary(ref, item.place),
      borderRadius: BorderRadius.circular(Radii.cover),
      child: Padding(
        padding: const EdgeInsets.all(Space.sm),
        child: Row(
          children: [
            _MarkedArt(art: item.art, playing: playing),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: playing != null ? colors.accent : null,
                    ),
                  ),
                  Text(
                    item.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A cover in the sidebar, with the mark of what is playing over it, as a
/// track's row has, while what plays is from it: [playing] says whether it
/// plays or is paused, and `null` that it is not from it.
class _MarkedArt extends StatelessWidget {
  const _MarkedArt({required this.art, required this.playing});

  final CollectionArt art;
  final bool? playing;

  static const _size = 48.0;

  @override
  Widget build(BuildContext context) {
    final cover = CollectionArtView(art: art, size: _size);
    final playing = this.playing;
    if (playing == null) return cover;
    final mark = CoverMark(child: PlayingBars(playing: playing));
    return Stack(
      children: [
        cover,
        Positioned.fill(
          child: art is PhotoArt
              ? ClipOval(child: mark)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(artCorner(_size)),
                  child: mark,
                ),
        ),
      ],
    );
  }
}
