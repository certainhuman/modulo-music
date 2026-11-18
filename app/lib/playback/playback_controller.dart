import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_engine.dart';

export 'package:modulo/playback/playback_engine.dart' show Repeat;
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';

/// A track in the play queue, with what the player shows alongside it.
class QueueItem {
  const QueueItem({
    required this.track,
    required this.albumTitle,
    this.albumId,
    this.recording,
    this.albumMusicbrainzId,
  });

  /// A song to play next that the server may not have added yet: it adds
  /// it when it starts to stream, and the controller then swaps in the
  /// real track.
  QueueItem.upcoming(
    Upcoming upcoming, {
    required this.albumTitle,
    this.albumMusicbrainzId,
  }) : track = Track(
         id: 'recording:${upcoming.musicbrainzId}',
         title: upcoming.title,
         duration: upcoming.duration,
         artists: upcoming.artists.isNotEmpty
             ? upcoming.artists
             : [ArtistCredit(name: upcoming.artist)],
         renditions: const [],
       ),
       albumId = null,
       recording = upcoming.musicbrainzId;

  /// From a track in a list of the person's own, such as a playlist.
  QueueItem.listed(ListedTrack listed)
    : track = listed.track,
      albumTitle = listed.album?.title ?? '',
      albumId = listed.album?.id,
      recording = null,
      albumMusicbrainzId = null;

  final Track track;

  /// Empty for a track that is on no album.
  final String albumTitle;
  final String? albumId;

  /// For a song not yet added: its MusicBrainz recording.
  final String? recording;

  /// The album's MusicBrainz release group, for an album not in the
  /// catalog: what its cover is found by.
  final String? albumMusicbrainzId;

  /// The cover of its album.
  ArtSource? get art => switch ((albumId, albumMusicbrainzId)) {
    (final id?, _) => ArtSource.album(id),
    (null, final musicbrainzId?) => ArtSource.releaseGroup(musicbrainzId),
    _ => null,
  };

  /// Whether [track] only stands in for a song not yet added.
  bool get isUpcoming => recording != null;

  /// The track as favourites and playlists hold one.
  ListedTrack get listed => ListedTrack(
    track: track,
    album: switch (albumId) {
      final id? => AlbumRef(id: id, title: albumTitle),
      null => null,
    },
  );
}

class PlaybackState {
  const PlaybackState({
    this.queue = const [],
    this.index = 0,
    this.playing = false,
    this.duration = Duration.zero,
    this.error,
    this.repeat = Repeat.off,
    this.shuffled = false,
  });

  final List<QueueItem> queue;
  final int index;
  final bool playing;

  /// What happens at the end of a track.
  final Repeat repeat;

  /// Whether what is up next was put in a random order.
  final bool shuffled;

  /// Length of the current track; zero until it is known.
  final Duration duration;

  /// The most recent playback failure, until something else is played.
  final String? error;

  QueueItem? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  bool get hasPrevious => index > 0;

  /// Whether there is a track to go on to: after this one, or the first
  /// again when repeating them all.
  bool get hasNext =>
      index < queue.length - 1 || (repeat == Repeat.all && queue.isNotEmpty);

  /// What plays after the current track, in order.
  List<QueueItem> get upNext =>
      index + 1 < queue.length ? queue.sublist(index + 1) : const [];

  PlaybackState copyWith({
    List<QueueItem>? queue,
    int? index,
    bool? playing,
    Duration? duration,
    String? error,
    bool clearError = false,
    Repeat? repeat,
    bool? shuffled,
  }) => PlaybackState(
    queue: queue ?? this.queue,
    index: index ?? this.index,
    playing: playing ?? this.playing,
    duration: duration ?? this.duration,
    error: clearError ? null : error ?? this.error,
    repeat: repeat ?? this.repeat,
    shuffled: shuffled ?? this.shuffled,
  );
}

/// The time now. Replaced in tests.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final playbackEngineProvider = Provider<PlaybackEngine>((ref) {
  final engine = MediaKitEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

/// Position within the current track. Kept apart from [PlaybackState]
/// because it changes several times a second.
final playbackPositionProvider = StreamProvider<Duration>(
  (ref) => ref.watch(playbackEngineProvider).position,
);

/// The recording being started, from a search or an album looked at, while
/// the server makes sure it can be played.
final startingProvider = NotifierProvider<Starting, String?>(Starting.new);

class Starting extends Notifier<String?> {
  @override
  String? build() => null;

  void start(String musicbrainzId) => state = musicbrainzId;

