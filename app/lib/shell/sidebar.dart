import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/drop_bar.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/features/search/from_links.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/collections/collection_shelves.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/features/library/refusals_note.dart';
import 'package:modulo/widgets/availability.dart';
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
import 'package:modulo/shell/sidebar_pins.dart';

/// How the sidebar is laid out, as the person left it on this device.
@immutable
class SidebarLayout {
  const SidebarLayout({this.width = defaultWidth, this.collapsed = false});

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

  SidebarLayout copyWith({double? width, bool? collapsed}) => SidebarLayout(
    width: width ?? this.width,
    collapsed: collapsed ?? this.collapsed,
  );
}

class SidebarLayoutNotifier extends Notifier<SidebarLayout> {
  static const _width = 'sidebar_width';
  static const _collapsed = 'sidebar_collapsed';

  @override
  SidebarLayout build() {
    final preferences = ref.read(sharedPreferencesProvider);
    return SidebarLayout(
      width: (preferences.getDouble(_width) ?? SidebarLayout.defaultWidth)
          .clamp(SidebarLayout.narrowest, SidebarLayout.widest),
      collapsed: preferences.getBool(_collapsed) ?? false,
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

/// One thing pinned, as the sidebar lists it.
class _Item {
  const _Item({
    required this.pin,
    required this.title,
    required this.detail,
    required this.art,
    required this.place,
    this.menu,
    this.notHere,
    this.opens = true,
    this.playlist,
  });

  final Pin pin;

  /// Why it is grayed out, where it cannot be played until the server is
  /// back; `null` where it can be.
  final String? notHere;

  /// Whether it opens: not where nothing of it is saved to show.
  final bool opens;

  /// The playlist it is, where songs dropped on it can be added to it.
  final Playlist? playlist;

  /// What a right click or the menu key on its row offers.
  final MenuEntries? menu;

  final String title;
  final String detail;
  final CollectionArt art;
  final Place place;

  _Item grayed(String notHere, {bool opens = true}) => _Item(
    pin: pin,
    title: title,
    detail: detail,
    art: art,
    place: place,
    menu: opens ? menu : null,
    notHere: notHere,
    opens: opens,
  );
}

/// The desktop's left side: where to go, and what of the library the
/// person has pinned there, always at hand.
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

  /// What is pinned, in its order, as far as the library has loaded. What
  /// a pin is of that is not there, as an album taken out of the library,
  /// is left out. Without the server, what is not on this device is grayed
  /// out, and a pin whose list was never saved shows as it was last shown,
  /// grayed out, and does not open.
  List<_Item> _items() {
    final favorites = ref.watch(favoritesProvider).value;
    final playlistsAnswer = ref.watch(playlistsProvider);
    final collectionsAnswer = ref.watch(collectionsProvider);
    final albumsAnswer = ref.watch(albumsProvider);
    final artistsAnswer = ref.watch(libraryArtistsProvider);
    final playlists = playlistsAnswer.value ?? const [];
    final collections = collectionsAnswer.value ?? const [];
    final albums = albumsAnswer.value ?? const [];
    final artists = artistsAnswer.value ?? const [];
    final playable = ref.watch(playableNowProvider);
    final notHere = notHereWords(
      downloads: ref.watch(downloadsAvailableProvider),
    );
    final items = <_Item>[
      _Item(
        pin: const Pin.favorites(),
        title: 'Favorite songs',
        detail: favorites == null
            ? 'Playlist'
            : 'Playlist · ${trackCount(favorites.length)}',
        art: const FavoritesArt(),
        place: const FavoritesPlace(),
        menu: (context) => favoritesMenu(context, ref),
      ),
      for (final collection in collections)
        _Item(
          pin: Pin(PinKind.collection, collection.id),
          title: collection.name,
          detail: collection.isOwner
              ? 'Collection'
              : 'Collection · ${collection.owner}',
          art: collection.art,
          place: CollectionPlace(collection.id),
          menu: (context) => collectionMenu(context, ref, collection),
        ),
      for (final playlist in playlists)
        _Item(
          pin: Pin(PinKind.playlist, playlist.id),
          title: playlist.name,
          detail: playlist.isOwner
              ? 'Playlist'
              : 'Playlist · ${playlist.owner}',
          art: playlist.art,
          place: PlaylistPlace(playlist.id),
          menu: (context) => playlistMenu(context, ref, playlist),
          playlist: playlist.canEdit ? playlist : null,
        ),
      for (final album in albums)
        _Item(
          pin: Pin(PinKind.album, album.id),
          title: album.title,
          detail: 'Album · ${album.artist}',
          art: CoverArt(ArtSource.album(album.id)),
          place: AlbumPlace(
            catalogId: album.id,
            musicbrainzId: album.musicbrainzId,
          ),
          menu: (context) => albumMenu(context, ref, album),
        ),
      for (final artist in artists)
        _Item(
          pin: Pin(PinKind.artist, artist.id),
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

    final byPin = {for (final item in items) item.pin: item};
    final pins =
        ref.watch(sidebarPinsProvider).value ?? const [Pin.favorites()];
    final shown = [for (final pin in pins) ?byPin[pin]];
    // What each was called, kept for when its list is not.
    final labels = ref.watch(pinLabelsProvider);
    if (labels.hasValue) {
      final now = {
        for (final item in shown)
          item.pin: (title: item.title, detail: item.detail),
      };
      Future.microtask(() {
        if (mounted) {
          ref.read(pinLabelsProvider.notifier).keep(now, pinned: pins);
        }
      });
    }
    // Whether the list a pin is of was had: if not, it cannot be told
    // whether the pin is of something still there.
    bool listed(PinKind kind) => switch (kind) {
      PinKind.favorites => true,
      PinKind.album => albumsAnswer.hasValue,
      PinKind.playlist => playlistsAnswer.hasValue,
      PinKind.artist => artistsAnswer.hasValue,
      PinKind.collection => collectionsAnswer.hasValue,
    };
    bool here(_Item item) => switch (item.pin) {
      Pin(kind: PinKind.album, :final id?) => playable.album(id),
      Pin(kind: PinKind.playlist, :final id?) => playable.playlist(id),
      // None at all is nothing to gray out; none known, as not saved, is.
      Pin(kind: PinKind.favorites) =>
        playable.server ||
            (favorites != null &&
                (favorites.isEmpty ||
                    playable.anyOf([
                      for (final listed in favorites) listed.track.id,
                    ]))),
      _ => true,
    };
    return [
      for (final pin in pins)
        if (byPin[pin] case final item?)
          here(item) ? item : item.grayed(notHere)
        else if (!playable.server && !listed(pin.kind))
          if (ref.read(pinLabelsProvider.notifier).of(pin) case final label?)
            _Item(
              pin: pin,
              title: label.title,
              detail: label.detail,
              art: switch (pin) {
                Pin(kind: PinKind.album, :final id?) => CoverArt(
                  ArtSource.album(id),
                ),
                _ => const MosaicArt([]),
              },
              place: const FavoritesPlace(),
            ).grayed(notHere, opens: false),
    ];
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
    // Room at the start of its top row for the window's buttons there, as
    // on macOS: the app's name after them, and the row there, folded too.
    final buttons = ref.watch(startButtonsWidthProvider);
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
        final name = buttons > 0
            ? SizedBox(
                height: StartButtons.row,
                child: fold.unfoldedOnly(
                  _Wordmark.besideButtons(
                    start: StartButtons.nameAfter(buttons),
                  ),
                ),
              )
            : fold.unfoldedOnly(const _Wordmark(), collapses: true);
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
                              // Folded, below the window's buttons, if they
                              // are at its top too.
                              alignment: buttons > 0
                                  ? Alignment(1, fold.moved)
                                  : Alignment.centerRight,
                              children: [
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    name,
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
                          WindowDragArea(child: name),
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
  static const duration = Duration(milliseconds: 280);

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
  static const _moves = Interval(0.22, 1, curve: Curves.easeInOutCubic);

  /// The unfolded sidebar's words fade, slowly enough to be seen to, and
  /// are as good as gone by the time its edge reaches any of them; the
  /// folded one's chevron fades in as it settles. The other way about as
  /// it unfolds.
  static const _unfoldedGoes = Interval(0, 0.48, curve: Curves.easeInOut);
  static const _foldedComes = Interval(0.52, 1, curve: Curves.easeInOut);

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

/// The app's name at the top of the sidebar.
class _Wordmark extends StatelessWidget {
  const _Wordmark() : start = 20, beside = false;

  /// After the window's buttons in the top row, as on macOS, [start] from
  /// the sidebar's edge: as tall as the row, its letters level with the
  /// buttons, whose middle is the row's. Narrowed rather than run past the
  /// sidebar's edge where text is very large.
  const _Wordmark.besideButtons({required this.start}) : beside = true;

  /// Where it starts, from the sidebar's edge.
  final double start;
  final bool beside;

  @override
  Widget build(BuildContext context) {
    // Not pressed, so that the window is moved from it.
    final mark = IgnorePointer(
      child: ExcludeSemantics(
        child: Wordmark(centeredIn: beside ? StartButtons.row : null),
      ),
    );
    if (!beside) {
      return Padding(
        padding: EdgeInsets.fromLTRB(start, 6 + Space.sm, 16, 10),
        child: mark,
      );
    }
    return Padding(
      padding: EdgeInsets.only(left: start, right: Space.lg),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: mark,
      ),
    );
  }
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
    required this.items,
  });

  final _Fold fold;

  /// Whether the library's own page is on screen.
  final bool selected;
  final VoidCallback onLibrary;

  /// Folds the library away or back; `null` where the window is too
  /// narrow to unfold it.
  final VoidCallback? onCollapse;

  /// What is pinned, in its order.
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
          // A change to the pins made without the server, until it is
          // sent.
          if (ref.watch(pinsWaitProvider))
            fold.unfoldedOnly(const PendingMark()),
          // Playlists and music from links are kept on the server. Something
          // dragged and dropped on it makes a playlist of it.
          fold.unfoldedOnly(
            _NewPlaylistDrop(
              child: MoreButton(
                tooltip: 'Add to your library',
                icon: Icons.add,
                enabled: ref.watch(onlineProvider),
                entries: (context) => [
                  MenuAction(
                    'New playlist',
                    () => _newPlaylist(context, ref),
                    icon: Icons.playlist_add,
                  ),
                  MenuAction(
                    'New collection',
                    () => _newCollection(context, ref),
                    icon: Icons.library_add_outlined,
                  ),
                  const MenuDivider(),
                  MenuAction(
                    'Add from a link',
                    () => showAddFromLink(context),
                    icon: Icons.add_link,
                  ),
                ],
              ),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading,
        fold.unfoldedOnly(RefusalsNote(which: (edit) => edit is PinsChange)),
        const SizedBox(height: Space.sm),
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
                  // Under the heading, where the pins would be.
                  Align(
                    alignment: AlignmentDirectional.topStart,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Text(
                        'Pin albums, playlists, artists and collections here '
                        'from their menus.',
                        style: theme.textTheme.bodySmall,
                      ),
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
                  // A row is dragged up or down to another place among the
                  // pins; clicked, it opens.
                  child: DragEdgeScroll(
                    inside: 14,
                    outside: 44,
                    builder: (context, controller) =>
                        ReorderableListView.builder(
                          scrollController: controller,
                          padding: EdgeInsets.fromLTRB(
                            fold.lerp(Space.sm, 0),
                            0,
                            fold.lerp(Space.sm, 0),
                            Space.sm,
                          ),
                          buildDefaultDragHandles: false,
                          proxyDecorator: (child, _, _) =>
                              Material(color: Colors.transparent, child: child),
                          onReorderItem: (from, to) =>
                              _move(context, ref, from, to),
                          itemCount: items.length,
                          itemBuilder: (context, index) =>
                              ReorderableDragStartListener(
                                key: ValueKey(items[index].pin),
                                index: index,
                                child: _LibraryRow(
                                  item: items[index],
                                  playing: markOf(items[index]),
                                  fold: fold,
                                ),
                              ),
                        ),
                  ),
                ),
        ),
      ],
    );
  }

  /// Moves the row at [from] to [to], where a drag left it, among the
  /// pins: what is pinned but not listed, not loaded yet, keeps its place.
  Future<void> _move(
    BuildContext context,
    WidgetRef ref,
    int from,
    int to,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final moved = items[from].pin;
    final listed = [for (final item in items) item.pin]..removeAt(from);
    final pins = [...?ref.read(sidebarPinsProvider).value]..remove(moved);
    final at = to < listed.length
        ? pins.indexOf(listed[to])
        : listed.isEmpty
        ? 0
        : pins.indexOf(listed.last) + 1;
    pins.insert(at.clamp(0, pins.length), moved);
    try {
      await ref.read(sidebarPinsProvider.notifier).change(pins);
    } on ServerException catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  static const _iconSize = 24.0;
}

/// The library's + while something is dragged: dropped on, it makes a
/// playlist of what was dropped, called what it is.
class _NewPlaylistDrop extends ConsumerWidget {
  const _NewPlaylistDrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dragging = ref.watch(draggingProvider);
    final accent = Theme.of(context).colorScheme.primary;
    return DropPlace(
      id: 'pin new playlist',
      accepts: (playable) => !playable.current,
      says: (playable, {required shift}) =>
          'Make a new playlist of ${playable.named}',
      onDrop: (playable, read) =>
          dropOnNewPlaylist(read, playable, newPlaylistName(playable, '')),
      builder: (context, over) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          color: over ? accent.withValues(alpha: 0.14) : null,
          shape: CircleBorder(
            side: BorderSide(
              color: over
                  ? accent
                  : dragging != null && !dragging.current
                  ? ModuloColors.of(context).textMuted
                  : Colors.transparent,
              width: over ? 2 : 1.5,
            ),
          ),
        ),
        child: child,
      ),
    );
  }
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
    final playlist = item.playlist;
    final row = _row(context, ref);
    Widget lit(bool over) => over
        ? DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.cover),
              border: Border.all(
                color: Theme.of(context).colorScheme.primary,
                width: 2,
              ),
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.12),
            ),
            child: row,
          )
        : row;
    if (item.pin.kind == PinKind.favorites) {
      return DropPlace(
        id: 'pin favorites',
        accepts: canLike,
        says: (playable, {required shift}) => 'Like ${playable.named}',
        onDrop: (playable, read) => dropOnFavorites(read, playable),
        builder: (context, over) => lit(over),
      );
    }
    if (playlist == null) return row;
    return DropPlace(
      id: 'pin ${playlist.id}',
      accepts: (playable) => !playable.current || playable.song != null,
      says: (playable, {required shift}) =>
          'Add ${playable.named} to "${playlist.name}"',
      onDrop: (playable, read) => dropOnPlaylist(read, playable, playlist),
      builder: (context, over) => lit(over),
    );
  }

  Widget _row(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final notHere = item.notHere;
    final muted = notHere == null ? null : colors.textMuted;
    return _FoldedTooltip(
      fold: fold,
      message: notHere == null ? item.title : '${item.title}. $notHere',
      child: ContextMenuArea(
        entries: item.menu,
        child: InkWell(
          onTap: item.opens ? () => openInLibrary(ref, item.place) : null,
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
                              color: playing != null ? colors.accent : muted,
                            ),
                          ),
                          Text(
                            item.detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Grayed out, the mark its tracks have, saying why.
                if (notHere != null)
                  fold.unfoldedOnly(
                    AvailabilityMark(
                      Availability.notDownloaded,
                      explanation: notHere,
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
            child: CoverMark(
              child: PlayingMark(
                playing: playing,
                size: CoverMark.playing(_size),
              ),
            ),
          ),
      ],
    );
  }
}
