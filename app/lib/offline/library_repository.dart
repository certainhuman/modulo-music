import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// The library, from the server when it can be reached and from the copy
/// saved on this device when it cannot.
///
/// Every answer from the server is saved as it arrives, so the saved copy is
/// as fresh as the last time each thing was looked at.
class LibraryRepository {
  LibraryRepository({
    required this._api,
    required this._store,
    required this._reportOnline,
  });

  final ServerApi _api;
  final OfflineStore _store;
  final void Function(bool online) _reportOnline;

  static const _albums = 'albums';
  static String _album(String id) => 'album-$id';
  static const _favourites = 'favourites';
  static const _recommendations = 'recommendations';
  static const _capabilities = 'capabilities';
  static const _playlists = 'playlists';
  static String _playlist(String id) => 'playlist-$id';

  Future<List<Album>> albums() async =>
      ServerApi.parseAlbums(await _document(_albums, _api.albumsDocument));

  Future<AlbumDetail> album(String id) async => AlbumDetail.fromJson(
    await _document(_album(id), () => _api.albumDocument(id)),
  );

  /// The signed-in person's favourite tracks, newest first.
  Future<List<ListedTrack>> favourites() async => ServerApi.parseFavourites(
    await _document(_favourites, _api.favouritesDocument),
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

  /// The saved copy of an album, without asking the server.
  Future<AlbumDetail?> savedAlbum(String id) async {
    final document = await _store.readDocument(_album(id));
    return document == null ? null : AlbumDetail.fromJson(document);
  }

  /// Fetches a document and saves it. If the server cannot be reached, the
  /// saved copy is returned instead; only if there is none does the failure
  /// surface. Any other failure, such as being signed out, always surfaces.
  Future<Json> _document(String name, Future<Json> Function() fetch) async {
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
    return fresh;
  }
}

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(
    api: ref.watch(serverApiProvider),
    store: ref.watch(offlineStoreProvider),
    reportOnline: (online) =>
        ref.read(onlineProvider.notifier).set(online: online),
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

final albumsProvider = FutureProvider<List<Album>>(
  (ref) => ref.watch(libraryRepositoryProvider).albums(),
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
