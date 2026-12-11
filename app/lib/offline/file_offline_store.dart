import 'dart:async';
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
/// complete even if the app closes in between. Songs kept only to play
/// next or played lately are in a folder of their own.
class FileOfflineStore implements OfflineStore {
  FileOfflineStore(this.root);

  /// The folder everything is kept under. Created when first needed.
  final Directory root;

  Directory get _documents => Directory('${root.path}/documents');
  Directory get _audio => Directory('${root.path}/audio');

  /// Songs kept to play next or played lately: see [cacheAudio].
  Directory get _cached => Directory('${root.path}/cached');

  /// Pictures read lately, trimmed now and then.
  Directory get _art => Directory('${root.path}/art/cache');

  /// Pictures of what is saved on the device, never trimmed.
  Directory get _keptArt => Directory('${root.path}/art/kept');

  /// IDs come from the server, so they are not trusted to be file names.
  static String _fileName(String id) => Uri.encodeComponent(id);

  File _documentFile(String name) =>
      File('${_documents.path}/${_fileName(name)}.json');

  String _savedName(String trackId, String extension) =>
      '${_fileName(trackId)}.$extension';

  String _partName(String trackId, String renditionId) =>
      '${_fileName(trackId)}@${_fileName(renditionId)}.part';

  File _audioFile(String name) => File('${_audio.path}/$name');

  /// The names of the files in the audio folder, by the track each is of:
  /// its saved audio and its parts. Listed once, then kept up to date as
  /// files come and go, so that saving one track does not list every
  /// other's.
  Future<Map<String, Set<String>>>? _audioFiles;

  Future<Map<String, Set<String>>> _audioIndex() =>
      _audioFiles ??= _listAudio();

  /// How big each file of saved audio is, by name, once asked. Saved audio
  /// does not change but by being replaced, unlike a part, which grows.
  final _sizes = <String, int>{};

  Future<Map<String, Set<String>>> _listAudio() async {
    final files = <String, Set<String>>{};
    try {
      if (await _audio.exists()) {
        await for (final entry in _audio.list()) {
          if (entry is File) _note(files, entry.uri.pathSegments.last);
        }
      }
    } on FileSystemException {
      // Listed again next time.
      _audioFiles = null;
      rethrow;
    }
    return files;
  }

  /// The track a file in the audio folder is of, by its name: up to the
  /// rendition of a part, and up to the extension of saved audio. IDs are
  /// encoded, so an `@` cannot be part of one.
  static String? _trackOf(String name) {
    final end = name.endsWith('.part')
        ? name.indexOf('@')
        : name.lastIndexOf('.');
    return end > 0 ? name.substring(0, end) : null;
  }

  static void _note(Map<String, Set<String>> files, String name) {
    if (_trackOf(name) case final track?) (files[track] ??= {}).add(name);
  }

  static void _unnote(Map<String, Set<String>> files, String name) {
    final track = _trackOf(name);
    final names = files[track];
    if (names == null) return;
    names.remove(name);
    if (names.isEmpty) files.remove(track);
  }

  /// Deletes a file in the audio folder, and forgets it once it is gone.
  Future<void> _deleteAudio(Map<String, Set<String>> files, String name) async {
    if (await _delete(_audioFile(name))) {
      _unnote(files, name);
      _sizes.remove(name);
    }
  }

  /// Deletes the files of [trackId] whose names [test] accepts.
  Future<void> _deleteOf(
    Map<String, Set<String>> files,
    String trackId,
    bool Function(String name) test,
  ) async {
    final names = files[_fileName(trackId)];
    if (names == null) return;
    for (final name in names.where(test).toList()) {
      await _deleteAudio(files, name);
    }
  }

  Future<void> _removeSaved(Map<String, Set<String>> files, String trackId) =>
      _deleteOf(files, trackId, (name) => !name.endsWith('.part'));

  /// Files being replaced, by path: done once the last replacing asked for
  /// is, whether it worked or not.
  final _replacing = <String, Future<void>>{};

