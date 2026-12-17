import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/collections/collection_shelves.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/features/library/library_editor.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/breakpoints.dart';
import 'package:modulo/widgets/art_placeholder.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/pull_to_refresh.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/shell/page_title.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/features/artist/artist_actions.dart';

/// Where the library is looking stays put through switching sections and
/// resizing between the desktop and mobile shells, which is why it is held
/// in providers rather than in the page. It starts afresh for whoever signs
/// in next.
void _startAfreshOnSignIn(Ref ref) =>
    ref.watch(sessionProvider.select((session) => session.value?.identity));

/// The lists the library can show, and a little of each together.
enum LibraryView {
  all('All', 'Filter your library'),
  albums('Albums', 'Filter albums'),
  artists('Artists', 'Filter artists'),
  songs('Songs', 'Filter songs'),
  playlists('Playlists', 'Filter playlists'),
  collections('Collections', 'Filter collections');

  const LibraryView(this.label, this.filterHint);

  final String label;
  final String filterHint;
}

/// The list the library shows: all of them together until another is
/// chosen, which is remembered on the device.
class SelectedLibraryView extends Notifier<LibraryView> {
  /// Where the list chosen is remembered.
  static const preference = 'library_view';

  @override
  LibraryView build() {
    _startAfreshOnSignIn(ref);
    final saved = ref.read(sharedPreferencesProvider).getString(preference);
    return LibraryView.values.asNameMap()[saved] ?? LibraryView.all;
  }

  void show(LibraryView view) {
    if (view == state) return;
    state = view;
    ref.read(sharedPreferencesProvider).setString(preference, view.name);
  }
}

final libraryViewProvider = NotifierProvider<SelectedLibraryView, LibraryView>(
  SelectedLibraryView.new,
);

enum AlbumOrder {
  added('Recently added'),
  title('Title'),
  artist('Artist'),
  year('Year');

  const AlbumOrder(this.label);

  final String label;
}

enum ArtistOrder {
  name('Name'),
  albums('Most albums');

  const ArtistOrder(this.label);

  final String label;
}

enum SongOrder {
  added('Recently added'),

  /// Only where the server counts plays: [Capabilities.topSongs].
  plays('Most played'),
  title('Title'),
  artist('Artist'),
  album('Album');

  const SongOrder(this.label);

  final String label;
}

/// How the library's lists are shown.
class LibraryOptions {
  const LibraryOptions({
    this.filter = '',
    this.albumOrder = AlbumOrder.added,
    this.artistOrder = ArtistOrder.name,
    this.songOrder = SongOrder.added,
    this.albumGrid = true,
    this.playlistGrid = false,
    this.savedOnly = false,
  });

  /// Words the lists are cut down to, in any case.
  final String filter;
  final AlbumOrder albumOrder;
  final ArtistOrder artistOrder;
  final SongOrder songOrder;

  /// Albums as covers, or as a list.
  final bool albumGrid;

  /// Playlists as covers, or as a list.
  final bool playlistGrid;

  /// Only what is downloaded to this device.
  final bool savedOnly;

  LibraryOptions copyWith({
    String? filter,
    AlbumOrder? albumOrder,
    ArtistOrder? artistOrder,
    SongOrder? songOrder,
    bool? albumGrid,
    bool? playlistGrid,
    bool? savedOnly,
  }) => LibraryOptions(
    filter: filter ?? this.filter,
    albumOrder: albumOrder ?? this.albumOrder,
    artistOrder: artistOrder ?? this.artistOrder,
    songOrder: songOrder ?? this.songOrder,
    albumGrid: albumGrid ?? this.albumGrid,
    playlistGrid: playlistGrid ?? this.playlistGrid,
    savedOnly: savedOnly ?? this.savedOnly,
  );

  /// Whether [text] is among what is shown, by the filter.
  bool matches(Iterable<String?> text) {
    final words = filter.trim().toLowerCase();
    if (words.isEmpty) return true;
    final haystack = text.whereType<String>().join(' ').toLowerCase();
    return words.split(RegExp(r'\s+')).every(haystack.contains);
  }
}

/// How the library's lists are shown. The orders and the layouts are
/// remembered on the device; the filter lasts until signing out.
class LibraryOptionsNotifier extends Notifier<LibraryOptions> {
  static const _albumOrder = 'library_album_order';
  static const _artistOrder = 'library_artist_order';
  static const _songOrder = 'library_song_order';
  static const _albumGrid = 'library_album_grid';
  static const _playlistGrid = 'library_playlist_grid';

  @override
  LibraryOptions build() {
    _startAfreshOnSignIn(ref);
    final saved = ref.read(sharedPreferencesProvider);
    T named<T extends Enum>(List<T> values, String key, T fallback) =>
        values.asNameMap()[saved.getString(key)] ?? fallback;
    return LibraryOptions(
      albumOrder: named(AlbumOrder.values, _albumOrder, AlbumOrder.added),
      artistOrder: named(ArtistOrder.values, _artistOrder, ArtistOrder.name),
      songOrder: named(SongOrder.values, _songOrder, SongOrder.added),
      albumGrid: saved.getBool(_albumGrid) ?? true,
      playlistGrid: saved.getBool(_playlistGrid) ?? false,
    );
  }

  void filter(String words) => state = state.copyWith(filter: words);

  void orderAlbums(AlbumOrder order) {
    state = state.copyWith(albumOrder: order);
    ref.read(sharedPreferencesProvider).setString(_albumOrder, order.name);
  }

  void orderArtists(ArtistOrder order) {
    state = state.copyWith(artistOrder: order);
    ref.read(sharedPreferencesProvider).setString(_artistOrder, order.name);
  }

  void orderSongs(SongOrder order) {
    state = state.copyWith(songOrder: order);
    ref.read(sharedPreferencesProvider).setString(_songOrder, order.name);
  }

  void showAlbumsAsGrid({required bool grid}) {
    state = state.copyWith(albumGrid: grid);
    ref.read(sharedPreferencesProvider).setBool(_albumGrid, grid);
  }

  void showPlaylistsAsGrid({required bool grid}) {
    state = state.copyWith(playlistGrid: grid);
    ref.read(sharedPreferencesProvider).setBool(_playlistGrid, grid);
  }

  void onlySaved({required bool only}) =>
      state = state.copyWith(savedOnly: only);
}

final libraryOptionsProvider =
    NotifierProvider<LibraryOptionsNotifier, LibraryOptions>(
      LibraryOptionsNotifier.new,
    );

/// What the lists go by of what is saved, but not how a download is coming
/// along, which would filter and sort the whole library again each time.
final _savedAudio = downloadsProvider.select(
  (downloads) => downloads.savedAudio,
);

/// Whether only what is downloaded to this device is listed: when asked for,
/// and always without the server, since nothing else can be played then.
/// Never where nothing can be saved, as in a web browser.
final _savedOnlyProvider = Provider<bool>(
  (ref) =>
      ref.watch(downloadsAvailableProvider) &&
      (ref.watch(
            libraryOptionsProvider.select((options) => options.savedOnly),
          ) ||
          !ref.watch(onlineProvider)),
);

