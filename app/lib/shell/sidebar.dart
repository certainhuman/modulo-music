import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/collections/collection_shelves.dart';
import 'package:modulo/features/collections/collections_state.dart';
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
import 'package:modulo/widgets/art_image.dart' show CoverShade;
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/widgets/track_row.dart' show CoverMark;
import 'package:modulo/features/artist/artist_actions.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// Which of the library the sidebar lists; everything when none is chosen.
enum SidebarShows {
  playlists('Playlists'),
  albums('Albums'),
  artists('Artists'),
  collections('Collections'),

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

/// While the sidebar folds or unfolds, how the width of the page beside it
/// is changing: see [SettlingWidth].
final sidebarFoldingProvider = Provider<ValueNotifier<WidthChange>>((ref) {
  final folding = ValueNotifier(WidthChange.none);
  ref.onDispose(folding.dispose);
  return folding;
});

/// One thing in the library, as the sidebar lists it.
class _Item {
  const _Item({
    required this.title,
    required this.detail,
    required this.art,
    required this.place,
    required this.kind,
    this.menu,
    this.added,
    this.pinned = false,
  });

  /// What a right click or the menu key on its row offers.
  final MenuEntries? menu;

  final String title;
  final String detail;
  final CollectionArt art;
  final Place place;
  final SidebarShows kind;
  final DateTime? added;

  /// Favorite songs, which stay at the top.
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

  /// How wide it is unfolded: what it folds from, and unfolds to.
  late double _unfolded = ref.read(sidebarLayoutProvider).width;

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
    final favorites = ref.watch(favoritesProvider).value;
    final playlists = ref.watch(playlistsProvider).value ?? const [];
    final collections = ref.watch(collectionsProvider).value ?? const [];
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
    final keptCollections = shows == SidebarShows.downloaded
        ? ref.watch(
            downloadsProvider.select(
              (downloads) => downloads.collections.keys.toSet(),
            ),
          )
        : const <String>{};

