import 'dart:convert';
import 'dart:io';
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

  /// Removes everything: documents, audio and pictures alike.
  Future<void> clear();

  /// A picture kept under [key], or `null`.
  Future<Uint8List?> readArt(String key);

  /// Keeps a picture under [key]. A [kept] one is never trimmed away: the
  /// cover of an album saved on the device, say.
  Future<void> writeArt(String key, Uint8List bytes, {bool kept = false});

  /// Where the picture kept under [key] is, for the operating system to
  /// show it, or `null` if there is none.
  Future<Uri?> artFile(String key);

  /// Removes the pictures read least lately, other than kept ones, until
  /// the rest take up no more than [maxBytes].
  Future<void> trimArt(int maxBytes);
}

/// Keeps everything in plain files under one folder.
///
/// Documents are the server's own JSON, saved as received. Audio is one file
/// per track, named after the track's ID. A download in progress is a
/// `.part` file, named after the track and the rendition, kept until it is
/// complete even if the app closes in between.
class FileOfflineStore implements OfflineStore {
  FileOfflineStore(this.root);

  /// The folder everything is kept under. Created when first needed.
  final Directory root;

  Directory get _documents => Directory('${root.path}/documents');
  Directory get _audio => Directory('${root.path}/audio');

  /// Pictures read lately, trimmed now and then.
  Directory get _art => Directory('${root.path}/art/cache');

  /// Pictures of what is saved on the device, never trimmed.
  Directory get _keptArt => Directory('${root.path}/art/kept');

  /// IDs come from the server, so they are not trusted to be file names.
  static String _fileName(String id) => Uri.encodeComponent(id);

  File _documentFile(String name) =>
      File('${_documents.path}/${_fileName(name)}.json');

  File _part(String trackId, String renditionId) => File(
    '${_audio.path}/${_fileName(trackId)}@${_fileName(renditionId)}.part',
  );

  @override
  Future<void> writeDocument(String name, Json document) async {
    await _documents.create(recursive: true);
    // Written beside the target and renamed over it, so a crash mid-write
    // leaves the previous copy rather than half of a new one.
    final target = _documentFile(name);
    final scratch = File('${target.path}.tmp');
    await scratch.writeAsString(jsonEncode(document), flush: true);
    await scratch.rename(target.path);
  }

  @override
  Future<Json?> readDocument(String name) async {
    try {
      final decoded = jsonDecode(await _documentFile(name).readAsString());
      return decoded is Json ? decoded : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<Uri> saveAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  }) async {
    const whole = 'whole';
    try {
      await writePart(trackId, whole, bytes, append: false);
    } on Object {
      await _delete(_part(trackId, whole));
      rethrow;
    }
    return completePart(trackId, whole, extension: extension);
  }

  @override
  Future<int> partSize(String trackId, String renditionId) async {
    final part = _part(trackId, renditionId);
    return await part.exists() ? part.length() : 0;
  }

  @override
  Future<void> writePart(
    String trackId,
    String renditionId,
    Stream<List<int>> bytes, {
    required bool append,
  }) async {
    await _audio.create(recursive: true);
    final part = _part(trackId, renditionId);
    await _deleteParts(trackId, except: part);
    final file = await part.open(
      mode: append ? FileMode.append : FileMode.write,
    );
    try {
      await for (final chunk in bytes) {
        await file.writeFrom(chunk);
      }
    } finally {
      await file.close();
    }
  }

  @override
  Future<Uri> completePart(
    String trackId,
    String renditionId, {
    required String extension,
  }) async {
    final part = _part(trackId, renditionId);
    await _removeSaved(trackId);
    final saved = await part.rename(
      '${_audio.path}/${_fileName(trackId)}.$extension',
    );
    return saved.uri;
  }

  @override
  Future<Uri> adoptAudio(
    String trackId,
    String path, {
    required String extension,
  }) async {
    await _audio.create(recursive: true);
    await _removeSaved(trackId);
    final target = '${_audio.path}/${_fileName(trackId)}.$extension';
    final source = File(path);
    try {
      return (await source.rename(target)).uri;
    } on FileSystemException {
      // On another volume: copy instead.
      final copied = await source.copy(target);
      await _delete(source);
      return copied.uri;
    }
  }

