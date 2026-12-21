import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/precise_clock.dart';

/// The library, from the server when it can be reached and from the copy
/// saved on this device when it cannot.
///
/// Every answer from the server is saved as it arrives, so the saved copy is
/// as fresh as the last time each thing was looked at. All the library's
/// songs are the exception: there can be many thousands, so they are looked
/// through a page at a time with the server, and the copy for use without
/// it is fetched again only when it is out of date.
///
/// What is saved comes first, the server second. Offline, the saved copy
/// comes at once, without the server being asked. And what a provider
/// shows ([Ref], given as `shownBy`) comes from the saved copy at once the
/// first time it is shown, while the server is asked behind it: once the
/// server answers, the provider is built again with the answer. So nothing
/// that was seen before waits on a slow or silent server to be seen again.
class LibraryRepository {
  LibraryRepository({
    required this._api,
    required this._store,
    required this._reportOnline,
    this._isOnline = _always,
    this._writes = _none,
    this._now = DateTime.now,
    this._onSongsKept = _nothing,
    this._onAlbumsListed = _nothing,
  });

  final ServerApi _api;
  final OfflineStore _store;
  final void Function(bool online) _reportOnline;

  /// Whether the app takes the server to be reachable now.
  final bool Function() _isOnline;

  /// A number that moves each time the server is asked to change something
  /// and each time that is over: see `ServerWrites`. An answer fetched
  /// behind a saved copy while it moved may be from before the change, so
  /// it is not shown in place of what was asked for since.
  final int Function() _writes;
  final DateTime Function() _now;

  /// Told when the copy of the songs has been fetched again in the
  /// background.
  final void Function() _onSongsKept;

  /// Told each time the server has listed the library's albums afresh and
  /// the list is saved: see [savedAlbumIds].
  final void Function() _onAlbumsListed;

  static void _nothing() {}
  static bool _always() => true;
  static int _none() => 0;

  /// The server's answers fetched behind a saved copy that a provider
  /// showed, or the failures that came instead, by document: each waits
  /// for that provider to be built again, as it is told to. With each,
  /// what [_writes] said when it came.
  final _fresher = <String, ({Object answer, int writes})>{};

  /// How many times each document has been asked of the server, and which
  /// of those askings' answers was last saved: an earlier asking's answer
  /// that comes after a later one's is not saved over it.
  final _asked = <String, int>{};
  final _saved = <String, int>{};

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
  Future<List<Album>> albums({Ref? shownBy}) async => ServerApi.parseAlbums(
    await _document(
      _albums,
      _api.myAlbumsDocument,
      shownBy: shownBy,
      then: (_) async => _onAlbumsListed(),
    ),
  );

  /// The songs on the signed-in person's albums, all of them, as kept on
  /// the device to list them without the server.
  ///
  /// The copy kept is fetched again only when it is out of date: when the
  /// songs in the library have changed since, as the server says when asked
  /// for one song, or when it is [songsKeptFor] old.
  Future<List<SavedSong>> songs({Ref? shownBy}) async =>
      ServerApi.parseSongs(await _shown(_songs, _songsNow, shownBy));

  /// The songs as the library has them now: the copy kept, while it is
  /// current, or all of them fetched again.
  Future<Json> _songsNow() async {
    final kept = await _store.readDocument(_songsKept);
    if (kept != null && !_isOld(kept) && await _isCurrent(kept)) {
      final saved = await _store.readDocument(_songs);
      if (saved != null) return saved;
    }
    return _fetch(_songs, _api.mySongsDocument, then: _noteSongsKept);
  }

  /// Fetches all the songs again to keep, if the copy kept is not of
  /// [version] of the library or is [songsKeptFor] old.
  Future<void> keepSongsUpToDate(String version) async {
    final kept = await _store.readDocument(_songsKept);
    if (kept != null && kept['version'] == version && !_isOld(kept)) return;
    await (_keepingSongs ??= _fetch(
      _songs,
      _api.mySongsDocument,
      then: _noteSongsKept,
    ).whenComplete(() => _keepingSongs = null));
    _onSongsKept();
  }

