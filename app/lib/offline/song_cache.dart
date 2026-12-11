import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/session.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/download_transport.dart' show downloadRefusal;
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/playback_controller.dart' show clockProvider;
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The most the songs kept to play next and played lately may take up on
/// this device, in gigabytes of 1,024³ bytes: 0 for none kept, and
/// [initial] at first.
///
/// A setting of the device, as the download limit is. Nothing is kept
/// where nothing can be downloaded, as in a web browser.
class SongCacheLimit extends Notifier<int> {
  /// Where it is remembered.
  static const preference = 'song_cache_gb';

  /// The sizes there are to choose from, none first.
  static const choices = [0, 1, 2, 5];

  static const initial = 1;

  @override
  int build() {
    if (!ref.watch(downloadsAvailableProvider)) return 0;
    final saved = ref.watch(sharedPreferencesProvider).getInt(preference);
    return choices.contains(saved) ? saved! : initial;
  }

  Future<void> set(int gigabytes) async {
    if (!choices.contains(gigabytes)) return;
    state = gigabytes;
    await ref.read(sharedPreferencesProvider).setInt(preference, gigabytes);
  }
}

final songCacheLimitProvider = NotifierProvider<SongCacheLimit, int>(
  SongCacheLimit.new,
);

/// A song kept by [SongCache].
@immutable
class CachedSong {
  const CachedSong({
    required this.location,
    required this.size,
    required this.used,
    this.rendition,
  });

  /// Where it plays from.
  final Uri location;

  /// How many bytes it takes up.
  final int size;

  /// When it was kept, or last began to play: the songs used longest ago
  /// go first when room is wanted.
  final DateTime used;

  /// Which of the track's renditions it is, where known: what its levels
  /// are asked for by.
  final String? rendition;

  CachedSong usedAt(DateTime at) => CachedSong(
    location: location,
    size: size,
    used: at,
    rendition: rendition,
  );

  Json toJson() => {
    'size': size,
    'used': used.millisecondsSinceEpoch,
    'rendition': ?rendition,
  };
}

/// The songs [SongCache] keeps, by track.
@immutable
class CachedSongs {
  const CachedSongs([this.songs = const {}]);

  final Map<String, CachedSong> songs;

  bool contains(String trackId) => songs.containsKey(trackId);

  Uri? locationOf(String trackId) => songs[trackId]?.location;

  String? renditionOf(String trackId) => songs[trackId]?.rendition;

  /// How many bytes they take up together.
  int get size => songs.values.fold(0, (sum, song) => sum + song.size);
}

/// Keeps the audio of the next few songs in the queue on the device before
/// they play, and of those played lately for a while, so that music goes on
/// where the server cannot be reached for a while: in a dead zone, say.
///
/// They are kept apart from downloads. They show as downloaded nowhere and
/// count for nothing a download does, but they play without the server, and
/// from the device even while it can be reached. Their levels and lyrics
/// are kept with them, so the player looks as it does online.
///
/// What is kept is what streaming would send: the server's file at the
/// quality the person chose for streaming. Only songs the server keeps a
/// file of are fetched ahead: one it streams from a source would cost it a
/// source's time before it plays.
///
/// They take up no more than [songCacheLimitProvider] says, and no more
/// than the download limit leaves of itself once the downloads are counted:
/// the songs played longest ago go first. Nothing is fetched while
/// downloads wait for Wi-Fi.
///
/// They belong to the signed-in account, as downloads do, but they do not
/// outlast signing out: see [OfflineStore.removeAllBut].
class SongCache extends Notifier<CachedSongs> {
  /// The document that notes what is kept.
  static const document = 'song-cache';

  /// How many of the songs after the one playing are kept ahead.
  static const ahead = 5;

  /// How long the server may take to start sending a song, and to send its
  /// next bytes, before it is taken to be out of reach.
  static const answerTimeout = Duration(seconds: 15);
  static const stallTimeout = Duration(seconds: 15);

