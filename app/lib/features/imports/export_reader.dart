import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:modulo/features/imports/apple_music_export.dart';
import 'package:modulo/features/imports/csv_rows.dart';
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/files_native.dart'
    if (dart.library.js_interop) 'package:modulo/features/imports/files_web.dart';
import 'package:modulo/features/imports/ranged_zip.dart';
import 'package:modulo/features/imports/spotify_export.dart';
import 'package:modulo/features/imports/youtube_music_export.dart';

/// A file someone chose to bring in: an export's zip, or one of the files
/// in it.
final class ChosenFile {
  const ChosenFile({
    required this.name,
    required this.open,
    this.path,
    this.size,
    this.readRange,
  });

  /// A file held in memory, as a browser hands one over.
  factory ChosenFile.bytes(String name, List<int> bytes) {
    final held = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    return ChosenFile(
      name: name,
      size: held.length,
      open: () => Stream.value(held),
    );
  }

  /// The file at [path] on this device, called [name] or by the last part
  /// of its path.
  factory ChosenFile.at(String path, {String? name}) => ChosenFile(
    name: name ?? path.split(RegExp(r'[/\\]')).last,
    path: path,
    size: sizeOfPath(path),
    open: () => openPath(path),
  );

  /// What it is called, with any folders it was in: a file inside a zip is
  /// named with its place there.
  final String name;

  /// Where it is on this device, when it is a file there.
  final String? path;
  final int? size;

  /// Reads only part of a browser file, when the original file is available.
  final ReadRange? readRange;

  /// Its bytes, from the start, each time it is called.
  final Stream<List<int>> Function() open;
}

/// Reads what someone chose: one zip or several, or loose files. Says whose
/// export it is and what is in it, without sending anything.
///
/// The work is done off the main thread where the files are on this
/// device, since an export can be large; in a browser it is done here, a
/// file at a time.
Future<ExportReading> readExport(List<ChosenFile> files) {
  if (!kIsWeb && files.isNotEmpty && files.every((file) => file.path != null)) {
    return compute(_readAt, [
      for (final file in files) (file.name, file.path!),
    ]);
  }
  return readExportHere(files);
}

Future<ExportReading> _readAt(List<(String, String)> files) => readExportHere([
  for (final (name, path) in files) ChosenFile.at(path, name: name),
]);

/// As [readExport], on the thread it is called on.
///
/// A file inside a zip that is larger than [unpackOver] bytes is unpacked
/// to disk and read from there, where that can be done, rather than held
/// in memory: Apple's play activity can be hundreds of megabytes.
Future<ExportReading> readExportHere(
  List<ChosenFile> files, {
  int unpackOver = 48 * 1024 * 1024,
}) async {
  final reader = _Reader(unpackOver);
  try {
    for (final file in files) {
      await reader.take(file);
    }
    return await reader.read();
  } finally {
    reader.close();
  }
}

/// What a file of an export is, told by its name.
enum _Kind {
  spotifyExtended(ExportService.spotify),
  spotifyHistory(ExportService.spotify),
  spotifyPlaylists(ExportService.spotify),
  spotifyLibrary(ExportService.spotify),
  applePlays(ExportService.appleMusic),
  appleTracks(ExportService.appleMusic),
  applePlaylists(ExportService.appleMusic),
  appleFavorites(ExportService.appleMusic),
  youtubeHistory(ExportService.youtubeMusic),
  youtubeHistoryPage(ExportService.youtubeMusic),
  youtubeSongs(ExportService.youtubeMusic),
  youtubeSubscriptions(ExportService.youtubeMusic),
  youtubePlaylist(ExportService.youtubeMusic);

  const _Kind(this.service);

  final ExportService service;

