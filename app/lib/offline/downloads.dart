import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// How far along the audio of one album is in being saved to this device.
class AlbumDownload {
  const AlbumDownload({
    required this.wanted,
    required this.saved,
    required this.inProgress,
    required this.failed,
  });

  /// How many of the album's tracks the person asked to keep.
  final int wanted;
  final int saved;

  /// Whether any of them is downloading or waiting to.
  final bool inProgress;

  /// Whether any of them could not be downloaded.
  final bool failed;

  bool get isWanted => wanted > 0;

  bool get isComplete => wanted > 0 && saved == wanted;
}

class DownloadsState {
  const DownloadsState({
    this.saved = const {},
    this.wanted = const {},
    this.active,
    this.progress,
    this.waiting = const [],
    this.failed = const {},
  });

  /// Where the audio of each saved track can be played from.
  final Map<String, Uri> saved;

  /// The tracks the person asked to keep, by album.
  final Map<String, List<String>> wanted;

  /// The track being downloaded right now, if any.
  final String? active;

  /// How much of [active] has arrived, from 0 to 1, when the server said
  /// how much there is.
  final double? progress;

  /// Tracks queued behind [active], in order.
  final List<String> waiting;

  /// Tracks that could not be downloaded, and why.
  final Map<String, String> failed;

  bool isSaved(String trackId) => saved.containsKey(trackId);

  AlbumDownload album(String albumId) {
    final tracks = wanted[albumId] ?? const <String>[];
    return AlbumDownload(
      wanted: tracks.length,
      saved: tracks.where(saved.containsKey).length,
      inProgress: tracks.any((id) => id == active || waiting.contains(id)),
      failed: tracks.any(failed.containsKey),
    );
  }

  DownloadsState copyWith({
    Map<String, Uri>? saved,
    Map<String, List<String>>? wanted,
    List<String>? waiting,
    Map<String, String>? failed,
  }) => DownloadsState(
    saved: saved ?? this.saved,
    wanted: wanted ?? this.wanted,
    active: active,
    progress: progress,
    waiting: waiting ?? this.waiting,
    failed: failed ?? this.failed,
  );

  DownloadsState withActive(String? active, [double? progress]) =>
      DownloadsState(
        saved: saved,
        wanted: wanted,
        active: active,
        progress: progress,
        waiting: waiting,
        failed: failed,
      );
}

final downloadsProvider = NotifierProvider<Downloads, DownloadsState>(
  Downloads.new,
);

/// Saves albums' audio to this device, one track at a time, and remembers
/// which albums the person asked to keep.
class Downloads extends Notifier<DownloadsState> {
  /// The saved document that lists which tracks are wanted, by album.
  static const _wantedDocument = 'downloads';
  static const _connectTimeout = Duration(seconds: 15);

  late OfflineStore _store;

  /// Bumped whenever the account changes. A download that began under an
  /// earlier account notices and abandons its work.
  int _era = 0;
  bool _working = false;

  /// Completes once what is already on the device has been read. Anything
  /// that changes the state waits for it, so it builds on the real picture.
  Future<void> _ready = Future.value();

  /// Tracks whose download should be abandoned.
  final _cancelled = <String>{};

  @override
  DownloadsState build() {
    _store = ref.watch(offlineStoreProvider);
    // Signing in or out replaces everything saved, so start again.
    ref.watch(sessionProvider.select((session) => session.value?.token));
    final era = ++_era;
    _ready = _load(era);
    return const DownloadsState();
  }

  Future<void> _load(int era) async {
    final saved = await _store.savedTracks();
    final document = await _store.readDocument(_wantedDocument);
    if (era != _era) return;
    final albums = document?['albums'];
    state = state.copyWith(
      saved: saved,
      wanted: {
        if (albums is Json)
          for (final MapEntry(key: albumId, value: tracks) in albums.entries)
            albumId: [...(tracks as List<dynamic>).cast<String>()],
      },
    );
  }

  Future<void> _saveWanted() =>
      _store.writeDocument(_wantedDocument, {'albums': state.wanted});