/// The library's lists, with a switch between them. On a phone they are
/// side by side, and a swipe goes from one to the next.
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  late final _lists = PageController(
    initialPage: ref.read(libraryViewProvider).index,
  );

  @override
  void dispose() {
    _lists.dispose();
    super.dispose();
  }

  /// Brings [view] on screen, as its chip asks.
  void _bring(LibraryView view, {required bool sliding}) {
    if (!_lists.hasClients) return;
    final at = _lists.page?.round();
    if (at == view.index) return;
    // Only to the list next door: passing over one between would load it
    // for nothing.
    if (sliding && at != null && (at - view.index).abs() == 1) {
      _lists.animateToPage(
        view.index,
        duration: Motion.slide,
        curve: Motion.enter,
      );
    } else {
      _lists.jumpToPage(view.index);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Swiped by a finger on a phone; in a wide window, where pointing is
    // by mouse, the chips alone choose.
    final swiped = MediaQuery.sizeOf(context).width < desktopBreakpoint;
    ref.listen(
      libraryViewProvider,
      (_, view) => _bring(view, sliding: swiped && !Motion.reduced(context)),
    );
    final view = ref.watch(libraryViewProvider);
    // The lists on one line, scrolling sideways where they do not fit, with
    // the filter and the rest at its end.
    final chips = FilterChips<LibraryView>(
      values: LibraryView.values,
      selected: view,
      label: (view) => view.label,
      onSelected: ref.read(libraryViewProvider.notifier).show,
      padding: EdgeInsets.zero,
      oneLine: true,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageTitle('Your library'),
        _Toolbar(view: view, chips: chips),
        Expanded(
          child: PageView(
            controller: _lists,
            physics: swiped ? null : const NeverScrollableScrollPhysics(),
            onPageChanged: (page) => ref
                .read(libraryViewProvider.notifier)
                .show(LibraryView.values[page]),
            children: [
              for (final list in LibraryView.values)
                _Kept(
                  child: switch (list) {
                    LibraryView.all => const _EverythingView(),
                    LibraryView.albums => const _AlbumsView(),
                    LibraryView.artists => const _ArtistsView(),
                    LibraryView.songs => const _SongsView(),
                    LibraryView.playlists => const _PlaylistsView(),
                    LibraryView.collections => const _CollectionsView(),
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Keeps a list of the library once it has been shown, so that swiping
/// back to it finds it scrolled where it was.
class _Kept extends StatefulWidget {
  const _Kept({required this.child});

  final Widget child;

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// The lists to choose from, and on the same line a way to filter them,
/// which opens in their place, and the rest: only what is downloaded, the
/// order and covers or rows, as buttons, or, as narrow as a phone, under
/// one.
class _Toolbar extends ConsumerStatefulWidget {
  const _Toolbar({required this.view, required this.chips});

  final LibraryView view;

  /// The lists to choose from.
  final Widget chips;

  /// Narrower than this, the buttons but the filter's are under one.
  static const _narrow = 600.0;

  @override
  ConsumerState<_Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends ConsumerState<_Toolbar> {
  late final TextEditingController _filter;
  final _field = FocusNode();

  /// Whether the filter is open in place of the lists, though nothing is
  /// typed in it yet. With words typed, it stays open.
  bool _finding = false;

  bool get _open => _finding || _filter.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _filter = TextEditingController(
      text: ref.read(libraryOptionsProvider).filter,
    );
    // Left with nothing typed, it closes again.
    _field.addListener(() {
      if (!_field.hasFocus && _filter.text.isEmpty && _finding) {
        setState(() => _finding = false);
      }
    });
  }

  @override
  void dispose() {
    _filter.dispose();
    _field.dispose();
    super.dispose();
  }

  void _find() {
    setState(() => _finding = true);
    _field.requestFocus();
  }

  /// Clears the filter and gives the line back to the lists.
  void _close() {
    _filter.clear();
    ref.read(libraryOptionsProvider.notifier).filter('');
    setState(() => _finding = false);
  }

  @override
  Widget build(BuildContext context) {
    // Cleared from elsewhere, as by the button where nothing matches.
    ref.listen(libraryOptionsProvider.select((options) => options.filter), (
      _,
      filter,
    ) {
      if (_filter.text != filter) setState(() => _filter.text = filter);
    });
    final options = ref.watch(libraryOptionsProvider);
    final change = ref.read(libraryOptionsProvider.notifier);
    final view = widget.view;
    final online = ref.watch(onlineProvider);
    // Without the server, only what is downloaded is there to list.
    final savedOnly = options.savedOnly || !online;
    final downloads = ref.watch(downloadsAvailableProvider);
    final narrow = MediaQuery.sizeOf(context).width < _Toolbar._narrow;
    final colors = ModuloColors.of(context);
    // All of them together go as each list does, and playlists as they
    // were made.
    final orders = switch (view) {
      LibraryView.albums => [
        for (final order in AlbumOrder.values)
          (
            order.label,
            options.albumOrder == order,
            () => change.orderAlbums(order),
          ),
      ],
      LibraryView.artists => [
        for (final order in ArtistOrder.values)
          (
            order.label,
            options.artistOrder == order,
            () => change.orderArtists(order),
          ),
      ],
      LibraryView.songs => [
        for (final order in SongOrder.values)
          if (order != SongOrder.plays || ref.read(_topSongsProvider))
            (
              order.label,
              options.songOrder == order,
              () => change.orderSongs(order),
            ),
      ],
      LibraryView.all ||
      LibraryView.playlists ||
      LibraryView.collections => const <(String, bool, VoidCallback)>[],
    };
    // As covers or as a list.
    final grid = switch (view) {
      LibraryView.albums => options.albumGrid,
      LibraryView.playlists => options.playlistGrid,
      _ => null,
    };
    void showGrid() => view == LibraryView.albums
        ? change.showAlbumsAsGrid(grid: !grid!)
        : change.showPlaylistsAsGrid(grid: !grid!);
    void onlySaved() => change.onlySaved(only: !options.savedOnly);

    final field = Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _close();
              return null;
            },
          ),
        },
        child: TextField(
          controller: _filter,
          focusNode: _field,
          onChanged: (words) {
            change.filter(words);
            setState(() {});
          },
          decoration: InputDecoration(
            isDense: true,
            hintText: view.filterHint,
            prefixIcon: const Icon(Icons.search, size: 20),
            suffixIcon: IconButton(
              tooltip: 'Clear filter',
              icon: const Icon(Icons.close),
              onPressed: _close,
            ),
          ),
        ),
      ),
    );

    final List<Widget> rest;
    if (narrow) {
      final entries = <MenuEntry>[
        if (orders.isNotEmpty) const MenuHeading(Text('Sort')),
        for (final (label, chosen, run) in orders)
          MenuAction(label, run, icon: chosen ? Icons.check : null),
        if (grid != null) ...[
          if (orders.isNotEmpty) const MenuDivider(),
          MenuAction(
            grid ? 'Show as a list' : 'Show as covers',
            showGrid,
            icon: grid ? Icons.view_list : Icons.grid_view,
          ),
        ],
        if (downloads) ...[
          if (orders.isNotEmpty || grid != null) const MenuDivider(),
          MenuAction(
            'Only downloads',
            onlySaved,
            icon: savedOnly ? Icons.check_box : Icons.check_box_outline_blank,
            enabled: online,
          ),
        ],
      ];
      rest = [
        if (entries.isNotEmpty)
          MoreButton(
            tooltip: 'Order and show',
            entries: (context) => entries,
            // Lit while only downloads are listed, which the menu hides.
            child: Icon(Icons.tune, color: savedOnly ? colors.accent : null),
          ),
      ];
    } else {
      rest = [
        if (downloads)
          IconButton(
            tooltip: 'Only downloads',
            isSelected: savedOnly,
            onPressed: online ? onlySaved : null,
            icon: Icon(Availability.downloaded.icon),
            selectedIcon: Icon(
              Availability.downloaded.icon,
              color: colors.accent,
            ),
          ),
        if (orders.isNotEmpty)
          PopupMenuButton<VoidCallback>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            onSelected: (run) => run(),
            itemBuilder: (context) => [
              for (final (label, chosen, run) in orders)
                CheckedPopupMenuItem(
                  checked: chosen,
                  value: run,
                  child: Text(label),
                ),
            ],
          ),
        if (grid != null)
          IconButton(
            tooltip: grid ? 'Show as a list' : 'Show as covers',
            icon: Icon(grid ? Icons.view_list : Icons.grid_view),
            onPressed: showGrid,
          ),
      ];
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, PageTitle.endRoom(context, 8), 8),
      child: Row(
        children: [
          Expanded(
            child: _open
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: field,
                    ),
                  )
                : Align(alignment: Alignment.centerLeft, child: widget.chips),
          ),
          const SizedBox(width: Space.xs),
          if (!_open)
            IconButton(
              tooltip: 'Filter',
              icon: const Icon(Icons.search),
              onPressed: _find,
            ),
          ...rest,
        ],
      ),
    );
  }
}