    final items = <_Item>[
      if (showing(SidebarShows.playlists))
        _Item(
          title: 'Favorite songs',
          detail: favorites == null
              ? 'Playlist'
              : 'Playlist · ${trackCount(favorites.length)}',
          art: const FavoritesArt(),
          place: const FavoritesPlace(),
          kind: SidebarShows.playlists,
          menu: (context) => favoritesMenu(context, ref),
          pinned: true,
        ),
      for (final collection in collections)
        if (showing(SidebarShows.collections) ||
            keptCollections.contains(collection.id))
          _Item(
            title: collection.name,
            detail: collection.isOwner
                ? 'Collection'
                : 'Collection · ${collection.owner}',
            art: collection.art,
            place: CollectionPlace(collection.id),
            kind: SidebarShows.collections,
            menu: (context) => collectionMenu(context, ref, collection),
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
            menu: (context) => playlistMenu(context, ref, playlist),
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
            menu: (context) => albumMenu(context, ref, album),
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
              menu: (context) => artistMenu(
                context,
                ref,
                ArtistPlace(
                  name: artist.name,
                  catalogId: artist.id,
                  musicbrainzId: artist.musicbrainzId,
                ),
                following: artist.following,
              ),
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
    // Kept while it is folded, so that the width a drag that folded it
    // saves as it ends does not move it on its way.
    if (!collapsed) _unfolded = layout.width;
    final unfolded = _unfolded;
    final items = _items();
    return _Folding(
      folded: collapsed,
      unfolded: unfolded,
      page: ref.read(sidebarFoldingProvider),
      builder: (context, fold) {
        final width = fold.lerp(unfolded, SidebarLayout.collapsedWidth);
        // As wide as it is unfolded until it is folded, and cut off at its
        // edge on the way: nothing in it is laid out again as it narrows
        // or widens.
        final laidOut = fold.restsFolded
            ? SidebarLayout.collapsedWidth
            : unfolded;
        // The account rides the sidebar's edge, from the end of the app's
        // name to the top of the folded column.
        final account = Transform.translate(
          offset: Offset(width - laidOut, 0),
          child: Padding(
            padding: EdgeInsets.only(
              top: fold.lerp(Space.xs, Space.sm),
              right: fold.lerp(Space.md, Space.lg),
            ),
            child: AccountButton(size: fold.lerp(28, _accountFolded)),
          ),
        );
        return SizedBox(
          width: width,
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Panel(
                    laidOut: laidOut,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // At the top of the window, where nothing is
                        // pressed, it moves the window. Folded, the account
                        // is all there is there; its name gives way to it.
                        if (widget.account)
                          WindowDragArea(
                            child: Stack(
                              alignment: Alignment.centerRight,
                              children: [
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    fold.unfoldedOnly(
                                      const _Wordmark(),
                                      collapses: true,
                                    ),
                                    SizedBox(
                                      height:
                                          fold.moved *
                                          (Space.sm +
                                              _accountFolded +
                                              2 * Space.xs),
                                    ),
                                  ],
                                ),
                                account,
                              ],
                            ),
                          )
                        else
                          fold.unfoldedOnly(const _Wordmark(), collapses: true),
                        // Each answers to the panel's edges, with no gap.
                        _NavItem(
                          destination: Destination.home,
                          selected: widget.selected == Destination.home,
                          fold: fold,
                          above: fold.lerp(0, Space.sm),
                          onTap: () => widget.onSelected(Destination.home),
                        ),
                        _NavItem(
                          destination: Destination.search,
                          selected: widget.selected == Destination.search,
                          fold: fold,
                          below: Space.sm,
                          onTap: () => widget.onSelected(Destination.search),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Space.sm),
                  Expanded(
                    child: _Panel(
                      laidOut: laidOut,
                      child: _Library(
                        fold: fold,
                        selected: widget.selected == Destination.library,
                        onLibrary: () => widget.onSelected(Destination.library),
                        onCollapse: narrow
                            ? null
                            : () => change.collapse(collapsed: !collapsed),
                        shows: _shows,
                        onShows: (shows) => setState(
                          () => _shows = shows == _shows ? null : shows,
                        ),
                        filter: _filter,
                        filtering: _filtering,
                        onFiltering: () => setState(() {
                          _filtering = !_filtering;
                          if (!_filtering) _filter.clear();
                        }),
                        onFilterChanged: () => setState(() {}),
                        items: items,
                      ),
                    ),
                  ),
                ],
              ),
              // Folded or not, so that a drag goes on across the fold:
              // dragged in past halfway to covers it folds, and back out it
              // unfolds.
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
                      // From where the button went down, not where the
                      // drag was recognized a pixel or two on.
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
      },
    );
  }
}

/// How big the account's picture is at the top of the folded sidebar; 4
/// more around it on each side can be pressed.
const _accountFolded = 32.0;

/// Eases the sidebar between unfolded and folded in one movement, as
/// [builder] lays it out at each point on the way. With as little as can
/// be to move, it is at once.
class _Folding extends StatefulWidget {
  const _Folding({
    required this.folded,
    required this.unfolded,
    required this.page,
    required this.builder,
  });

  final bool folded;

  /// How wide the sidebar is unfolded.
  final double unfolded;

  /// Told, frame by frame, how the width of the page beside the sidebar is
  /// changing: see [SettlingWidth].
  final ValueNotifier<WidthChange> page;
  final Widget Function(BuildContext context, _Fold fold) builder;

  /// How long the whole of it takes.
  static const duration = Duration(milliseconds: 400);

  @override
  State<_Folding> createState() => _FoldingState();
}