  static const _gigabyte = 1024 * 1024 * 1024;

  /// The lyrics documents of the songs noted in [store] as kept: see
  /// `removeOldPages`.
  static Future<Set<String>> keptDocuments(OfflineStore store) async {
    final songs = (await store.readDocument(document))?['songs'];
    return {
      if (songs is Json)
        for (final trackId in songs.keys)
          LibraryRepository.lyricsDocument(trackId),
    };
  }

  late OfflineStore _store;

  /// Bumped whenever the account changes: work begun before stops.
  int _era = 0;
  Object? _signIn;
  Future<void> _ready = Future.value();
  bool _working = false;
  bool _again = false;

  /// What the player needs next, in that order: see [follow].
  List<Track> _wanted = const [];

  /// The track playing, which is never let go of while it plays.
  String? _playing;

  /// Tracks the server would not send, as it said, in this run.
  final _refused = <String>{};

  /// Tracks there was no room for, until the room or what is wanted
  /// changes.
  final _noRoom = <String>{};

  @override
  CachedSongs build() {
    _store = ref.watch(offlineStoreProvider);
    final signIn = ref.watch(
      sessionProvider.select((session) => session.value?.identity),
    );
    final available = ref.watch(downloadsAvailableProvider);
    _signIn = signIn;
    final era = ++_era;
    ref.onDispose(() => _era++);
    _refused.clear();
    _noRoom.clear();
    if (signIn == null || !available) {
      _ready = Future.value();
      return const CachedSongs();
    }
    ref
      ..listen(onlineProvider, (_, online) {
        if (online) _schedule();
      })
      ..listen(waitingForWiFiProvider, (_, waiting) {
        if (!waiting) _schedule();
      })
      ..listen(songCacheLimitProvider, (_, gigabytes) {
        _noRoom.clear();
        unawaited(gigabytes == 0 ? removeAll() : _trimThenWork());
      })
      ..listen(downloadLimitBytesProvider, (_, _) {
        _noRoom.clear();
        unawaited(_trimThenWork());
      });
    _ready = _load(era);
    return const CachedSongs();
  }

  /// Takes in that the downloads take up more room, or less: see
  /// [Downloads]. They have the room first.
  void downloadsMeasured() {
    _noRoom.clear();
    unawaited(_trimThenWork());
  }

  /// Completes once what is kept on the device has been read.
  Future<void> get ready => _ready;

  bool _current(int era) => ref.mounted && era == _era && _signIn != null;

  DateTime _now() => ref.read(clockProvider)();

  Future<void> _load(int era) async {
    final files = await _store.cachedAudio();
    final noted = (await _store.readDocument(document))?['songs'];
    if (!_current(era)) return;
    final songs = <String, CachedSong>{};
    for (final MapEntry(key: trackId, value: file) in files.entries) {
      final about = noted is Json ? noted[trackId] : null;
      if (about is! Json) {
        // Left behind by a removal that could not finish, as of a song
        // still being played.
        await _store.removeCachedAudio(trackId);
        continue;
      }
      songs[trackId] = CachedSong(
        location: file.location,
        size: file.size,
        used: DateTime.fromMillisecondsSinceEpoch(
          about['used'] as int? ?? 0,
          isUtc: true,
        ),
        rendition: about['rendition'] as String?,
      );
    }
    if (!_current(era)) return;
    state = CachedSongs(songs);
    await _trim();
    _schedule();
  }

  Future<void> _save() => _store.writeDocument(document, {
    'songs': {
      for (final MapEntry(:key, :value) in state.songs.entries)
        key: value.toJson(),
    },
  });

