import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart' show Json;

/// What the app keeps on the device so that it works without the server:
/// copies of what the server said about the library, and audio.
///
/// Audio arrives in parts. A download writes into a part file for the track
/// and the rendition it is fetching, possibly over several attempts, and the
/// part only becomes the track's saved audio once it is complete. Until
/// then, whatever was saved for the track before stays as it was.
abstract interface class OfflineStore {
  Future<void> writeDocument(String name, Json document);

  /// The saved document, or `null` if there is none or it cannot be read.
  Future<Json?> readDocument(String name);

  /// Forgets a saved document. Nothing happens if there is none.
  Future<void> removeDocument(String name);

  /// Every saved document's name, and when it was last written.
  Future<Map<String, DateTime>> documentDates();

  /// Saves a track's audio in one go and returns where it can be played
  /// from. [extension] says what kind of file it is, e.g. `flac`. If
  /// [bytes] ends in an error nothing is kept, and the error is passed on.
  Future<Uri> saveAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  });

  /// How many bytes of [renditionId]'s audio for [trackId] have been
  /// written so far: 0 if none.
  Future<int> partSize(String trackId, String renditionId);

  /// Writes [bytes] into the part file for [trackId]'s [renditionId], after
  /// what is there if [append], and otherwise from the start. Parts of the
  /// track's other renditions are thrown away. If [bytes] ends in an error,
  /// what arrived before it is kept, to be continued later.
  Future<void> writePart(
    String trackId,
    String renditionId,
    Stream<List<int>> bytes, {
    required bool append,
  });

  /// Makes the finished part the track's saved audio, in place of anything
  /// saved for it before, and returns where it can be played from.
  Future<Uri> completePart(
    String trackId,
    String renditionId, {
    required String extension,
  });

  /// Makes a finished file downloaded elsewhere the track's saved audio,
  /// moving it in.
  Future<Uri> adoptAudio(
    String trackId,
    String path, {
    required String extension,
  });

  /// Every track with saved audio, and where it can be played from. Parts
  /// do not count.
  Future<Map<String, Uri>> savedTracks();

  /// Removes a track's saved audio and any parts of it.
  Future<void> removeTrack(String trackId);

  /// How many bytes the saved audio and its parts take up.
  Future<int> audioSize();

  /// Keeps [trackId]'s audio apart from what is saved for good: a song kept
  /// to play next, or played lately, which goes again when room is wanted
  /// (see `SongCache`). It is none of [savedTracks] and not counted in
  /// [audioSize]. Returns where it can be played from. If [bytes] ends in
  /// an error nothing is kept, and the error is passed on.
  Future<Uri> cacheAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  });

  /// Every track with audio kept by [cacheAudio]: where it plays from, and
  /// how many bytes it takes up.
  Future<Map<String, ({Uri location, int size})>> cachedAudio();

  /// Removes the audio [cacheAudio] kept of [trackId], if any.
  Future<void> removeCachedAudio(String trackId);

  /// Removes everything: documents, audio and pictures alike.
  Future<void> clear();

  /// Removes every document but those [keepDocument] accepts, every
  /// picture but kept ones, and the audio kept by [cacheAudio]. Saved audio
  /// and its parts stay.
  Future<void> removeAllBut(bool Function(String name) keepDocument);

  /// A picture kept under [key], or `null`.
  Future<Uint8List?> readArt(String key);

  /// Keeps a picture under [key]. A [kept] one is never trimmed away: the
  /// cover of an album saved on the device, say.
  Future<void> writeArt(String key, Uint8List bytes, {bool kept = false});

  /// Where the picture kept under [key] is, for the operating system to
  /// show it, or `null` if there is none.
  Future<Uri?> artFile(String key);

  /// Removes the picture under [key], kept for good or not.
  Future<void> removeArt(String key);

  /// Removes the pictures read least lately, other than kept ones, until
  /// the rest take up no more than [maxBytes].
  Future<void> trimArt(int maxBytes);
}

/// Keeps everything in memory, for as long as the app runs. Used in tests
/// that must not touch the disk, and in a web browser, which has no folder
/// to keep files in.
class MemoryOfflineStore implements OfflineStore {
  MemoryOfflineStore({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  final documents = <String, Json>{};

  /// When each document was last written.
  final written = <String, DateTime>{};

  /// Saved audio by track ID.
  final audio = <String, List<int>>{};

  /// Parts by track ID, then rendition ID.
  final parts = <String, Map<String, List<int>>>{};

  /// Files "downloaded elsewhere", by path, for [adoptAudio].
  final elsewhere = <String, List<int>>{};

  /// Pictures by key, read least lately first, and which of them are kept
  /// for good.
  final art = <String, Uint8List>{};
  final keptArt = <String>{};
  final _locations = <String, Uri>{};

  /// Audio kept by [cacheAudio], by track ID, and where each plays from.
  final cached = <String, List<int>>{};
  final _cachedLocations = <String, Uri>{};

  @override
  Future<void> writeDocument(String name, Json document) async {
    // Through JSON and back, as a file would be, so nothing is shared.
    documents[name] = jsonDecode(jsonEncode(document)) as Json;
    written[name] = _now();
  }

  @override
  Future<Json?> readDocument(String name) async => documents[name];

  @override
  Future<void> removeDocument(String name) async {
    documents.remove(name);
    written.remove(name);
  }

  @override
  Future<Map<String, DateTime>> documentDates() async => {
    for (final name in documents.keys) name: written[name] ?? _now(),
  };

  @override
  Future<Uri> saveAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  }) async {
    final received = <int>[];
    await for (final chunk in bytes) {
      received.addAll(chunk);
    }
    return _keep(trackId, received, extension);
  }

