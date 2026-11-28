import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart' show clockProvider;
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The library, from the server when it can be reached and from the copy
/// saved on this device when it cannot.
///
/// Every answer from the server is saved as it arrives, so the saved copy is
/// as fresh as the last time each thing was looked at. All the library's
/// songs are the exception: there can be many thousands, so they are looked
/// through a page at a time with the server, and the copy for use without
/// it is fetched again only when it is out of date.
class LibraryRepository {
  LibraryRepository({
    required this._api,
    required this._store,
    required this._reportOnline,
    this._now = DateTime.now,
    this._onSongsKept = _nothing,
  });

  final ServerApi _api;
  final OfflineStore _store;
  final void Function(bool online) _reportOnline;
  final DateTime Function() _now;

  /// Told when the copy of the songs has been fetched again in the
  /// background.
  final void Function() _onSongsKept;

  static void _nothing() {}

  static const _albums = 'me-albums';
  static const _songs = 'me-songs';

  /// When the copy of the songs was fetched, and of which version of the
  /// library: a small document, read without reading the songs.
  static const _songsKept = 'me-songs-kept';

  /// How long the copy of the songs is trusted while the songs in the
  /// library stay the same: their titles and audio may change.
  static const songsKeptFor = Duration(days: 1);
  static const _artists = 'me-artists';
  static String _album(String id) => albumDocument(id);
  static const _favorites = 'favorites';
  static const _recommendations = 'recommendations';
  static const _capabilities = 'capabilities';
  static const _playlists = 'playlists';
  static String _playlist(String id) => playlistDocument(id);
  static const _collections = 'collections';

  /// The names the saved copies of an album, and of a track's lyrics, go
  /// by: what a download keeps of them for use without the server.
  static String albumDocument(String id) => 'album-$id';
  static String lyricsDocument(String trackId) => 'lyrics-$trackId';
  static String playlistDocument(String id) => 'playlist-$id';
  static String collectionDocument(String id) => 'collection-$id';

  /// Whether the document called [name] is the copy of a page, kept as it
  /// was last looked at: an album, a playlist or a track's lyrics.
  static bool isPage(String name) =>
      name.startsWith(albumDocument('')) ||
      name.startsWith(playlistDocument('')) ||
      name.startsWith(collectionDocument('')) ||
      name.startsWith(lyricsDocument(''));

  /// The pages saved in [store] that are of something the person keeps:
  /// their library's albums, and their playlists, as last listed.
  static Future<Set<String>> savedPages(OfflineStore store) async {
    final albums = await store.readDocument(_albums);
    final playlists = await store.readDocument(_playlists);
    final collections = await store.readDocument(_collections);
    try {
      return {
        if (albums != null)
          for (final album in ServerApi.parseAlbums(albums))
            albumDocument(album.id),
        if (playlists != null)
          for (final playlist in ServerApi.parsePlaylists(playlists))
            playlistDocument(playlist.id),
        if (collections != null)
          for (final collection in ServerApi.parseCollections(collections))
            collectionDocument(collection.id),
      };
    } on Object catch (error) {
      // Not what this version saves: nothing can be told to be kept.
      throw StateError('The saved library cannot be read: $error');
    }
  }

  /// The signed-in person's albums, most recently added first.
  Future<List<Album>> albums() async =>
      ServerApi.parseAlbums(await _document(_albums, _api.myAlbumsDocument));

  /// The songs on the signed-in person's albums, all of them, as kept on
  /// the device to list them without the server.
  ///
  /// The copy kept is fetched again only when it is out of date: when the
  /// songs in the library have changed since, as the server says when asked
  /// for one song, or when it is [songsKeptFor] old.
  Future<List<SavedSong>> songs() async =>
      ServerApi.parseSongs(await _songsDocument());

  Future<Json> _songsDocument() async {
    final kept = await _store.readDocument(_songsKept);
    if (kept != null && !_isOld(kept) && await _isCurrent(kept)) {
      final saved = await _store.readDocument(_songs);
      if (saved != null) return saved;
    }
    return _document(_songs, _api.mySongsDocument, then: _noteSongsKept);
  }

  /// Fetches all the songs again to keep, if the copy kept is not of
  /// [version] of the library or is [songsKeptFor] old.
  Future<void> keepSongsUpToDate(String version) async {
    final kept = await _store.readDocument(_songsKept);
    if (kept != null && kept['version'] == version && !_isOld(kept)) return;
    await (_keepingSongs ??= _document(
      _songs,
      _api.mySongsDocument,
      then: _noteSongsKept,
    ).whenComplete(() => _keepingSongs = null));
    _onSongsKept();
  }