class _FoldingState extends State<_Folding>
    with SingleTickerProviderStateMixin {
  late final _fold = AnimationController(
    vsync: this,
    duration: _Folding.duration,
    value: widget.folded ? 1 : 0,
  )..addListener(_tellPage);

  @override
  void initState() {
    super.initState();
    // Over what a sidebar gone mid-way, as the window narrowed to a
    // phone's, last told it.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tellPage();
    });
  }

  /// How wide the sidebar was as it set off.
  late double _from = _width(widget);

  double _width(_Folding widget) => _Fold(
    _fold.value,
    folded: widget.folded,
  ).lerp(widget.unfolded, SidebarLayout.collapsedWidth);

  /// The page grows as much as the sidebar shrinks.
  void _tellPage() {
    final ends = widget.folded ? SidebarLayout.collapsedWidth : widget.unfolded;
    final change = _Fold(_fold.value, folded: widget.folded).atRest
        ? WidthChange.none
        : WidthChange(toCome: _width(widget) - ends, all: _from - ends);
    if (widget.page.value == change) return;
    // Not while the screen is being built, when the page cannot be built
    // again: just after.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tellPage();
      });
      return;
    }
    widget.page.value = change;
  }

  @override
  void didUpdateWidget(covariant _Folding old) {
    super.didUpdateWidget(old);
    if (old.folded == widget.folded) return;
    _from = _width(old);
    final to = widget.folded ? 1.0 : 0.0;
    if (Motion.reduced(context)) {
      _fold.value = to;
    } else {
      unawaited(_fold.animateTo(to));
    }
  }

  @override
  void dispose() {
    _fold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _fold,
    builder: (context, _) =>
        widget.builder(context, _Fold(_fold.value, folded: widget.folded)),
  );
}

/// Where the sidebar is between unfolded, at 0, and folded, at 1, and so
/// how it is laid out and what of it shows.
///
/// Its width, and the heights and places that differ between the two, go
/// from the one to the other in one eased movement, [moved] of the way.
/// What only the unfolded sidebar has, such as the words beside the icons,
/// fades out before that movement and back in after it; what only the
/// folded one has fades in at its end and out at its start. The icons and
/// covers are the same all the way, never faded: they keep their places,
/// give or take the few pixels between where the one and the other has
/// them. At rest only the one layout is there, to press and to be told of.
@immutable
class _Fold {
  const _Fold(this.at, {required this.folded});

  /// From 0, unfolded, to 1, folded.
  final double at;

  /// Whether it is folded, or on its way there.
  final bool folded;

  /// It sets off gently as the words go, and settles gently.
  static const _moves = Interval(0.15, 1, curve: Curves.easeInOutCubic);

  /// The unfolded sidebar's words fade, slowly enough to be seen to, and
  /// are as good as gone by the time its edge reaches any of them; the
  /// folded one's chevron fades in as it settles. The other way about as
  /// it unfolds.
  static const _unfoldedGoes = Interval(0, 0.4, curve: Curves.easeInOut);
  static const _foldedComes = Interval(0.6, 1, curve: Curves.easeInOut);

  bool get atRest => at == 0 || at == 1;
  bool get restsFolded => at == 1;

  /// How far it has moved from unfolded to folded.
  double get moved => _moves.transform(at);

  /// [unfolded] as far from it towards [folded] as it has moved.
  double lerp(double unfolded, double folded) =>
      lerpDouble(unfolded, folded, moved)!;

  /// [child], which only the unfolded sidebar has; with [collapses], its
  /// height goes as the sidebar narrows.
  Widget unfoldedOnly(Widget child, {bool collapses = false}) => at == 1
      ? const SizedBox.shrink()
      : _part(
          child,
          shown: 1 - _unfoldedGoes.transform(at),
          stays: !folded,
          height: collapses ? 1 - moved : 1,
        );

  /// [child], which only the folded sidebar has; with [grows], its height
  /// comes as the sidebar narrows.
  Widget foldedOnly(Widget child, {bool grows = false}) => at == 0
      ? const SizedBox.shrink()
      : _part(
          child,
          shown: _foldedComes.transform(at),
          stays: folded,
          height: grows ? moved : 1,
        );

  /// The same widgets at rest as on the way, so that what is in [child]
  /// stays as it was when the sidebar sets off. Only what is there to stay
  /// may be pressed, and is told of. It is cut off only while it is less
  /// high than [child].
  static Widget _part(
    Widget child, {
    required double shown,
    required bool stays,
    required double height,
  }) => ClipRect(
    clipBehavior: height < 1 ? Clip.hardEdge : Clip.none,
    child: Align(
      alignment: Alignment.centerLeft,
      heightFactor: height,
      child: IgnorePointer(
        ignoring: !stays,
        child: ExcludeSemantics(
          excluding: !stays,
          child: Opacity(opacity: shown, child: child),
        ),
      ),
    ),
  );
}

