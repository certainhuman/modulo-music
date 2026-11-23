import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart' show Json;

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
  Future<void> removeDocument(String name) async {
    try {
      await _documentFile(name).delete();
    } on FileSystemException {
      // Already gone.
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

  @override
  Future<void> removeAllBut(bool Function(String name) keepDocument) async {
    if (await _documents.exists()) {
      await for (final entry in _documents.list()) {
        if (entry is! File) continue;
        final file = entry.uri.pathSegments.last;
        // Leftovers of writes cut short go too.
        if (file.endsWith('.json') &&
            keepDocument(
              Uri.decodeComponent(file.substring(0, file.length - 5)),
            )) {
          continue;
        }
        await _delete(entry);
      }
    }
    try {
      if (await _art.exists()) await _art.delete(recursive: true);
    } on FileSystemException {
      // A picture still open elsewhere; the rest are gone.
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