  /// Replaces [target] with what [write] writes to the file it is given,
  /// making the folder it goes in if need be.
  ///
  /// That file is beside the target and renamed over it, so a crash
  /// mid-write leaves the previous copy rather than half of a new one. It is
  /// the same file each time, so writes to one target take turns, in the
  /// order they were asked for: the last asked for is the one left.
  Future<void> _replace(
    File target,
    Future<void> Function(File scratch) write,
  ) {
    final path = target.path;
    final done = (_replacing[path] ?? Future<void>.value()).then((_) async {
      await target.parent.create(recursive: true);
      final scratch = File('$path.tmp');
      await write(scratch);
      await scratch.rename(path);
    });
    // Whether it worked is for whoever asked for it; the next goes anyway.
    final turn = done.then<void>((_) {}, onError: (Object _) {});
    _replacing[path] = turn;
    unawaited(
      turn.whenComplete(() {
        if (identical(_replacing[path], turn)) _replacing.remove(path);
      }),
    );
    return done;
  }

  @override
  Future<void> writeDocument(String name, Json document) async {
    await _replace(
      _documentFile(name),
      (scratch) => scratch.writeAsString(jsonEncode(document), flush: true),
    );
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

  /// When each was last written is when its file last changed: a document
  /// is written whole, to a file beside it renamed over it.
  @override
  Future<Map<String, DateTime>> documentDates() async {
    final dates = <String, DateTime>{};
    try {
      if (!await _documents.exists()) return dates;
      await for (final entry in _documents.list()) {
        if (entry is! File) continue;
        final file = entry.uri.pathSegments.last;
        // Leftovers of writes cut short are not documents.
        if (!file.endsWith('.json')) continue;
        try {
          dates[Uri.decodeComponent(file.substring(0, file.length - 5))] =
              await entry.lastModified();
        } on FileSystemException {
          // Removed meanwhile.
        }
      }
    } on FileSystemException {
      // The folder went meanwhile, as when everything is removed.
    }
    return dates;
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
      await _deleteAudio(await _audioIndex(), _partName(trackId, whole));
      rethrow;
    }
    return completePart(trackId, whole, extension: extension);
  }

  @override
  Future<int> partSize(String trackId, String renditionId) async {
    final part = _audioFile(_partName(trackId, renditionId));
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
    final files = await _audioIndex();
    final name = _partName(trackId, renditionId);
    await _deleteOf(
      files,
      trackId,
      (other) => other != name && other.endsWith('.part'),
    );
    final file = await _audioFile(name)
        .open(mode: append ? FileMode.append : FileMode.write);
    _note(files, name);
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
    final files = await _audioIndex();
    final part = _partName(trackId, renditionId);
    await _removeSaved(files, trackId);
    final name = _savedName(trackId, extension);
    final saved = await _audioFile(part).rename(_audioFile(name).path);
    _unnote(files, part);
    _note(files, name);
    _sizes.remove(name);
    return saved.uri;
  }

  @override
  Future<Uri> adoptAudio(
    String trackId,
    String path, {
    required String extension,
  }) async {
    await _audio.create(recursive: true);
    final files = await _audioIndex();
    await _removeSaved(files, trackId);
    final name = _savedName(trackId, extension);
    final target = _audioFile(name).path;
    final source = File(path);
    File adopted;
    try {
      adopted = await source.rename(target);
    } on FileSystemException {
      // On another volume: copy instead.
      adopted = await source.copy(target);
      await _delete(source);
    }
    _note(files, name);
    _sizes.remove(name);
    return adopted.uri;
  }

  @override
  Future<Map<String, Uri>> savedTracks() async => {
    for (final MapEntry(key: track, value: names)
        in (await _audioIndex()).entries)
      for (final name in names)
        if (!name.endsWith('.part'))
          Uri.decodeComponent(track): _audioFile(name).uri,
  };

  @override
  Future<void> removeTrack(String trackId) async =>
      _deleteOf(await _audioIndex(), trackId, (_) => true);