/// A list of the library while it loads, if it fails, or once it is there.
class _Loaded<T> extends ConsumerWidget {
  const _Loaded({
    required this.provider,
    required this.shown,
    required this.loading,
  });

  final FutureProvider<List<T>> provider;
  final Widget Function(List<T> items) shown;

  /// Shaped like what will be shown.
  final Widget loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    return ref
        .watch(provider)
        .when(
          // Kept on screen while it is asked for again, as after a change.
          skipLoadingOnRefresh: true,
          skipLoadingOnReload: true,
          loading: () => SkeletonFill(child: loading),
          // Offline with no saved copy of the library is not a fault to
          // report: there is simply nothing here, and the banner above
          // already says why and offers to try again.
          error: (error, _) => online
              ? ErrorState(
                  message: '$error',
                  onRetry: () => ref.invalidate(provider),
                )
              : const _NothingSaved(),
          data: shown,
        );
  }
}

class _NothingSaved extends ConsumerWidget {
  const _NothingSaved();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A web browser keeps no downloads.
    if (!ref.watch(downloadsAvailableProvider)) return const _NotSavedHere();
    return const EmptyState(
      icon: Icons.cloud_off,
      title: 'No downloads',
      message: 'Download albums to play them offline.',
    );
  }
}

/// Says that nothing in a list matches the filter, or that there is
/// nothing saved, or, given as [empty], that the list has nothing at all.
/// The filter is the one typed, or [filter], the words a list was found by.
Widget _nothingShown(
  WidgetRef ref, {
  required int total,
  required Widget empty,
  String? filter,
}) {
  final words = (filter ?? ref.watch(libraryOptionsProvider).filter).trim();
  if (total > 0 && words.isNotEmpty) {
    return EmptyState(
      icon: Icons.search_off,
      title: 'Nothing matches "$words"',
      message: 'Try fewer words, or clear the filter.',
      actionLabel: 'Clear the filter',
      onAction: () => ref.read(libraryOptionsProvider.notifier).filter(''),
    );
  }
  if (ref.watch(_savedOnlyProvider)) return const _NothingSaved();
  return empty;
}

/// Compares text as people expect it ordered: without regard to case, and
/// with any "The " in front left out.
int _byText(String a, String b) => _sortable(a).compareTo(_sortable(b));

String _sortable(String text) {
  final lower = text.toLowerCase();
  return lower.startsWith('the ') ? lower.substring(4) : lower;
}

// --- All of it --------------------------------------------------------------

/// The most of each list shown together before its "Show all".
const _onAShelf = 20;
const _songsTogether = 5;

/// How wide the covers on a shelf are in a window as narrow as a phone's:
/// narrow enough that the next shows at the edge, and the shelf is seen to
/// go on.
const _narrowCover = 132.0;

/// A little of each of the library's lists, together: shelves of
/// playlists, albums and artists, and the songs played most, each with a
/// way to the rest. The filter and "Downloaded" cut them all down at once.
class _EverythingView extends StatelessWidget {
  const _EverythingView();

  @override
  Widget build(BuildContext context) => _Loaded(
    provider: albumsProvider,
    shown: (albums) => _Everything(albums),
    loading: const SkeletonShelves(),
  );
}

class _Everything extends ConsumerStatefulWidget {
  const _Everything(this.albums);

  final List<Album> albums;

  @override
  ConsumerState<_Everything> createState() => _EverythingState();
}

/// The first songs, how many there are in all, and how to play from one;
/// and whether they are those played most, or the first as the Songs list
/// has them, where the server cannot say which are.
typedef _SomeSongs = ({
  List<ListedTrack> first,
  int total,
  void Function(int index) play,
  bool top,
});

class _EverythingState extends ConsumerState<_Everything> {
  /// The query whose songs are shown, kept on screen while the next one's
  /// come, as the Songs list keeps them.
  SongQuery? _songsOf;

  /// The songs played most, or else the first as the Songs list has them;
  /// `null` until they come.
  _SomeSongs? _songs() {
    final playback = ref.read(playbackProvider.notifier);
    final fromServer =
        !ref.watch(_savedOnlyProvider) && ref.watch(onlineProvider);
    final capabilities = ref.watch(capabilitiesProvider);
    // Worth waiting for, as the Songs list does, rather than fetching every
    // song for nothing.
    if (fromServer && !capabilities.hasValue && !capabilities.hasError) {
      return null;
    }
    final paged = fromServer && (capabilities.value?.songPages ?? false);
    if (!paged) {
      final songs = ref.watch(songsProvider).value;
      if (songs == null) return null;
      final shown = _songsShown(ref, songs);
      return (
        first: shown.take(_songsTogether).toList(),
        total: shown.length,
        play: (index) => playback.playList([
          for (final listed in shown) QueueItem.listed(listed),
        ], startAt: index),
        top: false,
      );
    }
    final top = ref.watch(_topSongsProvider);
    final asked = ref.watch(_songQueryProvider);
    var query = top
        ? SongQuery(words: asked.words, order: SongOrder.plays.name)
        : asked;
    var pages = ref.watch(songPagesProvider(query)).value;
    if (pages != null) {
      _songsOf = query;
    } else if (_songsOf case final before? when before != query) {
      pages = ref.watch(songPagesProvider(before)).value;
      query = before;
    }
    if (pages == null) return null;
    final songs = ref.read(songPagesProvider(query).notifier);
    return (
      first: [
        for (
          var index = 0;
          index < math.min(_songsTogether, pages.total);
          index++
        )
          ?pages[index]?.listed,
      ],
      total: pages.total,
      play: (index) async {
        final (around, startAt) = await songs.around(index);
        if (around.isEmpty) return;
        await playback.playList([
          for (final song in around) QueueItem.listed(song.listed),
        ], startAt: startAt);
      },
      top: top,
    );
  }