  /// Has the next [songs] fetch them all again, as after an album was read
  /// again: what its songs are called may have changed, which the version
  /// of the library does not say.
  Future<void> songsChanged() => _store.removeDocument(_songsKept);

  /// The songs being fetched to keep, while they are.
  Future<Json>? _keepingSongs;

  Future<void> _noteSongsKept(Json songs) => _store.writeDocument(_songsKept, {
    'version': songs['version'],
    'fetched_at': _now().millisecondsSinceEpoch,
  });

  bool _isOld(Json kept) => switch (kept['fetched_at']) {
    final int at =>
      _now().difference(DateTime.fromMillisecondsSinceEpoch(at)) >=
          songsKeptFor,
    _ => true,
  };

  /// Whether the songs kept, as [kept] describes them, are those the
  /// library has now. Without the server, they are the best there is.
  Future<bool> _isCurrent(Json kept) async {
    try {
      final page = await _api.songPageDocument(limit: 1);
      _reportOnline(true);
      return page['version'] == kept['version'];
    } on ServerUnreachableException {
      _reportOnline(false);
      return true;
    } on ServerException {
      // A server from before songs came a page at a time cannot say: it is
      // asked for them all, as it was then.
      return false;
    }
  }

  /// Some of the songs on the signed-in person's albums: those [query]
  /// finds, from [offset] on. Never kept: without the server, [songs] lists
  /// them.
  Future<SongPage> songPage(
    SongQuery query, {
    int offset = 0,
    int limit = SongPages.size,
  }) async {
    final Json document;
    try {
      document = await _api.songPageDocument(
        words: query.words,
        order: query.order,
        offset: offset,
        limit: limit,
      );
    } on ServerUnreachableException {
      _reportOnline(false);
      rethrow;
    }
    _reportOnline(true);
    return SongPage.fromJson(document);
  }

  /// The artists of the signed-in person's albums, and those they follow.
  Future<List<LibraryArtist>> artists() async =>
      ServerApi.parseArtists(await _document(_artists, _api.myArtistsDocument));

  Future<AlbumDetail> album(String id) async => AlbumDetail.fromJson(
    await _document(_album(id), () => _api.albumDocument(id)),
  );

  /// The signed-in person's favorite tracks, newest first.
  Future<List<ListedTrack>> favorites() async => ServerApi.parseFavorites(
    await _document(_favorites, _api.favoritesDocument),
  );

  /// What the server can do. Without the server, what it last said, or
  /// nothing.
  Future<Capabilities> capabilities() async {
    try {
      return Capabilities.fromJson(
        await _document(_capabilities, _api.capabilitiesDocument),
      );
    } on ServerException {
      return const Capabilities();
    }
  }

  Future<List<RecommendationSection>> recommendations() async =>
      ServerApi.parseRecommendations(
        await _document(_recommendations, _api.recommendationsDocument),
      );

  Future<List<Playlist>> playlists() async => ServerApi.parsePlaylists(
    await _document(_playlists, _api.playlistsDocument),
  );

  Future<PlaylistDetail> playlist(String id) async => PlaylistDetail.fromJson(
    await _document(_playlist(id), () => _api.playlistDocument(id)),
  );

  Future<List<Collection>> collections() async => ServerApi.parseCollections(
    await _document(_collections, _api.collectionsDocument),
  );

  Future<CollectionDetail> collection(String id) async =>
      CollectionDetail.fromJson(
        await _document(
          collectionDocument(id),
          () => _api.collectionDocument(id),
        ),
      );

  /// What is pinned to the sidebar, as the server sent it, or as it was
  /// last seen.
  Future<Json> pins() => _document(pinsDocument, _api.pinsDocument);

  /// Pins [pins] on the server, and keeps the copy seen without it.
  Future<void> setPins(List<Json> pins) async {
    await _api.setPins(pins);
    await _store.writeDocument(pinsDocument, {'items': pins});
  }

  static const pinsDocument = 'pins';

  /// A track's lyrics, or `null` if there are none. That there are none is
  /// saved too, so it is known offline.
  Future<Lyrics?> lyrics(String trackId) async {
    final document = await _document(
      lyricsDocument(trackId),
      () async => await _api.lyricsDocument(trackId) ?? const {'none': true},
    );
    return document['none'] == true ? null : Lyrics.fromJson(document);
  }