  /// Has the songs the player needs next kept: the one [playing] and those
  /// that follow it, [next], in order. Those kept already stay, and the one
  /// playing counts as used now.
  void follow({required Track? playing, required List<Track> next}) {
    final wanted = [...next.take(1), ?playing, ...next.skip(1).take(ahead - 1)];
    final changed =
        playing?.id != _playing ||
        wanted.length != _wanted.length ||
        [
          for (final (index, track) in wanted.indexed)
            track.id != _wanted[index].id,
        ].any((differs) => differs);
    if (!changed) return;
    _wanted = wanted;
    if (playing?.id != _playing) {
      _playing = playing?.id;
      _noRoom.clear();
      unawaited(_used(playing?.id));
    }
    _schedule();
  }

  /// Notes that the song kept of [trackId], if any, began to play now.
  Future<void> _used(String? trackId) async {
    await _ready;
    final song = trackId == null ? null : state.songs[trackId];
    if (song == null || !ref.mounted) return;
    state = CachedSongs({...state.songs, trackId!: song.usedAt(_now())});
    await _save();
  }

  void _schedule() => unawaited(_work());

  Future<void> _trimThenWork() async {
    await _ready;
    if (!ref.mounted) return;
    await _trim();
    _schedule();
  }

  /// The most the songs may take up now, in bytes.
  int _budget() {
    final limit = ref.read(songCacheLimitProvider) * _gigabyte;
    final downloadLimit = ref.read(downloadLimitBytesProvider);
    if (downloadLimit == null) return limit;
    final downloads = ref.read(downloadsProvider).size ?? 0;
    return math.max(0, math.min(limit, downloadLimit - downloads));
  }

  /// Whether songs may be fetched now.
  bool _mayFetch() =>
      ref.read(songCacheLimitProvider) > 0 &&
      ref.read(onlineProvider) &&
      !ref.read(waitingForWiFiProvider) &&
      _budget() > 0;

  /// The next song to fetch, if any.
  Track? _nextWanted() {
    final downloads = ref.read(downloadsProvider);
    for (final track in _wanted) {
      if (!track.isPlayable ||
          downloads.isSaved(track.id) ||
          state.contains(track.id) ||
          _refused.contains(track.id) ||
          _noRoom.contains(track.id)) {
        continue;
      }
      return track;
    }
    return null;
  }

  /// Fetches the songs wanted, one after another, while it may.
  Future<void> _work() async {
    if (_working) {
      _again = true;
      return;
    }
    _working = true;
    _again = false;
    try {
      await _ready;
      final era = _era;
      while (_current(era) && _mayFetch()) {
        final track = _nextWanted();
        if (track == null || !await _fetch(track, era)) break;
      }
    } finally {
      _working = false;
      // Asked for again meanwhile, as when what is wanted changed.
      if (_again) _schedule();
    }
  }