  /// Done with [musicbrainzId], unless another has been started since.
  void done(String musicbrainzId) {
    if (state == musicbrainzId) state = null;
  }
}

final playbackProvider = NotifierProvider<PlaybackController, PlaybackState>(
  PlaybackController.new,
);

/// Owns the play queue. It turns what people do, in the app or through the
/// operating system's media controls, into engine calls, and keeps the
/// system informed of what is playing.
class PlaybackController extends Notifier<PlaybackState> {
  /// Pressing "previous" this far into a track restarts it instead of going
  /// to the track before, as music players conventionally do.
  static const restartThreshold = Duration(seconds: 3);

  late PlaybackEngine _engine;
  late SystemMediaSession _system;
  Duration _position = Duration.zero;

  /// What the system was last told, to avoid telling it the same again.
  NowPlayingInfo? _published;

  /// The cover file to show the system for the track [_artworkOf], once
  /// found.
  Uri? _artwork;
  String? _artworkOf;

  /// How wide a cover the system is given.
  static const _artworkSize = 500;

  /// Finds the cover of what is playing, for the system to show, if that
  /// is not done already.
  void _findArtwork(QueueItem current) {
    final trackId = current.track.id;
    if (_artworkOf == trackId) return;
    _artworkOf = trackId;
    _artwork = null;
    final art = current.art;
    if (art == null) return;
    ref
        .read(artCacheProvider)
        .fileOf(art, _artworkSize)
        .then((file) {
          if (!ref.mounted || _artworkOf != trackId || file == null) return;
          _artwork = file;
          _publish();
        })
        .catchError((Object error) {
          developer.log(
            'Could not find the cover to show',
            name: 'modulo.system',
            error: error,
          );
        });
  }

  /// The gain last given to the engine, in dB.
  double? _gain;

  /// How long the current track has been listened to, counting only time
  /// that played through, not jumps made by seeking.
  Duration _listened = Duration.zero;

  /// When the current track began playing.
  DateTime? _startedAt;

  /// Whether the current track's play has been recorded.
  bool _counted = false;

  /// The place in the queue of the track the failure shown is about.
  int? _errorIndex;

