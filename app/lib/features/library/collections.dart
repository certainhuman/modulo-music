import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/library/playlist_sharing.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The signed-in person's favorite tracks, newest first.
///
/// From the server when it can be reached, and otherwise from the copy saved
/// on this device. Either way, changes the server has not heard of yet are
/// shown as made.
class Favorites extends AsyncNotifier<List<ListedTrack>> {
  /// Changes sent to the server and not yet answered.
  int _pending = 0;

  @override
  Future<List<ListedTrack>> build() async {
    final listed = await ref
        .watch(libraryRepositoryProvider)
        .favorites(shownBy: ref);
    // Read, not watched: the outbox changes with every play, and that is no
    // reason to ask the server for the favorites again.
    await ref.read(outboxProvider.future);
    final waiting = ref.read(outboxProvider.notifier).favoriteChanges;
    if (waiting.isEmpty) return listed;
    return [
      for (final change in waiting.values.toList().reversed)
        if (change.favorite) change.listed,
      for (final other in listed)
        if (!waiting.containsKey(other.track.id)) other,
    ];
  }

  /// Asks the server for the favorites again, as they were changed on
  /// another device. While changes made here are on their way, that waits
  /// for them to be answered, which asks again anyway: the list as the
  /// server has it now would lack them.
  void changedElsewhere() {
    if (_pending == 0) ref.invalidateSelf();
  }

  /// Makes [listed] a favorite if it is not one, and no longer one if it
  /// is.
  ///
  /// It shows at once, without waiting for the server. If the server cannot
  /// be reached, the change is kept on the device and sent when it can be.
  /// If the server refuses it, it is put back as it was and the
  /// `ServerException` is thrown.
  Future<void> toggle(ListedTrack listed) async {
    final api = ref.read(serverApiProvider);
    final outbox = ref.read(outboxProvider.notifier);
    final id = listed.track.id;
    final before = state.value ?? const <ListedTrack>[];
    final wasFavorite = before.any((other) => other.track.id == id);
    state = AsyncData([
      if (!wasFavorite) listed,
      for (final other in before)
        if (other.track.id != id) other,
    ]);
    final change = FavoriteChange(listed: listed, favorite: !wasFavorite);

    if (!ref.read(onlineProvider)) {
      await outbox.add(change);
      return;
    }
    _pending++;
    try {
      wasFavorite ? await api.removeFavorite(id) : await api.addFavorite(id);
      // Whatever was waiting for this track is out of date now.
      await outbox.forgetFavorite(id);
    } on ServerUnreachableException {
      await outbox.add(change);
    } on ServerException {
      if (ref.mounted) {
        // Undo this one change, leaving any made since as they are.
        final now = state.value ?? const <ListedTrack>[];
        state = AsyncData([
          if (wasFavorite) listed,
          for (final other in now)
            if (other.track.id != id) other,
        ]);
      }
      rethrow;
    } finally {
      _pending--;
      // Once the server has heard everything, ask it for the list as it
      // has it. That is also what refreshes the copy saved for offline use.
      if (_pending == 0 && ref.mounted && ref.read(onlineProvider)) {
        ref.invalidateSelf();
      }
    }
  }
}

final favoritesProvider = AsyncNotifierProvider<Favorites, List<ListedTrack>>(
  Favorites.new,
);

/// The IDs of the favorite tracks, for showing which tracks are.
final favoriteIdsProvider = Provider<Set<String>>(
  (ref) => {
    for (final listed in ref.watch(favoritesProvider).value ?? const [])
      listed.track.id,
  },
);

/// The signed-in person's playlists, and those shared with them, counting
/// the tracks added and removed that wait to be sent.
final playlistsProvider = FutureProvider<List<Playlist>>((ref) async {
  ref.watch(
    outboxProvider.select(
      (waiting) => editsKey(
        waiting.value,
        (edit) => edit is PlaylistAdd || edit is PlaylistRemoval,
      ),
    ),
  );
  final playlists = await ref
      .watch(libraryRepositoryProvider)
      .playlists(shownBy: ref);
  final waiting = ref.read(outboxProvider).value;
  return [
    for (final playlist in playlists)
      _withCount(
        playlist,
        playlist.trackCount + _countChange(playlist.id, waiting),
      ),
  ];
});

/// One playlist, with the tracks added to it and removed from it that wait
/// to be sent shown as made: see [PlaylistAdd] and [PlaylistRemoval].
final playlistProvider = FutureProvider.family<PlaylistDetail, String>((
  ref,
  id,
) async {
  // Built again as those change, which also asks the server again once
  // one is sent.
  ref.watch(
    outboxProvider.select(
      (waiting) => editsKey(waiting.value, (edit) => _isFor(edit, id)),
    ),
  );
  final playlist = await ref
      .watch(libraryRepositoryProvider)
      .playlist(id, shownBy: ref);
  // A kept playlist's download follows it as the server has it.
  unawaited(ref.read(downloadsProvider.notifier).followPlaylist(playlist));
  return withPlaylistEdits(playlist, ref.read(outboxProvider).value);
});

