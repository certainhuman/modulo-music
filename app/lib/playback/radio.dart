import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// What a radio station is built around: songs like it play on and on.
sealed class RadioSeed {
  const RadioSeed();

  /// As the server's `POST /radio` takes it.
  Json toJson();

  /// Read back from [toJson], as another device sends a station it plays.
  /// `null` for one this app does not know.
  static RadioSeed? fromJson(Json json) {
    final id = json['id'] as String?;
    return switch (json['kind']) {
      'track' when id != null => TrackSeed(id),
      'recording' when id != null => RecordingSeed(id),
      'album' when id != null => AlbumSeed(id),
      'playlist' when id != null => PlaylistSeed(id),
      'artist' when id != null || json['musicbrainz_id'] != null => ArtistSeed(
        catalogId: id,
        musicbrainzId: json['musicbrainz_id'] as String?,
      ),
      'recent' => RecentSeed([
        for (final id in json['ids'] as List<dynamic>? ?? const [])
          if (id is String) id,
      ]),
      _ => null,
    };
  }
}

/// A track in the catalog.
final class TrackSeed extends RadioSeed {
  const TrackSeed(this.trackId);

  final String trackId;

  @override
  Json toJson() => {'kind': 'track', 'id': trackId};
}

/// A song not in the catalog, as from a search, by its MusicBrainz
/// recording.
final class RecordingSeed extends RadioSeed {
  const RecordingSeed(this.musicbrainzId);

  final String musicbrainzId;

  @override
  Json toJson() => {'kind': 'recording', 'id': musicbrainzId};
}

/// An album in the catalog.
final class AlbumSeed extends RadioSeed {
  const AlbumSeed(this.albumId);

  final String albumId;

  @override
  Json toJson() => {'kind': 'album', 'id': albumId};
}

/// An artist, by their ID in the catalog or in MusicBrainz.
final class ArtistSeed extends RadioSeed {
  const ArtistSeed({this.catalogId, this.musicbrainzId})
    : assert(catalogId != null || musicbrainzId != null);

  final String? catalogId;
  final String? musicbrainzId;

  @override
  Json toJson() => {
    'kind': 'artist',
    'id': ?catalogId,
    'musicbrainz_id': ?musicbrainzId,
  };
}

/// A playlist of the person's own, or one shared with them.
final class PlaylistSeed extends RadioSeed {
  const PlaylistSeed(this.playlistId);

  final String playlistId;

  @override
  Json toJson() => {'kind': 'playlist', 'id': playlistId};
}

/// What was just played, oldest first: catalog tracks, or recordings of
/// songs not yet added. For playing on once the queue is done.
final class RecentSeed extends RadioSeed {
  const RecentSeed(this.ids);

  final List<String> ids;

  @override
  Json toJson() => {'kind': 'recent', 'ids': ids};
}

/// A station playing: what it is built around, and what to call it.
class RadioStation {
  const RadioStation({
    required this.seed,
    required this.title,
    this.autoplay = false,
  });

  final RadioSeed seed;

  /// The name of what it is built around: a song, an album, an artist.
  final String title;

  /// Started by itself when the queue ran out, rather than asked for.
  final bool autoplay;

  /// As other devices are told of it.
  Json toJson() => {
    'seed': seed.toJson(),
    'title': title,
    'autoplay': autoplay,
  };

  /// Read back from [toJson]; `null` for a station this app cannot play.
  static RadioStation? fromJson(Object? json) {
    if (json is! Json) return null;
    final seed = switch (json['seed']) {
      final Json seed => RadioSeed.fromJson(seed),
      _ => null,
    };
    if (seed == null) return null;
    return RadioStation(
      seed: seed,
      title: json['title'] as String? ?? '',
      autoplay: json['autoplay'] as bool? ?? false,
    );
  }
}

/// Whether music like what just played follows once the queue is done.
/// On unless turned off, remembered between runs.
class AutoplaySetting extends Notifier<bool> {
  static const _key = 'autoplay';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? true;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final autoplayProvider = NotifierProvider<AutoplaySetting, bool>(
  AutoplaySetting.new,
);