  /// Keeps the copy of all the songs up to date while the server can be
  /// reached, as [keepSongsUpToDate] does: for listing what is downloaded
  /// without the server, whether or not the songs were ever listed with
  /// it. Never throws.
  Future<void> keepSongs() async {
    if (!_isOnline()) return;
    try {
      final page = await _api.songPageDocument(limit: 1);
      if (page['version'] case final String version) {
        await keepSongsUpToDate(version);
      }
    } on ServerException {
      // Kept the next time the server can be asked. A server from before
      // songs came a page at a time cannot say which version it has: the
      // songs are kept as they are listed.
    }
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
  /// library has now. Throws [ServerUnreachableException] when that cannot
  /// be asked.
  Future<bool> _isCurrent(Json kept) async {
    try {
      final page = await _api.songPageDocument(limit: 1);
      _reportOnline(true);
      return page['version'] == kept['version'];
    } on ServerUnreachableException {
      rethrow;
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
    if (!_isOnline()) throw _offline();
    final document = await _api.songPageDocument(
      words: query.words,
      order: query.order,
      offset: offset,
      limit: limit,
    );
    _reportOnline(true);
    return SongPage.fromJson(document);
  }

  /// The artists of the signed-in person's albums, and those they follow.
  Future<List<LibraryArtist>> artists({Ref? shownBy}) async =>
      ServerApi.parseArtists(
        await _document(_artists, _api.myArtistsDocument, shownBy: shownBy),
      );

  Future<AlbumDetail> album(String id, {Ref? shownBy}) async =>
      AlbumDetail.fromJson(
        await _document(
          _album(id),
          () => _api.albumDocument(id),
          shownBy: shownBy,
        ),
      );

  /// The signed-in person's favorite tracks, newest first.
  Future<List<ListedTrack>> favorites({Ref? shownBy}) async =>
      ServerApi.parseFavorites(
        await _document(_favorites, _api.favoritesDocument, shownBy: shownBy),
      );

  /// What the server can do. Without the server, what it last said, or
  /// nothing.
  Future<Capabilities> capabilities({Ref? shownBy}) async {
    try {
      return Capabilities.fromJson(
        await _document(
          _capabilities,
          _api.capabilitiesDocument,
          shownBy: shownBy,
        ),
      );
    } on ServerException {
      return const Capabilities();
    }
  }

  Future<List<RecommendationSection>> recommendations({Ref? shownBy}) async =>
      ServerApi.parseRecommendations(
        await _document(
          _recommendations,
          _api.recommendationsDocument,
          shownBy: shownBy,
        ),
      );

  Future<List<Playlist>> playlists({Ref? shownBy}) async =>
      ServerApi.parsePlaylists(
        await _document(_playlists, _api.playlistsDocument, shownBy: shownBy),
      );

  Future<PlaylistDetail> playlist(String id, {Ref? shownBy}) async =>
      PlaylistDetail.fromJson(
        await _document(
          _playlist(id),
          () => _api.playlistDocument(id),
          shownBy: shownBy,
        ),
      );

  Future<List<Collection>> collections({Ref? shownBy}) async =>
      ServerApi.parseCollections(
        await _document(
          _collections,
          _api.collectionsDocument,
          shownBy: shownBy,
        ),
      );

  Future<CollectionDetail> collection(String id, {Ref? shownBy}) async =>
      CollectionDetail.fromJson(
        await _document(
          collectionDocument(id),
          () => _api.collectionDocument(id),
          shownBy: shownBy,
        ),
      );

  /// What is pinned to the sidebar, as the server sent it, or as it was
  /// last seen.
  Future<Json> pins({Ref? shownBy}) =>
      _document(pinsDocument, _api.pinsDocument, shownBy: shownBy);

  /// Pins [pins] on the server, and keeps the copy seen without it.
  Future<void> setPins(List<Json> pins) async {
    await _api.setPins(pins);
    await _store.writeDocument(pinsDocument, {'items': pins});
  }

  static const pinsDocument = 'pins';

  /// A track's lyrics, or `null` if there are none. That there are none is
  /// saved too, so it is known offline.
  Future<Lyrics?> lyrics(String trackId, {Ref? shownBy}) async {
    final document = await _document(
      lyricsDocument(trackId),
      () async => await _api.lyricsDocument(trackId) ?? const {'none': true},
      shownBy: shownBy,
    );
    return document['none'] == true ? null : Lyrics.fromJson(document);
  }

  /// The albums of the library as the server last listed them, without
  /// asking it again, and without the changes waiting to be sent: `null`
  /// where they were never listed.
  Future<Set<String>?> savedAlbumIds() async {
    final saved = await _store.readDocument(_albums);
    if (saved == null) return null;
    return {for (final album in ServerApi.parseAlbums(saved)) album.id};
  }

  /// The saved copy of an album, without asking the server.
  Future<AlbumDetail?> savedAlbum(String id) async {
    final document = await _store.readDocument(_album(id));
    return document == null ? null : AlbumDetail.fromJson(document);
  }

  /// The saved copy of all the songs, without asking the server: none
  /// where it was never saved.
  Future<List<SavedSong>> savedSongs() async {
    final document = await _store.readDocument(_songs);
    return document == null ? const [] : ServerApi.parseSongs(document);
  }

  /// The saved copy of a playlist, without asking the server.
  Future<PlaylistDetail?> savedPlaylist(String id) async {
    final document = await _store.readDocument(_playlist(id));
    return document == null ? null : PlaylistDetail.fromJson(document);
  }

  /// An album of the library whose own page was never saved, as the saved
  /// list of albums and of all the songs have it: its title, credits and
  /// cover, and its songs in their order, numbered from one, as that list
  /// knows no discs. Its songs are none where that list was never saved.
  /// `null` for an album the saved list of albums does not have.
  Future<AlbumDetail?> albumFromSaved(String id) async {
    final albums = await _store.readDocument(_albums);
    final album = albums == null
        ? null
        : ServerApi.parseAlbums(albums)
              .where((album) => album.id == id)
              .firstOrNull;
    if (album == null) return null;
    final songs = await _store.readDocument(_songs);
    final tracks = [
      for (final song
          in songs == null ? const <SavedSong>[] : ServerApi.parseSongs(songs))
        if (song.listed.album?.id == id) song.listed.track,
    ];
    return AlbumDetail(
      album: album,
      tracks: [
        for (final (index, track) in tracks.indexed)
          AlbumTrack(disc: 1, position: index + 1, track: track),
      ],
    );
  }

  /// The document called [name]: as [_shown] gives it, fetched with
  /// [fetch], and saved, and then [then] done with it, as it comes.
  Future<Json> _document(
    String name,
    Future<Json> Function() fetch, {
    Ref? shownBy,
    Future<void> Function(Json fresh)? then,
  }) => _shown(name, () => _fetch(name, fetch, then: then), shownBy);

  /// The document called [name], as [fresh] gets it from the server, or the
  /// copy saved on the device:
  ///
  /// - offline, the saved copy, without asking the server;
  /// - shown by a provider for the first time ([shownBy]), the saved copy
  ///   at once, if there is one, with the server asked behind it (see
  ///   [_freshBehind]);
  /// - otherwise, the server's answer, or the saved copy if the server
  ///   cannot be reached.
  ///
  /// Only if there is no saved copy to give does being offline surface, as
  /// a [ServerUnreachableException]. Any other failure, such as being signed
  /// out, always surfaces.
  Future<Json> _shown(
    String name,
    Future<Json> Function() fresh,
    Ref? shownBy,
  ) async {
    if (shownBy != null) {
      final held = _fresher.remove(name);
      // One from before the server was last changed may lack the change:
      // the server is asked again instead.
      if (held != null && held.writes == _writes()) {
        switch (held.answer) {
          case final Json answer:
            return answer;
          case final Object failure:
            throw failure;
        }
      }
    }
    if (!_isOnline()) {
      final saved = await _store.readDocument(name);
      if (saved == null) throw _offline();
      return saved;
    }
    if (shownBy != null && shownBy.isFirstBuild) {
      final saved = await _store.readDocument(name);
      if (saved != null) {
        unawaited(_freshBehind(name, fresh, shownBy));
        return saved;
      }
    }
    try {
      return await fresh();
    } on ServerUnreachableException {
      final saved = await _store.readDocument(name);
      if (saved == null) rethrow;
      return saved;
    }
  }

  /// Asks the server for what [shownBy] shows the saved copy of, and has it
  /// built again with the answer, or with the failure if the server
  /// refuses. If the server cannot be reached, the saved copy stays.
  Future<void> _freshBehind(
    String name,
    Future<Json> Function() fresh,
    Ref shownBy,
  ) async {
    final before = _writes();
    final Object answer;
    try {
      answer = await fresh();
    } on ServerUnreachableException {
      return;
    } on ServerException catch (error) {
      if (!shownBy.mounted) return;
      _fresher[name] = (answer: error, writes: _writes());
      shownBy.invalidateSelf();
      return;
    }
    if (!shownBy.mounted) return;
    // The server was changed while it answered, as by what waited to be
    // sent as the app opened: the answer may be from before the change, so
    // the provider asks again rather than show it.
    if (_writes() == before) _fresher[name] = (answer: answer, writes: before);
    shownBy.invalidateSelf();
  }

  /// Fetches a document with [fetch] and saves it, and then does [then]
  /// with it.
  Future<Json> _fetch(
    String name,
    Future<Json> Function() fetch, {
    Future<void> Function(Json fresh)? then,
  }) async {
    final asked = _asked[name] = (_asked[name] ?? 0) + 1;
    final fresh = await fetch();
    _reportOnline(true);
    // The answer to a later asking is saved already: this is the older.
    if ((_saved[name] ?? 0) > asked) return fresh;
    _saved[name] = asked;
    await _store.writeDocument(name, fresh);
    await then?.call(fresh);
    return fresh;
  }

  /// What is thrown for what is not saved while the app is offline.
  ServerUnreachableException _offline() => ServerUnreachableException(
    'Could not reach the server at ${_api.baseUrl}.',
  );
}

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(
    api: ref.watch(serverApiProvider),
    store: ref.watch(offlineStoreProvider),
    // A request can outlast the repository it was made through, as when
    // the server changes or the app closes: what it says is then no one's.
    reportOnline: (online) {
      if (ref.mounted) ref.read(onlineProvider.notifier).set(online: online);
    },
    isOnline: () => ref.mounted && ref.read(onlineProvider),
    writes: () => ref.mounted ? ref.read(serverWritesProvider).count : 0,
    now: ref.watch(clockProvider),
    onAlbumsListed: () {
      if (ref.mounted) ref.read(albumsListedProvider.notifier).more();
    },
    onSongsKept: () {
      if (ref.mounted) ref.invalidate(songsProvider);
    },
  ),
);

/// Counts the times the server has listed the library's albums afresh:
/// for what follows the library as the server has it, without the changes
/// waiting to be sent that [albumsProvider] counts as made.
class AlbumsListed extends Notifier<int> {
  @override
  int build() => 0;