  /// What the file called [name] is, or `null` for one that is no part of
  /// an export this reads. [name] may have folders before it.
  static _Kind? of(String name) {
    final path = name.replaceAll('\\', '/').toLowerCase();
    final base = path.split('/').last;
    if (RegExp(r'^streaming_history_audio_.*\.json$').hasMatch(base) ||
        RegExp(r'^endsong(_\d+)?\.json$').hasMatch(base)) {
      return spotifyExtended;
    }
    if (RegExp(r'^streaminghistory(_music)?(_?\d+)?\.json$').hasMatch(base)) {
      return spotifyHistory;
    }
    if (RegExp(r'^playlist\d*\.json$').hasMatch(base)) return spotifyPlaylists;
    if (base == 'yourlibrary.json') return spotifyLibrary;
    if (base.endsWith('.csv') && base.contains('play activity')) {
      return applePlays;
    }
    if (base == 'apple music library tracks.json') return appleTracks;
    if (base == 'apple music library playlists.json') return applePlaylists;
    if (base.endsWith('.csv') &&
        base.contains('apple music') &&
        (base.contains('favorites') || base.contains('likes'))) {
      return appleFavorites;
    }
    if (base == 'watch-history.json') return youtubeHistory;
    if (base == 'watch-history.html') return youtubeHistoryPage;
    if (base == 'music library songs.csv' ||
        base == 'music-library-songs.csv') {
      return youtubeSongs;
    }
    if (base == 'subscriptions.csv') return youtubeSubscriptions;
    if (base.endsWith('.csv') &&
        base != 'playlists.csv' &&
        (path.contains('/playlists/') || base.endsWith('-videos.csv'))) {
      return youtubePlaylist;
    }
    return null;
  }
}

/// One file to read, wherever it came from.
final class _Source {
  _Source(this.name, this.kind, this.open);

  final String name;
  final _Kind kind;
  final Stream<List<int>> Function() open;

  String get base => name.replaceAll('\\', '/').split('/').last;
}

final class _Reader {
  _Reader(this._unpackOver);

  /// An entry of a zip larger than this is unpacked to disk and read from
  /// there, where that can be done, rather than held in memory.
  final int _unpackOver;

  final _sources = <_Source>[];
  final _unread = <UnreadFile>[];
  final _read = <String>[];

  /// Zips open on disk, and what was unpacked from them, to let go of.
  final _open = <InputFileStream>[];
  final _scratch = <String>[];

  void close() {
    for (final input in _open) {
      try {
        input.closeSync();
      } on Object {
        // Closed already.
      }
    }
    _scratch.forEach(removeScratch);
  }

  /// Takes a chosen file: a zip is opened and looked through, another is
  /// kept if its name, or failing that what it begins with, says what it
  /// is.
  Future<void> take(ChosenFile file, {int depth = 0}) async {
    if (file.name.toLowerCase().endsWith('.zip')) {
      await _unzip(file, depth);
      return;
    }
    final kind = _Kind.of(file.name) ?? await _sniffed(file);
    if (kind != null) _sources.add(_Source(file.name, kind, file.open));
  }

  /// What a loose CSV with a name of its own is, from its first rows: a
  /// playlist someone renamed, or Apple's play activity.
  Future<_Kind?> _sniffed(ChosenFile file) async {
    if (!file.name.toLowerCase().endsWith('.csv')) return null;
    try {
      await for (final row in csvRows(file.open()).take(6)) {
        if (row.isEmpty) continue;
        final header = CsvHeader(row);
        if (header.has(const ['Video ID', 'Video Id'])) {
          return _Kind.youtubePlaylist;
        }
        if (header.has(const ['Event Start Timestamp', 'End Reason Type'])) {
          return _Kind.applePlays;
        }
      }
    } on Object {
      // Not text at all.
    }
    return null;
  }

