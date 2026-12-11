import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/library/playlist_sharing.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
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

final playlistsProvider = FutureProvider<List<Playlist>>(
  (ref) => ref.watch(libraryRepositoryProvider).playlists(shownBy: ref),
);

final playlistProvider = FutureProvider.family<PlaylistDetail, String>((
  ref,
  id,
) async {
  final playlist = await ref
      .watch(libraryRepositoryProvider)
      .playlist(id, shownBy: ref);
  // A kept playlist's download follows it as it now stands.
  unawaited(ref.read(downloadsProvider.notifier).followPlaylist(playlist));
  return playlist;
});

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

  /// Puts tracks at the end of a playlist, in their order.
  Future<void> addAll(String id, List<String> trackIds) async {
    try {
      for (final trackId in trackIds) {
        await _api.addToPlaylist(id, trackId);
      }
    } finally {
      _changed(id);
    }
  }

  Future<void> remove(String id, String entryId) async {
    await _api.removeFromPlaylist(id, entryId);
    _changed(id);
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
