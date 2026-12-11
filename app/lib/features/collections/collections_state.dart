import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/played_from.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/collection_page.dart';

/// The collections the signed-in person may see: their own by name, then
/// those shared with them.
final collectionsProvider = FutureProvider<List<Collection>>(
  (ref) => ref.watch(libraryRepositoryProvider).collections(shownBy: ref),
);

/// One collection with what is in it.
final collectionProvider = FutureProvider.family<CollectionDetail, String>((
  ref,
  id,
) async {
  final collection = await ref
      .watch(libraryRepositoryProvider)
      .collection(id, shownBy: ref);
  // A kept collection's download follows it as it now stands.
  unawaited(ref.read(downloadsProvider.notifier).followCollection(collection));
  return collection;
});

extension CollectionArtOf on Collection {
  /// What it is pictured by: its first albums' and playlists' covers.
  StackedArt get art => StackedArt([
    for (final cover in covers)
      if (cover.albumId case final id?)
        ArtSource.album(id)
      else if (cover.releaseGroupId case final id?)
        ArtSource.releaseGroup(id),
  ]);

  /// What it holds, in a few words: "3 albums, 2 playlists".
  String get contents => describeContents(albumCount, playlistCount);

  /// Under its name where it is listed: whose it is, or what it holds.
  String get detail => isOwner ? contents : 'From $owner';
}

extension CollectionDetailArt on CollectionDetail {
  /// Its picture as what is in it now stands, dragged or not.
  StackedArt artOf(List<CollectionItem> items) {
    final sources = <ArtSource>[];
    for (final item in items) {
      final source = switch (item) {
        CollectionItem(:final album?) => ArtSource.album(album.id),
        CollectionItem(:final playlist?) => playlist.art.sources.firstOrNull,
        _ => null,
      };
      if (source == null || sources.contains(source)) continue;
      sources.add(source);
      if (sources.length == StackedArt.most) break;
    }
    return StackedArt(sources);
  }
}

/// "3 albums, 2 playlists", or "Empty".
String describeContents(int albums, int playlists) {
  final parts = [
    if (albums > 0) '$albums album${albums == 1 ? '' : 's'}',
    if (playlists > 0) '$playlists playlist${playlists == 1 ? '' : 's'}',
  ];
  return parts.isEmpty ? 'Empty' : parts.join(', ');
}

/// Changes collections on the server, and has whatever shows them look
/// again. Each method throws a `ServerException` if the server refuses.
class CollectionEditor {
  CollectionEditor(this._ref);

  final Ref _ref;

  ServerApi get _api => _ref.read(serverApiProvider);

  void _changed([String? id]) {
    _ref.invalidate(collectionsProvider);
    if (id != null) _ref.invalidate(collectionProvider(id));
  }

  Future<Collection> create(String name) async {
    final collection = await _api.createCollection(name);
    _changed();
    return collection;
  }

  Future<void> rename(String id, String name) async {
    await _api.changeCollection(id, name: name);
    _changed(id);
  }

  Future<void> delete(String id) async {
    await _api.deleteCollection(id);
    _changed();
  }

  /// Puts an album or a playlist at the end of a collection.
  Future<void> add(String id, {String? albumId, String? playlistId}) async {
    try {
      await _api.addToCollection(id, albumId: albumId, playlistId: playlistId);
    } finally {
      _changed(id);
    }
  }

  Future<void> remove(String id, String itemId) async {
    try {
      await _api.removeFromCollection(id, itemId);
    } finally {
      _changed(id);
    }
  }

  /// Moves one item to [index], counted from zero.
  Future<void> move(String id, String itemId, int index) async {
    try {
      await _api.moveInCollection(id, itemId, index);
    } finally {
      // Whether it worked or not, what is shown should be what is so.
      _changed(id);
    }
  }

  Future<void> shareWithEveryone(String id, CollectionLevel level) async {
    await _api.changeCollection(id, everyone: level);
    _changed(id);
  }

  /// Gives someone a level of their own, or, with `null`, leaves them
  /// everyone's.
  Future<void> share(
    String id,
    String accountId,
    CollectionLevel? level,
  ) async {
    if (level == null) {
      await _api.unshareCollection(id, accountId);
    } else {
      await _api.shareCollection(id, accountId, level);
    }
    _changed(id);
  }

  /// Stops seeing a collection someone shared.
  Future<void> leave(String id, String myAccountId) async {
    await _api.shareCollection(id, myAccountId, CollectionLevel.none);
    _changed();
  }
}

final collectionEditorProvider = Provider<CollectionEditor>(
  CollectionEditor.new,
);

/// Everything in a collection, in its order, as the queue holds it: each
/// album's songs, then each playlist's.
Future<List<QueueItem>> collectionSongs(
  ProviderContainer container,
  String id,
) async {
  final detail = await container.read(collectionProvider(id).future);
  final playedFrom = playedFromTag(CollectionPlace(id));
  final parts = await Future.wait([
    for (final item in detail.items)
      switch (item) {
        CollectionItem(:final album?) =>
          container
              .read(albumProvider(album.id).future)
              .then(
                (album) => [
                  for (final entry in album.tracks)
                    QueueItem(
                      track: entry.track,
                      albumTitle: album.album.title,
                      albumId: album.album.id,
                      playedFrom: playedFrom,
                    ),
                ],
              ),
        CollectionItem(:final playlist?) =>
          container
              .read(playlistProvider(playlist.id).future)
              .then(
                (playlist) => [
                  for (final entry in playlist.entries)
                    QueueItem.listed(entry.listed, playedFrom: playedFrom),
                ],
              ),
        _ => Future.value(const <QueueItem>[]),
      },
  ]);
  return [for (final part in parts) ...part];
}

/// Plays all of a collection from the first of its songs that can be
/// played, or [shuffle]d. [name] is what it is called, to say if none of
/// it can be.
Future<void> playCollection(
  Acting acting,
  String id, {
  required String name,
  bool shuffle = false,
}) async {
  final (:container, :messenger) = acting;
  final List<QueueItem> songs;
  try {
    songs = await collectionSongs(container, id);
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
    return;
  }
  final player = container.read(playbackProvider.notifier);
  final played = shuffle
      ? await player.playShuffled(songs)
      : await player.playFromStart(songs);
  if (!played) {
    messenger.showSnackBar(
      SnackBar(content: Text('Nothing in "$name" can be played now.')),
    );
  }
}

/// Does [change] to a collection on the server, saying why if it cannot be
/// done.
Future<void> attemptCollectionChange(
  ScaffoldMessengerState messenger,
  Future<void> Function() change,
) async {
  try {
    await change();
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
}