  Uri _keep(String trackId, List<int> bytes, String extension) {
    audio[trackId] = bytes;
    return _locations[trackId] = Uri.parse('file:///saved/$trackId.$extension');
  }

  @override
  Future<int> partSize(String trackId, String renditionId) async =>
      parts[trackId]?[renditionId]?.length ?? 0;

  @override
  Future<void> writePart(
    String trackId,
    String renditionId,
    Stream<List<int>> bytes, {
    required bool append,
  }) async {
    final List<int>? previous = append ? (parts[trackId]?[renditionId]) : null;
    final part = [...?previous];
    parts[trackId] = {renditionId: part};
    await for (final chunk in bytes) {
      part.addAll(chunk);
    }
  }

  @override
  Future<Uri> completePart(
    String trackId,
    String renditionId, {
    required String extension,
  }) async {
    final part = parts[trackId]?.remove(renditionId);
    if (part == null) throw StateError('no part of $trackId to complete');
    return _keep(trackId, part, extension);
  }

  @override
  Future<Uri> adoptAudio(
    String trackId,
    String path, {
    required String extension,
  }) async {
    final bytes = elsewhere.remove(path);
    if (bytes == null) throw StateError('nothing at $path');
    return _keep(trackId, bytes, extension);
  }

  @override
  Future<Map<String, Uri>> savedTracks() async => {..._locations};

  @override
  Future<void> removeTrack(String trackId) async {
    audio.remove(trackId);
    parts.remove(trackId);
    _locations.remove(trackId);
  }

  @override
  Future<int> audioSize() async =>
      audio.values.fold<int>(0, (sum, bytes) => sum + bytes.length) +
      parts.values
          .expand((byRendition) => byRendition.values)
          .fold<int>(0, (sum, bytes) => sum + bytes.length);

  @override
  Future<Uri> cacheAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  }) async {
    final received = <int>[];
    await for (final chunk in bytes) {
      received.addAll(chunk);
    }
    cached[trackId] = received;
    return _cachedLocations[trackId] = Uri.parse(
      'file:///cached/$trackId.$extension',
    );
  }

  @override
  Future<Map<String, ({Uri location, int size})>> cachedAudio() async => {
    for (final MapEntry(key: trackId, value: location)
        in _cachedLocations.entries)
      trackId: (location: location, size: cached[trackId]?.length ?? 0),
  };

  @override
  Future<void> removeCachedAudio(String trackId) async {
    cached.remove(trackId);
    _cachedLocations.remove(trackId);
  }

  @override
  Future<void> clear() async {
    documents.clear();
    written.clear();
    audio.clear();
    parts.clear();
    _locations.clear();
    art.clear();
    keptArt.clear();
    cached.clear();
    _cachedLocations.clear();
  }

  @override
  Future<void> removeAllBut(bool Function(String name) keepDocument) async {
    documents.removeWhere((name, _) => !keepDocument(name));
    written.removeWhere((name, _) => !documents.containsKey(name));
    art.removeWhere((key, _) => !keptArt.contains(key));
    cached.clear();
    _cachedLocations.clear();
  }

  @override
  Future<Uint8List?> readArt(String key) async {
    final bytes = art.remove(key);
    if (bytes != null) art[key] = bytes;
    return bytes;
  }

  @override
  Future<void> writeArt(
    String key,
    Uint8List bytes, {
    bool kept = false,
  }) async {
    art
      ..remove(key)
      ..[key] = bytes;
    if (kept) keptArt.add(key);
  }

  @override
  Future<Uri?> artFile(String key) async =>
      art.containsKey(key) ? Uri.parse('memory:art/$key') : null;

  @override
  Future<void> removeArt(String key) async {
    art.remove(key);
    keptArt.remove(key);
  }

  @override
  Future<void> trimArt(int maxBytes) async {
    final trimmable = [
      for (final MapEntry(:key, :value) in art.entries)
        if (!keptArt.contains(key)) (key, value.length),
    ];
    var total = trimmable.fold(0, (sum, picture) => sum + picture.$2);
    for (final (key, size) in trimmable) {
      if (total <= maxBytes) break;
      art.remove(key);
      total -= size;
    }
  }
}

/// Replaced in `main` with a store under the app's own data folder.
final offlineStoreProvider = Provider<OfflineStore>(
  (ref) => throw StateError('offlineStoreProvider was not overridden'),
);