  @override
  Widget build(BuildContext context) {
    final albums = _albumsShown(ref, widget.albums);
    final artists = _artistsShown(
      ref,
      ref.watch(libraryArtistsProvider).value ?? const [],
    );
    final playlists = _playlistShelf(context, ref);
    final collections = _collectionsShown(
      ref,
      ref.watch(collectionsProvider).value ?? const [],
    );
    final songs = _songs();
    final saved = ref.watch(_savedAudio);
    final show = ref.read(libraryViewProvider.notifier).show;
    final cover = MediaQuery.sizeOf(context).width < compactBreakpoint
        ? _narrowCover
        : 168.0;
    Widget showAll(LibraryView view) =>
        TextButton(onPressed: () => show(view), child: const Text('Show all'));
    final parts = <Widget>[
      if (collections.isNotEmpty)
        Shelf(
          title: 'Collections',
          tileWidth: cover,
          action: showAll(LibraryView.collections),
          count: math.min(collections.length, _onAShelf),
          tile: (index) => collectionCover(context, ref, collections[index]),
        ),
      if (playlists.isNotEmpty)
        Shelf(
          title: 'Playlists',
          tileWidth: cover,
          action: showAll(LibraryView.playlists),
          count: playlists.length,
          tile: (index) => playlists[index],
        ),
      if (albums.isNotEmpty)
        Shelf(
          title: 'Albums',
          tileWidth: cover,
          action: showAll(LibraryView.albums),
          count: math.min(albums.length, _onAShelf),
          tile: (index) => _albumCover(context, ref, albums[index], saved),
        ),
      if (artists.isNotEmpty)
        Shelf(
          title: 'Artists',
          tileWidth: cover,
          action: showAll(LibraryView.artists),
          count: math.min(artists.length, _onAShelf),
          tile: (index) => _artistCover(ref, artists[index]),
        ),
      if (songs != null && songs.first.isNotEmpty) ...[
        SectionTitle(
          songs.top ? 'Top songs' : 'Songs',
          trailing: songs.total > songs.first.length
              ? TextButton(
                  // All of them, in the same order.
                  onPressed: () {
                    if (songs.top) {
                      ref
                          .read(libraryOptionsProvider.notifier)
                          .orderSongs(SongOrder.plays);
                    }
                    show(LibraryView.songs);
                  },
                  child: const Text('Show all'),
                )
              : null,
        ),
        for (final (index, listed) in songs.first.indexed)
          ListedTrackTile(
            listed: listed,
            pick: listed.track.id,
            onPlay: () => songs.play(index),
          ),
      ],
    ];

    if (parts.isEmpty) {
      // Songs that may yet match the words typed.
      if (songs == null) return const SkeletonFill(child: SkeletonRows());
      return _nothingShown(
        ref,
        total:
            widget.albums.length +
            (ref.watch(playlistsProvider).value?.length ?? 0) +
            (ref.watch(collectionsProvider).value?.length ?? 0),
        empty: _noAlbums(ref),
      );
    }
    final picking = songs?.first ?? const <ListedTrack>[];
    // Several of its songs can be picked, to be carried together.
    return SongPicking(
      count: picking.length,
      keyAt: (index) => picking[index].track.id,
      playableAt: (index) => Playable.song(picking[index]),
      trackIdAt: (index) => picking[index].track.id,
      child: PullToRefresh(
        onRefresh: () {
          ref
            ..invalidate(libraryArtistsProvider)
            ..invalidate(playlistsProvider)
            ..invalidate(collectionsProvider)
            ..invalidate(songsProvider)
            ..invalidate(songPagesProvider);
          return ref.refresh(albumsProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: Space.xl),
          children: parts,
        ),
      ),
    );
  }
}

// --- Collections ------------------------------------------------------------

/// The collections shown of [collections]: cut down by the filter, and by
/// asking for only what is downloaded, as playlists are.
List<Collection> _collectionsShown(
  WidgetRef ref,
  List<Collection> collections,
) {
  final options = ref.watch(libraryOptionsProvider);
  return collectionsShown(
    collections,
    matches: options.matches,
    downloads: options.savedOnly && ref.watch(downloadsAvailableProvider)
        ? ref.watch(downloadsProvider)
        : null,
  );
}

/// The collections the signed-in person may see, each as a shelf of what
/// is in it, and a way to make another.
class _CollectionsView extends ConsumerWidget {
  const _CollectionsView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final answer = ref.watch(collectionsProvider);
    final collections = answer.value;
    if (collections == null) {
      return answer.hasError
          ? (online
                ? ErrorState(
                    message: '${answer.error}',
                    onRetry: () => ref.invalidate(collectionsProvider),
                  )
                : const _NothingSaved())
          : const SkeletonFill(child: SkeletonShelves());
    }
    final cutDown = ref.watch(
      libraryOptionsProvider.select(
        (options) => options.filter.trim().isNotEmpty || options.savedOnly,
      ),
    );
    return CollectionShelves(
      collections: _collectionsShown(ref, collections),
      // Kept on the server, so making one needs it.
      canMake: online && !cutDown,
      tileWidth: MediaQuery.sizeOf(context).width < compactBreakpoint
          ? _narrowCover
          : 150,
      empty: _nothingShown(
        ref,
        total: collections.length,
        empty: const _NothingSaved(),
      ),
    );
  }
}

/// The playlists shown together, favorite songs first, as covers.
List<Widget> _playlistShelf(BuildContext context, WidgetRef ref) {
  final favorites = ref.watch(favoritesProvider).value;
  final shown = _playlistsShown(
    ref,
    ref.watch(playlistsProvider).value ?? const [],
  );
  return [
    if (favorites != null && favorites.isNotEmpty && shown.favorites)
      _favoritesCover(context, ref, favorites.length),
    // Those made here first, then those shared, as their list has them.
    for (final playlist in [...shown.mine, ...shown.shared].take(_onAShelf))
      _playlistCover(context, ref, playlist),
  ];
}

// --- Playlists --------------------------------------------------------------

/// The playlists shown of [playlists]: whether the favorite songs are, and
/// those made here and those shared with the signed-in person, as their
/// list has them. The filter cuts them down, and so does asking for only
/// what is downloaded; but not being without the server, when those opened
/// before show as they were, with whatever of them is downloaded.
typedef _ShownPlaylists = ({
  bool favorites,
  List<Playlist> mine,
  List<Playlist> shared,
});

_ShownPlaylists _playlistsShown(WidgetRef ref, List<Playlist> playlists) {
  final options = ref.watch(libraryOptionsProvider);
  // Those with songs downloaded to this device.
  final downloads = options.savedOnly && ref.watch(downloadsAvailableProvider)
      ? ref.watch(downloadsProvider)
      : null;
  bool shown(Playlist playlist) =>
      (downloads == null || downloads.playlist(playlist.id).saved > 0) &&
      options.matches([playlist.name, playlist.owner]);
  return (
    favorites:
        (downloads == null || downloads.favoritesDownload.saved > 0) &&
        options.matches(['Favorite songs']),
    mine: [
      for (final playlist in playlists)
        if (playlist.isOwner && shown(playlist)) playlist,
    ],
    shared: [
      for (final playlist in playlists)
        if (!playlist.isOwner && shown(playlist)) playlist,
    ],
  );
}

