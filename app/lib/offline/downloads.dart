import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/collections/collections_state.dart'
    show collectionsProvider;
import 'package:modulo/features/library/collections.dart'
    show playlistsProvider;
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/favorite_downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart' show clockProvider;
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// How often a download whose audio the server is getting is looked at
/// again, while it is: see [Downloads.followFetch].
const fetchFollowEvery = Duration(seconds: 30);

/// Whether this app can save music on the device it runs on. A web browser
/// cannot, so the web app shows no way to.
final downloadsAvailableProvider = Provider<bool>((ref) => true);

/// How far along the audio of one album, or one playlist, is in being
/// saved to this device.
class AlbumDownload {
  const AlbumDownload({
    required this.wanted,
    required this.saved,
    required this.inProgress,
    required this.failed,
    this.paused = false,
    this.waitingForWiFi = false,
    this.waitingForRoom = false,
  });

  /// How many of its tracks the person asked to keep.
  final int wanted;
  final int saved;

  /// Whether any of them is downloading or waiting to.
  final bool inProgress;

  /// Whether any of them could not be downloaded.
  final bool failed;

  /// Whether downloading waits for the server to be back.
  final bool paused;

  /// Whether downloading waits for the device to be on Wi-Fi.
  final bool waitingForWiFi;

  /// Whether downloading waits because downloads take up as much as their
  /// limit allows.
  final bool waitingForRoom;

  bool get isWanted => wanted > 0;

  bool get isComplete => wanted > 0 && saved == wanted;
}

/// Which tracks are saved on this device, and which albums were asked for,
/// without how the download under way is coming along: what lists of the
/// whole library go by. Watched through [DownloadsState.savedAudio], they
/// are not filtered and sorted again each time a download moves on.
class SavedAudio {
  const SavedAudio(this._wanted, this._saved, [this._playlists = const {}]);

  final Map<String, List<String>> _wanted;
  final Map<String, Uri> _saved;
  final Map<String, List<String>> _playlists;

  /// Whether every track asked for of the playlist is saved.
  bool hasAllOfPlaylist(String playlistId) {
    final tracks = _playlists[playlistId] ?? const <String>[];
    return tracks.isNotEmpty && tracks.every(_saved.containsKey);
  }

  /// Whether any of the tracks asked for of the playlist is saved.
  bool hasAnyOfPlaylist(String playlistId) =>
      (_playlists[playlistId] ?? const []).any(_saved.containsKey);

  bool isSaved(String trackId) => _saved.containsKey(trackId);

  /// Whether the album was asked for, as [AlbumDownload.isWanted].
  bool asksFor(String albumId) => _wanted[albumId]?.isNotEmpty ?? false;

  /// Whether any of the tracks asked for of the album is saved.
  bool hasAnyOf(String albumId) =>
      (_wanted[albumId] ?? const []).any(_saved.containsKey);

  /// Whether every track asked for of the album is saved, as
  /// [AlbumDownload.isComplete].
  bool hasAllOf(String albumId) {
    final tracks = _wanted[albumId] ?? const <String>[];
    return tracks.isNotEmpty && tracks.every(_saved.containsKey);
  }

  // The same only while neither changes: both are replaced, not changed in
  // place.
  @override
  bool operator ==(Object other) =>
      other is SavedAudio &&
      identical(other._wanted, _wanted) &&
      identical(other._saved, _saved) &&
      identical(other._playlists, _playlists);

  @override
  int get hashCode => Object.hash(
    identityHashCode(_wanted),
    identityHashCode(_saved),
    identityHashCode(_playlists),
  );
}

/// A collection kept on the device: what was in it when last looked at,
/// as `album:<id>` and `playlist:<id>`, and which of those it keeps for
/// itself, having downloaded them, rather than the person on their own.
class KeptCollection {
  const KeptCollection({required this.items, required this.own});

  factory KeptCollection.fromJson(Json json) => KeptCollection(
    items: [...(json['items'] as List<dynamic>).cast<String>()],
    own: {...(json['own'] as List<dynamic>).cast<String>()},
  );

  final List<String> items;
  final Set<String> own;

  Json toJson() => {
    'items': items,
    'own': [...own],
  };

  /// The key of [item] in [items].
  static String? keyOf(CollectionItem item) => switch (item) {
    CollectionItem(:final album?) => 'album:${album.id}',
    CollectionItem(:final playlist?) => 'playlist:${playlist.id}',
    _ => null,
  };
}

class DownloadsState {
  const DownloadsState({
    this.saved = const {},
    this.renditions = const {},
    this.wanted = const {},
    this.playlists = const {},
    this.collections = const {},
    this.favorites = const {},
    this.leaving = const {},
    this.active,
    this.progress,
    this.waiting = const [],
    this.failed = const {},
    this.failedForNow = const {},
    this.paused = false,
    this.waitingForWiFi = false,
    this.covers = const {},
    this.size,
    this.full = false,
    this.removing = const {},
  });

  /// Where the audio of each saved track can be played from.
  final Map<String, Uri> saved;

  /// Which rendition each saved track's audio is, where known.
  final Map<String, String> renditions;

  /// The tracks the person asked to keep, by album.
  final Map<String, List<String>> wanted;

  /// The tracks kept for being in a playlist the person asked to keep, by
  /// playlist: those of them the server has audio for, as the playlist
  /// last stood.
  final Map<String, List<String>> playlists;

  /// The collections the person asked to keep, by collection: each keeps
  /// its albums and playlists, as [wanted] and [playlists] have them.
  final Map<String, KeptCollection> collections;

  /// The tracks kept for being favorites, while the setting to download
  /// them is on: see [downloadFavoritesProvider].
  final Set<String> favorites;

  /// Tracks kept for being favorites that no longer are, and when each is
  /// removed, unless it becomes one again or an album has it meanwhile.
  final Map<String, DateTime> leaving;

  /// What is being downloaded right now, if anything.
  final DownloadJob? active;

  /// How much of [active] has arrived, from 0 to 1, when the server said
  /// how much there is.
  final double? progress;

  /// Downloads queued behind [active], in order.
  final List<DownloadJob> waiting;

  /// Tracks that could not be downloaded, and why.
  final Map<String, String> failed;

  /// What to download again, by track, for those of [failed] that failed
  /// for a reason that passes, such as the server being busy or failing:
  /// they are tried again by themselves. A track that is no longer in
  /// [failed] is not.
  final Map<String, DownloadJob> failedForNow;

  /// Whether downloading has stopped until the server is back.
  final bool paused;

  /// Whether downloads wait for the device to be on Wi-Fi, as the setting
  /// asks while it is on another network: see [waitingForWiFiProvider]. Said
  /// whether or not anything is left to download.
  final bool waitingForWiFi;

  /// The cover kept on the device for each track in [favorites],
  /// [leaving] or [playlists], by the key it is kept under, where it has
  /// one: see [ArtSource.key]. A downloaded album's is known by the album.
  final Map<String, String> covers;

  /// How many bytes the downloaded audio takes up on the device, once
  /// measured.
  final int? size;

