import 'dart:async';

import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/collections/collections_state.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/play_button.dart';

/// The library's search, while it is open.
Route<void>? _open;

/// Opens the search of the whole library over whatever [navigator] shows,
/// closing what is over the app's own pages first; or closes it, if it is
/// open. Ctrl+K does this.
void toggleLibrarySearch(NavigatorState navigator) {
  if (_open case final open? when open.isActive) {
    if (open.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(open);
    }
    return;
  }
  navigator.popUntil((route) => route.isFirst);
  final route = RawDialogRoute<void>(
    barrierDismissible: true,
    barrierLabel: 'Close search',
    barrierColor: const Color(0x99000000),
    transitionDuration: Motion.hover,
    pageBuilder: (context, _, _) => const LibrarySearch(),
    transitionBuilder: (context, animation, _, child) => Motion.reduced(context)
        ? child
        : FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Motion.enter),
            child: child,
          ),
  );
  _open = route;
  unawaited(
    navigator.push(route).whenComplete(() {
      if (_open == route) _open = null;
    }),
  );
}

/// Finds the collections, playlists, albums, artists and songs of the
/// library whose names have the words typed, the best answers first in
/// each. The arrow keys choose among them, Enter opens the one chosen or
/// plays a song, and the button at the end of a collection, a playlist or
/// an album plays it. While the
/// server is there, the last choice searches for the words beyond the
/// library.
class LibrarySearch extends ConsumerStatefulWidget {
  const LibrarySearch({super.key});

  @override
  ConsumerState<LibrarySearch> createState() => _LibrarySearchState();
}

/// Something found, and what choosing it does.
class _Found {
  const _Found({
    required this.title,
    required this.detail,
    required this.art,
    required this.choose,
    this.play,
    this.menu,
  });

  final String title;
  final String detail;
  final Widget art;

  /// Opens it, or plays it if it is a song.
  final VoidCallback choose;

  /// Plays a collection, a playlist or an album without opening it.
  final VoidCallback? play;

  /// A song's menu, for a right click or a long press on its row.
  final MenuEntries? menu;
}

class _LibrarySearchState extends ConsumerState<LibrarySearch> {
  /// How long typing pauses before the server is asked for songs.
  static const _typing = Duration(milliseconds: 250);

  /// The most of each kind shown.
  static const _collections = 3;
  static const _playlists = 3;
  static const _albums = 4;
  static const _artists = 3;
  static const _songs = 5;

  /// Of the songs the server finds first, how many are ranked by how well
  /// their names answer.
  static const _songsRanked = 30;

  static const _art = 40.0;

  final _text = TextEditingController();
  final _chosenRow = GlobalKey();

  /// The words typed, lowercased.
  String _words = '';

  /// The words the server is asked for songs by, once typing pauses.
  String _asked = '';
  Timer? _typed;

  /// The query whose songs are shown, kept while the next one's come.
  SongQuery? _songsOf;

  int _chosen = 0;