  /// Set when the system asks playback to stop, for example when the
  /// Android notification is dismissed. Until something plays again, the
  /// system is told that nothing is playing, although the queue remains.
  bool _stopped = false;

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    _system = ref.watch(systemMediaSessionProvider);
    final subscriptions = <StreamSubscription<void>>[
      _engine.playing.listen((playing) {
        if (playing) _stopped = false;
        state = state.copyWith(playing: playing);
      }),
      _engine.duration.listen((duration) {
        state = state.copyWith(duration: duration);
      }),
      _engine.index.listen((index) {
        if (index != state.index && index >= 0 && index < state.queue.length) {
          _position = Duration.zero;
          state = state.copyWith(index: index, duration: Duration.zero);
          _startListening();
          unawaited(_level());
          unawaited(_settleUpcoming(index));
        }
      }),
      _engine.position.listen(_heard),
      _engine.errors.listen((error) {
        // The engine opens the next track a little early. If that fails it
        // says so then, about a track that is not playing, and tries again
        // when the track is reached, saying so again if it still fails.
        if (_aboutAnotherTrack(error)) {
          developer.log(
            'Could not open a track ahead of time: $error',
            name: 'modulo.playback',
          );
          return;
        }
        // When the engine could not open the server's address, it only names
        // the address; the server says why.
        final current = state.current;
        final unopened =
            current != null &&
            _fromServer(current) &&
            error.contains(_urlOf(current).toString());
        state = state.copyWith(
          error: unopened ? 'The server could not send it.' : error,
        );
        _errorIndex = state.index;
        if (unopened) unawaited(_explain(state.index));
      }),
      _system.commands.listen((command) => unawaited(_obey(command))),
    ];
    listenSelf((_, _) => _publish());
    ref.listen(levelingProvider, (_, _) => unawaited(_level()));
    ref.onDispose(() {
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return const PlaybackState();
  }

  /// Plays [album] starting at the track with [startTrackId].
  Future<void> playAlbum(AlbumDetail album, {required String startTrackId}) {
    final items = [
      for (final entry in album.tracks)
        QueueItem(
          track: entry.track,
          albumTitle: album.album.title,
          albumId: album.album.id,
        ),
    ];
    return playList(
      items,
      startAt: items.indexWhere((item) => item.track.id == startTrackId),
    );
  }

  /// Plays a whole album from its first track that can be played, or all
  /// of it in a random order. Returns whether anything could be.
  Future<bool> playWholeAlbum(AlbumDetail album, {bool shuffle = false}) async {
    final items = [
      for (final entry in album.tracks)
        QueueItem(
          track: entry.track,
          albumTitle: album.album.title,
          albumId: album.album.id,
        ),
    ];
    if (shuffle) items.shuffle(_random);
    final canPlay = _canPlay();
    final start = items.indexWhere(canPlay);
    if (start < 0) return false;
    await playList(items, startAt: start);
    return true;
  }

  final _random = math.Random();

  /// Whether a track can be played now.
  bool Function(QueueItem) _canPlay() {
    final downloads = ref.read(downloadsProvider);
    final online = ref.read(onlineProvider);
    // Without audio of its own, a track can still be streamed from a
    // source, while the server is there and can.
    final streaming = ref.read(canStreamProvider);
    return (item) =>
        downloads.isSaved(item.track.id) ||
        (online && (item.track.isPlayable || streaming));
  }

  /// Plays [items] in order, starting with the one at [startAt].
  ///
  /// Not all of them need be playable. Tracks saved on this device play
  /// from there. The rest are streamed, so they are only queued while the
  /// server can be reached, and tracks the server has no audio for are
  /// never queued. If the one at [startAt] cannot be played, nothing is.
  Future<void> playList(List<QueueItem> items, {required int startAt}) async {
    if (startAt < 0 || startAt >= items.length) return;
    final canPlay = _canPlay();
    if (!canPlay(items[startAt])) return;

    final queue = items.where(canPlay).toList();
    // By place in the list, not by track: a playlist can hold a track twice.
    startAt = items.take(startAt).where(canPlay).length;

    final server = ref.read(serverApiProvider);
    _position = Duration.zero;
    _stopped = false;
    _unshuffled = null;
    state = PlaybackState(queue: queue, index: startAt, repeat: state.repeat);
    _startListening();
    // Before opening, so the first track starts at its own level.
    await _level();
    await _engine.open(
      [for (final item in queue) _urlOf(item)],
      startAt: startAt,
      // Only the streamed items use these; local files need no sign-in.
      headers: server.authHeaders,
    );
    // Opening a new queue may set the engine's own back.
    if (state.repeat != Repeat.off) await _engine.setRepeat(state.repeat);
  }

  // --- The queue -------------------------------------------------------------

  /// What was up next before it was shuffled, to put it back in that order.
  List<QueueItem>? _unshuffled;

  /// Puts [items] into the queue as [enqueue] does, and says so in [say]:
  /// that [what] plays next or was added, or that none of it can be played
  /// now.
  Future<void> enqueueAndSay(
    List<QueueItem> items, {
    required bool next,
    required String what,
    required void Function(String message) say,
  }) async {
    final wasPlaying = state.queue.isNotEmpty;
    final added = await enqueue(items, next: next);
    if (added == 0) {
      say('Nothing of "$what" can be played now.');
    } else if (wasPlaying) {
      say(next ? 'Playing "$what" next.' : 'Added "$what" to the queue.');
    }
  }

  /// Puts [items] into the queue: right after what is playing if [next],
  /// and otherwise at the end. With nothing playing, they start playing.
  /// Those that cannot be played now are left out. Returns how many went
  /// in.
  Future<int> enqueue(List<QueueItem> items, {required bool next}) async {
    final playable = items.where(_canPlay()).toList();
    if (playable.isEmpty) return 0;
    if (state.queue.isEmpty) {
      await playList(playable, startAt: 0);
      return playable.length;
    }
    final at = next ? state.index + 1 : state.queue.length;
    state = state.copyWith(
      queue: [...state.queue.take(at), ...playable, ...state.queue.skip(at)],
    );
    _unshuffled?.addAll(playable);
    final headers = ref.read(serverApiProvider).authHeaders;
    for (final (offset, item) in playable.indexed) {
      await _engine.insert(at + offset, _urlOf(item), headers: headers);
    }
    return playable.length;
  }

  /// Moves the track at [from] in the queue to [to], as
  /// `queue.insert(to, queue.removeAt(from))` would. What is playing keeps
  /// playing.
  Future<void> moveInQueue(int from, int to) async {
    final length = state.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final current = state.current;
    final queue = [...state.queue];
    queue.insert(to, queue.removeAt(from));
    state = state.copyWith(
      queue: queue,
      index: queue.indexWhere((item) => identical(item, current)),
    );
    await _engine.move(from, to);
  }

  /// Takes the track at [index] out of the queue. Not the one playing.
  Future<void> removeFromQueue(int index) async {
    if (index == state.index || index < 0 || index >= state.queue.length) {
      return;
    }
    final removed = state.queue[index];
    state = state.copyWith(
      queue: [...state.queue]..removeAt(index),
      index: index < state.index ? state.index - 1 : state.index,
    );
    _unshuffled?.removeWhere((item) => identical(item, removed));
    await _engine.remove(index);
  }

  /// Takes everything after what is playing out of the queue.
  Future<void> clearUpNext() async {
    final last = state.queue.length - 1;
    if (last <= state.index) return;
    final keep = state.index + 1;
    state = state.copyWith(queue: state.queue.sublist(0, keep));
    _unshuffled = _unshuffled == null ? null : [];
    for (var index = last; index >= keep; index--) {
      await _engine.remove(index);
    }
  }

  /// Plays the track at [index] in the queue from its start.
  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    if (index == state.index) {
      await seek(Duration.zero);
      await _engine.play();
      return;
    }
    await _engine.jump(index);
  }