bool _isFor(Edit edit, String playlistId) => switch (edit) {
  PlaylistAdd(playlistId: final id) ||
  PlaylistRemoval(playlistId: final id) => id == playlistId,
  _ => false,
};

/// How many tracks [waiting] adds to the playlist, less those it removes.
int _countChange(String playlistId, List<Pending>? waiting) {
  var change = 0;
  for (final pending in waiting ?? const <Pending>[]) {
    if (pending is PlaylistAdd && pending.playlistId == playlistId) change++;
    if (pending is PlaylistRemoval && pending.playlistId == playlistId) {
      change--;
    }
  }
  return change;
}

Playlist _withCount(Playlist playlist, int count) => Playlist(
  id: playlist.id,
  name: playlist.name,
  trackCount: count < 0 ? 0 : count,
  owner: playlist.owner,
  isOwner: playlist.isOwner,
  canEdit: playlist.canEdit,
  covers: playlist.covers,
  throughCollection: playlist.throughCollection,
);

/// [playlist] with what [waiting] adds to it at its end, as places that
/// [isPendingEntry], and without the places it removes.
PlaylistDetail withPlaylistEdits(
  PlaylistDetail playlist,
  List<Pending>? waiting,
) {
  final id = playlist.playlist.id;
  final edits = [
    for (final pending in waiting ?? const <Pending>[])
      if (pending is Edit && _isFor(pending, id)) pending,
  ];
  if (edits.isEmpty) return playlist;
  final removed = {
    for (final edit in edits)
      if (edit is PlaylistRemoval) edit.entryId,
  };
  final entries = [
    for (final entry in playlist.entries)
      if (!removed.contains(entry.entryId)) entry,
    for (final edit in edits)
      if (edit case PlaylistAdd(:final listed?))
        PlaylistEntry(entryId: edit.entryId, listed: listed),
  ];
  return PlaylistDetail(
    playlist: _withCount(
      playlist.playlist,
      playlist.playlist.trackCount + _countChange(id, waiting),
    ),
    entries: entries,
  );
}

/// Whether a playlist's place is a track added to it that waits to be
/// sent.
bool isPendingEntry(String entryId) => entryId.startsWith(Outbox.pendingEntry);

/// Changes the signed-in person's playlists on the server, and has whatever
/// shows them look again. Each method throws a `ServerException` if the
/// server refuses.
class PlaylistEditor {
  PlaylistEditor(this._ref);

  final Ref _ref;

  ServerApi get _api => _ref.read(serverApiProvider);

  void _changed([String? playlistId]) {
    _ref.invalidate(playlistsProvider);
    if (playlistId != null) _ref.invalidate(playlistProvider(playlistId));
  }

  Future<Playlist> create(String name) async {
    final playlist = await _api.createPlaylist(name);
    _changed();
    return playlist;
  }

  /// Saves the playlist at a link to YouTube as a new one of the person's,
  /// its songs brought in each as itself.
  Future<AddedPlaylist> saveFromLink(String link) async {
    final saved = await _api.addPlaylistLink(link);
    _changed();
    return saved;
  }

  Future<void> rename(String id, String name) async {
    await _api.renamePlaylist(id, name);
    _changed(id);
  }

  Future<void> delete(String id) async {
    await _api.deletePlaylist(id);
    _changed();
  }

  /// Puts a track at the end of a playlist.
  Future<void> add(String id, String trackId) async {
    await _api.addToPlaylist(id, trackId);
    _changed(id);
  }

  /// Puts tracks at the end of a playlist, in their order. Returns whether
  /// they all reached the server: those that could not are kept to be sent
  /// when it can be reached, shown as added meanwhile.
  Future<bool> addAll(String id, List<String> trackIds) async {
    if (trackIds.isEmpty) return true;
    var sent = 0;
    List<String> Function()? placesBefore;
    if (_ref.read(onlineProvider)) {
      // The playlist before any of them is sent: as last seen, or else as
      // the server has it now.
      var before = await _savedPlaylist(id);
      try {
        before ??= PlaylistDetail.fromJson(await _api.playlistDocument(id));
        for (final trackId in trackIds) {
          placesBefore = () => _places(before, trackId);
          await _api.addToPlaylist(id, trackId);
          sent++;
        }
        return true;
      } on ServerUnreachableException {
        // The one being sent may have got there, its answer lost: it is
        // looked for in the playlist before it is sent again.
      } finally {
        if (sent > 0) _changed(id);
      }
    }
    final rest = trackIds.sublist(sent);
    final outbox = _ref.read(outboxProvider.notifier);
    final name = await _nameOf(id);
    final listed = await knownTracks(_ref, rest);
    final tried = placesBefore?.call();
    await outbox.addAll([
      for (final (index, trackId) in rest.indexed)
        PlaylistAdd(
          id: outbox.newId(),
          playlistId: id,
          playlistName: name,
          trackId: trackId,
          listed: listed[trackId],
          before: index == 0 ? tried : null,
        ),
    ]);
    return false;
  }

