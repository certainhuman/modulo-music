import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/system_media_session.dart';

/// A track in the play queue, with what the player shows alongside it.
class QueueItem {
  const QueueItem({
    required this.track,
    required this.albumTitle,
    this.albumId,
  });

  /// From a track in a list of the person's own, such as a playlist.
  QueueItem.listed(ListedTrack listed)
    : track = listed.track,
      albumTitle = listed.album?.title ?? '',
      albumId = listed.album?.id;

  final Track track;

  /// Empty for a track that is on no album.
  final String albumTitle;
  final String? albumId;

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
  });

  final List<QueueItem> queue;
  final int index;
  final bool playing;

  /// Length of the current track; zero until it is known.
  final Duration duration;

  /// The most recent playback failure, until something else is played.
  final String? error;

  QueueItem? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  bool get hasPrevious => index > 0;

  bool get hasNext => index < queue.length - 1;

  PlaybackState copyWith({
    int? index,
    bool? playing,
    Duration? duration,
    String? error,
  }) => PlaybackState(
    queue: queue,
    index: index ?? this.index,
    playing: playing ?? this.playing,
    duration: duration ?? this.duration,
    error: error ?? this.error,
  );
}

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
        }
      }),
      _engine.position.listen((position) => _position = position),
      _engine.errors.listen((error) {
        state = state.copyWith(error: error);
      }),
      _system.commands.listen((command) => unawaited(_obey(command))),
    ];
    listenSelf((_, _) => _publish());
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

  /// Plays [items] in order, starting with the one at [startAt].
  ///
  /// Not all of them need be playable. Tracks saved on this device play
  /// from there. The rest are streamed, so they are only queued while the
  /// server can be reached, and tracks the server has no audio for are
  /// never queued. If the one at [startAt] cannot be played, nothing is.
  Future<void> playList(List<QueueItem> items, {required int startAt}) async {
    if (startAt < 0 || startAt >= items.length) return;
    final downloads = ref.read(downloadsProvider);
    final online = ref.read(onlineProvider);
    bool canPlay(QueueItem item) =>
        item.track.isPlayable && (online || downloads.isSaved(item.track.id));
    if (!canPlay(items[startAt])) return;

    final queue = items.where(canPlay).toList();
    // By place in the list, not by track: a playlist can hold a track twice.
    startAt = items.take(startAt).where(canPlay).length;

    final server = ref.read(serverApiProvider);
    _position = Duration.zero;
    _stopped = false;
    state = PlaybackState(queue: queue, index: startAt);
    await _engine.open(
      [
        for (final item in queue)
          downloads.saved[item.track.id] ?? server.streamUrl(item.track.id),
      ],
      startAt: startAt,
      // Only the streamed items use these; local files need no sign-in.
      headers: server.authHeaders,
    );
  }

  /// Stops playing and empties the queue, as when signing out.
  Future<void> stop() async {
    await _engine.stop();
    _position = Duration.zero;
    state = const PlaybackState();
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
