import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The signed-in person's favourite tracks, newest first.
///
/// From the server when it can be reached, and otherwise from the copy saved
/// on this device.
class Favourites extends AsyncNotifier<List<ListedTrack>> {
  /// Changes sent to the server and not yet answered.
  int _pending = 0;

  @override
  Future<List<ListedTrack>> build() =>
      ref.watch(libraryRepositoryProvider).favourites();

  /// Makes [listed] a favourite if it is not one, and no longer one if it
  /// is.
  ///
  /// It shows at once, without waiting for the server. If the server then
  /// refuses, it is put back as it was and the `ServerException` is thrown.
  Future<void> toggle(ListedTrack listed) async {
    final api = ref.read(serverApiProvider);
    final id = listed.track.id;
    final before = state.value ?? const <ListedTrack>[];
    final wasFavourite = before.any((other) => other.track.id == id);
    state = AsyncData([
      if (!wasFavourite) listed,
      for (final other in before)
        if (other.track.id != id) other,
    ]);

    _pending++;
    try {
      wasFavourite ? await api.removeFavourite(id) : await api.addFavourite(id);
    } on ServerException {
      if (ref.mounted) {
        // Undo this one change, leaving any made since as they are.
        final now = state.value ?? const <ListedTrack>[];
        state = AsyncData([
          if (wasFavourite) listed,
          for (final other in now)
            if (other.track.id != id) other,
        ]);
      }
      rethrow;
    } finally {
      _pending--;
      // Once the server has heard everything, ask it for the list as it
      // has it. That is also what refreshes the copy saved for offline use.
      if (_pending == 0 && ref.mounted) ref.invalidateSelf();
    }
  }
}

final favouritesProvider = AsyncNotifierProvider<Favourites, List<ListedTrack>>(
  Favourites.new,
);

/// The IDs of the favourite tracks, for showing which tracks are.
final favouriteIdsProvider = Provider<Set<String>>(
  (ref) => {
    for (final listed in ref.watch(favouritesProvider).value ?? const [])
      listed.track.id,
  },
);

final playlistsProvider = FutureProvider<List<Playlist>>(
  (ref) => ref.watch(libraryRepositoryProvider).playlists(),
);

final playlistProvider = FutureProvider.family<PlaylistDetail, String>(
  (ref, id) => ref.watch(libraryRepositoryProvider).playlist(id),
);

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

  Future<void> remove(String id, String entryId) async {
    await _api.removeFromPlaylist(id, entryId);
    _changed(id);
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