  /// Keeps an album on this device: every track of it that the server has
  /// audio for. Calling it again retries whatever is still missing.
  Future<void> keepAlbum(AlbumDetail album) async {
    final tracks = [
      for (final entry in album.tracks)
        if (entry.track.isPlayable) entry.track.id,
    ];
    if (tracks.isEmpty) return;
    await _ready;

    final missing = tracks.where(
      (id) =>
          !state.isSaved(id) &&
          id != state.active &&
          !state.waiting.contains(id),
    );
    _cancelled.removeAll(tracks);
    state = state.copyWith(
      wanted: {...state.wanted, album.album.id: tracks},
      waiting: [...state.waiting, ...missing],
      failed: {
        for (final entry in state.failed.entries)
          if (!tracks.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _saveWanted();
    unawaited(_work());
  }

  /// Removes an album's audio from this device. A track that another kept
  /// album also has stays.
  Future<void> removeAlbum(String albumId) async {
    await _ready;
    final tracks = state.wanted[albumId] ?? const <String>[];
    final wanted = {...state.wanted}..remove(albumId);
    final stillWanted = wanted.values.expand((ids) => ids).toSet();
    final unwanted = tracks.where((id) => !stillWanted.contains(id)).toSet();

    _cancelled.addAll(unwanted);
    state = state.copyWith(
      wanted: wanted,
      waiting: [
        for (final id in state.waiting)
          if (!unwanted.contains(id)) id,
      ],
      saved: {
        for (final entry in state.saved.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
      failed: {
        for (final entry in state.failed.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _saveWanted();
    for (final id in unwanted) {
      await _store.removeTrack(id);
    }
  }

  /// Removes all saved audio.
  Future<void> removeAll() async {
    await _ready;
    for (final albumId in state.wanted.keys.toList()) {
      await removeAlbum(albumId);
    }
  }

  /// Downloads whatever is waiting, one track after another.
  Future<void> _work() async {
    if (_working) return;
    _working = true;
    final era = _era;
    try {
      while (era == _era && state.waiting.isNotEmpty) {
        final trackId = state.waiting.first;
        state = state
            .copyWith(waiting: state.waiting.sublist(1))
            .withActive(trackId);

        Uri? location;
        String? problem;
        var serverGone = false;
        try {
          location = await _download(trackId, era);
        } on _Abandoned {
          // Removed while it was downloading: neither saved nor failed.
        } on ServerUnreachableException catch (error) {
          problem = error.message;
          serverGone = true;
        } on ServerException catch (error) {
          problem = error.message;
        }
        if (era != _era) return;

        state = state
            .copyWith(
              saved: {...state.saved, trackId: ?location},
              failed: {...state.failed, trackId: ?problem},
            )
            .withActive(null);

        if (serverGone) {
          // There is no point trying the rest; they fail the same way, and
          // asking for the album again later picks them up.
          final problemForRest = problem ?? '';
          state = state.copyWith(
            failed: {
              ...state.failed,
              for (final id in state.waiting) id: problemForRest,
            },
            waiting: const [],
          );
        }
      }
    } finally {
      _working = false;
    }
  }

  Future<Uri> _download(String trackId, int era) async {
    final api = ref.read(serverApiProvider);
    final request = http.Request('GET', api.streamUrl(trackId))
      ..headers.addAll(api.authHeaders);

    final http.StreamedResponse response;
    try {
      response = await ref
          .read(httpClientProvider)
          .send(request)
          .timeout(_connectTimeout);
    } on TimeoutException {
      throw const ServerUnreachableException(
        'The server did not answer in time.',
      );
    } on http.ClientException {
      throw const ServerUnreachableException('Could not reach the server.');
    }
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw ServerException(
        'The server answered with HTTP ${response.statusCode}.',
      );
    }

    final total = response.contentLength;
    var received = 0;
    var shownPercent = -1;
    final counted = response.stream.map((chunk) {
      if (era != _era || _cancelled.contains(trackId)) throw const _Abandoned();
      received += chunk.length;
      if (total != null && total > 0) {
        // Only announce whole percentage points, or every chunk of a large
        // file would redraw the screen.
        final percent = received * 100 ~/ total;
        if (percent != shownPercent) {
          shownPercent = percent;
          state = state.withActive(trackId, received / total);
        }
      }
      return chunk;
    });

    final Uri location;
    try {
      location = await _store.saveAudio(
        trackId,
        counted,
        extension: _extensionFor(response.headers['content-type']),
      );
    } on http.ClientException {
      throw const ServerUnreachableException(
        'The connection was lost during the download.',
      );
    }
    if (total != null && received != total) {
      await _store.removeTrack(trackId);
      throw const ServerUnreachableException(
        'The connection was lost during the download.',
      );
    }
    if (_cancelled.contains(trackId)) {
      await _store.removeTrack(trackId);
      throw const _Abandoned();
    }
    return location;
  }

  /// The file extension for what the server says the audio is.
  static String _extensionFor(String? contentType) =>
      switch (contentType?.split(';').first.trim().toLowerCase()) {
        'audio/flac' => 'flac',
        'audio/mpeg' => 'mp3',
        'audio/mp4' => 'm4a',
        'audio/aac' => 'aac',
        'audio/ogg' => 'ogg',
        'audio/wav' => 'wav',
        'audio/aiff' => 'aiff',
        _ => 'audio',
      };
}

/// Thrown inside a download to stop it because it is no longer wanted.
class _Abandoned implements Exception {
  const _Abandoned();
}
