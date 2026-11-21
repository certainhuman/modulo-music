import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Whether this app can save music on the device it runs on. A web browser
/// cannot, so the web app shows no way to.
final downloadsAvailableProvider = Provider<bool>((ref) => true);

/// How far along the audio of one album is in being saved to this device.
class AlbumDownload {
  const AlbumDownload({
    required this.wanted,
    required this.saved,
    required this.inProgress,
    required this.failed,
    this.paused = false,
  });

  /// How many of the album's tracks the person asked to keep.
  final int wanted;
  final int saved;

  /// Whether any of them is downloading or waiting to.
  final bool inProgress;

  /// Whether any of them could not be downloaded.
  final bool failed;

  /// Whether downloading waits for the server to be back.
  final bool paused;

  bool get isWanted => wanted > 0;

  bool get isComplete => wanted > 0 && saved == wanted;
}

class DownloadsState {
  const DownloadsState({
    this.saved = const {},
    this.renditions = const {},
    this.wanted = const {},
    this.active,
    this.progress,
    this.waiting = const [],
    this.failed = const {},
    this.paused = false,
  });

  /// Where the audio of each saved track can be played from.
  final Map<String, Uri> saved;

  /// Which rendition each saved track's audio is, where known.
  final Map<String, String> renditions;

  /// The tracks the person asked to keep, by album.
  final Map<String, List<String>> wanted;

  /// What is being downloaded right now, if anything.
  final DownloadJob? active;

  /// How much of [active] has arrived, from 0 to 1, when the server said
  /// how much there is.
  final double? progress;

  /// Downloads queued behind [active], in order.
  final List<DownloadJob> waiting;

  /// Tracks that could not be downloaded, and why.
  final Map<String, String> failed;

  /// Whether downloading has stopped until the server is back.
  final bool paused;

  bool isSaved(String trackId) => saved.containsKey(trackId);

  /// The rendition that [trackId] plays from on this device: `null` if it
  /// is not saved here, or was saved before renditions were noted.
  String? renditionFor(String trackId) =>
      isSaved(trackId) ? renditions[trackId] : null;

  /// Whether [trackId] is being downloaded or waits to be.
  bool isQueued(String trackId) =>
      active?.trackId == trackId ||
      waiting.any((job) => job.trackId == trackId);

  AlbumDownload album(String albumId) {
    final tracks = wanted[albumId] ?? const <String>[];
    final inProgress = tracks.any(isQueued);
    return AlbumDownload(
      wanted: tracks.length,
      saved: tracks.where(saved.containsKey).length,
      inProgress: inProgress,
      failed: tracks.any(failed.containsKey),
      paused: inProgress && paused,
    );
  }

  DownloadsState copyWith({
    Map<String, Uri>? saved,
    Map<String, String>? renditions,
    Map<String, List<String>>? wanted,
    List<DownloadJob>? waiting,
    Map<String, String>? failed,
    bool? paused,
  }) => DownloadsState(
    saved: saved ?? this.saved,
    renditions: renditions ?? this.renditions,
    wanted: wanted ?? this.wanted,
    active: active,
    progress: progress,
    waiting: waiting ?? this.waiting,
    failed: failed ?? this.failed,
    paused: paused ?? this.paused,
  );

  DownloadsState withActive(DownloadJob? active, [double? progress]) =>
      DownloadsState(
        saved: saved,
        renditions: renditions,
        wanted: wanted,
        active: active,
        progress: progress,
        waiting: waiting,
        failed: failed,
        paused: paused,
      );
}

final downloadsProvider = NotifierProvider<Downloads, DownloadsState>(
  Downloads.new,
);

/// Saves albums' audio to this device, one track at a time, and remembers
/// which albums the person asked to keep.
///
/// Everything it is doing is saved as it goes, so a download interrupted by
/// a lost connection or a closed app carries on, from where it stopped, as
/// soon as the server can be reached again. When the server comes to have
/// better audio for a saved track, the better audio is downloaded too, and
/// replaces the old once it is complete.
class Downloads extends Notifier<DownloadsState> {
  /// The saved document that lists what is wanted, saved and queued.
  static const _document = 'downloads';

  late OfflineStore _store;
  late DownloadTransport _transport;

  /// Bumped whenever the account changes. A download that began under an
  /// earlier account notices and abandons its work.
  int _era = 0;

  /// The sign-in the downloads belong to.
  Object? _signIn;
  bool _working = false;

  /// Completes once what is already on the device has been read. Anything
  /// that changes the state waits for it, so it builds on the real picture.
  Future<void> _ready = Future.value();

  /// Tracks whose download should be abandoned.
  final _cancelled = <String>{};