  /// Whether the downloads take up as much as [downloadLimitProvider]
  /// allows, or more: those waiting then wait for room.
  final bool full;

  /// Removals made offline that can still be undone, as
  /// [Downloads.removeUndoably] names them.
  final Set<String> removing;

  bool isSaved(String trackId) => saved.containsKey(trackId);

  SavedAudio get savedAudio => SavedAudio(wanted, saved, playlists);

  /// Every track something keeps on the device: a downloaded album or
  /// playlist, or being a favorite, now or until lately.
  Set<String> get kept => {
    for (final tracks in wanted.values) ...tracks,
    for (final tracks in playlists.values) ...tracks,
    ...favorites,
    ...leaving.keys,
  };

  /// The tracks whose cover is noted in [covers]: those kept one by one,
  /// for being a favorite or in a playlist, rather than with their album.
  Set<String> get keptOneByOne => {
    ...favorites,
    ...leaving.keys,
    for (final tracks in playlists.values) ...tracks,
  };

  /// The rendition that [trackId] plays from on this device: `null` if it
  /// is not saved here, or was saved before renditions were noted.
  String? renditionFor(String trackId) =>
      isSaved(trackId) ? renditions[trackId] : null;

  /// Whether [trackId] is being downloaded or waits to be.
  bool isQueued(String trackId) =>
      active?.trackId == trackId ||
      waiting.any((job) => job.trackId == trackId);

  AlbumDownload album(String albumId) =>
      _of(wanted[albumId] ?? const <String>[]);

  /// How far along the favorites are, while the setting downloads them:
  /// see [downloadFavoritesProvider].
  AlbumDownload get favoritesDownload => _of([...favorites]);

  /// How far along a playlist asked to be kept is, as [album] says of an
  /// album.
  AlbumDownload playlist(String playlistId) =>
      _of(playlists[playlistId] ?? const <String>[]);

  /// How far along a collection asked to be kept is: all its albums' and
  /// playlists' tracks together.
  AlbumDownload collection(String collectionId) {
    final kept = collections[collectionId];
    if (kept == null) return _of(const <String>[]);
    return _of([
      ...{for (final key in kept.items) ...?_tracksOf(key)},
    ]);
  }

  /// The tracks kept of what [key] says, as [KeptCollection.items] has it.
  List<String>? _tracksOf(String key) => switch (key.split(':')) {
    ['album', final id] => wanted[id],
    ['playlist', final id] => playlists[id],
    _ => null,
  };

  AlbumDownload _of(List<String> tracks) {
    final inProgress = tracks.any(isQueued);
    return AlbumDownload(
      wanted: tracks.length,
      saved: tracks.where(saved.containsKey).length,
      inProgress: inProgress,
      failed: tracks.any(failed.containsKey),
      paused: inProgress && paused,
      waitingForWiFi: inProgress && waitingForWiFi,
      waitingForRoom: inProgress && full,
    );
  }

  DownloadsState copyWith({
    Map<String, Uri>? saved,
    Map<String, String>? renditions,
    Map<String, List<String>>? wanted,
    Map<String, List<String>>? playlists,
    Map<String, KeptCollection>? collections,
    Set<String>? favorites,
    Map<String, DateTime>? leaving,
    List<DownloadJob>? waiting,
    Map<String, String>? failed,
    Map<String, DownloadJob>? failedForNow,
    bool? paused,
    bool? waitingForWiFi,
    Map<String, String>? covers,
    int? size,
    bool? full,
    Set<String>? removing,
  }) => DownloadsState(
    saved: saved ?? this.saved,
    renditions: renditions ?? this.renditions,
    wanted: wanted ?? this.wanted,
    playlists: playlists ?? this.playlists,
    collections: collections ?? this.collections,
    favorites: favorites ?? this.favorites,
    leaving: leaving ?? this.leaving,
    active: active,
    progress: progress,
    waiting: waiting ?? this.waiting,
    failed: failed ?? this.failed,
    failedForNow: failedForNow ?? this.failedForNow,
    paused: paused ?? this.paused,
    waitingForWiFi: waitingForWiFi ?? this.waitingForWiFi,
    covers: covers ?? this.covers,
    size: size ?? this.size,
    full: full ?? this.full,
    removing: removing ?? this.removing,
  );

  DownloadsState withActive(DownloadJob? active, [double? progress]) =>
      DownloadsState(
        saved: saved,
        renditions: renditions,
        wanted: wanted,
        playlists: playlists,
        collections: collections,
        favorites: favorites,
        leaving: leaving,
        active: active,
        progress: progress,
        waiting: waiting,
        failed: failed,
        failedForNow: failedForNow,
        paused: paused,
        waitingForWiFi: waitingForWiFi,
        covers: covers,
        size: size,
        full: full,
        removing: removing,
      );
}

final downloadsProvider = NotifierProvider<Downloads, DownloadsState>(
  Downloads.new,
);

/// Saves albums' and playlists' audio to this device, one track at a time,
/// and remembers which the person asked to keep. With the setting on, it
/// keeps the person's favorite tracks too.
///
/// Everything it is doing is saved as it goes, so a download interrupted by
/// a lost connection or a closed app carries on, from where it stopped, as
/// soon as the server can be reached again. When the server comes to have
/// better audio for a saved track, the better audio is downloaded too, and
/// replaces the old once it is complete.
///
/// It all belongs to the signed-in account. Signed out, it shows nothing
/// and does nothing, while what was saved stays on the device for the same
/// account to find again: see `OfflineOwner`.
class Downloads extends Notifier<DownloadsState> {
  /// The saved document that lists what is wanted, saved and queued.
  static const _document = 'downloads';

  /// Removes everything saved on the device but the downloads: their
  /// audio, the list of them, and what they need to be shown and played
  /// without the server (their albums, covers, lyrics and levels). The
  /// rest, such as the copy of the library, recent searches and what the
  /// server has not heard of yet, belongs to the account alone.
  ///
  /// For signing out, which leaves the downloads for the same account to
  /// find again.
  static Future<void> keepOnlyDownloads(OfflineStore store) async {
    final kept = await keptDocuments(store);
    // Levels are only ever kept for downloaded audio.
    final levels = LevelsLibrary.documentFor('');
    await store.removeAllBut(
      (name) => kept.contains(name) || name.startsWith(levels),
    );
  }

  /// The documents the downloads need, as the list of them saved in
  /// [store] says: that list, the pages of their albums and playlists, and
  /// their tracks' lyrics. Levels are apart, see [LevelsLibrary].
  static Future<Set<String>> keptDocuments(OfflineStore store) async {
    final document = await store.readDocument(_document);
    final albums = document?['albums'];
    return {
      _document,
      if (albums is Json)
        for (final MapEntry(key: albumId, value: tracks) in albums.entries) ...[
          LibraryRepository.albumDocument(albumId),
          for (final track in tracks as List<dynamic>)
            LibraryRepository.lyricsDocument(track as String),
        ],
      if (document?['playlists'] case final Json playlists)
        for (final MapEntry(key: playlistId, value: tracks)
            in playlists.entries) ...[
          LibraryRepository.playlistDocument(playlistId),
          for (final track in tracks as List<dynamic>)
            LibraryRepository.lyricsDocument(track as String),
        ],
      if (document?['collections'] case final Json collections)
        for (final collectionId in collections.keys)
          LibraryRepository.collectionDocument(collectionId),
      if (document?['favorites'] case final List<dynamic> favorites)
        for (final track in favorites)
          LibraryRepository.lyricsDocument(track as String),
      if (document?['leaving'] case final Json leaving)
        for (final track in leaving.keys)
          LibraryRepository.lyricsDocument(track),
    };
  }