/// A playlist, or the favorite songs at [place], as a cover with a button
/// to play it.
Widget _collectionCover(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required String detail,
  required CollectionArt art,
  required Place place,
  required MenuEntries menu,
  bool here = true,
}) => CoverTile(
  key: ValueKey(place),
  art: null,
  drag: Playable.playlist(
    ProviderScope.containerOf(context),
    place,
    title: title,
    art: art,
  ),
  picture: (size, standIn) =>
      CollectionArtView(art: art, size: size, standIn: standIn),
  title: title,
  detail: detail,
  titleLines: 1,
  // Without the server, what is not on this device is grayed out.
  dimmed: !here,
  badge: here
      ? null
      : notHereBadge(downloads: ref.watch(downloadsAvailableProvider)),
  menu: menu,
  menuTooltip: 'Playlist options',
  onPlay: here ? () => playPlaylist(context, ref, place, name: title) : null,
  onTap: () => openPlace(ref, place),
);

Widget _favoritesCover(BuildContext context, WidgetRef ref, int? count) =>
    _collectionCover(
      context,
      ref,
      title: 'Favorite songs',
      detail: count == null ? '' : trackCount(count),
      art: const FavoritesArt(),
      place: const FavoritesPlace(),
      menu: (context) => favoritesMenu(context, ref),
      here: ref.watch(playableNowProvider).anyOf([
        for (final listed in ref.watch(favoritesProvider).value ?? const [])
          listed.track.id,
      ]),
    );

Widget _playlistCover(BuildContext context, WidgetRef ref, Playlist playlist) =>
    _collectionCover(
      context,
      ref,
      title: playlist.name,
      detail: playlist.isOwner
          ? trackCount(playlist.trackCount)
          : 'From ${playlist.owner}',
      art: playlist.art,
      place: PlaylistPlace(playlist.id),
      menu: (context) => playlistMenu(context, ref, playlist),
      here: ref.watch(playableNowProvider).playlist(playlist.id),
    );

/// Asks for a name and makes a playlist of it.
Future<void> _makePlaylist(BuildContext context, WidgetRef ref) async {
  final name = await askPlaylistName(
    context,
    title: 'New playlist',
    action: 'Create',
  );
  if (name == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(playlistEditorProvider).create(name);
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
}

/// The signed-in person's playlists, as a list or as covers, and a way to
/// make another.
class _PlaylistsView extends ConsumerWidget {
  const _PlaylistsView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(onlineProvider);
    final answer = ref.watch(playlistsProvider);
    final playlists = answer.value;
    if (playlists == null) {
      return answer.hasError
          ? (online
                ? ErrorState(
                    message: '${answer.error}',
                    onRetry: () => ref.invalidate(playlistsProvider),
                  )
                : const _NoPlaylists())
          : const SkeletonFill(child: SkeletonRows(trailing: false));
    }
    final shown = _playlistsShown(ref, playlists);
    final cutDown = ref.watch(
      libraryOptionsProvider.select(
        (options) => options.filter.trim().isNotEmpty || options.savedOnly,
      ),
    );
    // Playlists are kept on the server, so making one needs it; and it is
    // not among what is filtered for.
    final canMake = online && !cutDown;
    if (!shown.favorites &&
        shown.mine.isEmpty &&
        shown.shared.isEmpty &&
        !canMake) {
      return _nothingShown(
        ref,
        total: playlists.length + 1,
        empty: const _NoPlaylists(),
      );
    }
    final favorites = ref.watch(favoritesProvider).value?.length;
    final theme = Theme.of(context);
    final none = playlists.isEmpty && !cutDown
        ? Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              "Your playlists show up here. Add songs from a song's ⋯ "
              'menu.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        : null;
    final grid = ref.watch(
      libraryOptionsProvider.select((options) => options.playlistGrid),
    );
    if (grid) {
      final mine = [
        if (shown.favorites) _favoritesCover(context, ref, favorites),
        if (canMake)
          CoverTile(
            key: const ValueKey('New playlist'),
            art: null,
            picture: (size, _) => _NewPlaylistArt(size: size),
            title: 'New playlist',
            titleLines: 1,
            onTap: () => _makePlaylist(context, ref),
          ),
        for (final playlist in shown.mine)
          _playlistCover(context, ref, playlist),
      ];
      return PullToRefresh(
        onRefresh: () => ref.refresh(playlistsProvider.future),
        child: CustomScrollView(
          slivers: [
            CoverGrid(
              count: mine.length,
              titleLines: 1,
              tile: (index) => mine[index],
            ),
            if (shown.shared.isNotEmpty) ...[
              const SliverToBoxAdapter(child: SectionTitle('Shared with you')),
              CoverGrid(
                count: shown.shared.length,
                titleLines: 1,
                tile: (index) =>
                    _playlistCover(context, ref, shown.shared[index]),
              ),
            ],
            if (none != null) SliverToBoxAdapter(child: none),
            const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
          ],
        ),
      );
    }
    return PullToRefresh(
      onRefresh: () => ref.refresh(playlistsProvider.future),
      child: ListView(
        children: [
          if (shown.favorites)
            ContextMenuArea(
              entries: (context) => favoritesMenu(context, ref),
              subject: _favoritesSubject,
              longPress: false,
              child: ListTile(
                leading: const ArtPlaceholder(icon: Icons.favorite),
                title: const Text('Favorite songs'),
                subtitle: favorites == null
                    ? null
                    : Text(trackCount(favorites)),
                // On a phone the row opens the same menu when held.
                trailing: isPhone(context)
                    ? null
                    : MoreButton(
                        tooltip: 'Playlist options',
                        entries: (context) => favoritesMenu(context, ref),
                      ),
                onTap: () => openPlace(ref, const FavoritesPlace()),
                onLongPress: () => showMenuAt(
                  context,
                  centerOf(context),
                  (context) => favoritesMenu(context, ref),
                  subject: _favoritesSubject,
                ),
              ),
            ),
          if (canMake)
            ListTile(
              leading: const ArtPlaceholder(icon: Icons.add),
              title: const Text('New playlist'),
              onTap: () => _makePlaylist(context, ref),
            ),
          for (final playlist in shown.mine) _PlaylistRow(playlist: playlist),
          if (shown.shared.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text('Shared with you', style: theme.textTheme.titleSmall),
            ),
            for (final playlist in shown.shared)
              _PlaylistRow(playlist: playlist),
          ],
          ?none,
        ],
      ),
    );
  }
}

/// What the favorites' menu is of, on a phone.
const _favoritesSubject = MenuSubject(
  title: 'Favorite songs',
  art: CollectionArtView(art: FavoritesArt(), size: 44),
);

/// Where a cover would be, on the cover that makes a new playlist.
class _NewPlaylistArt extends StatelessWidget {
  const _NewPlaylistArt({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Radii.cover),
      ),
      child: Icon(Icons.add, size: size * 0.3, color: colors.onSurfaceVariant),
    );
  }
}

class _PlaylistRow extends ConsumerWidget {
  const _PlaylistRow({required this.playlist});