/// A rounded panel, as the sidebar's parts and the page sit in, with
/// [child] laid out [laidOut] wide from its left whatever its own width:
/// what is past its right edge is cut off.
class _Panel extends StatelessWidget {
  const _Panel({required this.laidOut, required this.child});

  final double laidOut;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: ModuloColors.of(context).panel,
    borderRadius: BorderRadius.circular(Radii.panel),
    clipBehavior: Clip.antiAlias,
    child: OverflowBox(
      alignment: Alignment.topLeft,
      minWidth: laidOut,
      maxWidth: laidOut,
      fit: OverflowBoxFit.deferToChild,
      child: child,
    ),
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
    required this.fold,
    required this.onTap,
    this.above = 0,
    this.below = 0,
  });

  final Destination destination;
  final bool selected;
  final _Fold fold;
  final VoidCallback onTap;

  static const _iconSize = 26.0;

  /// Room above and below, inside it: at the panel's edge it reaches the
  /// edge, where the panel rounds its corners.
  final double above;
  final double below;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final color = selected ? theme.colorScheme.onSurface : colors.textSecondary;
    // The icon centered in the folded column, and its name beside it
    // unfolded.
    final row = Row(
      children: [
        Icon(
          selected ? destination.selectedIcon : destination.icon,
          color: color,
          size: _iconSize,
        ),
        fold.unfoldedOnly(
          Padding(
            padding: const EdgeInsets.only(left: Space.lg),
            child: Text(
              destination.label,
              style: theme.textTheme.titleMedium?.copyWith(color: color),
            ),
          ),
        ),
      ],
    );
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            fold.lerp(20, (SidebarLayout.collapsedWidth - _iconSize) / 2),
            10 + above,
            0,
            10 + below,
          ),
          child: fold.folded
              ? Tooltip(message: destination.label, child: row)
              : row,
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
    required this.fold,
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

  final _Fold fold;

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

  Future<void> _newCollection(BuildContext context, WidgetRef ref) async {
    final name = await askPlaylistName(
      context,
      title: 'New collection',
      action: 'Create',
    );
    if (name == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final collection = await ref.read(collectionEditorProvider).create(name);
      openInLibrary(ref, CollectionPlace(collection.id));
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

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
    // The icon leads to the library's page, folded or not, as Home's and
    // Search's do to theirs; the chevron folds and unfolds. Folded, it is
    // across the whole column and rounded, as the covers below are, and the
    // icon is in its middle.
    final heading = Padding(
      padding: EdgeInsets.fromLTRB(
        fold.lerp(Space.sm, 0),
        fold.lerp(Space.sm, 0),
        fold.lerp(Space.sm, 0),
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: fold.folded ? true : null,
              selected: fold.folded ? selected : null,
              child: _FoldedTooltip(
                fold: fold,
                message: 'Your library',
                child: InkWell(
                  onTap: onLibrary,
                  borderRadius: BorderRadius.circular(Radii.cover),
                  child: Row(
                    children: [
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: fold.lerp(
                            12,
                            (SidebarLayout.collapsedWidth - _iconSize) / 2,
                          ),
                          vertical: fold.lerp(12, (_foldedRow - _iconSize) / 2),
                        ),
                        child: Icon(
                          selected
                              ? Icons.library_music
                              : Icons.library_music_outlined,
                          size: _iconSize,
                          color: selected
                              ? theme.colorScheme.onSurface
                              : colors.textSecondary,
                        ),
                      ),
                      Expanded(
                        child: fold.unfoldedOnly(
                          Text(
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
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Playlists and music from links are kept on the server.
          fold.unfoldedOnly(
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
                  value: () => _newCollection(context, ref),
                  child: const Text('New collection'),
                ),
                PopupMenuItem(
                  value: () => showAddFromLink(context),
                  child: const Text('Add from a link'),
                ),
              ],
            ),
          ),
          fold.unfoldedOnly(
            IconButton(
              tooltip: 'Collapse library',
              iconSize: 20,
              onPressed: onCollapse,
              icon: const Icon(Icons.chevron_left),
            ),
          ),
        ],
      ),
    );
    final chips = SingleChildScrollView(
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
    );
    final filtered = Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: filtering ? 'Clear filter' : 'Filter your library',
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
                  SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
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
              tooltip: 'Sort library',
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
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading,
        fold.unfoldedOnly(chips, collapses: true),
        fold.unfoldedOnly(filtered, collapses: true),
        // Under the library's icon, as wide as the folded column.
        if (onCollapse case final unfold?)
          fold.foldedOnly(
            SizedBox(
              width: SidebarLayout.collapsedWidth,
              height: 40,
              child: Semantics(
                button: true,
                child: Tooltip(
                  message: 'Expand library',
                  child: InkWell(
                    onTap: unfold,
                    borderRadius: BorderRadius.circular(Radii.cover),
                    child: Center(
                      child: Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            grows: true,
          )
        else
          const SizedBox.shrink(),
        Expanded(
          child: items.isEmpty
              ? fold.unfoldedOnly(
                  Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Text(
                      filter.text.isEmpty
                          ? 'Nothing yet. Albums, playlists and artists you '
                                'add show up here.'
                          : 'No matches.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                )
              // Folded, the covers are scrolled by the wheel or a finger,
              // with no scroll bar: there is no room for one beside them.
              // The same list all the way, so it stays where it was
              // scrolled to.
              : ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context)
                      .copyWith(scrollbars: fold.at == 0),
                  child: ListView.builder(
                    padding: EdgeInsets.fromLTRB(
                      fold.lerp(Space.sm, 0),
                      0,
                      fold.lerp(Space.sm, 0),
                      Space.sm,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, index) => _LibraryRow(
                      item: items[index],
                      playing: markOf(items[index]),
                      fold: fold,
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  static const _iconSize = 24.0;
}

/// A tooltip saying [message] over [child] while the sidebar is folded, or
/// on its way there, where its words are not beside it.
class _FoldedTooltip extends StatelessWidget {
  const _FoldedTooltip({
    required this.fold,
    required this.message,
    required this.child,
  });

  final _Fold fold;
  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      fold.folded ? Tooltip(message: message, child: child) : child;
}

/// Something in the library, with its cover, and its names beside it while
/// the sidebar is unfolded. Folded, the cover is in the middle of the
/// column.
class _LibraryRow extends ConsumerWidget {
  const _LibraryRow({
    required this.item,
    required this.playing,
    required this.fold,
  });

  final _Item item;

  /// Whether what is playing is from it, and if so, whether it plays or
  /// is paused; `null` if it is not.
  final bool? playing;
  final _Fold fold;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return _FoldedTooltip(
      fold: fold,
      message: item.title,
      child: ContextMenuArea(
        entries: item.menu,
        child: InkWell(
          onTap: () => openInLibrary(ref, item.place),
          borderRadius: BorderRadius.circular(Radii.cover),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              fold.lerp(
                Space.sm,
                (SidebarLayout.collapsedWidth - _MarkedArt._size) / 2,
              ),
              Space.sm,
              Space.sm,
              Space.sm,
            ),
            child: Row(
              children: [
                _MarkedArt(art: item.art, playing: playing),
                Expanded(
                  child: fold.unfoldedOnly(
                    Padding(
                      padding: const EdgeInsets.only(left: Space.md),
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
                  ),
                ),
              ],
            ),
          ),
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
    final playing = this.playing;
    // The picture itself darkened, rather than a box laid over it, which
    // left a strip of it bare along its edges off the pixel grid. One
    // stack either way, so the picture keeps its place as the mark comes
    // and goes.
    return Stack(
      children: [
        CoverShade(
          shaded: playing != null,
          child: CollectionArtView(art: art, size: _size),
        ),
        if (playing != null)
          Positioned.fill(
            child: CoverMark(child: PlayingBars(playing: playing)),
          ),
      ],
    );
  }
}
