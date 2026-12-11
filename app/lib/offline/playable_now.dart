import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/server/server_api.dart';

/// What can be played now, and so what every screen grays out while the
/// server cannot be reached: the one place that decides it.
///
/// With the server, everything it has can be played, and nothing is grayed
/// out here (a screen still says what the server itself has no audio for).
/// Without it, only what is on this device can: a track whose audio is
/// saved here, downloaded or kept to play next (see [SongCache]), and an
/// album or playlist with at least one such track.
@immutable
class PlayableNow {
  const PlayableNow._({
    required this.server,
    required this._audio,
    this._kept = const {},
    this._saved = const _SavedTracks(),
  });

  /// Whether the server can be reached.
  final bool server;
  final SavedAudio _audio;

  /// The songs kept to play next, and those played lately, by track.
  final Map<String, CachedSong> _kept;
  final _SavedTracks _saved;

  /// Whether [trackId]'s audio is on this device, server or not.
  bool onDevice(String trackId) =>
      _audio.isSaved(trackId) || _kept.containsKey(trackId);

  /// Whether any of the album's tracks is on this device, server or not.
  bool albumOnDevice(String albumId) =>
      _audio.hasAnyOf(albumId) ||
      (_saved.albums[albumId]?.any(onDevice) ?? false);

  /// Whether any of the playlist's tracks is on this device, as far as is
  /// known: those it was downloaded with, as it was last saved, and
  /// [trackIds], where the caller knows them.
  bool playlistOnDevice(String playlistId, [Iterable<String>? trackIds]) =>
      _audio.hasAnyOfPlaylist(playlistId) ||
      (_saved.playlists[playlistId]?.any(onDevice) ?? false) ||
      (trackIds?.any(onDevice) ?? false);

  bool track(String trackId) => server || onDevice(trackId);

  bool album(String albumId) => server || albumOnDevice(albumId);

  bool playlist(String playlistId, [Iterable<String>? trackIds]) =>
      server || playlistOnDevice(playlistId, trackIds);

  /// Whether any of [trackIds] can be played.
  bool anyOf(Iterable<String> trackIds) => server || trackIds.any(onDevice);
}

/// Which tracks each album and playlist has, as the copies saved on the
/// device say: read once the server cannot be reached.
@immutable
class _SavedTracks {
  const _SavedTracks({this.albums = const {}, this.playlists = const {}});

  final Map<String, List<String>> albums;
  final Map<String, List<String>> playlists;
}

final _savedTracksProvider = FutureProvider<_SavedTracks>((ref) async {
  if (ref.watch(onlineProvider) || !ref.watch(downloadsAvailableProvider)) {
    return const _SavedTracks();
  }
  final repository = ref.watch(libraryRepositoryProvider);
  final albums = <String, List<String>>{};
  try {
    for (final song in await repository.songs()) {
      if (song.listed.album case final album?) {
        albums.putIfAbsent(album.id, () => []).add(song.listed.track.id);
      }
    }
  } on ServerException {
    // No list of the songs saved: albums go by their downloads alone.
  }
  final playlists = <String, List<String>>{};
  try {
    for (final playlist in await repository.playlists()) {
      final saved = await repository.savedPlaylist(playlist.id);
      if (saved == null) continue;
      playlists[playlist.id] = [
        for (final entry in saved.entries) entry.listed.track.id,
      ];
    }
  } on ServerException {
    // No list of the playlists saved.
  }
  return _SavedTracks(albums: albums, playlists: playlists);
});

/// What can be played now: see [PlayableNow].
final playableNowProvider = Provider<PlayableNow>((ref) {
  final audio = ref.watch(
    downloadsProvider.select((downloads) => downloads.savedAudio),
  );
  final server = ref.watch(onlineProvider);
  return PlayableNow._(
    server: server,
    audio: audio,
    kept: ref.watch(songCacheProvider.select((cache) => cache.songs)),
    saved: server
        ? const _SavedTracks()
        : ref.watch(_savedTracksProvider).value ?? const _SavedTracks(),
  );
});
