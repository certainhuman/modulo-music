import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// What a picture is of, and so where the server keeps it.
@immutable
sealed class ArtSource {
  const ArtSource();

  /// A catalog album's cover.
  const factory ArtSource.album(String id) = AlbumArt;

  /// The cover of an album known by its MusicBrainz release group, in the
  /// catalog or not.
  const factory ArtSource.releaseGroup(String musicbrainzId) = ReleaseGroupArt;

  /// A photo of an artist known by their MusicBrainz ID.
  const factory ArtSource.artist(String musicbrainzId) = ArtistArt;

  /// What the picture is kept under on the device, [size] wide.
  String key(int size);

  Uri url(ServerApi server, int size);
}

final class AlbumArt extends ArtSource {
  const AlbumArt(this.id);

  final String id;

  @override
  String key(int size) => 'album-$id-$size';

  @override
  Uri url(ServerApi server, int size) => server.albumArtUrl(id, size);

  @override
  bool operator ==(Object other) => other is AlbumArt && other.id == id;

  @override
  int get hashCode => Object.hash(AlbumArt, id);
}

final class ReleaseGroupArt extends ArtSource {
  const ReleaseGroupArt(this.musicbrainzId);

  final String musicbrainzId;

  @override
  String key(int size) => 'release-group-$musicbrainzId-$size';

  @override
  Uri url(ServerApi server, int size) =>
      server.releaseGroupArtUrl(musicbrainzId, size);

  @override
  bool operator ==(Object other) =>
      other is ReleaseGroupArt && other.musicbrainzId == musicbrainzId;

  @override
  int get hashCode => Object.hash(ReleaseGroupArt, musicbrainzId);
}

final class ArtistArt extends ArtSource {
  const ArtistArt(this.musicbrainzId);

  final String musicbrainzId;

  @override
  String key(int size) => 'artist-$musicbrainzId-$size';

  @override
  Uri url(ServerApi server, int size) =>
      server.artistArtUrl(musicbrainzId, size);

  @override
  bool operator ==(Object other) =>
      other is ArtistArt && other.musicbrainzId == musicbrainzId;

  @override
  int get hashCode => Object.hash(ArtistArt, musicbrainzId);
}

/// The widths pictures come in: the smallest at least [pixels] wide.
int artSizeFor(double pixels) => switch (pixels) {
  <= 250 => 250,
  <= 500 => 500,
  _ => 1200,
};

/// Pictures, from memory, the device or the server, in that order. What
/// comes from the server is kept on the device, so it shows offline too.
class ArtCache {
  ArtCache(this._ref);

  final Ref _ref;

  /// Pictures in memory, most recently used last. `null` for one the server
  /// said it has none of, until the app is next started.
  final _memory = <String, Uint8List?>{};
  final _loading = <String, Future<Uint8List?>>{};
  int _keptSinceTrim = 0;

  /// Whom to credit for pictures whose licences ask for it, by key; read
  /// from the device the first time one is wanted.
  Map<String, String>? _credits;

  static const _inMemory = 300;
  static const _creditsDocument = 'art-credits';

  /// How much the device keeps of pictures not saved for offline play.
  static const onDevice = 300 * 1024 * 1024;

  /// What is in memory for [source] at [size]: the picture, `null` for
  /// none, or not known (the [Object] case is absent).
  ({Uint8List? bytes})? peek(ArtSource source, int size) {
    final key = source.key(size);
    if (!_memory.containsKey(key)) return null;
    final bytes = _memory.remove(key);
    _memory[key] = bytes;
    return (bytes: bytes);
  }

  /// The picture of [source], [size] wide, or `null` if there is none or
  /// it cannot be had now.
  Future<Uint8List?> load(ArtSource source, int size) {
    final known = peek(source, size);
    if (known != null) return SynchronousFuture(known.bytes);
    final key = source.key(size);
    return _loading[key] ??= _fetch(source, size, key).whenComplete(() {
      // Not `=>`: the removed future would be waited for, and it is this one.
      _loading.remove(key);
    });
  }

  Future<Uint8List?> _fetch(ArtSource source, int size, String key) async {
    final store = _ref.read(offlineStoreProvider);
    final stored = await store.readArt(key);
    if (stored != null) {
      _remember(key, stored);
      return stored;
    }
    // Without the server there is nothing more to be had for now, but
    // there may be once it is back, so that is not remembered.
    if (!_ref.read(onlineProvider)) return null;
    final server = _ref.read(serverApiProvider);
    final Picture? picture;
    try {
      picture = await server.picture(source.url(server, size));
    } on ServerException catch (error) {
      developer.log(
        'Could not get a picture',
        name: 'modulo.art',
        error: error,
      );
      return null;
    }
    final bytes = picture?.bytes;
    _remember(key, bytes);
    if (picture?.credit case final credit?) {
      final credits = await _readCredits();
      if (credits[key] != credit) {
        credits[key] = credit;
        await store.writeDocument(_creditsDocument, {...credits});
      }
    }
    if (bytes != null) {
      await store.writeArt(key, bytes);
      if (++_keptSinceTrim >= 50) {
        _keptSinceTrim = 0;
        unawaited(store.trimArt(onDevice));
      }
    }
    return bytes;
  }

  /// Where the picture of [source] at [size] is kept on the device, once
  /// it has been loaded, or `null` if there is none.
  Future<Uri?> fileOf(ArtSource source, int size) async {
    if (await load(source, size) == null) return null;
    return _ref.read(offlineStoreProvider).artFile(source.key(size));
  }

  /// Whom to credit for the picture of [source] at [size], once it has
  /// been loaded, if its licence asks for that.
  Future<String?> credit(ArtSource source, int size) async {
    await load(source, size);
    return (await _readCredits())[source.key(size)];
  }

  Future<Map<String, String>> _readCredits() async {
    if (_credits case final credits?) return credits;
    final stored = await _ref
        .read(offlineStoreProvider)
        .readDocument(_creditsDocument);
    return _credits ??= {
      for (final MapEntry(:key, :value) in (stored ?? const {}).entries)
        if (value is String) key: value,
    };
  }

  void _remember(String key, Uint8List? bytes) {
    _memory.remove(key);
    _memory[key] = bytes;
    while (_memory.length > _inMemory) {
      _memory.remove(_memory.keys.first);
    }
  }

  /// Keeps the picture of [source] on the device for good, as for an album
  /// saved for offline play.
  Future<void> keep(ArtSource source, int size) async {
    final bytes = await load(source, size);
    if (bytes != null) {
      await _ref
          .read(offlineStoreProvider)
          .writeArt(source.key(size), bytes, kept: true);
    }
  }
}

final artCacheProvider = Provider<ArtCache>(ArtCache.new);

/// Whom to credit for a picture, by what it is of and how wide, once it has
/// been loaded; `null` for none needed.
final artCreditProvider = FutureProvider.family<String?, (ArtSource, int)>(
  (ref, picture) => ref.read(artCacheProvider).credit(picture.$1, picture.$2),
);
