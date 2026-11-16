import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// A track in the play queue, with what the player shows alongside it.
class QueueItem {
  const QueueItem({required this.track, required this.albumTitle});

  final Track track;
  final String albumTitle;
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

/// Owns the play queue and turns what people do into engine calls.
class PlaybackController extends Notifier<PlaybackState> {
  /// Pressing "previous" this far into a track restarts it instead of going
  /// to the track before, as music players conventionally do.
  static const restartThreshold = Duration(seconds: 3);

  late PlaybackEngine _engine;
  Duration _position = Duration.zero;

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    final subscriptions = <StreamSubscription<void>>[
      _engine.playing.listen((playing) {
        state = state.copyWith(playing: playing);
      }),
      _engine.duration.listen((duration) {
        state = state.copyWith(duration: duration);
      }),
      _engine.index.listen((index) {
        if (index != state.index && index >= 0 && index < state.queue.length) {
          state = state.copyWith(index: index, duration: Duration.zero);
        }
      }),
      _engine.position.listen((position) => _position = position),
      _engine.errors.listen((error) {
        state = state.copyWith(error: error);
      }),
    ];
    ref.onDispose(() {
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return const PlaybackState();
  }

  /// Plays [album] starting at the track with [startTrackId]. Tracks the
  /// server has no audio for are left out of the queue.
  Future<void> playAlbum(
    AlbumDetail album, {
    required String startTrackId,
  }) async {
    final queue = [
      for (final entry in album.tracks)
        if (entry.track.isPlayable)
          QueueItem(track: entry.track, albumTitle: album.album.title),
    ];
    final startAt = queue.indexWhere((item) => item.track.id == startTrackId);
    if (startAt < 0) return;

    final server = ref.read(serverApiProvider);
    _position = Duration.zero;
    state = PlaybackState(queue: queue, index: startAt);
    await _engine.open([
      for (final item in queue) server.streamUrl(item.track.id),
    ], startAt: startAt);
  }

  Future<void> togglePlaying() =>
      state.playing ? _engine.pause() : _engine.play();

  Future<void> next() async {
    if (state.hasNext) await _engine.next();
  }

  Future<void> previous() async {
    if (_position > restartThreshold || !state.hasPrevious) {
      await _engine.seek(Duration.zero);
    } else {
      await _engine.previous();
    }
  }

  Future<void> seek(Duration position) => _engine.seek(position);
}