  /// The saved copy of an album, without asking the server.
  Future<AlbumDetail?> savedAlbum(String id) async {
    final document = await _store.readDocument(_album(id));
    return document == null ? null : AlbumDetail.fromJson(document);
  }

  /// Fetches a document and saves it, and then does [then] with it. If the
  /// server cannot be reached, the saved copy is returned instead; only if
  /// there is none does the failure surface. Any other failure, such as
  /// being signed out, always surfaces.
  Future<Json> _document(
    String name,
    Future<Json> Function() fetch, {
    Future<void> Function(Json fresh)? then,
  }) async {
    final Json fresh;
    try {
      fresh = await fetch();
    } on ServerUnreachableException {
      _reportOnline(false);
      final saved = await _store.readDocument(name);
      if (saved == null) rethrow;
      return saved;
    }
    _reportOnline(true);
    await _store.writeDocument(name, fresh);
    await then?.call(fresh);
    return fresh;
  }
}

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(
    api: ref.watch(serverApiProvider),
    store: ref.watch(offlineStoreProvider),
    reportOnline: (online) =>
        ref.read(onlineProvider.notifier).set(online: online),
    now: ref.watch(clockProvider),
    onSongsKept: () => ref.invalidate(songsProvider),
  ),
);

/// What the server can do for the app.
final capabilitiesProvider = FutureProvider<Capabilities>(
  (ref) => ref.watch(libraryRepositoryProvider).capabilities(),
);

/// Whether tracks without audio can be played now, by streaming them: only
/// while the server can be reached and can stream.
final canStreamProvider = Provider<bool>(
  (ref) =>
      ref.watch(onlineProvider) &&
      (ref.watch(capabilitiesProvider).value?.streaming ?? false),
);

/// The signed-in person's albums.
final albumsProvider = FutureProvider<List<Album>>(
  (ref) => ref.watch(libraryRepositoryProvider).albums(),
);

/// The songs on the signed-in person's albums, all of them, as kept for
/// listing them without the server. With it, they are looked through a
/// page at a time: see [songPagesProvider].
final FutureProvider<List<SavedSong>> songsProvider =
    FutureProvider<List<SavedSong>>(
      (ref) => ref.watch(libraryRepositoryProvider).songs(),
    );

/// What the library's songs are looked through by with the server: words
/// to find in their titles, artists and albums, and their order, as the
/// server names it (`added`, `title`, `artist` or `album`).
@immutable
class SongQuery {
  const SongQuery({this.words = '', this.order = 'added'});

  final String words;
  final String order;

  @override
  bool operator ==(Object other) =>
      other is SongQuery && other.words == words && other.order == order;

  @override
  int get hashCode => Object.hash(words, order);
}

/// Counts the times the server has taken plays from this device: songs
/// ordered by how often they were played are asked for again each time.
class PlaysHeard extends Notifier<int> {
  @override
  int build() => 0;

  void more() => state++;
}

final playsHeardProvider = NotifierProvider<PlaysHeard, int>(PlaysHeard.new);

/// The songs a [SongQuery] finds, as far as they have been fetched: a page
/// at a time, as they are scrolled to.
class SongPages {
  const SongPages._(
    this._pages, {
    required this.total,
    required this.libraryTotal,
    required this.version,
  });

  SongPages._first(SongPage page)
    : this._(
        {0: page.items},
        total: page.total,
        libraryTotal: page.libraryTotal,
        version: page.version,
      );

  /// How many songs a page has.
  static const size = 100;

  final Map<int, List<SavedSong>> _pages;

  /// How many songs the query finds.
  final int total;

  /// How many songs the library has, found or not.
  final int libraryTotal;

  /// The version of the library the pages are of.
  final String version;

  /// The song at [index], or `null` while its page has not come.
  SavedSong? operator [](int index) {
    final page = _pages[index ~/ size];
    final at = index % size;
    return page != null && at < page.length ? page[at] : null;
  }

  bool _has(int page) => _pages.containsKey(page);

  SongPages _with(int number, List<SavedSong> songs) => SongPages._(
    {..._pages, number: songs},
    total: total,
    libraryTotal: libraryTotal,
    version: version,
  );
}

/// Looks through the songs a [SongQuery] finds with the server, fetching
/// each page when it is first needed.
class SongPagesNotifier extends AsyncNotifier<SongPages> {
  SongPagesNotifier(this.query);

  final SongQuery query;

  /// Pages asked for that have not come yet, or failed lately.
  final _asked = <int>{};