  @override
  DownloadsState build() {
    _store = ref.watch(offlineStoreProvider);
    _transport = ref.watch(downloadTransportProvider);
    // Signing in or out replaces everything saved, so start again.
    final signIn = ref.watch(
      sessionProvider.select((session) => session.value?.identity),
    );
    // Signed out, or in as someone else: whatever was left downloading is
    // not for whoever comes next. (Signing in after starting up is not
    // that, and must not stop what went on while the app was closed.)
    if (_signIn != null && signIn != _signIn) unawaited(_transport.reset());
    _signIn = signIn;
    ref.listen(onlineProvider, (_, online) {
      if (online && state.paused) {
        state = state.copyWith(paused: false);
        unawaited(_work());
      }
    });
    final era = ++_era;
    // Work begun in this era stops when the provider goes, too.
    ref.onDispose(() => _era++);
    _ready = _load(era);
    return const DownloadsState();
  }

  Future<void> _load(int era) async {
    final finished = await _transport.collectFinished();
    final saved = await _store.savedTracks();
    final document = await _store.readDocument(_document);
    if (era != _era) return;

    final albums = document?['albums'];
    final renditions = <String, String>{
      if (document?['renditions'] case final Json known)
        for (final MapEntry(:key, :value) in known.entries)
          if (saved.containsKey(key)) key: value as String,
    };
    for (final done in finished) {
      saved[done.job.trackId] = done.location;
      renditions[done.job.trackId] = done.job.renditionId;
    }
    final finishedTracks = {for (final done in finished) done.job.trackId};
    state = state.copyWith(
      saved: saved,
      renditions: renditions,
      wanted: {
        if (albums is Json)
          for (final MapEntry(key: albumId, value: tracks) in albums.entries)
            albumId: [...(tracks as List<dynamic>).cast<String>()],
      },
      waiting: [
        if (document?['queue'] case final List<dynamic> queue)
          for (final item in queue)
            if (DownloadJob.fromJson(item as Json) case final job
                when !finishedTracks.contains(job.trackId) ||
                    renditions[job.trackId] != job.renditionId)
              job,
      ],
      failed: {
        if (document?['failed'] case final Json failed)
          for (final MapEntry(:key, :value) in failed.entries)
            key: value as String,
      },
    );
    if (finished.isNotEmpty) await _save();
    unawaited(_work());
  }

  Future<void> _save() => _store.writeDocument(_document, {
    'albums': state.wanted,
    'renditions': state.renditions,
    'queue': [
      if (state.active case final active?) active.toJson(),
      for (final job in state.waiting) job.toJson(),
    ],
    'failed': state.failed,
  });