  void more() => state++;
}

final albumsListedProvider = NotifierProvider<AlbumsListed, int>(
  AlbumsListed.new,
);

/// What the server can do for the app.
final capabilitiesProvider = FutureProvider<Capabilities>(
  (ref) => ref.watch(libraryRepositoryProvider).capabilities(shownBy: ref),
);

/// Whether tracks without audio can be played now, by streaming them: only
/// while the server can be reached and can stream.
final canStreamProvider = Provider<bool>(
  (ref) =>
      ref.watch(onlineProvider) &&
      (ref.watch(capabilitiesProvider).value?.streaming ?? false),
);

/// The signed-in person's albums, with the changes to the library still
/// waiting to be sent counted as made: see [LibraryChange].
final albumsProvider = FutureProvider<List<Album>>((ref) async {
  // Built again as those change, which also asks the server again once
  // one is sent.
  ref.watch(
    outboxProvider.select(
      (waiting) => editsKey(waiting.value, (edit) => edit is LibraryChange),
    ),
  );
  final albums = await ref
      .watch(libraryRepositoryProvider)
      .albums(shownBy: ref);
  return withLibraryChanges(albums, ref.read(outboxProvider).value);
});

/// [albums], with [waiting]'s changes to the library made: an album added
/// is first, as added then, and one taken out is not there.
List<Album> withLibraryChanges(List<Album> albums, List<Pending>? waiting) {
  final changes = {
    for (final pending in waiting ?? const <Pending>[])
      if (pending is LibraryChange) pending.albumId: pending,
  };
  if (changes.isEmpty) return albums;
  return [
    for (final change in changes.values.toList().reversed)
      if (change.inLibrary &&
          !albums.any((album) => album.id == change.albumId))
        Album(
          id: change.album.id,
          title: change.album.title,
          artists: change.album.artists,
          kind: change.album.kind,
          firstReleaseDate: change.album.firstReleaseDate,
          musicbrainzId: change.album.musicbrainzId,
          addedAt: change.at,
          trackCount: change.album.trackCount,
          tracksWithAudio: change.album.tracksWithAudio,
        ),
    for (final album in albums)
      if (changes[album.id]?.inLibrary ?? true) album,
  ];
}

/// The songs on the signed-in person's albums, all of them, as kept for
/// listing them without the server. With it, they are looked through a
/// page at a time: see [songPagesProvider].
final FutureProvider<List<SavedSong>> songsProvider =
    FutureProvider<List<SavedSong>>(
      (ref) => ref.watch(libraryRepositoryProvider).songs(shownBy: ref),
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
  (ref) => ref.watch(libraryRepositoryProvider).artists(shownBy: ref),
);

/// A track's lyrics, by its catalog ID; `null` when it has none.
final lyricsProvider = FutureProvider.family<Lyrics?, String>(
  (ref, trackId) =>
      ref.watch(libraryRepositoryProvider).lyrics(trackId, shownBy: ref),
);

/// The catalog IDs of the albums in the signed-in person's library, as far
/// as is known.
final libraryAlbumIdsProvider = Provider<Set<String>>(
  (ref) => {
    for (final album in ref.watch(albumsProvider).value ?? const <Album>[])
      album.id,
  },
);

/// An album's page: from the server, or as it was saved, or, for an album
/// of the library whose page never was, as the saved lists of the albums
/// and songs have it (see [LibraryRepository.albumFromSaved]).
final albumProvider = FutureProvider.family<AlbumDetail, String>((
  ref,
  id,
) async {
  final repository = ref.watch(libraryRepositoryProvider);
  final AlbumDetail album;
  try {
    album = await repository.album(id, shownBy: ref);
  } on ServerUnreachableException {
    final built = await repository.albumFromSaved(id);
    if (built == null) rethrow;
    return built;
  }
  // If the server has better audio now than what is saved, fetch it.
  unawaited(ref.read(downloadsProvider.notifier).checkForNewer(album));
  return album;
});
