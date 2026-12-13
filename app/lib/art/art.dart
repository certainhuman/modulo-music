import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/logging/log.dart';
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

  /// A photo of an artist known by their MusicBrainz ID, or by their ID in
  /// the catalog for one MusicBrainz does not know: from Wikimedia Commons,
  /// or the picture on their page on YouTube Music.
  const factory ArtSource.artist(String musicbrainzId) = ArtistArt;

  /// A picture on one of the music sites links lead to, by its address, as
  /// a YouTube Music song in search results has.
  const factory ArtSource.remote(String address) = RemoteArt;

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

/// Every width [artSizeFor] gives, smallest first.
const artSizes = [250, 500, 1200];

/// How many bytes of pictures not saved for offline play the device keeps:
/// 300 MB, and less in a web browser, which holds them in memory (see
/// `startup_web.dart`).
final artOnDeviceProvider = Provider<int>((ref) => 300 * 1024 * 1024);

/// Pictures, from memory, the device or the server, in that order. What
/// comes from the server is kept on the device, so it shows offline too.
///
/// What it holds in memory is let go whenever the sign-in changes: signing
/// out removes what was kept on the device, which would otherwise be
/// written back from here.
class ArtCache {
  ArtCache(this._ref) {
    _ref.listen(
      sessionProvider.select((session) => session.value?.identity),
      (_, _) => _reset(),
    );
  }

  final Ref _ref;

  /// Bumped when the sign-in changes. What was being fetched before then is
  /// neither remembered nor kept.
  int _era = 0;

  /// Pictures in memory, most recently used last. `null` for one the server
  /// said it has none of, until the app is next started.
  final _memory = <String, Uint8List?>{};
  final _loading = <String, Future<Uint8List?>>{};

  /// For each picture being loaded, a copy of it at another size on the
  /// device, if there is one and that size is not: see [standIn].
  final _standIns = <String, Future<Uint8List?>>{};
  int _keptSinceTrim = 0;

  /// Whom to credit for pictures whose licenses ask for it, by key; read
  /// from the device the first time one is wanted.
  Map<String, String>? _credits;

  static const _inMemory = 300;
  static const _creditsDocument = 'art-credits';

  void _reset() {
    _era++;
    _memory.clear();
    _credits = null;
    _forgotten.clear();
    _keptSinceTrim = 0;
  }

  /// What is in memory for [source] at [size]: the picture, `null` for
  /// none, or not known (the [Object] case is absent).
  ({Uint8List? bytes})? peek(ArtSource source, int size) {
    final key = source.key(size);
    if (!_memory.containsKey(key)) return null;
    final bytes = _memory.remove(key);
    _memory[key] = bytes;
    return (bytes: bytes);
  }

  /// The picture of [source] in memory at another size than [size], to
  /// stand in for it, or `null` if there is none.
  Uint8List? peekOtherSize(ArtSource source, int size) {
    for (final other in _otherSizes(source, size)) {
      if (peek(source, other)?.bytes case final bytes?) return bytes;
    }
    return null;
  }

  /// While the picture of [source] at [size] is asked of the server, a copy
  /// of it at another size, from memory or the device, to show until it
  /// comes. `null`, or a future of `null`, when there is none, or none is
  /// needed: it was not being loaded, or that size was on the device.
  Future<Uint8List?>? standIn(ArtSource source, int size) =>
      _standIns[source.key(size)];

  /// The picture of [source], [size] wide, or `null` if there is none or
  /// it cannot be had now. Without the server, a copy of it at another
  /// size on the device is given instead, as a saved album keeps its cover
  /// at one size only.
  Future<Uint8List?> load(ArtSource source, int size) {
    final known = peek(source, size);
    if (known != null) return SynchronousFuture(known.bytes);
    final key = source.key(size);
    return _loading[key] ??= _fetch(source, size, key).whenComplete(() {
      // Not `=>`: the removed future would be waited for, and it is this one.
      _loading.remove(key);
    });
  }

  /// What of each picture forgotten lately has been had afresh since, by
  /// the start its keys share. The rest are not read from the device.
  final _forgotten = <String, Set<String>>{};

  /// Forgets the pictures of [source] at every size, in memory and on the
  /// device, so that each is asked of the server again, as after an album
  /// was refreshed. Pictures of it on screen load again.
  void forget(ArtSource source) {
    final small = source.key(0);
    // Keys end in the size, except where every size is the same picture.
    final start = small == source.key(1)
        ? small
        : small.substring(0, small.length - 1);
    _memory.removeWhere((key, _) => key.startsWith(start));
    _loading.removeWhere((key, _) => key.startsWith(start));
    _forgotten[start] = {};
    _ref.read(artVersionsProvider.notifier).bump(source);
  }

  /// The other sizes of [source] that can stand in for it at [size], best
  /// first: the nearest larger, then the largest smaller.
  static Iterable<int> _otherSizes(ArtSource source, int size) => [
    ...artSizes.where((other) => other > size),
    ...artSizes.reversed.where((other) => other < size),
  ].where((other) => source.key(other) != source.key(size));

  /// Whether what is on the device under [key] was kept before its picture
  /// was last forgotten, and not had afresh since.
  bool _outOfDate(String key) {
    final forgotten = _forgotten.keys.where(key.startsWith).firstOrNull;
    return forgotten != null && !_forgotten[forgotten]!.contains(key);
  }

  /// The picture of [source] at another size than [size], from memory or
  /// the device, or `null` if there is none.
  Future<Uint8List?> _otherSize(ArtSource source, int size) async {
    final era = _era;
    final store = _ref.read(offlineStoreProvider);
    for (final other in _otherSizes(source, size)) {
      final key = source.key(other);
      if (_memory[key] case final bytes?) return bytes;
      if (_outOfDate(key)) continue;
      final stored = await store.readArt(key);
      if (stored == null) continue;
      // Remembered at its own size, which it is.
      if (era == _era) _remember(key, stored);
      return stored;
    }
    return null;
  }