  late OfflineStore _store;
  late DownloadTransport _transport;

  /// Bumped whenever the account changes. A download that began under an
  /// earlier account notices and abandons its work.
  int _era = 0;

  /// The sign-in the downloads belong to.
  Object? _signIn;
  bool _working = false;

  /// Completes once what is already on the device has been read. Anything
  /// that changes the state waits for it, so it builds on the real picture.
  Future<void> _ready = Future.value();

  /// Completes once what is already on the device has been read, so that
  /// which tracks are saved here is known.
  Future<void> get ready => _ready;

  /// Tracks whose download should be abandoned.
  final _canceled = <String>{};

  /// Goes off when the first of [DownloadsState.leaving] is due to go.
  Timer? _leavingTimer;

  /// Whether kept playlists are followed as the list of playlists changes,
  /// in this era: see [_followPlaylists].
  bool _followingPlaylists = false;

  /// Whether kept collections are followed as the list of collections
  /// changes, in this era: see [_watchCollections].
  bool _followingCollections = false;

  /// The kept albums and playlists whose audio the server is getting, as
  /// `album:<id>` or `playlist:<id>`: looked at again every
  /// [fetchFollowEvery] until the server is done, so that each track is
  /// downloaded as its audio arrives, whether or not its page is open.
  final _fetching = <String>{};
  Timer? _fetchTimer;

  /// Goes off when what failed for now, or waits after the server was
  /// slow, is to be tried again: see [_tryAgainLater].
  Timer? _retryTimer;

  /// How many times in a row that has been put off, which puts it off for
  /// longer each time.
  int _retries = 0;

