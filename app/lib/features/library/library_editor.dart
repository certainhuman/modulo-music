import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/precise_clock.dart';

/// Changes to the library made on this device lately, by catalog album ID:
/// whether each is in it now. They count at once, before the library is
/// next fetched, and agree with it after.
class LibraryChanges extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() {
    // They belong to whoever made them.
    ref.watch(serverApiProvider);
    return const {};
  }

  void mark(String albumId, {required bool inLibrary}) =>
      state = {...state, albumId: inLibrary};

  /// Lets go of [marks], as the library fetched since has them: what was
  /// changed elsewhere after counts then. Those marked again since stay.
  void forget(Map<String, bool> marks) => state = {
    for (final MapEntry(key: id, value: inLibrary) in state.entries)
      if (marks[id] != inLibrary) id: inLibrary,
  };
}

final libraryChangesProvider =
    NotifierProvider<LibraryChanges, Map<String, bool>>(LibraryChanges.new);

/// The catalog IDs of the albums in the signed-in person's library, with
/// changes made here counted at once: those sent, and then those waiting
/// to be.
final inLibraryProvider = Provider<Set<String>>((ref) {
  final ids = {...ref.watch(libraryAlbumIdsProvider)};
  for (final MapEntry(key: id, value: inLibrary)
      in ref.watch(libraryChangesProvider).entries) {
    inLibrary ? ids.add(id) : ids.remove(id);
  }
  for (final MapEntry(key: id, value: inLibrary)
      in ref.watch(_waitingLibraryChangesProvider).entries) {
    inLibrary ? ids.add(id) : ids.remove(id);
  }
  return ids;
});

/// The changes to the library waiting to be sent, by album: whether each
/// is to be in it.
final _waitingLibraryChangesProvider = Provider<Map<String, bool>>((ref) {
  ref.watch(
    outboxProvider.select(
      (waiting) => editsKey(waiting.value, (edit) => edit is LibraryChange),
    ),
  );
  return waitingLibraryChanges(ref.read(outboxProvider).value);
});

/// The changes to the library in [waiting], by album: whether each is to
/// be in it.
Map<String, bool> waitingLibraryChanges(List<Pending>? waiting) => {
  for (final pending in waiting ?? const <Pending>[])
    if (pending is LibraryChange) pending.albumId: pending.inLibrary,
};

/// Whether the album [albumId] was put into the library or taken out of it
/// where the server could not be told, which waits to be sent.
final libraryChangeWaitsProvider = Provider.family<bool, String>(
  (ref, albumId) =>
      ref.watch(_waitingLibraryChangesProvider).containsKey(albumId),
);

/// Adds albums to the library and takes them out, and follows artists.
/// Each throws a `ServerException` if the server refuses or cannot be
/// reached.
class LibraryEditor {
  LibraryEditor(this._ref);

  final Ref _ref;

  void _refresh() => _ref
    ..invalidate(albumsProvider)
    ..invalidate(songsProvider)
    ..invalidate(songPagesProvider)
    ..invalidate(libraryArtistsProvider);

  /// Puts an album the catalog has into the library.
  Future<void> save(String albumId) async {
    await _ref.read(serverApiProvider).saveAlbum(albumId);
    added(albumId);
  }

  /// Says that an album is in the library now, as adding it from
  /// MusicBrainz puts it.
  void added(String albumId) {
    _ref.read(libraryChangesProvider.notifier).mark(albumId, inLibrary: true);
    _refresh();
  }

  /// Puts [album] into the library. Without the server, it is kept to be
  /// sent when the server can be reached, and counts as in it meanwhile.
  /// Returns whether the server has it.
  Future<bool> saveAlbum(Album album) async {
    if (_ref.read(onlineProvider)) {
      try {
        await save(album.id);
        await _ref.read(outboxProvider.notifier).forgetLibraryChange(album.id);
        return true;
      } on ServerUnreachableException {
        // Kept to be sent, as offline. Saving it twice is as once.
      }
    }
    await _wait(album, inLibrary: true);
    return false;
  }

  /// Takes [album] out of the library, and its download off this device.
  /// Without the server, it is kept to be sent when the server can be
  /// reached, and counts as out meanwhile; its download stays until then.
  /// Returns whether a download was taken off.
  Future<bool> removeAlbum(Album album) async {
    if (_ref.read(onlineProvider)) {
      try {
        final downloaded = await remove(album.id);
        await _ref.read(outboxProvider.notifier).forgetLibraryChange(album.id);
        return downloaded;
      } on ServerUnreachableException {
        // Kept to be sent, as offline.
      }
    }
    await _wait(album, inLibrary: false);
    return false;
  }

  Future<void> _wait(Album album, {required bool inLibrary}) => _ref
      .read(outboxProvider.notifier)
      .add(
        LibraryChange(
          album: album,
          inLibrary: inLibrary,
          at: _ref.read(clockProvider)(),
        ),
      );

  /// Takes an album out of the library, and its download off this device.
  /// Returns whether there was a download to take off.
  Future<bool> remove(String albumId) async {
    await _ref.read(serverApiProvider).removeAlbum(albumId);
    _ref.read(libraryChangesProvider.notifier).mark(albumId, inLibrary: false);
    final downloads = _ref.read(downloadsProvider.notifier);
    final downloaded = _ref.read(downloadsProvider).album(albumId).isWanted;
    if (downloaded) await downloads.removeAlbum(albumId);
    _refresh();
    return downloaded;
  }

  /// Follows an artist, by their catalog ID or else their MusicBrainz ID.
  Future<void> follow({String? catalogId, String? musicbrainzId}) async {
    final api = _ref.read(serverApiProvider);
    if (catalogId != null) {
      await api.follow(catalogId);
    } else {
      await api.followMusicBrainz(musicbrainzId!);
    }
    _followingChanged(musicbrainzId);
  }

  Future<void> unfollow(String catalogId, {String? musicbrainzId}) async {
    await _ref.read(serverApiProvider).unfollow(catalogId);
    _followingChanged(musicbrainzId);
  }

  void _followingChanged(String? musicbrainzId) {
    _ref.invalidate(libraryArtistsProvider);
    if (musicbrainzId != null) {
      _ref.invalidate(artistPageProvider(musicbrainzId));
    }
  }
}

final libraryEditorProvider = Provider<LibraryEditor>(LibraryEditor.new);