  Future<PlaylistDetail?> _savedPlaylist(String id) =>
      _ref.read(libraryRepositoryProvider).savedPlaylist(id);

  /// The places in [playlist] that hold [trackId].
  static List<String> _places(PlaylistDetail? playlist, String trackId) => [
    for (final entry in playlist?.entries ?? const <PlaylistEntry>[])
      if (entry.listed.track.id == trackId) entry.entryId,
  ];

  Future<String> _nameOf(String id) async {
    final playlists = _ref.read(playlistsProvider).value;
    return playlists
            ?.where((playlist) => playlist.id == id)
            .firstOrNull
            ?.name ??
        (await _savedPlaylist(id))?.playlist.name ??
        'the playlist';
  }

  /// Takes one place out of a playlist: [title] is its track's, for saying
  /// so if the server refuses. Without the server it is kept to be sent,
  /// and shown as gone meanwhile. A track added that has not been sent yet
  /// is simply not sent.
  Future<void> remove(String id, String entryId, {String title = ''}) async {
    if (isPendingEntry(entryId)) {
      if (!await _ref.read(outboxProvider.notifier).takeBack(entryId)) {
        throw const ServerException(
          'It may have reached the server already. Remove it once the '
          'server is back.',
        );
      }
      return;
    }
    if (_ref.read(onlineProvider)) {
      try {
        await _api.removeFromPlaylist(id, entryId);
        _changed(id);
        return;
      } on ServerUnreachableException {
        // Kept to be sent, as offline.
      }
    }
    await _ref
        .read(outboxProvider.notifier)
        .add(
          PlaylistRemoval(
            playlistId: id,
            playlistName: await _nameOf(id),
            entryId: entryId,
            title: title,
          ),
        );
  }

  /// Shares the playlist with someone, or stops sharing it.
  Future<void> share(String id, String accountId, ShareLevel level) async {
    switch (level) {
      case ShareLevel.none:
        await _api.unsharePlaylist(id, accountId);
      case ShareLevel.listen || ShareLevel.change:
        await _api.sharePlaylist(
          id,
          accountId,
          canEdit: level == ShareLevel.change,
        );
    }
  }

  /// Stops seeing a playlist someone shared.
  Future<void> leave(String id, String myAccountId) async {
    await _api.unsharePlaylist(id, myAccountId);
    _ref.invalidate(playlistsProvider);
  }

  /// Makes the signed-in person's own copy of a playlist.
  Future<Playlist> copy(String id, {String? name}) async {
    final copy = await _api.copyPlaylist(id, name: name);
    _changed();
    return copy;
  }

  /// Moves one entry to [position], counted from zero.
  Future<void> move(String id, String entryId, int position) async {
    try {
      await _api.moveInPlaylist(id, entryId, position);
    } finally {
      // Whether it worked or not, what is shown should be what is so.
      _changed(id);
    }
  }
}

final playlistEditorProvider = Provider<PlaylistEditor>(PlaylistEditor.new);

/// The tracks [ids] are, by ID, as far as the device knows them without
/// the server: from the queue, the favorites, the library's songs, the
/// playlists and the albums' pages, as saved. For showing tracks added to a playlist before the
/// server has them.
Future<Map<String, ListedTrack>> knownTracks(Ref ref, List<String> ids) async {
  final wanted = ids.toSet();
  final found = <String, ListedTrack>{};
  bool look(Iterable<ListedTrack> tracks) {
    for (final listed in tracks) {
      final id = listed.track.id;
      if (wanted.contains(id)) found.putIfAbsent(id, () => listed);
    }
    return found.length == wanted.length;
  }

  if (look([
    for (final item in ref.read(playbackProvider).queue) item.listed,
  ])) {
    return found;
  }
  if (look(ref.read(favoritesProvider).value ?? const [])) return found;
  final repository = ref.read(libraryRepositoryProvider);
  if (look([for (final song in await repository.savedSongs()) song.listed])) {
    return found;
  }
  for (final playlist in ref.read(playlistsProvider).value ?? const []) {
    final saved = await repository.savedPlaylist(playlist.id);
    if (look([for (final entry in saved?.entries ?? const []) entry.listed])) {
      return found;
    }
  }
  // The albums' own pages, where they were opened.
  for (final album in ref.read(albumsProvider).value ?? const <Album>[]) {
    final saved = await repository.savedAlbum(album.id);
    if (saved == null) continue;
    final on = AlbumRef(id: album.id, title: album.title);
    if (look([
      for (final entry in saved.tracks)
        ListedTrack(track: entry.track, album: on),
    ])) {
      return found;
    }
  }
  return found;
}