  @override
  Future<Map<String, Uri>> savedTracks() async {
    if (!await _audio.exists()) return {};
    final saved = <String, Uri>{};
    await for (final entry in _audio.list()) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      final dot = name.lastIndexOf('.');
      if (dot <= 0 || name.endsWith('.part')) continue;
      saved[Uri.decodeComponent(name.substring(0, dot))] = entry.uri;
    }
    return saved;
  }

  @override
  Future<void> removeTrack(String trackId) async {
    await _removeSaved(trackId);
    await _deleteParts(trackId);
  }

  Future<void> _removeSaved(String trackId) async {
    if (!await _audio.exists()) return;
    final prefix = '${_fileName(trackId)}.';
    await for (final entry in _audio.list()) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if (name.startsWith(prefix) && !name.endsWith('.part')) {
        await _delete(entry);
      }
    }
  }

  Future<void> _deleteParts(String trackId, {File? except}) async {
    if (!await _audio.exists()) return;
    final prefix = '${_fileName(trackId)}@';
    // By name: listed paths and built ones differ in their separators.
    final kept = except?.uri.pathSegments.last;
    await for (final entry in _audio.list()) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      if (name == kept) continue;
      if (name.startsWith(prefix) && name.endsWith('.part')) {
        await _delete(entry);
      }
    }
  }

  @override
  Future<void> clear() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on FileSystemException {
      // A file still open elsewhere, typically one being played. Whatever
      // could be deleted has been.
    }
  }

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Already gone, or still open; there is nothing more to do about it.
    }
  }

  @override
  Future<Uint8List?> readArt(String key) async {
    for (final folder in [_keptArt, _art]) {
      final file = File('${folder.path}/${_fileName(key)}');
      try {
        final bytes = await file.readAsBytes();
        if (folder == _art) {
          // Marks it as read lately, which trimming goes by.
          await file.setLastModified(DateTime.now());
        }
        return bytes;
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  @override
  Future<void> writeArt(
    String key,
    Uint8List bytes, {
    bool kept = false,
  }) async {
    final folder = kept ? _keptArt : _art;
    await folder.create(recursive: true);
    final target = File('${folder.path}/${_fileName(key)}');
    final scratch = File('${target.path}.tmp');
    await scratch.writeAsBytes(bytes, flush: true);
    await scratch.rename(target.path);
    if (kept) await _delete(File('${_art.path}/${_fileName(key)}'));
  }

  @override
  Future<Uri?> artFile(String key) async {
    for (final folder in [_keptArt, _art]) {
      final file = File('${folder.path}/${_fileName(key)}');
      if (await file.exists()) return file.absolute.uri;
    }
    return null;
  }

  @override
  Future<void> trimArt(int maxBytes) async {
    if (!await _art.exists()) return;
    final files = <(File, FileStat)>[];
    await for (final entity in _art.list()) {
      if (entity is File) files.add((entity, await entity.stat()));
    }
    var total = files.fold<int>(0, (sum, file) => sum + file.$2.size);
    if (total <= maxBytes) return;
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in files) {
      if (total <= maxBytes) break;
      await _delete(file);
      total -= stat.size;
    }
  }
}

/// Keeps everything in memory. Used in tests that must not touch the disk.
class MemoryOfflineStore implements OfflineStore {
  final documents = <String, Json>{};

  /// Saved audio by track ID.
  final audio = <String, List<int>>{};

  /// Parts by track ID, then rendition ID.
  final parts = <String, Map<String, List<int>>>{};

  /// Files "downloaded elsewhere", by path, for [adoptAudio].
  final elsewhere = <String, List<int>>{};

  /// Pictures by key, and which of them are kept for good.
  final art = <String, Uint8List>{};
  final keptArt = <String>{};
  final _locations = <String, Uri>{};

  @override
  Future<void> writeDocument(String name, Json document) async {
    // Through JSON and back, as a file would be, so nothing is shared.
    documents[name] = jsonDecode(jsonEncode(document)) as Json;
  }

  @override
  Future<Json?> readDocument(String name) async => documents[name];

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
  Future<void> clear() async {
    documents.clear();
    audio.clear();
    parts.clear();
    _locations.clear();
    art.clear();
    keptArt.clear();
  }

  @override
  Future<Uint8List?> readArt(String key) async => art[key];

  @override
  Future<void> writeArt(
    String key,
    Uint8List bytes, {
    bool kept = false,
  }) async {
    art[key] = bytes;
    if (kept) keptArt.add(key);
  }

  @override
  Future<Uri?> artFile(String key) async =>
      art.containsKey(key) ? Uri.parse('memory:art/$key') : null;

  @override
  Future<void> trimArt(int maxBytes) async {}
}

/// Replaced in `main` with a store under the app's own data folder.
final offlineStoreProvider = Provider<OfflineStore>(
  (ref) => throw StateError('offlineStoreProvider was not overridden'),
);