  Future<void> _unzip(ChosenFile zip, int depth) async {
    final folder = zip.name.substring(0, zip.name.length - '.zip'.length);
    if (zip.readRange case final readRange? when zip.size != null) {
      final List<RangedZipEntry> entries;
      try {
        entries = await readZipDirectory(zip.size!, readRange);
      } on Object {
        _unread.add(UnreadFile(zip.name, 'It could not be opened as a zip.'));
        return;
      }
      if (entries.isEmpty) _emptyZip(zip);
      for (final entry in entries) {
        await _takeZipEntry(
          folder,
          entry.name,
          depth,
          (name, _) =>
              ChosenFile(name: name, size: entry.size, open: entry.open),
        );
      }
      return;
    }
    final Archive archive;
    try {
      if (zip.path case final path? when !kIsWeb) {
        final input = InputFileStream(path);
        _open.add(input);
        archive = ZipDecoder().decodeStream(input);
      } else {
        archive = ZipDecoder().decodeBytes(await _bytes(zip.open()));
      }
    } on Object {
      _unread.add(UnreadFile(zip.name, 'It could not be opened as a zip.'));
      return;
    }
    if (archive.files.isEmpty) _emptyZip(zip);
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      await _takeZipEntry(
        folder,
        entry.name,
        depth,
        (name, nested) =>
            _unpacked(entry, name, toDisk: nested || entry.size > _unpackOver),
      );
    }
  }

  void _emptyZip(ChosenFile zip) {
    _unread.add(
      UnreadFile(zip.name, 'It is not a zip that can be opened, or is empty.'),
    );
  }

  Future<void> _takeZipEntry(
    String folder,
    String entryName,
    int depth,
    ChosenFile? Function(String name, bool nested) unpack,
  ) async {
    final name = '$folder/${entryName.replaceAll('\\', '/')}';
    final lower = name.toLowerCase();
    if (lower.endsWith('.zip')) {
      // Apple's export is a zip of zips.
      if (depth < 2 && _maybeOurs(lower.split('/').last)) {
        final inner = unpack(name, true);
        if (inner != null) await take(inner, depth: depth + 1);
      }
      return;
    }
    final kind = _Kind.of(name);
    if (kind == null) return;
    final file = unpack(name, false);
    if (file != null) _sources.add(_Source(name, kind, file.open));
  }

  /// Whether a zip inside a zip, called [name], might hold part of an
  /// export: Apple's does, beside others that hold none of it.
  static bool _maybeOurs(String name) =>
      name.contains('media') ||
      name.contains('music') ||
      name.contains('takeout') ||
      name.contains('spotify');

  /// An entry of a zip as a file to read: unpacked to disk when asked and
  /// possible, and otherwise unpacked in memory when it is first read.
  ChosenFile? _unpacked(
    ArchiveFile entry,
    String name, {
    required bool toDisk,
  }) {
    if (toDisk) {
      final path = kIsWeb ? null : newScratchPath(name.split('/').last);
      if (path != null) {
        try {
          final output = OutputFileStream(path);
          entry.writeContent(output);
          output.closeSync();
          entry.clear();
          _scratch.add(path);
          return ChosenFile.at(path, name: name);
        } on Object {
          _unread.add(UnreadFile(name, 'It could not be unpacked.'));
          return null;
        }
      }
    }
    // Read once, and then let go of: an export's files are many and large.
    return ChosenFile(
      name: name,
      size: entry.size,
      open: () {
        final bytes = entry.readBytes() ?? Uint8List(0);
        entry.clear();
        return Stream.value(bytes);
      },
    );
  }

  /// Reads everything taken, as one service's export: the one most of the
  /// files are from.
  Future<ExportReading> read() async {
    if (_sources.isEmpty) {
      return ExportReading(service: null, unread: _unread);
    }
    final counts = <ExportService, int>{};
    for (final source in _sources) {
      counts.update(source.kind.service, (n) => n + 1, ifAbsent: () => 1);
    }
    var service = _sources.first.kind.service;
    for (final MapEntry(:key, :value) in counts.entries) {
      if (value > counts[service]!) service = key;
    }
    final mine = <_Source>[];
    for (final source in _sources) {
      if (source.kind.service == service) {
        mine.add(source);
      } else {
        _unread.add(
          UnreadFile(
            source.name,
            'It is from ${source.kind.service.label}: import that on its own.',
          ),
        );
      }
    }
    mine.sort((a, b) => _natural(a.name, b.name));
    final plays = <ImportedPlay>[];
    final lists = <ImportedList>[];
    switch (service) {
      case ExportService.spotify:
        await _spotify(mine, plays, lists);
      case ExportService.appleMusic:
        await _apple(mine, plays, lists);
      case ExportService.youtubeMusic:
        await _youtube(mine, plays, lists);
    }
    plays.sort((a, b) => a.at.compareTo(b.at));
    return ExportReading(
      service: service,
      plays: plays,
      lists: lists,
      unread: _unread,
      read: _read,
    );
  }

  Future<void> _spotify(
    List<_Source> sources,
    List<ImportedPlay> plays,
    List<ImportedList> lists,
  ) async {
    final extended = sources.any((s) => s.kind == _Kind.spotifyExtended);
    for (final source in sources) {
      await _breathe();
      if (source.kind == _Kind.spotifyHistory && extended) {
        _unread.add(
          UnreadFile(
            source.name,
            'The extended history has the same plays in more detail, so '
            'this was left out.',
          ),
        );
        continue;
      }
      final json = await _json(source);
      if (identical(json, _notJson)) continue;
      switch (source.kind) {
        case _Kind.spotifyExtended:
          _kept(source, plays, SpotifyExport.extendedPlays(json));
        case _Kind.spotifyHistory:
          _kept(source, plays, SpotifyExport.accountPlays(json));
        case _Kind.spotifyPlaylists:
          lists.addAll(
            SpotifyExport.playlists(
              json,
              first: lists
                  .where((l) => l.kind == ImportedListKind.playlist)
                  .length,
            ).where((list) => list.items.isNotEmpty),
          );
          _read.add(source.name);
        case _Kind.spotifyLibrary:
          lists.addAll(SpotifyExport.library(json));
          _read.add(source.name);
        default:
          break;
      }
    }
  }

  Future<void> _apple(
    List<_Source> sources,
    List<ImportedPlay> plays,
    List<ImportedList> lists,
  ) async {
    Object? tracks, playlists;
    String? tracksName, playlistsName;
    for (final source in sources) {
      await _breathe();
      switch (source.kind) {
        case _Kind.applePlays:
          try {
            final found = await AppleMusicExport.playActivity(
              csvRows(source.open()),
            );
            if (found.problem case final problem?) {
              _unread.add(UnreadFile(source.name, problem));
              continue;
            }
            _kept(source, plays, found.plays);
            if (found.unreadable > 0) {
              _unread.add(
                UnreadFile(
                  source.name,
                  '${found.unreadable} of its rows do not say when they '
                  'played, and were left out.',
                ),
              );
            }
          } on Object {
            _unread.add(UnreadFile(source.name, 'It could not be read.'));
          }
        case _Kind.appleTracks:
          final json = await _json(source);
          if (!identical(json, _notJson)) {
            tracks = json;
            tracksName = source.name;
          }
        case _Kind.applePlaylists:
          final json = await _json(source);
          if (!identical(json, _notJson)) {
            playlists = json;
            playlistsName = source.name;
          }
        case _Kind.appleFavorites:
          _unread.add(
            UnreadFile(
              source.name,
              'Favorites are not read from this file: its shape is not '
              'known yet.',
            ),
          );
        default:
          break;
      }
    }
    if (tracks == null && playlists == null) return;
    final library = AppleMusicExport.library(
      tracks: tracks,
      playlists: playlists,
    );
    lists.addAll(library.lists);
    final name = playlistsName ?? tracksName!;
    for (final problem in library.problems) {
      _unread.add(UnreadFile(name, problem));
    }
    if (library.lists.isNotEmpty) {
      _read.addAll([?tracksName, ?playlistsName]);
    }
  }

  Future<void> _youtube(
    List<_Source> sources,
    List<ImportedPlay> plays,
    List<ImportedList> lists,
  ) async {
    final songs = <String, YoutubeSong>{};
    // The videos known to be YouTube Music's, and whether anything read
    // could say: without a history or a library there is nothing to tell
    // a playlist of music from one of ordinary videos by.
    final music = <String>{};
    var canTell = false;
    final playlists = <({String name, List<ImportedItem> items})>[];
    for (final source in sources) {
      await _breathe();
      try {
        switch (source.kind) {
          case _Kind.youtubeHistory:
            final json = await _json(source);
            if (identical(json, _notJson)) continue;
            final history = YoutubeMusicExport.watchHistory(json);
            // The library's own word on a song, with its album, stands.
            for (final MapEntry(:key, :value) in history.songs.entries) {
              songs.putIfAbsent(key, () => value);
            }
            music.addAll(history.music);
            canTell = true;
            _kept(source, plays, history.plays);
          case _Kind.youtubeHistoryPage:
            // The same history as JSON, where both are there, is the one
            // read.
            if (sources.any((s) => s.kind == _Kind.youtubeHistory)) continue;
            final page = await utf8.decodeStream(_withoutMark(source.open()));
            final read = YoutubeMusicExport.watchHistoryPage(page);
            if (read.history.plays.isEmpty && read.undated > 0) {
              _unread.add(
                UnreadFile(
                  source.name,
                  'Takeout wrote the history as a web page, with times in a '
                  'form this cannot read. Export it again with the '
                  'history’s format set to JSON.',
                ),
              );
              continue;
            }
            for (final MapEntry(:key, :value) in read.history.songs.entries) {
              songs.putIfAbsent(key, () => value);
            }
            music.addAll(read.history.music);
            canTell = true;
            _kept(source, plays, read.history.plays);
          case _Kind.youtubeSongs:
            final library = await YoutubeMusicExport.librarySongs(
              csvRows(source.open()),
            );
            songs.addAll(library);
            music.addAll(library.keys);
            canTell = true;
            _read.add(source.name);
          case _Kind.youtubeSubscriptions:
            final artists = await YoutubeMusicExport.subscriptions(
              csvRows(source.open()),
            );
            if (artists.isNotEmpty) {
              lists.add(
                ImportedList(
                  key: 'artists',
                  kind: ImportedListKind.artists,
                  items: artists,
                ),
              );
              _read.add(source.name);
            }
          case _Kind.youtubePlaylist:
            final found = await YoutubeMusicExport.playlist(
              csvRows(source.open()),
            );
            if (found.items.isEmpty) continue;
            playlists.add((
              name: found.name ?? _playlistName(source.base),
              items: found.items,
            ));
            _read.add(source.name);
          default:
            break;
        }
      } on Object {
        _unread.add(UnreadFile(source.name, 'It could not be read.'));
      }
    }
    var made = 0;
    var liked = 0;
    bool isMusic(ImportedItem item) => music.contains(item.extId);
    for (final playlist in playlists) {
      var items = YoutubeMusicExport.named(playlist.items, songs);
      final lower = playlist.name.toLowerCase();
      // Not music, and not anyone's list of it.
      if (lower == 'watch later') continue;
      // Takeout hands over every YouTube playlist, not only those of
      // music. One with no video of YouTube Music's is left out; what was
      // liked on all of YouTube keeps only the songs.
      if (canTell && lower != 'liked music') {
        if (_likedNames.contains(lower)) {
          items = items.where(isMusic).toList();
        }
        if (!items.any(isMusic)) {
          _unread.add(
            UnreadFile(
              playlist.name,
              'Left out: none of its videos are YouTube Music’s.',
            ),
          );
          continue;
        }
      }
      if (_likedNames.contains(lower)) {
        lists.add(
          ImportedList(
            key: liked == 0 ? 'liked' : 'liked:$liked',
            kind: ImportedListKind.liked,
            items: items,
          ),
        );
        liked++;
      } else {
        lists.add(
          ImportedList(
            key: 'playlist:${made++}',
            kind: ImportedListKind.playlist,
            name: playlist.name,
            items: items,
          ),
        );
      }
    }
  }

  /// What YouTube Music calls the playlists of what was liked.
  static const _likedNames = {
    'liked music',
    'liked videos',
    'liked songs',
    'your likes',
  };

  /// A playlist's name from its file's: `Road Trip-videos.csv`.
  static String _playlistName(String base) {
    var name = base;
    if (name.toLowerCase().endsWith('.csv')) {
      name = name.substring(0, name.length - 4);
    }
    if (name.toLowerCase().endsWith('-videos')) {
      name = name.substring(0, name.length - '-videos'.length);
    }
    name = name.trim();
    return name.isEmpty ? 'Playlist' : name;
  }

  /// Keeps [found] among [plays], or notes that [source] had none.
  void _kept(
    _Source source,
    List<ImportedPlay> plays,
    List<ImportedPlay> found,
  ) {
    if (found.isEmpty) {
      _unread.add(UnreadFile(source.name, 'No plays were found in it.'));
      return;
    }
    plays.addAll(found);
    _read.add(source.name);
  }

  /// Marks a file that was not JSON, which [_json] has noted as unread.
  static const _notJson = Object();

  /// The JSON in [source], decoded as it is read so the text is never held
  /// whole. [_notJson] if it is not JSON.
  Future<Object?> _json(_Source source) async {
    try {
      return await _withoutMark(source.open())
          .transform(utf8.decoder.fuse(json.decoder))
          .first;
    } on Object {
      _unread.add(UnreadFile(source.name, 'It is not the JSON it should be.'));
      return _notJson;
    }
  }

  /// [bytes] without the byte-order mark some files begin with.
  static Stream<List<int>> _withoutMark(Stream<List<int>> bytes) async* {
    var first = true;
    await for (final chunk in bytes) {
      if (first && chunk.isNotEmpty) {
        first = false;
        if (chunk.length >= 3 &&
            chunk[0] == 0xEF &&
            chunk[1] == 0xBB &&
            chunk[2] == 0xBF) {
          yield chunk.sublist(3);
          continue;
        }
      }
      yield chunk;
    }
  }

  static Future<Uint8List> _bytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Lets whatever else waits on this thread have a turn: in a browser the
  /// page itself.
  static Future<void> _breathe() => Future<void>.delayed(Duration.zero);

  /// Orders names so that `Playlist2` comes before `Playlist10`.
  static int _natural(String a, String b) {
    final numbers = RegExp(r'\d+');
    String padded(String name) => name.toLowerCase().replaceAllMapped(
      numbers,
      (match) => match[0]!.padLeft(8, '0'),
    );
    return padded(a).compareTo(padded(b));
  }
}
