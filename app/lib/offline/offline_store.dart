import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart' show Json;

/// What the app keeps on the device so that it works without the server:
/// copies of what the server said about the library, and audio.
abstract interface class OfflineStore {
  Future<void> writeDocument(String name, Json document);

  /// The saved document, or `null` if there is none or it cannot be read.
  Future<Json?> readDocument(String name);

  /// Saves a track's audio as it arrives and returns where it can be played
  /// from. [extension] says what kind of file it is, e.g. `flac`. If [bytes]
  /// ends in an error nothing is kept, and the error is passed on.
  Future<Uri> saveAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  });

  /// Every track with saved audio, and where it can be played from.
  Future<Map<String, Uri>> savedTracks();

  Future<void> removeTrack(String trackId);

  /// Removes everything: documents and audio alike.
  Future<void> clear();
}

/// Keeps everything in plain files under one folder.
///
/// Documents are the server's own JSON, saved as received. Audio is one file
/// per track, named after the track's ID. A download in progress is a
/// `.part` file that only becomes a real one when it is complete.
class FileOfflineStore implements OfflineStore {
  FileOfflineStore(this.root);

  /// The folder everything is kept under. Created when first needed.
  final Directory root;

  Directory get _documents => Directory('${root.path}/documents');
  Directory get _audio => Directory('${root.path}/audio');

  /// IDs come from the server, so they are not trusted to be file names.
  static String _fileName(String id) => Uri.encodeComponent(id);

  File _documentFile(String name) =>
      File('${_documents.path}/${_fileName(name)}.json');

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
    await _audio.create(recursive: true);
    final part = File('${_audio.path}/${_fileName(trackId)}.part');
    final file = await part.open(mode: FileMode.write);
    try {
      await for (final chunk in bytes) {
        await file.writeFrom(chunk);
      }
    } on Object {
      await file.close();
      await _delete(part);
      rethrow;
    }
    await file.close();

    await removeTrack(trackId);
    final saved = await part.rename(
      '${_audio.path}/${_fileName(trackId)}.$extension',
    );
    return saved.uri;
  }

  @override
  Future<Map<String, Uri>> savedTracks() async {
    if (!await _audio.exists()) return {};
    final saved = <String, Uri>{};
    await for (final entry in _audio.list()) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      final dot = name.lastIndexOf('.');
      if (dot <= 0) continue;
      if (name.endsWith('.part')) {
        // Left behind by a download that was cut short by the app closing.
        await _delete(entry);
        continue;
      }
      saved[Uri.decodeComponent(name.substring(0, dot))] = entry.uri;
    }
    return saved;
  }

  @override
  Future<void> removeTrack(String trackId) async {
    if (!await _audio.exists()) return;
    final prefix = '${_fileName(trackId)}.';
    await for (final entry in _audio.list()) {
      if (entry is! File) continue;
      final name = entry.uri.pathSegments.last;
      // A `.part` file is a download still under way, not saved audio.
      if (name.startsWith(prefix) && !name.endsWith('.part')) {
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
}

/// Keeps everything in memory. Used in tests that must not touch the disk.
class MemoryOfflineStore implements OfflineStore {
  final documents = <String, Json>{};

  /// Saved audio by track ID.
  final audio = <String, List<int>>{};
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
    audio[trackId] = received;
    return _locations[trackId] = Uri.parse('file:///saved/$trackId.$extension');
  }

  @override
  Future<Map<String, Uri>> savedTracks() async => {..._locations};

  @override
  Future<void> removeTrack(String trackId) async {
    audio.remove(trackId);
    _locations.remove(trackId);
  }

  @override
  Future<void> clear() async {
    documents.clear();
    audio.clear();
    _locations.clear();
  }
}

/// Replaced in `main` with a store under the app's own data folder.
final offlineStoreProvider = Provider<OfflineStore>(
  (ref) => throw StateError('offlineStoreProvider was not overridden'),
);
