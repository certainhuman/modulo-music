import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/server_providers.dart';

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
}

final libraryChangesProvider =
    NotifierProvider<LibraryChanges, Map<String, bool>>(LibraryChanges.new);

/// The catalog IDs of the albums in the signed-in person's library, with
/// changes made here counted at once.
final inLibraryProvider = Provider<Set<String>>((ref) {
  final ids = {...ref.watch(libraryAlbumIdsProvider)};
  for (final MapEntry(key: id, value: inLibrary)
      in ref.watch(libraryChangesProvider).entries) {
    inLibrary ? ids.add(id) : ids.remove(id);
  }
  return ids;
});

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