  final Playlist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    // Without the server, what is not on this device is grayed out.
    final here = ref.watch(playableNowProvider).playlist(playlist.id);
    List<MenuEntry> menu(BuildContext context) =>
        playlistMenu(context, ref, playlist);
    final detail = [
      if (!playlist.isOwner) 'From ${playlist.owner}',
      trackCount(playlist.trackCount),
    ].join(' · ');
    final subject = MenuSubject(
      title: playlist.name,
      detail: Text(detail),
      art: CollectionArtView(art: playlist.art, size: 44),
    );
    final playable = Playable.playlist(
      ProviderScope.containerOf(context),
      PlaylistPlace(playlist.id),
      title: playlist.name,
      art: playlist.art,
      count: playlist.trackCount,
    );
    // On a phone the row opens the same menu when held, with the devices at
    // its top.
    final phone = isPhone(context);
    void open() => showMenuAt(
      context,
      centerOf(context),
      menu,
      subject: subject,
      top: phone ? PlayOnRow(playable: playable) : null,
    );
    final row = ContextMenuArea(
      entries: menu,
      subject: subject,
      longPress: false,
      child: ListTile(
        leading: CollectionArtView(art: playlist.art, size: 48),
        title: Text(
          playlist.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: here ? null : TextStyle(color: colors.textMuted),
        ),
        subtitle: Text(
          detail,
          style: here ? null : TextStyle(color: colors.textMuted),
        ),
        trailing: _rowEnd(
          ref,
          here: here,
          // On a phone the row opens the same menu when held.
          menu: isPhone(context)
              ? null
              : MoreButton(tooltip: 'Playlist options', entries: menu),
        ),
        onTap: () => openPlace(ref, PlaylistPlace(playlist.id)),
        onLongPress: open,
      ),
    );
    // Picked up with a pointer; a finger scrolls, and holds for the menu.
    return phone ? row : PlayableDrag(playable: playable, child: row);
  }
}

class _NoPlaylists extends ConsumerWidget {
  const _NoPlaylists();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A web browser keeps no downloads.
    if (!ref.watch(downloadsAvailableProvider)) return const _NotSavedHere();
    return const EmptyState(
      icon: Icons.cloud_off,
      title: 'No downloaded playlists',
      message: 'Playlists you open online show up here.',
    );
  }
}

/// The end of a row of the library: the mark of why it is grayed out,
/// where it is, then its [menu].
Widget? _rowEnd(WidgetRef ref, {required bool here, required Widget? menu}) {
  if (here) return menu;
  final mark = AvailabilityMark(
    Availability.notDownloaded,
    explanation: notHereWords(downloads: ref.watch(downloadsAvailableProvider)),
  );
  if (menu == null) return mark;
  return Row(mainAxisSize: MainAxisSize.min, children: [mark, menu]);
}

/// Where a list of the library has nothing saved, in a web browser, which
/// keeps no downloads.
class _NotSavedHere extends StatelessWidget {
  const _NotSavedHere();

  @override
  Widget build(BuildContext context) => const EmptyState(
    icon: Icons.cloud_off,
    title: 'Not saved for offline',
    message: 'It shows here once your server is back.',
  );
}

// --- Albums -----------------------------------------------------------------

class _AlbumsView extends StatelessWidget {
  const _AlbumsView();

  @override
  Widget build(BuildContext context) => _Loaded(
    provider: albumsProvider,
    shown: (albums) => _Albums(albums),
    loading: const SkeletonGrid(),
  );
}

/// The albums shown of [albums]: filtered, and in the order chosen.
List<Album> _albumsShown(WidgetRef ref, List<Album> albums) {
  final options = ref.watch(libraryOptionsProvider);
  final savedOnly = ref.watch(_savedOnlyProvider);
  final saved = ref.watch(_savedAudio);
  // Without the server, what can be played without it.
  final playable = ref.watch(playableNowProvider);
  bool onDevice(Album album) => playable.server
      ? saved.hasAnyOf(album.id)
      : playable.albumOnDevice(album.id);
  final shown = [
    for (final album in albums)
      if ((!savedOnly || onDevice(album)) &&
          options.matches([album.title, album.artist]))
        album,
  ];
  switch (options.albumOrder) {
    case AlbumOrder.added:
      break;
    case AlbumOrder.title:
      shown.sort((a, b) => _byText(a.title, b.title));
    case AlbumOrder.artist:
      shown.sort(
        (a, b) => switch (_byText(a.artist, b.artist)) {
          0 => (a.firstReleaseDate ?? '').compareTo(b.firstReleaseDate ?? ''),
          final order => order,
        },
      );
    case AlbumOrder.year:
      // Newest first; undated last.
      shown.sort(
        (a, b) =>
            (b.firstReleaseDate ?? '').compareTo(a.firstReleaseDate ?? ''),
      );
  }
  return shown;
}

void _openAlbum(WidgetRef ref, Album album) => openPlace(
  ref,
  AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
);

/// An album of the library as a cover, marked as far as it is downloaded.
Widget _albumCover(
  BuildContext context,
  WidgetRef ref,
  Album album,
  SavedAudio saved,
) => CoverTile(
  key: ValueKey(album.id),
  art: ArtSource.album(album.id),
  drag: Playable.album(ProviderScope.containerOf(context), album),
  title: album.title,
  detail: album.artist,
  // Without the server, what is not on this device is grayed out; one
  // added where the server could not be told is marked until it is.
  dimmed: !ref.watch(playableNowProvider).album(album.id),
  badge: !ref.watch(playableNowProvider).album(album.id)
      ? notHereBadge(downloads: ref.watch(downloadsAvailableProvider))
      : ref.watch(libraryChangeWaitsProvider(album.id))
      ? pendingBadge
      : albumBadge(
          downloaded: saved.hasAllOf(album.id),
          partlyDownloaded: saved.asksFor(album.id),
          tracks: album.trackCount,
          tracksWithAudio: album.tracksWithAudio,
        ),
  titleLines: 1,
  menuTooltip: 'Album options',
  menu: (context) => albumMenu(context, ref, album),
  onPlay: ref.watch(playableNowProvider).album(album.id)
      ? () => playAlbum(context, ref, album)
      : null,
  onTap: () => _openAlbum(ref, album),
);

/// Says there are no albums at all.
Widget _noAlbums(WidgetRef ref) => EmptyState(
  icon: Icons.library_music_outlined,
  title: 'Your library is empty',
  message:
      "Add albums from Search. Music in the server's folder shows up "
      'here too.',
  actionLabel: 'Find music',
  onAction: () => goToSearch(ref),
);

class _Albums extends ConsumerWidget {
  const _Albums(this.albums);

  final List<Album> albums;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final grid = ref.watch(
      libraryOptionsProvider.select((options) => options.albumGrid),
    );
    final saved = ref.watch(_savedAudio);
    final shown = _albumsShown(ref, albums);
    if (shown.isEmpty) {
      return _nothingShown(ref, total: albums.length, empty: _noAlbums(ref));
    }
    return PullToRefresh(
      onRefresh: () => ref.refresh(albumsProvider.future),
      child: grid
          ? CustomScrollView(
              slivers: [
                CoverGrid(
                  count: shown.length,
                  titleLines: 1,
                  tile: (index) =>
                      _albumCover(context, ref, shown[index], saved),
                ),
                const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
              ],
            )
          : ListView.builder(
              itemCount: shown.length,
              itemBuilder: (context, index) => _AlbumRow(
                key: ValueKey(shown[index].id),
                album: shown[index],
                saved: saved,
                onTap: () => _openAlbum(ref, shown[index]),
              ),
            ),
    );
  }
}