  /// Changes each time the pages start again, so that a page asked for
  /// before is not put among them.
  int _generation = 0;

  @override
  Future<SongPages> build() async {
    // Played more since, the most played may be others.
    if (query.order == 'plays') ref.watch(playsHeardProvider);
    final generation = ++_generation;
    _asked.clear();
    final repository = ref.watch(libraryRepositoryProvider);
    final page = await repository.songPage(query);
    // Kept for listing what is downloaded, so not where nothing can be, as
    // in a web browser.
    if (generation == _generation && ref.read(downloadsAvailableProvider)) {
      // In the background, so as not to hold up the list.
      unawaited(
        repository.keepSongsUpToDate(page.version).catchError((Object _) {}),
      );
    }
    return SongPages._first(page);
  }

  /// Fetches the page with the song at [index], unless it is here or on its
  /// way. Safe to call while building: nothing changes until it comes.
  void need(int index) {
    final pages = state.value;
    if (pages == null || index < 0 || index >= pages.total) return;
    final number = index ~/ SongPages.size;
    if (pages._has(number) || !_asked.add(number)) return;
    unawaited(_fetch(number, _generation));
  }

  Future<void> _fetch(int number, int generation) async {
    try {
      final page = await ref
          .read(libraryRepositoryProvider)
          .songPage(query, offset: number * SongPages.size);
      if (!ref.mounted || generation != _generation) return;
      _asked.remove(number);
      final pages = state.value;
      if (pages == null) return;
      if (page.version != pages.version) {
        // Songs came or went since the first page, so the rest may be
        // elsewhere: start again.
        ref.invalidateSelf();
        return;
      }
      state = AsyncData(pages._with(number, page.items));
    } on ServerException {
      // Asked for again when scrolled to, but not over and over.
      Future.delayed(const Duration(seconds: 5), () {
        if (generation == _generation) _asked.remove(number);
      });
    }
  }

  /// The songs around the one at [index], to play from it: up to [before]
  /// before it and [after] after it. They are taken from the pages here if
  /// they have them all, and otherwise asked for at once. Returns them, and
  /// where the one at [index] is among them.
  Future<(List<SavedSong>, int)> around(
    int index, {
    int before = 100,
    int after = 399,
  }) async {
    final pages = state.requireValue;
    final chosen = pages[index];
    final start = max(0, index - before);
    final end = min(pages.total, index + after + 1);
    final here = [for (var at = start; at < end; at++) pages[at]];
    if (!here.contains(null)) return (here.nonNulls.toList(), index - start);
    try {
      final page = await ref
          .read(libraryRepositoryProvider)
          .songPage(query, offset: start, limit: end - start);
      final at = page.items.indexWhere(
        (song) => song.listed.track.id == chosen?.listed.track.id,
      );
      if (at >= 0) return (page.items, at);
    } on ServerException {
      // Those here will do.
    }
    // Those here next to it, without a gap.
    var first = index;
    while (first > start && pages[first - 1] != null) {
      first--;
    }
    var last = index;
    while (last + 1 < end && pages[last + 1] != null) {
      last++;
    }
    return ([for (var at = first; at <= last; at++) ?pages[at]], index - first);
  }
}

/// The songs on the signed-in person's albums that a [SongQuery] finds, a
/// page at a time from the server.
final songPagesProvider = AsyncNotifierProvider.autoDispose
    .family<SongPagesNotifier, SongPages, SongQuery>(SongPagesNotifier.new);

/// The artists in the signed-in person's library.
final libraryArtistsProvider = FutureProvider<List<LibraryArtist>>(
  (ref) => ref.watch(libraryRepositoryProvider).artists(),
);

/// A track's lyrics, by its catalog ID; `null` when it has none.
final lyricsProvider = FutureProvider.family<Lyrics?, String>(
  (ref, trackId) => ref.watch(libraryRepositoryProvider).lyrics(trackId),
);

/// The catalog IDs of the albums in the signed-in person's library, as far
/// as is known.
final libraryAlbumIdsProvider = Provider<Set<String>>(
  (ref) => {
    for (final album in ref.watch(albumsProvider).value ?? const <Album>[])
      album.id,
  },
);

final albumProvider = FutureProvider.family<AlbumDetail, String>((
  ref,
  id,
) async {
  final album = await ref.watch(libraryRepositoryProvider).album(id);
  // If the server has better audio now than what is saved, fetch it.
  unawaited(ref.read(downloadsProvider.notifier).checkForNewer(album));
  return album;
});