  /// The waits before trying again, the last repeated for as long as it
  /// takes. Coming back online tries again at once.
  static const retryWaits = [
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 10),
    Duration(minutes: 30),
    Duration(hours: 1),
  ];

  /// Removals waiting to be undone, as [removeUndoably] names them.
  final _removals = <String, Timer>{};

  /// How long a removal made offline can be undone before the audio goes.
  static const undoFor = Duration(seconds: 8);

  /// What [removeUndoably] calls an album's download.
  static String albumKey(String albumId) => 'album:$albumId';

  /// What [removeUndoably] calls all the downloads.
  static const everything = 'all';

  DateTime _now() => ref.read(clockProvider)();

  @override
  DownloadsState build() {
    _store = ref.watch(offlineStoreProvider);
    _transport = ref.watch(downloadTransportProvider);
    // Signing in or out replaces everything saved, so start again.
    final signIn = ref.watch(
      sessionProvider.select((session) => session.value?.identity),
    );
    // Signed out, or in as someone else: whatever was left downloading is
    // not for whoever comes next. (Signing in after starting up is not
    // that, and must not stop what went on while the app was closed.)
    if (_signIn != null && signIn != _signIn) unawaited(_transport.reset());
    _signIn = signIn;
    final era = ++_era;
    _followingPlaylists = false;
    _followingCollections = false;
    _fetching.clear();
    // Work begun in this era stops when the provider goes, too.
    ref.onDispose(() {
      _era++;
      _leavingTimer?.cancel();
      _fetchTimer?.cancel();
      _fetchTimer = null;
      _retryTimer?.cancel();
      _retryTimer = null;
      _retries = 0;
      // Not removed after all: the app is closing, or someone else is
      // signing in, which deals with what is saved in its own way.
      for (final removal in _removals.values) {
        removal.cancel();
      }
      _removals.clear();
    });
    // Whoever is signed in, if anyone: it is the device's setting, and a
    // transport may hold downloads the app left it.
    ref.listen(
      downloadOnlyOnWiFiProvider,
      (_, on) => unawaited(_transport.onlyOnWiFi(on)),
      fireImmediately: true,
    );
    if (signIn == null) {
      // What is on the device stays there, for whoever saved it.
      _ready = Future.value();
      return const DownloadsState();
    }
    ref.listen(onlineProvider, (_, online) {
      if (online) {
        _retries = 0;
        _tryAgain();
      } else if (!state.paused &&
          (state.active != null || state.waiting.isNotEmpty)) {
        // What is under way finds out for itself; what waits says so now.
        state = state.copyWith(paused: true);
      }
    });
    final wifi = ref.listen(waitingForWiFiProvider, (_, waiting) {
      if (waiting == state.waitingForWiFi) return;
      state = state.copyWith(waitingForWiFi: waiting);
      if (!waiting) unawaited(_work());
    });
    // A limit raised or lifted may make room for those waiting, and one
    // lowered says they wait.
    ref.listen(downloadLimitBytesProvider, (_, _) => unawaited(_work()));
    _ready = _load(era);
    ref.listen(
      favoritesToKeepProvider,
      (_, wish) => unawaited(_keepFavorites(wish, era)),
      fireImmediately: true,
    );
    return DownloadsState(waitingForWiFi: wifi.read());
  }

  /// Whether work begun in [era] may go on.
  bool _current(int era) => ref.mounted && era == _era && _signIn != null;

  /// Whether downloads are held back here until the device is on Wi-Fi: as
  /// the setting asks, where the transport cannot see to that itself. One
  /// already under way finishes.
  ///
  /// A transport that can is handed every download as usual, and has them
  /// wait: that way they go on once the device is on Wi-Fi even if the app
  /// is closed by then.
  bool get _heldForWiFi => state.waitingForWiFi && !_transport.waitsForWiFi;

  Future<void> _load(int era) async {
    final finished = await _transport.collectFinished();
    final saved = await _store.savedTracks();
    final document = await _store.readDocument(_document);
    if (era != _era) return;

    final albums = document?['albums'];
    final renditions = <String, String>{
      if (document?['renditions'] case final Json known)
        for (final MapEntry(:key, :value) in known.entries)
          if (saved.containsKey(key)) key: value as String,
    };
    for (final done in finished) {
      saved[done.job.trackId] = done.location;
      renditions[done.job.trackId] = done.job.renditionId;
    }
    final finishedTracks = {for (final done in finished) done.job.trackId};
    state = state.copyWith(
      saved: saved,
      renditions: renditions,
      wanted: {
        if (albums is Json)
          for (final MapEntry(key: albumId, value: tracks) in albums.entries)
            albumId: [...(tracks as List<dynamic>).cast<String>()],
      },
      playlists: {
        if (document?['playlists'] case final Json playlists)
          for (final MapEntry(key: playlistId, value: tracks)
              in playlists.entries)
            playlistId: [...(tracks as List<dynamic>).cast<String>()],
      },
      collections: {
        if (document?['collections'] case final Json collections)
          for (final MapEntry(key: collectionId, value: kept)
              in collections.entries)
            collectionId: KeptCollection.fromJson(kept as Json),
      },
      favorites: {
        if (document?['favorites'] case final List<dynamic> favorites)
          ...favorites.cast<String>(),
      },
      leaving: {
        if (document?['leaving'] case final Json leaving)
          for (final MapEntry(:key, :value) in leaving.entries)
            key: DateTime.fromMillisecondsSinceEpoch(value as int, isUtc: true),
      },
      waiting: [
        if (document?['queue'] case final List<dynamic> queue)
          for (final item in queue)
            if (DownloadJob.fromJson(item as Json) case final job
                when !finishedTracks.contains(job.trackId) ||
                    renditions[job.trackId] != job.renditionId)
              job,
      ],
      failed: {
        if (document?['failed'] case final Json failed)
          for (final MapEntry(:key, :value) in failed.entries)
            key: value as String,
      },
      failedForNow: {
        if (document?['failed_for_now'] case final Json failed)
          for (final MapEntry(:key, :value) in failed.entries)
            key: DownloadJob.fromJson(value as Json),
      },
      covers: {
        if (document?['covers'] case final Json covers)
          for (final MapEntry(:key, :value) in covers.entries)
            key: value as String,
      },
    );
    if (finished.isNotEmpty) await _save();
    _watchLeaving();
    _watchPlaylists(era);
    _watchCollections(era);
    // What failed for now last time is tried again as the app opens.
    await _queueFailedForNow();
    if (!_current(era)) return;
    unawaited(_work());
    _keepSongs();
  }

  /// Keeps the copy of the library's songs up to date while anything is
  /// downloaded, for listing what is without the server.
  void _keepSongs() {
    if (!ref.mounted || state.kept.isEmpty) return;
    unawaited(ref.read(libraryRepositoryProvider).keepSongs());
  }

  /// Queues again each track of [DownloadsState.failedForNow] that is still
  /// kept and failed, and lets go of the rest.
  Future<void> _queueFailedForNow() async {
    if (!ref.mounted || state.failedForNow.isEmpty) return;
    final kept = state.kept;
    final again = [
      for (final MapEntry(key: trackId, value: job)
          in state.failedForNow.entries)
        if (state.failed.containsKey(trackId) &&
            kept.contains(trackId) &&
            !state.isQueued(trackId))
          job,
    ];
    final ids = {for (final job in again) job.trackId};
    state = state.copyWith(
      failed: {
        for (final MapEntry(:key, :value) in state.failed.entries)
          if (!ids.contains(key)) key: value,
      },
      failedForNow: const {},
      waiting: [...state.waiting, ...again],
    );
    await _save();
  }

  /// Has what waits for the server go on: the queue, if it was paused, and
  /// whatever failed for now, queued again.
  void _tryAgain() {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (state.paused) state = state.copyWith(paused: false);
    unawaited(
      _queueFailedForNow().then((_) {
        if (ref.mounted) unawaited(_work());
      }),
    );
    _keepSongs();
  }

  /// Tries again after a while: the first of [retryWaits] that has not
  /// been waited yet. Already set to, it stays as it was.
  void _tryAgainLater() {
    if (_retryTimer?.isActive ?? false) return;
    final era = _era;
    final wait = retryWaits[min(_retries, retryWaits.length - 1)];
    _retries++;
    _retryTimer = Timer(wait, () {
      _retryTimer = null;
      // Offline, coming back tries again.
      if (_current(era) && ref.read(onlineProvider)) _tryAgain();
    });
  }

  /// Once a playlist is kept, follows the list of playlists: as it changes,
  /// each kept playlist is looked at again and its download brought in line
  /// with it, and one no longer listed (deleted, or no longer shared with
  /// the person) is removed.
  void _watchPlaylists(int era) {
    if (_followingPlaylists || state.playlists.isEmpty || !_current(era)) {
      return;
    }
    _followingPlaylists = true;
    ref.listen(playlistsProvider, (_, next) {
      if (next case AsyncData(:final value) when !next.isLoading) {
        unawaited(_followPlaylists(value, era));
      }
    });
  }

  Future<void> _followPlaylists(List<Playlist> listed, int era) async {
    await _ready;
    if (!_current(era)) return;
    final ids = {for (final playlist in listed) playlist.id};
    final library = ref.read(libraryRepositoryProvider);
    for (final id in state.playlists.keys.toList()) {
      if (!_current(era)) return;
      try {
        await followPlaylist(await library.playlist(id));
      } on ServerException catch (error) {
        // Not listed, and not to be had: deleted, or no longer shared with
        // the person, directly or by a collection. Only as the server
        // says: a copy kept offline may be behind.
        if (!ids.contains(id) && error.status == 404) {
          if (ref.read(onlineProvider)) await removePlaylist(id);
          continue;
        }
        log(
          'Could not look again at a kept playlist',
          name: 'modulo.downloads',
          error: error,
        );
      }
    }
  }

  Future<void> _save() => _store.writeDocument(_document, {
    'albums': state.wanted,
    'playlists': state.playlists,
    'collections': {
      for (final MapEntry(:key, :value) in state.collections.entries)
        key: value.toJson(),
    },
    'favorites': [...state.favorites],
    'leaving': {
      for (final MapEntry(:key, :value) in state.leaving.entries)
        key: value.millisecondsSinceEpoch,
    },
    'renditions': state.renditions,
    'queue': [
      if (state.active case final active?) active.toJson(),
      for (final job in state.waiting) job.toJson(),
    ],
    'failed': state.failed,
    'failed_for_now': {
      for (final MapEntry(:key, :value) in state.failedForNow.entries)
        if (state.failed.containsKey(key)) key: value.toJson(),
    },
    'covers': state.covers,
  });

  /// Keeps an album on this device: every track of it that the server has
  /// audio for, and each of the rest once it has (see [checkForNewer]).
  /// Calling it again retries whatever is still missing.
  Future<void> keepAlbum(AlbumDetail album) async {
    final jobs = [
      for (final entry in album.tracks) ?DownloadJob.best(entry.track),
    ];
    // Its cover too, so the album looks the same offline, and its lyrics.
    unawaited(
      ref
          .read(artCacheProvider)
          .keep(ArtSource.album(album.album.id), _coverSize),
    );
    unawaited(_keepLyrics([for (final entry in album.tracks) entry.track.id]));
    await _ready;
    if (_signIn == null) return;

    final tracks = [for (final job in jobs) job.trackId];
    _canceled.removeAll(tracks);
    state = state.copyWith(
      wanted: {...state.wanted, album.album.id: tracks},
      waiting: [
        ...state.waiting,
        for (final job in jobs)
          if (!state.isSaved(job.trackId) && !state.isQueued(job.trackId)) job,
      ],
      failed: {
        for (final entry in state.failed.entries)
          if (!tracks.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _save();
    unawaited(_work());
    unawaited(_keepLevels(jobs));
    _keepSongs();
  }

  /// Keeps a playlist on this device: every track of it that the server
  /// has audio for, with the cover of each track's album and its lyrics.
  /// Calling it again retries whatever is still missing.
  Future<void> keepPlaylist(PlaylistDetail playlist) async {
    await _ready;
    if (_signIn == null) return;
    await _keepPlaylist(playlist, retry: true);
  }

  /// Brings a kept playlist's download in line with [playlist] as it now
  /// stands: tracks added to it are downloaded, those taken out are let go
  /// unless something else keeps them, and better audio is fetched. A
  /// playlist not kept is left alone.
  Future<void> followPlaylist(PlaylistDetail playlist) async {
    await _ready;
    if (!ref.mounted || _signIn == null) return;
    if (!state.playlists.containsKey(playlist.playlist.id)) return;
    await _keepPlaylist(playlist, retry: false);
  }

  Future<void> _keepPlaylist(
    PlaylistDetail playlist, {
    required bool retry,
  }) async {
    final id = playlist.playlist.id;
    final best = <String, DownloadJob>{};
    final listed = <String, ListedTrack>{};
    for (final entry in playlist.entries) {
      final track = entry.listed.track;
      if (DownloadJob.best(track) case final job?) {
        best[track.id] = job;
        listed[track.id] = entry.listed;
      }
    }
    final before = state.playlists[id];
    final now = best.keys.toList();
    final added = now.toSet().difference({...?before});
    final gone = {...?before}.difference(now.toSet());
    final queue = [
      for (final MapEntry(key: trackId, value: job) in best.entries)
        if (!state.isQueued(trackId) &&
            (!state.isSaved(trackId)
                ? retry ||
                      added.contains(trackId) ||
                      !state.failed.containsKey(trackId)
                // Better audio than what was saved; audio saved before
                // renditions were noted is left alone.
                : state.renditions[trackId] != null &&
                      state.renditions[trackId] != job.renditionId))
          job,
    ];
    if (before != null && added.isEmpty && gone.isEmpty && queue.isEmpty) {
      return;
    }
    _canceled.removeAll(now);
    state = state.copyWith(
      playlists: {...state.playlists, id: now},
      covers: {
        ...state.covers,
        for (final MapEntry(key: trackId, value: one) in listed.entries)
          if (_coverOf(one) case final cover?) trackId: cover.key(_coverSize),
      },
      waiting: [...state.waiting, ...queue],
      failed: {
        for (final MapEntry(:key, :value) in state.failed.entries)
          if (!(retry && best.containsKey(key))) key: value,
      },
    );
    await _forget(gone);
    _watchPlaylists(_era);
    unawaited(_work());
    unawaited(_keepLevels(queue));
    final keeping = [
      for (final MapEntry(key: trackId, value: one) in listed.entries)
        if (before == null || added.contains(trackId)) one,
    ];
    unawaited(_keepCovers(keeping));
    unawaited(_keepLyrics([for (final one in keeping) one.track.id]));
  }

  /// Keeps a collection on this device: each of its albums and playlists,
  /// as [keepAlbum] and [keepPlaylist] keep them, those already kept left
  /// as they are. From then on its download follows it: see
  /// [followCollection].
  Future<void> keepCollection(CollectionDetail collection) =>
      _keepCollection(collection, asked: true);

  /// Brings a kept collection's download in line with [collection] as it
  /// now stands: albums and playlists put in it are kept, and those taken
  /// out are let go, unless the person kept them themselves or another
  /// kept collection has them. A collection not kept is left alone.
  Future<void> followCollection(CollectionDetail collection) =>
      _keepCollection(collection, asked: false);

  Future<void> _keepCollection(
    CollectionDetail collection, {
    required bool asked,
  }) async {
    await _ready;
    if (!ref.mounted || _signIn == null) return;
    final era = _era;
    final id = collection.collection.id;
    final before = state.collections[id];
    if (before == null && !asked) return;
    final items = [
      for (final item in collection.items) ?KeptCollection.keyOf(item),
    ];
    if (!asked && listEquals(items, before?.items)) return;
    final own = {...?before?.own};
    final library = ref.read(libraryRepositoryProvider);
    state = state.copyWith(
      collections: {
        ...state.collections,
        id: KeptCollection(items: items, own: own),
      },
    );
    for (final item in collection.items) {
      if (!_current(era)) return;
      final key = KeptCollection.keyOf(item);
      if (key == null || (before?.items.contains(key) ?? false) && !asked) {
        continue;
      }
      try {
        switch (item) {
          case CollectionItem(:final album?):
            final kept = state.wanted.containsKey(album.id);
            if (kept && !own.contains(key)) continue;
            await keepAlbum(await library.album(album.id));
          case CollectionItem(:final playlist?):
            final kept = state.playlists.containsKey(playlist.id);
            if (kept && !own.contains(key)) continue;
            await keepPlaylist(await library.playlist(playlist.id));
        }
        own.add(key);
      } on ServerException catch (error) {
        log(
          'Could not keep what is in a collection',
          name: 'modulo.downloads',
          error: error,
        );
      }
    }
    if (!_current(era)) return;
    final gone = {
      for (final key in own)
        if (!items.contains(key)) key,
    };
    state = state.copyWith(
      collections: {
        ...state.collections,
        id: KeptCollection(items: items, own: own.difference(gone)),
      },
    );
    await _letGoOf(gone, from: id);
    await _save();
    _watchCollections(era);
  }

  /// Once a collection is kept, follows the list of collections: one no
  /// longer listed (deleted, or no longer shared with the person) stops
  /// being kept, as the server says.
  void _watchCollections(int era) {
    if (_followingCollections || state.collections.isEmpty || !_current(era)) {
      return;
    }
    _followingCollections = true;
    ref.listen(collectionsProvider, (_, next) {
      if (next case AsyncData(:final value)
          when !next.isLoading && ref.read(onlineProvider) && _current(era)) {
        final ids = {for (final collection in value) collection.id};
        for (final id in state.collections.keys.toList()) {
          if (!ids.contains(id)) unawaited(removeCollection(id));
        }
      }
    });
  }

  /// Stops keeping a collection on this device: the albums and playlists
  /// it kept go, unless another kept collection has them.
  Future<void> removeCollection(String collectionId) async {
    await _ready;
    if (_signIn == null) return;
    final kept = state.collections[collectionId];
    if (kept == null) return;
    state = state.copyWith(
      collections: {...state.collections}..remove(collectionId),
    );
    await _letGoOf(kept.own, from: collectionId);
    await _save();
  }

  /// Lets go of the albums and playlists of [keys] that collection [from]
  /// kept, but for those another kept collection has: that one keeps them
  /// from then on.
  Future<void> _letGoOf(Set<String> keys, {required String from}) async {
    for (final key in keys) {
      final other = state.collections.entries
          .where((kept) => kept.key != from && kept.value.items.contains(key))
          .firstOrNull;
      if (other != null) {
        state = state.copyWith(
          collections: {
            ...state.collections,
            other.key: KeptCollection(
              items: other.value.items,
              own: {...other.value.own, key},
            ),
          },
        );
        continue;
      }
      switch (key.split(':')) {
        case ['album', final albumId]:
          await removeAlbum(albumId);
        case ['playlist', final playlistId]:
          await removePlaylist(playlistId);
      }
    }
  }

  /// Removes a playlist's audio from this device. A track that something
  /// else keeps stays: a kept album or playlist that has it, or its being
  /// a favorite.
  Future<void> removePlaylist(String playlistId) async {
    await _ready;
    if (_signIn == null) return;
    final tracks = state.playlists[playlistId] ?? const <String>[];
    state = state.copyWith(playlists: {...state.playlists}..remove(playlistId));
    await _forget(tracks.toSet());
  }

  /// Keeps the levels of each track's audio on the device, for the bars
  /// behind the player: of the audio saved, or about to be. Those the
  /// server is still working out are fetched when the track next plays.
  Future<void> _keepLevels(List<DownloadJob> jobs) async {
    if (!ref.mounted) return;
    final levels = ref.read(levelsLibraryProvider);
    for (final job in jobs) {
      if (!ref.mounted) return;
      final rendition = state.isSaved(job.trackId)
          ? state.renditionFor(job.trackId)
          : job.renditionId;
      if (rendition != null) await levels.keep(job.trackId, rendition);
    }
  }

  /// Has each track's lyrics looked up, which keeps them on the device.
  /// Tracks without any, or that cannot be asked about now, are passed by.
  Future<void> _keepLyrics(List<String> trackIds) async {
    final library = ref.read(libraryRepositoryProvider);
    for (final trackId in trackIds) {
      if (!ref.mounted) return;
      try {
        await library.lyrics(trackId);
      } on ServerException catch (error) {
        log(
          'Could not keep the lyrics of a track',
          name: 'modulo.downloads',
          error: error,
        );
      }
    }
  }

  /// Looks at what the server now says about a kept album: a track of it
  /// that has come to have audio since is downloaded too, and where the
  /// server has better audio than what is saved for a track, that is. The
  /// saved audio stays playable until the better audio has arrived.
  Future<void> checkForNewer(AlbumDetail album) async {
    await _ready;
    if (!ref.mounted || _signIn == null) return;
    final kept = state.wanted[album.album.id];
    if (kept == null) return;
    final arrived = {
      for (final entry in album.tracks)
        if (DownloadJob.best(entry.track) case final best?
            when !kept.contains(best.trackId))
          best.trackId: best,
    };
    final newer = [
      for (final entry in album.tracks)
        if (DownloadJob.best(entry.track) case final best?
            when kept.contains(best.trackId) &&
                state.isSaved(best.trackId) &&
                !state.isQueued(best.trackId) &&
                // Audio saved before renditions were noted is left alone.
                state.renditions[best.trackId] != null &&
                state.renditions[best.trackId] != best.renditionId)
          best,
    ];
    if (arrived.isEmpty && newer.isEmpty) return;
    _canceled.removeAll(arrived.keys);
    state = state.copyWith(
      wanted: {
        ...state.wanted,
        album.album.id: [...kept, ...arrived.keys],
      },
      waiting: [
        ...state.waiting,
        for (final job in arrived.values)
          if (!state.isSaved(job.trackId) && !state.isQueued(job.trackId)) job,
        ...newer,
      ],
    );
    await _save();
    unawaited(_work());
    unawaited(_keepLevels([...arrived.values]));
    unawaited(_keepLyrics([...arrived.keys]));
  }

  /// Follows the server getting audio for a kept album or playlist: until
  /// it is done, they are looked at again every [fetchFollowEvery], and
  /// each track downloaded as its audio arrives.
  void followFetch({String? albumId, String? playlistId}) {
    assert((albumId == null) != (playlistId == null));
    _fetching.add(albumId != null ? 'album:$albumId' : 'playlist:$playlistId');
    final era = _era;
    _fetchTimer ??= Timer(fetchFollowEvery, () => unawaited(_lookAgain(era)));
  }

  Future<void> _lookAgain(int era) async {
    _fetchTimer = null;
    if (!_current(era)) return;
    if (ref.read(onlineProvider)) {
      final api = ref.read(serverApiProvider);
      final library = ref.read(libraryRepositoryProvider);
      for (final key in _fetching.toList()) {
        if (!_current(era)) return;
        final id = key.substring(key.indexOf(':') + 1);
        try {
          // How the fetch stands before the list is read, so that once it
          // is done, the list read after has all the audio it brought.
          if (key.startsWith('album:')) {
            final fetch = await api.albumFetch(id);
            await checkForNewer(await library.album(id));
            if (fetch.waiting == 0) _fetching.remove(key);
          } else {
            final fetch = await api.playlistFetch(id);
            await followPlaylist(await library.playlist(id));
            if (fetch.waiting == 0) _fetching.remove(key);
          }
        } on ServerException catch (error) {
          log(
            'Could not look again at a download the server is getting',
            name: 'modulo.downloads',
            error: error,
          );
        }
      }
    }
    if (_fetching.isNotEmpty && _current(era)) {
      _fetchTimer = Timer(fetchFollowEvery, () => unawaited(_lookAgain(era)));
    }
  }

  /// Removes an album's audio from this device. A track that another kept
  /// album also has stays, as does one kept for being a favorite.
  Future<void> removeAlbum(String albumId) async {
    await _ready;
    if (_signIn == null) return;
    final tracks = state.wanted[albumId] ?? const <String>[];
    state = state.copyWith(wanted: {...state.wanted}..remove(albumId));
    await _forget(tracks.toSet(), covers: {_albumCover(albumId)});
  }

  /// The key a downloaded album's cover is kept under.
  static String _albumCover(String albumId) =>
      ArtSource.album(albumId).key(_coverSize);

  /// How wide the covers kept with downloads are.
  static const _coverSize = 500;

  /// The cover to keep with [listed], kept for being a favorite: its
  /// album's.
  static ArtSource? _coverOf(ListedTrack listed) => switch (listed) {
    ListedTrack(:final album?) => ArtSource.album(album.id),
    ListedTrack(:final releaseGroup?) => ArtSource.releaseGroup(
      releaseGroup.musicbrainzId,
    ),
    _ => null,
  };

  /// Removes those of [tracks] that nothing keeps any longer: their audio,
  /// or their download if it has not finished, their levels and their
  /// lyrics. Their covers go as well, and those of [covers], unless kept for
  /// something else.
  Future<void> _forget(
    Set<String> tracks, {
    Set<String> covers = const {},
  }) async {
    final levels = ref.read(levelsLibraryProvider);
    final stillWanted = state.kept;
    final unwanted = tracks.where((id) => !stillWanted.contains(id)).toSet();
    final unneededCovers = {
      ...covers,
      for (final id in tracks) ?state.covers[id],
    };
    // Covers are noted for what is kept one by one, and for nothing else.
    final oneByOne = state.keptOneByOne;
    if (state.covers.keys.any((id) => !oneByOne.contains(id))) {
      state = state.copyWith(
        covers: {
          for (final MapEntry(:key, :value) in state.covers.entries)
            if (oneByOne.contains(key)) key: value,
        },
      );
    }
    unneededCovers.removeAll({
      for (final albumId in state.wanted.keys) _albumCover(albumId),
      ...state.covers.values,
    });
    if (unwanted.isEmpty) {
      await _save();
      await _removeCovers(unneededCovers);
      return;
    }

    _canceled.addAll(unwanted);
    final unwantedLevels = {
      for (final id in unwanted) ?state.renditions[id],
      for (final job in [?state.active, ...state.waiting])
        if (unwanted.contains(job.trackId)) job.renditionId,
    };
    state = state.copyWith(
      waiting: [
        for (final job in state.waiting)
          if (!unwanted.contains(job.trackId)) job,
      ],
      saved: {
        for (final entry in state.saved.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
      renditions: {
        for (final entry in state.renditions.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
      failed: {
        for (final entry in state.failed.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _save();
    for (final id in unwanted) {
      await _transport.cancel(id);
      await _store.removeTrack(id);
      await _store.removeDocument(LibraryRepository.lyricsDocument(id));
    }
    for (final rendition in unwantedLevels) {
      await levels.forget(rendition);
    }
    await _removeCovers(unneededCovers);
    // There may be room for those waiting now.
    unawaited(_work());
  }

  Future<void> _removeCovers(Set<String> keys) async {
    for (final key in keys) {
      await _store.removeArt(key);
    }
  }

  /// Removes what [key] names: an album's download ([albumKey]), or all of
  /// them ([everything]).
  ///
  /// While the server can be reached that happens at once, as whatever is
  /// removed can be downloaded again. Offline it cannot be until the server
  /// is back, so the removal waits [undoFor] first, for [undoRemoval] to
  /// take it back, and says so in [DownloadsState.removing]: nothing leaves
  /// the device before then.
  Future<void> removeUndoably(String key) async {
    if (ref.read(onlineProvider)) return _removeNow(key);
    if (_removals.containsKey(key)) return;
    final era = _era;
    _removals[key] = Timer(undoFor, () {
      _removals.remove(key);
      if (!_current(era)) return;
      state = state.copyWith(removing: {...state.removing}..remove(key));
      unawaited(_removeNow(key));
    });
    state = state.copyWith(removing: {...state.removing, key});
  }

  /// Takes back a removal [removeUndoably] is holding.
  void undoRemoval(String key) {
    _removals.remove(key)?.cancel();
    if (!state.removing.contains(key)) return;
    state = state.copyWith(removing: {...state.removing}..remove(key));
  }

  Future<void> _removeNow(String key) => switch (key.split(':')) {
    ['album', final albumId] => removeAlbum(albumId),
    _ => removeAll(),
  };

  /// Removes all saved audio. Downloading favorites is turned off too, or
  /// they would come straight back. The songs kept to play next go as well:
  /// what frees the device of music frees it of those.
  Future<void> removeAll() async {
    await _ready;
    if (_signIn == null) return;
    await ref.read(songCacheProvider.notifier).removeAll();
    await ref.read(downloadFavoritesProvider.notifier).set(false);
    state = state.copyWith(collections: const {});
    for (final albumId in state.wanted.keys.toList()) {
      await removeAlbum(albumId);
    }
    for (final playlistId in state.playlists.keys.toList()) {
      await removePlaylist(playlistId);
    }
    await _letGoOfFavorites();
  }

  /// Brings what is kept for being a favorite in line with [wish]: the
  /// favorites' audio downloaded, or the best audio of each once the
  /// server has better, and tracks that are no longer favorites let go.
  ///
  /// A favorite's audio already on the device stays for [favoriteGrace]
  /// once it is no longer one; one still to download is dropped at once.
  /// Turning the setting off removes them all at once. Either way, a track
  /// on an album that was downloaded stays.
  Future<void> _keepFavorites(FavoritesToKeep wish, int era) async {
    await _ready;
    if (!_current(era)) return;
    if (!wish.on) return _letGoOfFavorites();
    final tracks = wish.tracks;
    if (tracks == null) return _removeLeaving();

    final best = {
      for (final listed in tracks)
        listed.track.id: DownloadJob.best(listed.track),
    };
    final now = best.keys.toSet();
    final added = now.difference(state.favorites);
    final gone = state.favorites.difference(now);
    final goneSaved = gone.where(state.isSaved).toSet();
    final due = _now().add(favoriteGrace);
    final queue = <DownloadJob>[];
    for (final MapEntry(key: id, value: job) in best.entries) {
      if (job == null || state.isQueued(id)) continue;
      if (!state.isSaved(id)) {
        // One that failed is tried again only when it is hearted again.
        if (added.contains(id) || !state.failed.containsKey(id)) queue.add(job);
      } else if (state.renditions[id] case final saved?
          when saved != job.renditionId) {
        // Better audio than what was saved. Audio saved before renditions
        // were noted is left alone.
        queue.add(job);
      }
    }
    // Those of tracks that are no longer favorites stay noted while they
    // are leaving, as do those of playlists' tracks; the rest are let go by
    // [_forget].
    final inPlaylists = {
      for (final tracks in state.playlists.values) ...tracks,
    };
    final covers = {
      for (final MapEntry(:key, :value) in state.covers.entries)
        if (state.leaving.containsKey(key) ||
            gone.contains(key) ||
            inPlaylists.contains(key))
          key: value,
      for (final listed in tracks)
        if (_coverOf(listed) case final cover?)
          listed.track.id: cover.key(_coverSize),
    };
    if (added.isEmpty && gone.isEmpty && queue.isEmpty) {
      if (!_sameCovers(covers)) {
        state = state.copyWith(covers: covers);
        await _save();
      }
      return _removeLeaving();
    }
    _canceled.removeAll(added);
    state = state.copyWith(
      covers: covers,
      favorites: now,
      leaving: {
        for (final MapEntry(:key, :value) in state.leaving.entries)
          if (!now.contains(key)) key: value,
        for (final id in goneSaved) id: state.leaving[id] ?? due,
      },
      waiting: [...state.waiting, ...queue],
      failed: {
        for (final MapEntry(:key, :value) in state.failed.entries)
          if (!added.contains(key)) key: value,
      },
    );
    await _forget(gone.difference(goneSaved));
    if (!_current(era)) return;
    _watchLeaving();
    unawaited(_work());
    final keeping = [
      for (final listed in tracks)
        if (added.contains(listed.track.id)) listed,
    ];
    unawaited(_keepLevels(queue));
    unawaited(_keepCovers(keeping));
    unawaited(_keepLyrics([for (final listed in keeping) listed.track.id]));
    await _removeLeaving();
  }

  /// Whether [covers] are those noted already.
  bool _sameCovers(Map<String, String> covers) =>
      covers.length == state.covers.length &&
      covers.entries.every((entry) => state.covers[entry.key] == entry.value);

  /// Keeps the cover of each track's album on the device, as for a
  /// downloaded album, so the track looks the same offline.
  Future<void> _keepCovers(List<ListedTrack> tracks) async {
    final art = ref.read(artCacheProvider);
    final covers = {for (final listed in tracks) ?_coverOf(listed)};
    for (final cover in covers) {
      if (!ref.mounted) return;
      await art.keep(cover, _coverSize);
    }
  }

  /// Removes every track kept only for being a favorite, now or lately.
  Future<void> _letGoOfFavorites() async {
    final kept = {...state.favorites, ...state.leaving.keys};
    if (kept.isEmpty) return;
    state = state.copyWith(favorites: const {}, leaving: const {});
    _watchLeaving();
    await _forget(kept);
  }

  /// Removes the tracks whose time in [DownloadsState.leaving] is up.
  Future<void> _removeLeaving() async {
    final now = _now();
    final due = {
      for (final MapEntry(:key, :value) in state.leaving.entries)
        if (!value.isAfter(now)) key,
    };
    if (due.isEmpty) return;
    state = state.copyWith(
      leaving: {
        for (final MapEntry(:key, :value) in state.leaving.entries)
          if (!due.contains(key)) key: value,
      },
    );
    _watchLeaving();
    await _forget(due);
  }

  /// Sets [_leavingTimer] for the first track due to leave, if any.
  void _watchLeaving() {
    _leavingTimer?.cancel();
    _leavingTimer = null;
    if (state.leaving.isEmpty) return;
    final first = state.leaving.values.reduce((a, b) => a.isBefore(b) ? a : b);
    final era = _era;
    _leavingTimer = Timer(first.difference(_now()), () {
      if (_current(era)) unawaited(_removeLeaving());
    });
  }

  /// The most the downloads may take up, in bytes, if there is a limit.
  int? get _limit => ref.read(downloadLimitBytesProvider);

  /// Notes how much the downloads take up, and whether that is as much as
  /// the limit allows. Says whether it is, or whether work begun in [era]
  /// is to stop for another reason.
  Future<bool> _measure(int era) async {
    final size = await _store.audioSize();
    if (!_current(era)) return true;
    final limit = _limit;
    final full = limit != null && size >= limit;
    if (size != state.size || full != state.full) {
      state = state.copyWith(size: size, full: full);
      // What the downloads leave of their limit is the songs kept ahead's.
      ref.read(songCacheProvider.notifier).downloadsMeasured();
    }
    return full;
  }

  /// Downloads whatever is waiting, one track after another, until the
  /// queue is empty, the server cannot be reached, downloads are to wait
  /// for Wi-Fi, or they take up as much as the limit allows. What they take
  /// up is measured before each.
  ///
  /// A track the server refuses is noted as failed. If the refusal is one
  /// that passes, such as the server being busy, it is tried again by
  /// itself, after a while or as soon as the server is back.
  Future<void> _work() async {
    if (_working) return;
    _working = true;
    final era = _era;
    try {
      while (!await _measure(era) &&
          _current(era) &&
          !state.paused &&
          !_heldForWiFi &&
          state.waiting.isNotEmpty) {
        // Known to be offline: nothing to try until the server is back.
        if (!ref.read(onlineProvider)) {
          state = state.copyWith(paused: true);
          break;
        }
        final job = state.waiting.first;
        state = state
            .copyWith(waiting: state.waiting.sublist(1))
            .withActive(job);
        // With a limit, those after it are not handed on ahead: a transport
        // that works in the background would fetch them whatever room is
        // left.
        await _transport.prepare(_limit == null ? state.waiting : const []);

        Uri? location;
        String? problem;
        var forNow = false;
        DownloadJob? retry;
        ServerUnreachableException? gone;
        try {
          location = await _transport.fetch(
            job,
            onProgress: (progress) {
              if (era == _era) state = state.withActive(job, progress);
            },
            isCanceled: () => era != _era || _canceled.contains(job.trackId),
          );
        } on DownloadCanceled {
          // Removed while it was downloading: neither saved nor failed.
        } on RenditionGoneException {
          try {
            (retry, problem, forNow) = await _bestNow(job);
          } on ServerUnreachableException catch (error) {
            gone = error;
          }
        } on ServerUnreachableException catch (error) {
          gone = error;
        } on ServerException catch (error) {
          problem = error.message;
          forNow = _passes(error);
        }
        final serverGone = gone != null;
        if (era != _era) return;
        if (_canceled.contains(job.trackId)) {
          // Whatever arrived for it is not wanted either.
          if (location != null) await _store.removeTrack(job.trackId);
          location = null;
        }
        // Better audio in place of what was saved: its levels in place of
        // the old audio's too.
        final replaced = state.renditions[job.trackId];
        if (location != null &&
            replaced != null &&
            replaced != job.renditionId) {
          final levels = ref.read(levelsLibraryProvider);
          unawaited(
            levels
                .forget(replaced)
                .then((_) => levels.keep(job.trackId, job.renditionId)),
          );
        }

        state = state
            .copyWith(
              saved: {...state.saved, job.trackId: ?location},
              renditions: {
                ...state.renditions,
                if (location != null) job.trackId: job.renditionId,
              },
              failed: {...state.failed, job.trackId: ?problem},
              failedForNow: {
                for (final MapEntry(:key, :value) in state.failedForNow.entries)
                  if (key != job.trackId) key: value,
                if (problem != null && forNow) job.trackId: job,
              },
              waiting: [if (serverGone) job, ?retry, ...state.waiting],
              paused: serverGone,
            )
            .withActive(null);
        if (location != null) _retries = 0;
        await _save();
        if (problem != null && forNow) _tryAgainLater();
        if (gone != null && era == _era) {
          // Picked up again once the server is back. If it only took too
          // long, and is there after all, in a while.
          await ref.read(onlineProvider.notifier).unreachable(gone);
          if (_current(era) && ref.read(onlineProvider)) _tryAgainLater();
        }
      }
    } finally {
      _working = false;
    }
  }

  /// Whether the server's refusal [error] may well pass: it failed or was
  /// busy, or something stood between, rather than refusing the track.
  static bool _passes(ServerException error) =>
      error.status == null || error.temporary;

  /// What to download for a track whose rendition went: its best now, or
  /// why there is nothing, and whether that may pass. Throws
  /// [ServerUnreachableException] if the server cannot be asked.
  Future<(DownloadJob?, String?, bool)> _bestNow(DownloadJob gone) async {
    const noAudio = 'The server no longer has audio for this track.';
    try {
      final track = await ref.read(serverApiProvider).track(gone.trackId);
      return switch (DownloadJob.best(track)) {
        // Said to be there, but not served: nothing to gain by asking again.
        final job? when job.renditionId == gone.renditionId => (
          null,
          noAudio,
          false,
        ),
        final job? => (job, null, false),
        null => (null, noAudio, false),
      };
    } on ServerUnreachableException {
      rethrow;
    } on ServerException catch (error) {
      log(
        'Could not look up a track whose audio went',
        name: 'modulo.downloads',
        error: error,
      );
      return (null, error.message, _passes(error));
    }
  }
}