  Future<Uint8List?> _fetch(ArtSource source, int size, String key) async {
    final standIn = Completer<Uint8List?>();
    _standIns[key] = standIn.future;
    try {
      return await _fetchOrStandIn(source, size, key, standIn);
    } finally {
      if (!standIn.isCompleted) standIn.complete(null);
      _standIns.remove(key);
    }
  }

  Future<Uint8List?> _fetchOrStandIn(
    ArtSource source,
    int size,
    String key,
    Completer<Uint8List?> standIn,
  ) async {
    final era = _era;
    final store = _ref.read(offlineStoreProvider);
    final forgotten = _forgotten.keys.where(key.startsWith).firstOrNull;
    final stored = _outOfDate(key) ? null : await store.readArt(key);
    if (stored != null) {
      if (era == _era) _remember(key, stored);
      return stored;
    }
    // Without the server there is nothing more to be had for now than
    // another size, but there may be once it is back, so that is not
    // remembered for this one.
    if (!_ref.read(onlineProvider)) return _otherSize(source, size);
    standIn.complete(_otherSize(source, size));
    final server = _ref.read(serverApiProvider);
    final Picture? picture;
    try {
      picture = await server.picture(source.url(server, size));
    } on ServerException catch (error) {
      log('Could not get a picture', name: 'modulo.art', error: error);
      return standIn.future;
    }
    final bytes = picture?.bytes;
    // Signed out or in as someone else meanwhile: what was kept for them
    // is not added to.
    if (era != _era) return bytes;
    if (forgotten != null) _forgotten[forgotten]?.add(key);
    _remember(key, bytes);
    if (picture?.credit case final credit?) {
      final credits = await _readCredits();
      if (era != _era) return bytes;
      if (credits[key] != credit) {
        credits[key] = credit;
        await store.writeDocument(_creditsDocument, {...credits});
      }
    }
    if (bytes != null) {
      await store.writeArt(key, bytes);
      if (++_keptSinceTrim >= 50) {
        _keptSinceTrim = 0;
        unawaited(store.trimArt(_ref.read(artOnDeviceProvider)));
      }
    }
    return bytes;
  }

  /// Where the picture of [source] at [size] is kept on the device, once
  /// it has been loaded, or `null` if there is none.
  Future<Uri?> fileOf(ArtSource source, int size) async {
    if (await load(source, size) == null) return null;
    final store = _ref.read(offlineStoreProvider);
    // Or at another size, which is all there is without the server.
    for (final other in [size, ..._otherSizes(source, size)]) {
      final key = source.key(other);
      if (other != size && _outOfDate(key)) continue;
      if (await store.artFile(key) case final file?) return file;
    }
    return null;
  }

  /// Whom to credit for the picture of [source] at [size], once it has
  /// been loaded, if its license asks for that.
  Future<String?> credit(ArtSource source, int size) async {
    await load(source, size);
    return (await _readCredits())[source.key(size)];
  }

  Future<Map<String, String>> _readCredits() async {
    if (_credits case final credits?) return credits;
    final era = _era;
    final stored = await _ref
        .read(offlineStoreProvider)
        .readDocument(_creditsDocument);
    final read = {
      for (final MapEntry(:key, :value) in (stored ?? const {}).entries)
        if (value is String) key: value,
    };
    // Read before the sign-in changed: of no use after.
    if (era != _era) return read;
    return _credits ??= read;
  }

  void _remember(String key, Uint8List? bytes) {
    _memory.remove(key);
    _memory[key] = bytes;
    while (_memory.length > _inMemory) {
      _memory.remove(_memory.keys.first);
    }
  }

  /// Keeps the picture of [source] on the device for good, as for an album
  /// saved for offline play. Says whether that is done with: it is kept, or
  /// the server said there is no such picture.
  Future<bool> keep(ArtSource source, int size) async {
    final bytes = await load(source, size);
    final known = peek(source, size);
    // Only at its own size: another standing in for it is not kept as it.
    if (bytes != null && identical(known?.bytes, bytes)) {
      await _ref
          .read(offlineStoreProvider)
          .writeArt(source.key(size), bytes, kept: true);
      return true;
    }
    return known != null && known.bytes == null;
  }
}

final artCacheProvider = Provider<ArtCache>(ArtCache.new);

/// How often each picture has been forgotten, for those on screen to load
/// again when it is: see [ArtCache.forget].
class ArtVersions extends Notifier<Map<ArtSource, int>> {
  @override
  Map<ArtSource, int> build() => const {};

  void bump(ArtSource source) =>
      state = {...state, source: (state[source] ?? 0) + 1};
}

final artVersionsProvider = NotifierProvider<ArtVersions, Map<ArtSource, int>>(
  ArtVersions.new,
);

/// Whom to credit for a picture, by what it is of and how wide, once it has
/// been loaded; `null` for none needed.
final artCreditProvider = FutureProvider.family<String?, (ArtSource, int)>(
  (ref, picture) => ref.read(artCacheProvider).credit(picture.$1, picture.$2),
);

final class RemoteArt extends ArtSource {
  const RemoteArt(this.address);

  final String address;

  // Sized by the site, the same picture at every size.
  @override
  String key(int size) => 'remote-${address.hashCode}';

  @override
  Uri url(ServerApi server, int size) => server.remoteArtUrl(address);

  @override
  bool operator ==(Object other) =>
      other is RemoteArt && other.address == address;

  @override
  int get hashCode => Object.hash(RemoteArt, address);
}