  @override
  void dispose() {
    _typed?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _type(String text) {
    final words = text.trim().toLowerCase();
    if (words == _words) return;
    setState(() {
      _words = words;
      _chosen = 0;
    });
    _typed?.cancel();
    _typed = Timer(_typing, () {
      if (mounted) setState(() => _asked = words);
    });
  }

  /// Whether [haystack] has each of the words typed.
  bool _matches(Iterable<String?> haystack) {
    final text = haystack.whereType<String>().join(' ').toLowerCase();
    return _words.split(RegExp(r'\s+')).every(text.contains);
  }

  /// How well [title] answers the words typed, best first: it starts with
  /// them, one of its words does, it has them all, or only what else is
  /// known of it does.
  int _rank(String title) {
    final lower = title.toLowerCase();
    if (lower.startsWith(_words)) return 0;
    if (lower.contains(' $_words')) return 1;
    if (_words.split(RegExp(r'\s+')).every(lower.contains)) return 2;
    return 3;
  }

  /// [found] ranked by [title], the best [most].
  List<T> _best<T>(Iterable<T> found, String Function(T) title, int most) {
    final ranked = [for (final item in found) (item, _rank(title(item)))];
    // Stable, so the same rank keeps its list's order.
    mergeSort(ranked, compare: (a, b) => a.$2.compareTo(b.$2));
    return [for (final (item, _) in ranked.take(most)) item];
  }

  /// Runs [action], and closes the search.
  void _then(VoidCallback action) {
    action();
    Navigator.of(context).pop();
  }

  List<(String, List<_Found>)> _found() {
    if (_words.isEmpty) return const [];
    final online = ref.watch(onlineProvider);
    // Without the server, only what is downloaded can be played.
    final savedOnly = !online && ref.watch(downloadsAvailableProvider);
    final downloads = savedOnly ? ref.watch(downloadsProvider) : null;
    final saved = savedOnly ? ref.watch(playableNowProvider) : null;
    final albums = [
      for (final album in ref.watch(albumsProvider).value ?? const <Album>[])
        if (saved == null || saved.albumOnDevice(album.id)) album,
    ];
    final withSaved = saved == null
        ? null
        : {
            for (final album in albums)
              for (final credit in album.artists) ?credit.artistId,
          };
    final favorites = ref.watch(favoritesProvider).value;

    // Found by their names or whose they are, as the library lists them.
    final collections = [
      for (final collection in _best(
        [
          for (final collection
              in ref.watch(collectionsProvider).value ?? const <Collection>[])
            if ((downloads == null ||
                    downloads.collection(collection.id).saved > 0) &&
                _matches([collection.name, collection.owner]))
              collection,
        ],
        (collection) => collection.name,
        _collections,
      ))
        _Found(
          title: collection.name,
          detail: collection.detail,
          art: CollectionArtView(art: collection.art, size: _art),
          choose: () => openPlace(ref, CollectionPlace(collection.id)),
          play: () => playCollection(
            actingOf(context),
            collection.id,
            name: collection.name,
          ),
        ),
    ];

    final playlists = <_Found>[
      if (favorites != null &&
          favorites.isNotEmpty &&
          (downloads == null || downloads.favoritesDownload.saved > 0) &&
          _matches(['Favorite songs']))
        _Found(
          title: 'Favorite songs',
          detail: trackCount(favorites.length),
          art: const CollectionArtView(art: FavoritesArt(), size: _art),
          choose: () => openPlace(ref, const FavoritesPlace()),
          play: () => playPlaylist(
            context,
            ref,
            const FavoritesPlace(),
            name: 'Favorite songs',
          ),
        ),
      for (final playlist in _best(
        [
          for (final playlist
              in ref.watch(playlistsProvider).value ?? const <Playlist>[])
            if ((downloads == null ||
                    downloads.playlist(playlist.id).saved > 0) &&
                _matches([playlist.name, playlist.owner]))
              playlist,
        ],
        (playlist) => playlist.name,
        _playlists,
      ))
        _Found(
          title: playlist.name,
          detail: playlist.isOwner
              ? trackCount(playlist.trackCount)
              : 'From ${playlist.owner}',
          art: CollectionArtView(art: playlist.art, size: _art),
          choose: () => openPlace(ref, PlaylistPlace(playlist.id)),
          play: () => playPlaylist(
            context,
            ref,
            PlaylistPlace(playlist.id),
            name: playlist.name,
          ),
        ),
    ].take(_playlists).toList();

    final foundAlbums = [
      for (final album in _best(
        albums.where((album) => _matches([album.title, album.artist])),
        (album) => album.title,
        _albums,
      ))
        _Found(
          title: album.title,
          detail: [album.artist, ?album.year].join(' · '),
          art: ArtImage(source: ArtSource.album(album.id), size: _art),
          choose: () => openPlace(
            ref,
            AlbumPlace(catalogId: album.id, musicbrainzId: album.musicbrainzId),
          ),
          play: () => playAlbum(context, ref, album),
        ),
    ];

    final artists = [
      for (final artist in _best(
        (ref.watch(libraryArtistsProvider).value ?? const <LibraryArtist>[])
            .where(
              (artist) =>
                  (withSaved == null || withSaved.contains(artist.id)) &&
                  _matches([artist.name, artist.disambiguation]),
            ),
        (artist) => artist.name,
        _artists,
      ))
        _Found(
          title: artist.name,
          detail: switch (artist.albums) {
            0 => artist.following ? 'Following' : '',
            1 => '1 album',
            final albums => '$albums albums',
          },
          art: ArtImage(
            source: ArtSource.artist(artist.musicbrainzId ?? artist.id),
            size: _art,
            icon: Icons.person,
            circle: true,
          ),
          choose: () => openPlace(
            ref,
            ArtistPlace(
              name: artist.name,
              catalogId: artist.id,
              musicbrainzId: artist.musicbrainzId,
            ),
          ),
        ),
    ];

    final playback = ref.read(playbackProvider.notifier);
    final songs = [
      for (final listed in _best(
        _songsFound(savedOnly: savedOnly, saved: saved),
        (listed) => listed.track.title,
        _songs,
      ))
        _Found(
          title: listed.track.title,
          detail: [listed.track.artist, ?listed.album?.title].join(' · '),
          art: ArtImage(source: listed.art, size: _art, icon: Icons.music_note),
          choose: () =>
              playback.playList([QueueItem.listed(listed)], startAt: 0),
          // Going to another page leaves the search.
          menu: (context) => TrackMenu.entries(
            context,
            ref,
            listed,
            leaving: () => Navigator.of(this.context).pop(),
          ),
        ),
    ];

    return [
      if (collections.isNotEmpty) ('Collections', collections),
      if (playlists.isNotEmpty) ('Playlists', playlists),
      if (foundAlbums.isNotEmpty) ('Albums', foundAlbums),
      if (artists.isNotEmpty) ('Artists', artists),
      if (songs.isNotEmpty) ('Songs', songs),
    ];
  }

  /// The songs with the words typed: found by the server, those played
  /// most first where it counts plays, or else from the copy of the
  /// library kept on the device.
  Iterable<ListedTrack> _songsFound({
    required bool savedOnly,
    required PlayableNow? saved,
  }) {
    final capabilities = ref.watch(capabilitiesProvider);
    if (!savedOnly && ref.watch(onlineProvider)) {
      if (capabilities.value?.songPages ?? false) {
        if (_asked.isEmpty) return const [];
        var query = SongQuery(
          words: _asked,
          order: (capabilities.value?.topSongs ?? false) ? 'plays' : 'added',
        );
        var pages = ref.watch(songPagesProvider(query)).value;
        if (pages != null) {
          _songsOf = query;
        } else if (_songsOf case final before? when before != query) {
          pages = ref.watch(songPagesProvider(before)).value;
          query = before;
        }
        if (pages == null) return const [];
        return [
          for (var index = 0; index < pages.total; index++)
            if (index < _songsRanked) ?pages[index]?.listed,
        ];
      }
      // Worth waiting for rather than fetching every song for nothing.
      if (!capabilities.hasValue && !capabilities.hasError) return const [];
    }
    return [
      for (final song in ref.watch(songsProvider).value ?? const <SavedSong>[])
        if ((saved == null || saved.onDevice(song.listed.track.id)) &&
            _matches([
              song.listed.track.title,
              song.listed.track.artist,
              song.listed.album?.title,
            ]))
          song.listed,
    ];
  }

  /// Moves the choice [by] rows, round from one end to the other.
  void _move(int by, int rows) {
    if (rows == 0) return;
    setState(() => _chosen = (_chosen + by) % rows);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _chosenRow.currentContext;
      if (row != null && row.mounted) {
        Scrollable.ensureVisible(
          row,
          alignmentPolicy: by > 0
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      }
    });
  }