  /// Puts what is up next in a random order, or back in the order it was.
  Future<void> toggleShuffle() async {
    final upNext = state.upNext;
    final List<QueueItem> order;
    if (state.shuffled) {
      // As it was, with whatever has been added since after it.
      final before = _unshuffled ?? const [];
      order = [
        for (final item in before)
          if (upNext.any((next) => identical(next, item))) item,
        for (final item in upNext)
          if (!before.any((was) => identical(was, item))) item,
      ];
      _unshuffled = null;
    } else {
      _unshuffled = [...upNext];
      order = [...upNext]..shuffle(_random);
    }
    state = state.copyWith(shuffled: !state.shuffled);
    await _reorderUpNext(order);
  }

  /// Puts what is up next in [order], one move at a time, as the engine
  /// takes them.
  Future<void> _reorderUpNext(List<QueueItem> order) async {
    final start = state.index + 1;
    for (final (offset, item) in order.indexed) {
      final to = start + offset;
      final from = state.queue.indexWhere((queued) => identical(queued, item));
      if (from < 0 || from == to) continue;
      await moveInQueue(from, to);
    }
  }

  /// Goes from not repeating, to repeating everything, to repeating the
  /// track, and back.
  Future<void> cycleRepeat() async {
    final repeat = switch (state.repeat) {
      Repeat.off => Repeat.all,
      Repeat.all => Repeat.one,
      Repeat.one => Repeat.off,
    };
    state = state.copyWith(repeat: repeat);
    await _engine.setRepeat(repeat);
  }

  /// Whether [item] plays from the server, rather than from this device.
  bool _fromServer(QueueItem item) =>
      ref.read(downloadsProvider).saved[item.track.id] == null;

  /// Asks the server why it would not send the track at [index], and says
  /// so, if that track's failure is still what is shown.
  Future<void> _explain(int index) async {
    final item = state.queue.elementAtOrNull(index);
    if (item == null) return;
    final reason = await ref.read(serverApiProvider).whyNotSent(_urlOf(item));
    if (reason == null || !ref.mounted) return;
    if (state.error != null && _errorIndex == index) {
      state = state.copyWith(error: reason);
    }
  }

  /// Whether the engine's [error] names the address of a track in the queue
  /// other than the one playing.
  bool _aboutAnotherTrack(String error) {
    final current = state.current;
    if (current == null || error.contains(_urlOf(current).toString())) {
      return false;
    }
    return state.queue.any((item) => error.contains(_urlOf(item).toString()));
  }

  /// Where [item] plays from: the device, the server, or for a song not
  /// yet added, the server's stream of the recording.
  Uri _urlOf(QueueItem item) {
    final server = ref.read(serverApiProvider);
    final recording = item.recording;
    return ref.read(downloadsProvider).saved[item.track.id] ??
        (recording != null
            ? server.listenUrl(recording)
            : server.streamUrl(item.track.id));
  }