class _AlbumRow extends ConsumerWidget {
  const _AlbumRow({
    super.key,
    required this.album,
    required this.saved,
    required this.onTap,
  });

  final Album album;
  final SavedAudio saved;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    List<MenuEntry> menu(BuildContext context) =>
        albumMenu(context, ref, album);
    // Its menu also from a right click, or from the keyboard as on Windows.
    final subject = MenuSubject(
      title: album.title,
      detail: Text(album.artist),
      art: ArtImage(source: ArtSource.album(album.id), size: 44),
    );
    final playable = Playable.album(ProviderScope.containerOf(context), album);
    // On a phone the row opens the same menu when held, with the devices at
    // its top.
    final phone = isPhone(context);
    void open() => showMenuAt(
      context,
      centerOf(context),
      menu,
      subject: subject,
      top: phone ? PlayOnRow(playable: playable) : null,
    );
    final row = ContextMenuArea(
      entries: menu,
      subject: subject,
      longPress: false,
      child: _tile(context, ref, theme, menu, open: open),
    );
    // Picked up with a pointer; a finger scrolls, and holds for the menu.
    return phone ? row : PlayableDrag(playable: playable, child: row);
  }

  Widget _tile(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    MenuEntries menu, {
    required VoidCallback open,
  }) {
    // Without the server, what is not on this device is grayed out; one
    // added where the server could not be told is marked until it is.
    final here = ref.watch(playableNowProvider).album(album.id);
    final waits = ref.watch(libraryChangeWaitsProvider(album.id));
    final muted = here
        ? null
        : TextStyle(color: ModuloColors.of(context).textMuted);
    return ListTile(
      leading: ArtTakeoff(
        size: 48,
        tag: ArtSource.album(album.id),
        picture: (size, standIn) => ArtImage(
          source: ArtSource.album(album.id),
          size: size,
          standIn: standIn,
        ),
      ),
      title: Text(
        album.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: muted,
      ),
      subtitle: Text(
        [album.artist, ?album.year].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: muted,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!here)
            AvailabilityMark(
              Availability.notDownloaded,
              explanation: notHereWords(
                downloads: ref.watch(downloadsAvailableProvider),
              ),
            )
          else if (waits)
            const PendingMark()
          else
            ?switch (albumBadge(
              downloaded: saved.hasAllOf(album.id),
              partlyDownloaded: saved.asksFor(album.id),
              tracks: album.trackCount,
              tracksWithAudio: album.tracksWithAudio,
            )) {
              final badge? => Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Tooltip(
                  message: badge.label,
                  child: Icon(
                    badge.icon,
                    size: 20,
                    color: badge.muted
                        ? theme.colorScheme.onSurfaceVariant
                        : ModuloColors.of(context).accent,
                  ),
                ),
              ),
              null => null,
            },
          // On a phone the row opens the same menu when held.
          if (!isPhone(context))
            MoreButton(tooltip: 'Album options', entries: menu),
        ],
      ),
      onTap: () {
        ArtTakeoff.from(context);
        onTap();
      },
      onLongPress: open,
    );
  }
}

// --- Artists ----------------------------------------------------------------

class _ArtistsView extends StatelessWidget {
  const _ArtistsView();

  @override
  Widget build(BuildContext context) => _Loaded(
    provider: libraryArtistsProvider,
    shown: (artists) => _Artists(artists),
    loading: const SkeletonGrid(round: true),
  );
}

/// The artists shown of [artists]: filtered, and in the order chosen.
List<LibraryArtist> _artistsShown(WidgetRef ref, List<LibraryArtist> artists) {
  final options = ref.watch(libraryOptionsProvider);
  final savedOnly = ref.watch(_savedOnlyProvider);
  // Those with an album downloaded to this device.
  final Set<String>? saved;
  if (savedOnly) {
    final downloads = ref.watch(_savedAudio);
    final playable = ref.watch(playableNowProvider);
    saved = {
      for (final album in ref.watch(albumsProvider).value ?? const <Album>[])
        if (playable.server
            ? downloads.hasAnyOf(album.id)
            : playable.albumOnDevice(album.id))
          for (final credit in album.artists) ?credit.artistId,
    };
  } else {
    saved = null;
  }
  final shown = [
    for (final artist in artists)
      if ((saved == null || saved.contains(artist.id)) &&
          options.matches([artist.name, artist.disambiguation]))
        artist,
  ];
  if (options.artistOrder == ArtistOrder.albums) {
    shown.sort((a, b) => b.albums.compareTo(a.albums));
  }
  return shown;
}

/// An artist of the library as a round photo, with how many albums of
/// theirs it has.
Widget _artistCover(WidgetRef ref, LibraryArtist artist) => CoverTile(
  key: ValueKey(artist.id),
  menuTooltip: 'Artist options',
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
  // By the catalog's ID for one MusicBrainz does not know.
  art: ArtSource.artist(artist.musicbrainzId ?? artist.id),
  icon: Icons.person,
  circle: true,
  title: artist.name,
  titleLines: 1,
  detail: switch (artist.albums) {
    0 => artist.following ? 'Following' : '',
    1 => '1 album',
    final albums => '$albums albums',
  },
  onTap: () => openPlace(
    ref,
    ArtistPlace(
      name: artist.name,
      catalogId: artist.id,
      musicbrainzId: artist.musicbrainzId,
    ),
  ),
);

class _Artists extends ConsumerWidget {
  const _Artists(this.artists);

  final List<LibraryArtist> artists;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = _artistsShown(ref, artists);
    if (shown.isEmpty) {
      return _nothingShown(
        ref,
        total: artists.length,
        empty: EmptyState(
          icon: Icons.person_outline,
          title: 'No artists yet',
          message: 'Artists from your albums, and those you follow.',
          actionLabel: 'Find music',
          onAction: () => goToSearch(ref),
        ),
      );
    }
    return PullToRefresh(
      onRefresh: () => ref.refresh(libraryArtistsProvider.future),
      child: CustomScrollView(
        slivers: [
          CoverGrid(
            count: shown.length,
            titleLines: 1,
            tile: (index) => _artistCover(ref, shown[index]),
          ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
        ],
      ),
    );
  }
}

// --- Songs ------------------------------------------------------------------

/// The songs: a page at a time from the server when it can find and order
/// them, and otherwise all of them from the copy kept on the device, which
/// is also all there is to show without the server, or when only what is
/// downloaded is asked for.
class _SongsView extends ConsumerWidget {
  const _SongsView();

  static const _loading = SkeletonRows(count: 12);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(_savedOnlyProvider) && ref.watch(onlineProvider)) {
      final capabilities = ref.watch(capabilitiesProvider);
      if (capabilities.value?.songPages ?? false) {
        return const _SongPagesView();
      }
      // Not yet known, and worth waiting for rather than fetching every
      // song for nothing.
      if (!capabilities.hasValue && !capabilities.hasError) {
        return const SkeletonFill(child: _loading);
      }
    }
    return _Loaded(
      provider: songsProvider,
      shown: (songs) => _Songs(songs),
      loading: _loading,
    );
  }
}

/// What the songs are asked of the server by: the library's options, a new
/// order at once, and words once typing pauses.
class _SongQueryNotifier extends Notifier<SongQuery> {
  static const _typing = Duration(milliseconds: 300);