  void _searchOnline() {
    final words = _text.text.trim();
    _then(() {
      ref.read(searchProvider.notifier).submit(words);
      goToSearch(ref);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sections = _found();
    final rows = [for (final (_, found) in sections) ...found];
    // Beyond the library, on the server.
    final online = _words.isNotEmpty && ref.watch(onlineProvider);
    final choices = rows.length + (online ? 1 : 0);
    final chosen = choices == 0 ? -1 : _chosen.clamp(0, choices - 1);

    void choose() {
      if (chosen < 0) return;
      if (chosen < rows.length) {
        _then(rows[chosen].choose);
      } else {
        _searchOnline();
      }
    }

    // Each row with its place among the choices.
    var counted = 0;
    final numbered = [
      for (final (label, found) in sections)
        (label, [for (final item in found) (counted++, item)]),
    ];
    final list = <Widget>[
      for (final (label, found) in numbered) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.sm,
            Space.lg,
            Space.xs,
          ),
          child: Semantics(
            header: true,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: Palette.textSecondary,
              ),
            ),
          ),
        ),
        for (final (index, item) in found)
          _Row(
            key: index == chosen ? _chosenRow : null,
            found: item,
            chosen: index == chosen,
            onChoose: () => _then(item.choose),
            onPlay: switch (item.play) {
              final play? => () => _then(play),
              null => null,
            },
          ),
      ],
      if (_words.isNotEmpty && rows.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.md,
            Space.lg,
            Space.sm,
          ),
          child: Text(
            'Nothing in your library',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: Palette.textMuted,
            ),
          ),
        ),
      if (online)
        _Row(
          key: rows.length == chosen ? _chosenRow : null,
          found: _Found(
            title: 'Search for "${_text.text.trim()}"',
            detail: 'Beyond your library',
            art: const SizedBox.square(
              dimension: _art,
              child: Icon(Icons.travel_explore, color: Palette.textSecondary),
            ),
            choose: _searchOnline,
          ),
          chosen: rows.length == chosen,
          onChoose: _searchOnline,
        ),
    ];

    final wide = !isPhone(context);
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Space.lg,
            wide ? 72 : Space.sm,
            Space.lg,
            Space.lg,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Material(
              color: Palette.menu,
              elevation: 12,
              borderRadius: BorderRadius.circular(Radii.panel),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) {
                      if (event is KeyUpEvent) return KeyEventResult.ignored;
                      final by = switch (event.logicalKey) {
                        LogicalKeyboardKey.arrowDown => 1,
                        LogicalKeyboardKey.arrowUp => -1,
                        _ => 0,
                      };
                      if (by == 0) return KeyEventResult.ignored;
                      _move(by, choices);
                      return KeyEventResult.handled;
                    },
                    child: TextField(
                      controller: _text,
                      autofocus: true,
                      onChanged: _type,
                      textInputAction: TextInputAction.go,
                      onSubmitted: (_) => choose(),
                      // The cursor stays, should nothing be chosen.
                      onEditingComplete: () {},
                      decoration: const InputDecoration(
                        hintText: 'Search your library',
                        prefixIcon: Icon(Icons.search),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(
                          vertical: Space.lg,
                        ),
                      ),
                    ),
                  ),
                  if (list.isNotEmpty) ...[
                    const Divider(height: 1, color: Palette.line),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: Space.sm),
                        children: list,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One thing found: its picture, its name and a word on it, lit when