  /// Plays a song found in a search at once, the server adding it as a
  /// song on its own, then queues the rest of its album after it.
  ///
  /// The server first makes sure it can be played: if it cannot, this
  /// throws saying why, and what was playing carries on.
  Future<void> playFound(TrackSearchResult found) async {
    final server = ref.read(serverApiProvider);
    final starting = ref.read(startingProvider.notifier)
      ..start(found.musicbrainzId);
    try {
      await server.ready(found.musicbrainzId);
      final track = await server.listen(found.musicbrainzId);
      final album = found.album;
      await playList([
        QueueItem(
          track: track,
          albumTitle: album?.title ?? '',
          albumId: album?.catalogId,
          albumMusicbrainzId: album?.musicbrainzId,
        ),
      ], startAt: 0);
      // Finding the rest takes MusicBrainz a moment, so the song is not
      // kept waiting for it.
      unawaited(_queueRestOfAlbum(found, track));
    } finally {
      starting.done(found.musicbrainzId);
    }
  }

  /// Queues the songs after [found] on its album, behind [track], which
  /// is [found] as added.
  Future<void> _queueRestOfAlbum(TrackSearchResult found, Track track) async {
    final album = found.album;
    if (album == null || !ref.mounted) return;
    final server = ref.read(serverApiProvider);
    try {
      final rest = await server.upNext(
        found.musicbrainzId,
        album.musicbrainzId,
      );
      // Something else may have been played meanwhile.
      if (!ref.mounted ||
          state.queue.length != 1 ||
          state.current?.track.id != track.id) {
        return;
      }
      await append([
        for (final upcoming in rest)
          QueueItem.upcoming(
            upcoming,
            albumTitle: album.title,
            albumMusicbrainzId: album.musicbrainzId,
          ),
      ]);
    } on ServerException catch (error, stackTrace) {
      developer.log(
        'Could not find what comes after a song',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Plays an album looked at without adding it, from the track at
  /// [startAt]. Each song streams by its recording, and the server adds it
  /// as a song on its own as it starts.
  ///
  /// The server first makes sure the one tapped can be played: if it
  /// cannot, this throws saying why, and what was playing carries on.
  Future<void> playPreview(AlbumPreview album, {required int startAt}) async {
    final tapped = album.tracks.elementAtOrNull(startAt);
    if (tapped == null) return;
    final starting = ref.read(startingProvider.notifier)
      ..start(tapped.musicbrainzId);
    try {
      await ref.read(serverApiProvider).ready(tapped.musicbrainzId);
      await playList([
        for (final track in album.tracks)
          QueueItem.upcoming(
            track.upcoming,
            albumTitle: album.title,
            albumMusicbrainzId: album.musicbrainzId,
          ),
      ], startAt: startAt);
      // The one it starts with is added as it starts, like the rest.
      if (state.current?.recording == tapped.musicbrainzId) {
        unawaited(_settleUpcoming(state.index));
      }
    } finally {
      starting.done(tapped.musicbrainzId);
    }
  }

  /// Adds [items] to the end of the queue.
  Future<void> append(List<QueueItem> items) async {
    if (items.isEmpty || state.queue.isEmpty) return;
    state = state.copyWith(queue: [...state.queue, ...items]);
    await _engine.append([
      for (final item in items) _urlOf(item),
    ], headers: ref.read(serverApiProvider).authHeaders);
  }

  /// When a song not yet added starts, the server adds it as it streams.
  /// The real track is swapped in, so it can be made a favourite, put in
  /// a playlist and counted as played.
  Future<void> _settleUpcoming(int index) async {
    final item = state.queue.elementAtOrNull(index);
    final recording = item?.recording;
    if (item == null || recording == null) return;
    try {
      final track = await ref.read(serverApiProvider).listen(recording);
      if (!ref.mounted) return;
      final queue = [...state.queue];
      if (index >= queue.length || queue[index].recording != recording) return;
      final settled = QueueItem(
        track: track,
        albumTitle: item.albumTitle,
        albumMusicbrainzId: item.albumMusicbrainzId,
      );
      queue[index] = settled;
      final unshuffled = _unshuffled;
      if (unshuffled != null) {
        final at = unshuffled.indexWhere((was) => identical(was, item));
        if (at >= 0) unshuffled[at] = settled;
      }
      state = state.copyWith(queue: queue);
    } on ServerException catch (error) {
      developer.log(
        'Could not add a song as it played',
        name: 'modulo.playback',
        error: error,
      );
    }
  }

  /// Stops playing and empties the queue, as when signing out.
  Future<void> stop() async {
    await _engine.stop();
    _position = Duration.zero;
    _unshuffled = null;
    state = PlaybackState(repeat: state.repeat);
  }

  Future<void> togglePlaying() =>
      state.playing ? _engine.pause() : _engine.play();

  Future<void> next() async {
    if (state.hasNext) await _engine.next();
  }

  Future<void> previous() async {
    if (_position > restartThreshold || !state.hasPrevious) {
      await seek(Duration.zero);
    } else {
      await _engine.previous();
    }
  }

  Future<void> seek(Duration position) async {
    await _engine.seek(position);
    _position = position;
    _publish(positionJumped: true);
  }

  /// Has the engine play the current track at the loudness chosen in
  /// settings, if it is not already.
  ///
  /// The engine moves on to the next track by itself and says so a moment
  /// later, so the first instant of a track can play at the previous track's
  /// level.
  Future<void> _level() async {
    final current = state.current;
    if (current == null) return;
    final gain = ref
        .read(levelingProvider)
        .gainFor(_renditionOf(current.track));
    if (gain == _gain) return;
    _gain = gain;
    try {
      await _engine.setGain(gain);
    } on Object catch (error, stackTrace) {
      developer.log(
        'Could not set the playback gain',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Plays shorter than this are not recorded.
  static const shortestCounted = Duration(seconds: 30);

  /// A play is recorded after half the track, or this much of it, has been
  /// heard, whichever comes first.
  static const enoughToCount = Duration(minutes: 4);

  void _startListening() {
    _listened = Duration.zero;
    _startedAt = ref.read(clockProvider)();
    _counted = false;
  }

  /// Notes a new position. Time that passed while playing counts as heard;
  /// a jump, from seeking, does not.
  void _heard(Duration position) {
    // A failure is over once another track plays.
    if (state.error != null &&
        state.index != _errorIndex &&
        state.playing &&
        position > Duration.zero) {
      state = state.copyWith(clearError: true);
    }
    final step = position - _position;
    _position = position;
    if (!state.playing || step <= Duration.zero) return;
    if (step > const Duration(seconds: 2)) return;
    _listened += step;
    _countIfHeardEnough();
  }

  void _countIfHeardEnough() {
    final current = state.current;
    final startedAt = _startedAt;
    if (_counted || current == null || startedAt == null) return;
    // Not added yet, so there is nothing to count it against; it will be
    // in a moment.
    if (current.isUpcoming) return;
    final length = state.duration > Duration.zero
        ? state.duration
        : current.track.duration;
    if (length != null && length < shortestCounted) return;
    final enough = length == null || length ~/ 2 > enoughToCount
        ? enoughToCount
        : length ~/ 2;
    if (_listened < enough) return;
    _counted = true;
    unawaited(
      ref
          .read(outboxProvider.notifier)
          .add(
            PlayReport(
              trackId: current.track.id,
              playedAt: startedAt.toUtc(),
              listened: _listened,
            ),
          ),
    );
  }

  /// The rendition that plays for [track]: the one saved on this device if
  /// there is one, and otherwise the best the server has.
  Rendition? _renditionOf(Track track) {
    final downloads = ref.read(downloadsProvider);
    final saved = downloads.isSaved(track.id)
        ? downloads.renditions[track.id]
        : null;
    return track.renditions.where((r) => r.id == saved).firstOrNull ??
        track.renditions.firstOrNull;
  }

  Future<void> _obey(MediaCommand command) async {
    switch (command) {
      case Play():
        if (state.current != null) await _engine.play();
      case Pause():
        await _engine.pause();
      case Next():
        await next();
      case Previous():
        await previous();
      case SeekTo(:final position):
        await seek(position);
      case Stop():
        _stopped = true;
        await _engine.pause();
        _publish();
    }
  }

  /// Tells the system what is playing, if that has changed.
  ///
  /// The position moves all the time and the system tracks it by itself, so
  /// it is only sent along with another change or when it has
  /// [positionJumped] through a seek.
  void _publish({bool positionJumped = false}) {
    final current = state.current;
    if (current != null) _findArtwork(current);
    final info = current == null || _stopped
        ? null
        : NowPlayingInfo(
            id: current.track.id,
            title: current.track.title,
            artist: current.track.artist,
            album: current.albumTitle,
            playing: state.playing,
            hasNext: state.hasNext,
            position: _position,
            // The engine learns the length a moment after a track starts;
            // until then, use what the catalog says.
            duration: state.duration > Duration.zero
                ? state.duration
                : current.track.duration,
            artwork: _artwork,
          );

    if (info == null && _published == null) return;
    if (!positionJumped && (info?.sameExceptPosition(_published) ?? false)) {
      return;
    }
    _published = info;
    unawaited(
      _system.publish(info).catchError((Object error, StackTrace stackTrace) {
        developer.log(
          'Could not update the system media controls',
          name: 'modulo.system',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
  }
}
