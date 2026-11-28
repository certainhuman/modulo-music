import 'package:modulo/server/models.dart';

/// What someone may do with a collection.
enum CollectionLevel {
  /// Not see it.
  none('Not shared'),

  /// See it and play what is in it.
  listen('Listen'),

  /// Also put albums and playlists in, take them out and move them.
  change('Change');

  const CollectionLevel(this.label);

  final String label;

  /// `none` for a level this version of the app does not know.
  static CollectionLevel fromJson(Object? json) =>
      values.asNameMap()[json] ?? none;
}

/// A named group of albums and playlists that one person made, as the
/// signed-in person sees it.
class Collection {
  const Collection({
    required this.id,
    required this.name,
    this.owner = '',
    this.isOwner = true,
    this.canEdit = true,
    this.everyone = CollectionLevel.none,
    this.people = 0,
    this.albumCount = 0,
    this.playlistCount = 0,
    this.albumIds = const {},
    this.playlistIds = const {},
    this.covers = const [],
  });

  factory Collection.fromJson(Json json) => Collection(
    id: json['id'] as String,
    name: json['name'] as String,
    owner: json['owner'] as String? ?? '',
    isOwner: json['is_owner'] as bool? ?? true,
    canEdit: json['can_edit'] as bool? ?? true,
    everyone: CollectionLevel.fromJson(json['everyone']),
    people: json['people'] as int? ?? 0,
    albumCount: json['album_count'] as int? ?? 0,
    playlistCount: json['playlist_count'] as int? ?? 0,
    // A server from before it said what is in each: nothing known.
    albumIds: {
      for (final id in json['album_ids'] as List<dynamic>? ?? const [])
        id as String,
    },
    playlistIds: {
      for (final id in json['playlist_ids'] as List<dynamic>? ?? const [])
        id as String,
    },
    covers: [
      for (final cover in json['covers'] as List<dynamic>? ?? const [])
        ?PlaylistCover.fromJson(cover as Json),
    ],
  );

  final String id;
  final String name;

  /// The owner's username.
  final String owner;

  /// Whether it is the signed-in person's own.
  final bool isOwner;

  /// Whether the signed-in person may put things in, take them out and
  /// move them.
  final bool canEdit;

  /// What everyone on the server may do with it, but those given a level
  /// of their own.
  final CollectionLevel everyone;

  /// How many people have a level of their own, other than none.
  final int people;

  final int albumCount;

  /// The playlists in it the signed-in person may listen to.
  final int playlistCount;

  /// The albums in it, and the playlists the signed-in person may listen
  /// to, by ID.
  final Set<String> albumIds;
  final Set<String> playlistIds;

  /// Whether it has the album or the playlist already.
  bool holds({String? albumId, String? playlistId}) =>
      albumIds.contains(albumId) || playlistIds.contains(playlistId);

  /// The covers of its first few albums and playlists, in its order.
  final List<PlaylistCover> covers;

  /// Whether anyone but its owner may see it.
  bool get isShared => everyone != CollectionLevel.none || people > 0;
}

/// One of a collection's albums or playlists, at its place.
class CollectionItem {
  const CollectionItem({
    required this.id,
    this.album,
    this.playlist,
    this.addedAt,
  });

  factory CollectionItem.fromJson(Json json) => CollectionItem(
    id: json['id'] as String,
    addedAt: switch (json['added_at']) {
      final int seconds => DateTime.fromMillisecondsSinceEpoch(
        seconds * 1000,
        isUtc: true,
      ),
      _ => null,
    },
    album: switch (json['album']) {
      final Json album => Album.fromJson(album),
      _ => null,
    },
    playlist: switch (json['playlist']) {
      final Json playlist => Playlist.fromJson(playlist),
      _ => null,
    },
  );

  /// Identifies its place in the collection.
  final String id;
  final DateTime? addedAt;

  /// One of these two; neither for a kind of thing this version of the app
  /// does not know.
  final Album? album;
  final Playlist? playlist;

  String get title => album?.title ?? playlist?.name ?? '';
}

class CollectionDetail {
  const CollectionDetail({required this.collection, required this.items});

  factory CollectionDetail.fromJson(Json json) => CollectionDetail(
    collection: Collection.fromJson(json),
    items: [
      for (final item in json['items'] as List<dynamic>)
        if (CollectionItem.fromJson(item as Json) case final item
            when item.album != null || item.playlist != null)
          item,
    ],
  );

  final Collection collection;

  /// In its order; only what this version of the app knows.
  final List<CollectionItem> items;
}

/// Who may do what with one of the signed-in person's collections.
class CollectionShares {
  const CollectionShares({required this.everyone, required this.people});

  factory CollectionShares.fromJson(Json json) => CollectionShares(
    everyone: CollectionLevel.fromJson(json['everyone']),
    people: {
      for (final person in json['people'] as List<dynamic>)
        (person as Json)['account_id'] as String: CollectionLevel.fromJson(
          person['level'],
        ),
    },
  );

  final CollectionLevel everyone;

  /// Those with a level of their own, by account.
  final Map<String, CollectionLevel> people;
}