  Timer? _typed;

  SongQuery _of(LibraryOptions options) => SongQuery(
    words: options.filter.trim(),
    // Chosen where the server could, and asked of one that cannot.
    order: options.songOrder == SongOrder.plays && !ref.read(_topSongsProvider)
        ? SongOrder.added.name
        : options.songOrder.name,
  );

  @override
  SongQuery build() {
    ref.watch(_topSongsProvider);
    ref.onDispose(() => _typed?.cancel());
    ref.listen(libraryOptionsProvider, (_, options) {
      _typed?.cancel();
      final query = _of(options);
      if (query == state) return;
      if (query.order != state.order || query.words.isEmpty) {
        state = query;
      } else {
        _typed = Timer(
          _typing,
          () => state = _of(ref.read(libraryOptionsProvider)),
        );
      }
    });
    return _of(ref.read(libraryOptionsProvider));
  }
}

final _songQueryProvider = NotifierProvider<_SongQueryNotifier, SongQuery>(
  _SongQueryNotifier.new,
);

/// Whether the songs come from the server, which can order them by how
/// often they were played: not without it, or when only what is downloaded
/// is listed, from the copy kept on the device.
final _topSongsProvider = Provider<bool>(
  (ref) =>
      !ref.watch(_savedOnlyProvider) &&
      ref.watch(onlineProvider) &&
      (ref.watch(capabilitiesProvider).value?.topSongs ?? false),
);

/// The songs a page at a time, found and ordered by the server.
class _SongPagesView extends ConsumerStatefulWidget {
  const _SongPagesView();

  @override
  ConsumerState<_SongPagesView> createState() => _SongPagesViewState();
}

class _SongPagesViewState extends ConsumerState<_SongPagesView> {
  /// The query whose songs are shown. They stay on screen while the next
  /// query's first page comes, so typing does not empty the list.
  SongQuery? _shown;

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(_songQueryProvider);
    final wanted = ref.watch(songPagesProvider(query));
    var shown = query;
    var pages = wanted;
    final before = _shown;
    if (wanted.hasValue || wanted.hasError) {
      _shown = query;
    } else if (before != null && before != query) {
      final previous = ref.watch(songPagesProvider(before));
      if (previous.hasValue) (shown, pages) = (before, previous);
    }
    return pages.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => const SkeletonFill(child: _SongsView._loading),
      error: (error, _) => ErrorState(
        message: '$error',
        onRetry: () => ref.invalidate(songPagesProvider(query)),
      ),
      data: (pages) => _PagedSongs(query: shown, pages: pages),
    );
  }
}

class _PagedSongs extends ConsumerWidget {
  const _PagedSongs({required this.query, required this.pages});

  final SongQuery query;
  final SongPages pages;

  /// How far ahead of the rows shown the next page is fetched.
  static const _ahead = 30;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (pages.total == 0) {
      return _nothingShown(
        ref,
        total: pages.libraryTotal,
        filter: query.words,
        empty: const _NoSongs(),
      );
    }
    final songs = ref.read(songPagesProvider(query).notifier);
    Future<void> playFrom(int index) async {
      final playback = ref.read(playbackProvider.notifier);
      final (around, startAt) = await songs.around(index);
      if (around.isEmpty) return;
      await playback.playList([
        for (final song in around) QueueItem.listed(song.listed),
      ], startAt: startAt);
    }

    // Ordered by how often each was played, each says how often, where
    // the server does.
    final counts =
        query.order == SongOrder.plays.name &&
        ref.watch(listeningAvailableProvider);
    // Several of them can be picked, to be carried together: those fetched.
    return SongPicking(
      // A new search starts with none picked.
      key: ValueKey(query),
      count: pages.total,
      keyAt: (index) => pages[index]?.listed.track.id,
      playableAt: (index) => switch (pages[index]) {
        final song? => Playable.song(song.listed),
        null => null,
      },
      trackIdAt: (index) => pages[index]?.listed.track.id,
      child: PullToRefresh(
        onRefresh: () => ref.refresh(songPagesProvider(query).future),
        child: ListView.builder(
          // The heads of the columns first, on a wide screen.
          itemCount: pages.total + 1,
          itemBuilder: (context, row) {
            if (row == 0) return TrackListHeader(album: true, plays: counts);
            final index = row - 1;
            final song = pages[index];
            if (song == null) {
              songs.need(index);
              return const TrackRowStandIn();
            }
            songs.need(index + _ahead);
            return ListedTrackTile(
              listed: song.listed,
              pick: song.listed.track.id,
              // An older server's songs say none: nothing is shown then.
              plays: counts ? song.plays : null,
              onPlay: () => playFrom(index),
            );
          },
        ),
      ),
    );
  }
}

class _NoSongs extends ConsumerWidget {
  const _NoSongs();

  @override
  Widget build(BuildContext context, WidgetRef ref) => EmptyState(
    icon: Icons.music_note_outlined,
    title: 'No songs yet',
    message: 'Songs from your albums show up here.',
    actionLabel: 'Find music',
    onAction: () => goToSearch(ref),
  );
}

/// The songs shown of [songs], from the copy kept on the device: filtered,
/// and in the order chosen.
List<ListedTrack> _songsShown(WidgetRef ref, List<SavedSong> songs) {
  final options = ref.watch(libraryOptionsProvider);
  final savedOnly = ref.watch(_savedOnlyProvider);
  final playable = savedOnly ? ref.watch(playableNowProvider) : null;
  final shown = [
    for (final song in songs)
      if ((playable == null || playable.onDevice(song.listed.track.id)) &&
          options.matches([
            song.listed.track.title,
            song.listed.track.artist,
            song.listed.album?.title,
          ]))
        song.listed,
  ];
  switch (options.songOrder) {
    // How often each was played is the server's to know: as added here.
    case SongOrder.added || SongOrder.plays:
      break;
    case SongOrder.title:
      shown.sort((a, b) => _byText(a.track.title, b.track.title));
    case SongOrder.artist:
      shown.sort((a, b) => _byText(a.track.artist, b.track.artist));
    case SongOrder.album:
      shown.sort((a, b) => _byText(a.album?.title ?? '', b.album?.title ?? ''));
  }
  return shown;
}

class _Songs extends ConsumerWidget {
  const _Songs(this.songs);

  final List<SavedSong> songs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = _songsShown(ref, songs);
    if (shown.isEmpty) {
      return _nothingShown(ref, total: songs.length, empty: const _NoSongs());
    }
    // Several of them can be picked, to be carried together.
    return SongPicking(
      count: shown.length,
      keyAt: (index) => shown[index].track.id,
      playableAt: (index) => Playable.song(shown[index]),
      trackIdAt: (index) => shown[index].track.id,
      child: PullToRefresh(
        onRefresh: () => ref.refresh(songsProvider.future),
        child: ListView.builder(
          // The heads of the columns first, on a wide screen.
          itemCount: shown.length + 1,
          itemBuilder: (context, index) => index == 0
              ? const TrackListHeader(album: true)
              : ListedTrackTile(
                  listed: shown[index - 1],
                  pick: shown[index - 1].track.id,
                  onPlay: () => ref.read(playbackProvider.notifier).playList([
                    for (final listed in shown) QueueItem.listed(listed),
                  ], startAt: index - 1),
                ),
        ),
      ),
    );
  }
}