/// chosen or pointed at; and, pointed at or chosen, a button to play it.
class _Row extends StatefulWidget {
  const _Row({
    super.key,
    required this.found,
    required this.chosen,
    required this.onChoose,
    this.onPlay,
  });

  final _Found found;
  final bool chosen;
  final VoidCallback onChoose;
  final VoidCallback? onPlay;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final found = widget.found;
    final onPlay = widget.onPlay;
    final lit = widget.chosen || _hovered;
    final menu = found.menu;
    final row = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: widget.chosen
            ? Palette.selected
            : _hovered
            ? Palette.hover
            : Colors.transparent,
        child: InkWell(
          onTap: widget.onChoose,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.md,
              vertical: Space.xs + 2,
            ),
            child: Row(
              children: [
                found.art,
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        found.title,
                        style: theme.textTheme.bodyLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (found.detail.isNotEmpty)
                        Text(
                          found.detail,
                          style: theme.textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (onPlay != null)
                  Opacity(
                    opacity: lit ? 1 : 0,
                    child: IgnorePointer(
                      ignoring: !lit,
                      child: ExcludeSemantics(
                        excluding: !lit,
                        child: PlayButton(
                          size: 32,
                          tooltip: 'Play ${found.title}',
                          onPressed: onPlay,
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
    if (menu == null) return row;
    return ContextMenuArea(
      entries: menu,
      subject: MenuSubject(
        title: found.title,
        detail: found.detail.isEmpty ? null : Text(found.detail),
        art: found.art,
      ),
      child: row,
    );
  }
}