  @override
  Future<int> audioSize() async {
    final files = await _audioIndex();
    var total = 0;
    for (final name in [for (final names in files.values) ...names]) {
      final part = name.endsWith('.part');
      var size = part ? null : _sizes[name];
      if (size == null) {
        try {
          size = await _audioFile(name).length();
        } on FileSystemException {
          // Removed meanwhile.
          continue;
        }
        if (!part) _sizes[name] = size;
      }
      total += size;
    }
    return total;
  }

  /// The track a file kept by [cacheAudio] is of, by its name, up to its
  /// extension; `null` for one still being written.
  static String? _cachedTrackOf(String name) {
    if (name.endsWith('.tmp')) return null;
    final end = name.lastIndexOf('.');
    return end > 0 ? Uri.decodeComponent(name.substring(0, end)) : null;
  }

  /// The files kept by [cacheAudio] of [trackId].
  Future<List<File>> _cachedFilesOf(String trackId) async {
    final files = <File>[];
    try {
      if (!await _cached.exists()) return files;
      await for (final entry in _cached.list()) {
        if (entry is File &&
            _cachedTrackOf(entry.uri.pathSegments.last) == trackId) {
          files.add(entry);
        }
      }
    } on FileSystemException {
      // The folder went meanwhile.
    }
    return files;
  }

  @override
  Future<Uri> cacheAudio(
    String trackId,
    Stream<List<int>> bytes, {
    required String extension,
  }) async {
    await _cached.create(recursive: true);
    final name = _savedName(trackId, extension);
    final scratch = File('${_cached.path}/$name.tmp');
    final file = await scratch.open(mode: FileMode.write);
    try {
      await for (final chunk in bytes) {
        await file.writeFrom(chunk);
      }
    } on Object {
      await file.close();
      await _delete(scratch);
      rethrow;
    }
    await file.close();
    for (final other in await _cachedFilesOf(trackId)) {
      await _delete(other);
    }
    return (await scratch.rename('${_cached.path}/$name')).absolute.uri;
  }

  @override
  Future<Map<String, ({Uri location, int size})>> cachedAudio() async {
    final kept = <String, ({Uri location, int size})>{};
    try {
      if (!await _cached.exists()) return kept;
      await for (final entry in _cached.list()) {
        if (entry is! File) continue;
        final trackId = _cachedTrackOf(entry.uri.pathSegments.last);
        if (trackId == null) {
          // Left by a write cut short.
          await _delete(entry);
          continue;
        }
        try {
          kept[trackId] = (
            location: entry.absolute.uri,
            size: await entry.length(),
          );
        } on FileSystemException {
          // Removed meanwhile.
        }
      }
    } on FileSystemException {
      // The folder went meanwhile, as when everything is removed.
    }
    return kept;
  }

  @override
  Future<void> removeCachedAudio(String trackId) async {
    for (final file in await _cachedFilesOf(trackId)) {
      await _delete(file);
    }
  }

  @override
  Future<void> clear() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on FileSystemException {
      // A file still open elsewhere, typically one being played. Whatever
      // could be deleted has been.
    } finally {
      // Listed afresh, to see what could not be deleted.
      _audioFiles = null;
      _sizes.clear();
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
    try {
      if (await _cached.exists()) await _cached.delete(recursive: true);
    } on FileSystemException {
      // A song still being played; the rest are gone, and it goes when
      // the songs kept are next read.
    }
  }

  /// Deletes [file], and says whether it is gone: it may still be open.
  static Future<bool> _delete(File file) async {
    try {
      await file.delete();
      return true;
    } on FileSystemException {
      // Already gone, or still open; there is nothing more to do about it.
      return !await file.exists();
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
    await _replace(
      File('${folder.path}/${_fileName(key)}'),
      (scratch) => scratch.writeAsBytes(bytes, flush: true),
    );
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
  Future<void> removeArt(String key) async {
    for (final folder in [_keptArt, _art]) {
      await _delete(File('${folder.path}/${_fileName(key)}'));
    }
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