  /// Keeps an album on this device: every track of it that the server has
  /// audio for. Calling it again retries whatever is still missing.
  Future<void> keepAlbum(AlbumDetail album) async {
    final jobs = [
      for (final entry in album.tracks) ?DownloadJob.best(entry.track),
    ];
    if (jobs.isEmpty) return;
    // Its cover too, so the album looks the same offline, and its lyrics.
    unawaited(
      ref.read(artCacheProvider).keep(ArtSource.album(album.album.id), 500),
    );
    unawaited(_keepLyrics(album));
    await _ready;

    final tracks = [for (final job in jobs) job.trackId];
    _cancelled.removeAll(tracks);
    state = state.copyWith(
      wanted: {...state.wanted, album.album.id: tracks},
      waiting: [
        ...state.waiting,
        for (final job in jobs)
          if (!state.isSaved(job.trackId) && !state.isQueued(job.trackId)) job,
      ],
      failed: {
        for (final entry in state.failed.entries)
          if (!tracks.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _save();
    unawaited(_work());
    unawaited(_keepLevels(jobs));
  }

  /// Keeps the levels of each track's audio on the device, for the bars
  /// behind the player: of the audio saved, or about to be. Those the
  /// server is still working out are fetched when the track next plays.
  Future<void> _keepLevels(List<DownloadJob> jobs) async {
    if (!ref.mounted) return;
    final levels = ref.read(levelsLibraryProvider);
    for (final job in jobs) {
      if (!ref.mounted) return;
      final rendition = state.isSaved(job.trackId)
          ? state.renditionFor(job.trackId)
          : job.renditionId;
      if (rendition != null) await levels.keep(job.trackId, rendition);
    }
  }

  /// Has each track's lyrics looked up, which keeps them on the device.
  /// Tracks without any, or that cannot be asked about now, are passed by.
  Future<void> _keepLyrics(AlbumDetail album) async {
    final library = ref.read(libraryRepositoryProvider);
    for (final entry in album.tracks) {
      if (!ref.mounted) return;
      try {
        await library.lyrics(entry.track.id);
      } on ServerException catch (error) {
        developer.log(
          'Could not keep the lyrics of a track',
          name: 'modulo.downloads',
          error: error,
        );
      }
    }
  }

  /// Looks at what the server now says about an album, and if it has
  /// better audio than what is saved for a track of it, downloads that. The
  /// saved audio stays playable until the better audio has arrived.
  Future<void> checkForNewer(AlbumDetail album) async {
    await _ready;
    if (!ref.mounted) return;
    final kept = state.wanted[album.album.id];
    if (kept == null) return;
    final newer = [
      for (final entry in album.tracks)
        if (DownloadJob.best(entry.track) case final best?
            when kept.contains(best.trackId) &&
                state.isSaved(best.trackId) &&
                !state.isQueued(best.trackId) &&
                // Audio saved before renditions were noted is left alone.
                state.renditions[best.trackId] != null &&
                state.renditions[best.trackId] != best.renditionId)
          best,
    ];
    if (newer.isEmpty) return;
    state = state.copyWith(waiting: [...state.waiting, ...newer]);
    await _save();
    unawaited(_work());
  }

  /// Removes an album's audio from this device. A track that another kept
  /// album also has stays.
  Future<void> removeAlbum(String albumId) async {
    final levels = ref.read(levelsLibraryProvider);
    await _ready;
    final tracks = state.wanted[albumId] ?? const <String>[];
    final wanted = {...state.wanted}..remove(albumId);
    final stillWanted = wanted.values.expand((ids) => ids).toSet();
    final unwanted = tracks.where((id) => !stillWanted.contains(id)).toSet();

    _cancelled.addAll(unwanted);
    final unwantedLevels = {
      for (final id in unwanted) ?state.renditions[id],
      for (final job in [?state.active, ...state.waiting])
        if (unwanted.contains(job.trackId)) job.renditionId,
    };
    state = state.copyWith(
      wanted: wanted,
      waiting: [
        for (final job in state.waiting)
          if (!unwanted.contains(job.trackId)) job,
      ],
      saved: {
        for (final entry in state.saved.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
      renditions: {
        for (final entry in state.renditions.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
      failed: {
        for (final entry in state.failed.entries)
          if (!unwanted.contains(entry.key)) entry.key: entry.value,
      },
    );
    await _save();
    for (final id in unwanted) {
      await _transport.cancel(id);
      await _store.removeTrack(id);
    }
    for (final rendition in unwantedLevels) {
      await levels.forget(rendition);
    }
  }

  /// Removes all saved audio.
  Future<void> removeAll() async {
    await _ready;
    for (final albumId in state.wanted.keys.toList()) {
      await removeAlbum(albumId);
    }
  }

  /// Downloads whatever is waiting, one track after another, until the
  /// queue is empty or the server cannot be reached.
  Future<void> _work() async {
    if (_working) return;
    _working = true;
    final era = _era;
    try {
      while (era == _era && !state.paused && state.waiting.isNotEmpty) {
        final job = state.waiting.first;
        state = state
            .copyWith(waiting: state.waiting.sublist(1))
            .withActive(job);
        await _transport.prepare(state.waiting);

        Uri? location;
        String? problem;
        DownloadJob? retry;
        var serverGone = false;
        try {
          location = await _transport.fetch(
            job,
            onProgress: (progress) {
              if (era == _era) state = state.withActive(job, progress);
            },
            isCancelled: () => era != _era || _cancelled.contains(job.trackId),
          );
        } on DownloadCancelled {
          // Removed while it was downloading: neither saved nor failed.
        } on RenditionGoneException {
          (retry, problem) = await _bestNow(job);
        } on ServerUnreachableException {
          serverGone = true;
        } on ServerException catch (error) {
          problem = error.message;
        }
        if (era != _era) return;
        if (_cancelled.contains(job.trackId)) {
          // Whatever arrived for it is not wanted either.
          if (location != null) await _store.removeTrack(job.trackId);
          location = null;
        }
        // Better audio in place of what was saved: its levels in place of
        // the old audio's too.
        final replaced = state.renditions[job.trackId];
        if (location != null &&
            replaced != null &&
            replaced != job.renditionId) {
          final levels = ref.read(levelsLibraryProvider);
          unawaited(
            levels
                .forget(replaced)
                .then((_) => levels.keep(job.trackId, job.renditionId)),
          );
        }

        state = state
            .copyWith(
              saved: {...state.saved, job.trackId: ?location},
              renditions: {
                ...state.renditions,
                if (location != null) job.trackId: job.renditionId,
              },
              failed: {...state.failed, job.trackId: ?problem},
              waiting: [if (serverGone) job, ?retry, ...state.waiting],
              paused: serverGone,
            )
            .withActive(null);
        await _save();
        if (serverGone && era == _era) {
          // Picked up again once the server is back.
          ref.read(onlineProvider.notifier).set(online: false);
        }
      }
    } finally {
      _working = false;
    }
  }

  /// What to download for a track whose rendition went: its best now, or
  /// why there is nothing.
  Future<(DownloadJob?, String?)> _bestNow(DownloadJob gone) async {
    const noAudio = 'The server no longer has audio for this track.';
    try {
      final track = await ref.read(serverApiProvider).track(gone.trackId);
      return switch (DownloadJob.best(track)) {
        // Said to be there, but not served: nothing to gain by asking again.
        final job? when job.renditionId == gone.renditionId => (null, noAudio),
        final job? => (job, null),
        null => (null, noAudio),
      };
    } on ServerException catch (error) {
      developer.log(
        'Could not look up a track whose audio went',
        name: 'modulo.downloads',
        error: error,
      );
      return (null, error.message);
    }
  }
}