  /// Keeps [track]'s audio. Says whether to go on with the next: not once
  /// the server cannot be reached, or this work is no longer wanted.
  Future<bool> _fetch(Track track, int era) async {
    final api = ref.read(serverApiProvider);
    // At the quality it would stream at, as the player asks for it.
    final ceiling = (ref.read(
      qualityPolicyProvider,
    )..quality = ref.read(streamQualityProvider)).ceiling;
    final stream = api.streamUrl(track.id);
    final url = ceiling == null
        ? stream
        : stream.replace(
            queryParameters: {
              ...stream.queryParameters,
              'max_kbps': '$ceiling',
            },
          );
    final request = http.Request('GET', url)..headers.addAll(api.authHeaders);
    final http.StreamedResponse response;
    try {
      response = await ref
          .read(httpClientProvider)
          .send(request)
          .timeout(answerTimeout);
    } on TimeoutException {
      return _unreachable(
        const ServerUnreachableException(
          'The server did not answer in time.',
          timedOut: true,
        ),
      );
    } on http.ClientException {
      return _unreachable(
        const ServerUnreachableException('Could not reach the server.'),
      );
    }
    if (!_current(era)) {
      unawaited(response.stream.listen(null).cancel());
      return false;
    }
    final type = response.headers['content-type'];
    if (response.statusCode != 200 ||
        (type?.startsWith('text/html') ?? false)) {
      final refusal = downloadRefusal(
        response.statusCode,
        contentType: type,
        body: await _body(response),
      );
      if (refusal is ServerUnreachableException) return _unreachable(refusal);
      log(
        'Could not keep a song to play next: $refusal',
        name: 'modulo.offline',
      );
      _refused.add(track.id);
      return true;
    }
    final length = response.contentLength;
    var received = 0;
    Stream<List<int>> whole() async* {
      final chunks = StreamIterator(response.stream);
      try {
        // A server that goes quiet part way is as good as gone.
        while (await chunks.moveNext().timeout(stallTimeout)) {
          received += chunks.current.length;
          yield chunks.current;
        }
      } finally {
        unawaited(chunks.cancel());
      }
      if (length != null && received != length) {
        throw const ServerUnreachableException(
          'The connection was lost while a song was kept.',
        );
      }
    }

    final Uri location;
    try {
      location = await _store.cacheAudio(
        track.id,
        whole(),
        extension: _extensionOf(type),
      );
    } on TimeoutException {
      return _unreachable(
        const ServerUnreachableException(
          'The server stopped sending a song.',
          timedOut: true,
        ),
      );
    } on http.ClientException {
      return _unreachable(
        const ServerUnreachableException(
          'The connection was lost while a song was kept.',
        ),
      );
    } on ServerUnreachableException catch (error) {
      return _unreachable(error);
    } on Object catch (error, stackTrace) {
      // No room on the device, say.
      log(
        'Could not keep a song to play next',
        name: 'modulo.offline',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
    if (!_current(era)) {
      await _store.removeCachedAudio(track.id);
      return false;
    }
    final rendition =
        response.headers['x-modulo-rendition'] ??
        track.renditions.firstOrNull?.id;
    state = CachedSongs({
      ...state.songs,
      track.id: CachedSong(
        location: location,
        size: received,
        used: _now(),
        rendition: rendition,
      ),
    });
    await _save();
    unawaited(_keepWith(track.id, rendition));
    await _trim(fetched: track.id);
    return true;
  }

  /// Takes in that the server could not be reached, as [error] says, the
  /// way any request does, and stops for now: once it is back, fetching
  /// goes on.
  bool _unreachable(ServerUnreachableException error) {
    unawaited(ref.read(onlineProvider.notifier).unreachable(error));
    return false;
  }

  /// Keeps [trackId]'s levels, of [rendition], and its lyrics, so that the
  /// player shows it whole without the server.
  Future<void> _keepWith(String trackId, String? rendition) async {
    if (rendition != null) {
      await ref.read(levelsLibraryProvider).keepCached(trackId, rendition);
    }
    if (!ref.mounted) return;
    // And the list of the library's songs, which screens tell by which
    // albums have something on the device: kept already where anything is
    // downloaded, and here where nothing is.
    unawaited(ref.read(libraryRepositoryProvider).keepSongs());
    try {
      await ref.read(libraryRepositoryProvider).lyrics(trackId);
    } on ServerException catch (error) {
      log(
        'Could not keep the lyrics of a song kept to play next',
        name: 'modulo.offline',
        error: error,
      );
    }
  }

  /// Lets go of songs until they take up no more than there is room for:
  /// those used longest ago first, then those wanted last. The one playing
  /// stays. One there was no room for, if [fetched] now, is not fetched
  /// again until there may be.
  Future<void> _trim({String? fetched}) async {
    final budget = _budget();
    var size = state.size;
    if (size <= budget) return;
    final wanted = [for (final track in _wanted) track.id];
    final order = [
      ...(state.songs.entries
              .where((entry) => !wanted.contains(entry.key))
              .toList()
            ..sort((a, b) => a.value.used.compareTo(b.value.used)))
          .map((entry) => entry.key),
      for (final trackId in wanted.reversed)
        if (state.contains(trackId) && trackId != _playing) trackId,
    ];
    final gone = <String>{};
    for (final trackId in order) {
      if (size <= budget) break;
      gone.add(trackId);
      size -= state.songs[trackId]!.size;
    }
    _noRoom.addAll(gone.where(wanted.contains));
    await _forget(gone);
  }

  Future<void> _forget(Set<String> trackIds) async {
    if (trackIds.isEmpty) return;
    final gone = {
      for (final trackId in trackIds) trackId: ?state.songs[trackId],
    };
    state = CachedSongs({
      for (final MapEntry(:key, :value) in state.songs.entries)
        if (!gone.containsKey(key)) key: value,
    });
    await _save();
    final levels = ref.read(levelsLibraryProvider);
    for (final MapEntry(key: trackId, value: song) in gone.entries) {
      await _store.removeCachedAudio(trackId);
      if (song.rendition case final rendition?) {
        await levels.forgetCached(rendition);
      }
    }
  }

  /// Lets go of the song kept of [trackId], whose file could not be
  /// played, and keeps it no more in this run.
  Future<void> letGo(String trackId) async {
    await _ready;
    if (!ref.mounted) return;
    _refused.add(trackId);
    await _forget({trackId});
  }

  /// Lets go of every song kept, as when the setting is turned off or every
  /// download is removed.
  Future<void> removeAll() async {
    await _ready;
    if (!ref.mounted) return;
    _noRoom.clear();
    await _forget({...state.songs.keys});
  }

  /// The most of a refusal's words read.
  static const _bodyLimit = 64 * 1024;

  static Future<List<int>> _body(http.StreamedResponse response) async {
    final body = <int>[];
    try {
      await for (final chunk in response.stream) {
        body.addAll(chunk);
        if (body.length >= _bodyLimit) break;
      }
    } on http.ClientException {
      // Cut off: what arrived says enough, or nothing.
    }
    return body;
  }

  /// What a file of [type] is called after. The player looks inside it
  /// regardless; this is for people.
  static String _extensionOf(String? type) =>
      switch (type?.split(';').first.trim()) {
        'audio/flac' || 'audio/x-flac' => 'flac',
        'audio/mpeg' => 'mp3',
        'audio/ogg' || 'application/ogg' => 'ogg',
        'audio/opus' => 'opus',
        'audio/webm' => 'webm',
        'audio/mp4' || 'audio/aac' || 'audio/x-m4a' => 'm4a',
        'audio/wav' || 'audio/x-wav' || 'audio/wave' => 'wav',
        _ => 'audio',
      };
}

final songCacheProvider = NotifierProvider<SongCache, CachedSongs>(
  SongCache.new,
);

/// Which tracks can be played without the server now: those downloaded,
/// and those the [SongCache] keeps. What the player goes by offline, and
/// what screens can grey the rest by.
@immutable
class AudioOnDevice {
  const AudioOnDevice(this._saved, this._cached);

  final Map<String, Uri> _saved;
  final Map<String, CachedSong> _cached;

  /// Whether [trackId] plays without the server.
  bool has(String trackId) =>
      _saved.containsKey(trackId) || _cached.containsKey(trackId);

  /// Where [trackId] plays from on this device, if it does: its download,
  /// or else the song kept.
  Uri? locationOf(String trackId) =>
      _saved[trackId] ?? _cached[trackId]?.location;

  // The same only while neither changes: both are replaced, not changed in
  // place.
  @override
  bool operator ==(Object other) =>
      other is AudioOnDevice &&
      identical(other._saved, _saved) &&
      identical(other._cached, _cached);

  @override
  int get hashCode =>
      Object.hash(identityHashCode(_saved), identityHashCode(_cached));
}

/// The one way to ask whether a track can be played without the server
/// now: see [AudioOnDevice].
final audioOnDeviceProvider = Provider<AudioOnDevice>(
  (ref) => AudioOnDevice(
    ref.watch(downloadsProvider.select((downloads) => downloads.saved)),
    ref.watch(songCacheProvider.select((cache) => cache.songs)),
  ),
);
