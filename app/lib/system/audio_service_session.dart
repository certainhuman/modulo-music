import 'dart:async';

import 'package:audio_service/audio_service.dart' as service;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:modulo/system/background_presence.dart';
import 'package:modulo/system/system_media_session.dart';

/// Media controls through the audio_service plugin: the notification, lock
/// screen and headset buttons on Android, Now Playing on macOS, MPRIS on
/// Linux, and in a web browser its Media Session.
///
/// On Android this is also what makes background playback possible. The
/// plugin runs a foreground service for as long as something is playing or
/// paused, and Android keeps the app alive while that service runs.
class AudioServiceSession implements SystemMediaSession {
  AudioServiceSession._(this._handler, this._commands, this._audioFocus);

  final _Handler _handler;
  final StreamController<MediaCommand> _commands;

  /// Android's audio focus; `null` on platforms that have no such thing.
  final AudioSession? _audioFocus;

  bool _playing = false;

  /// Whether the playback service has had music since it last had none,
  /// which on Android keeps it in the foreground, paused or playing.
  bool _loaded = false;

  static final _android =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Whether playback was stopped by an interruption, such as a phone call,
  /// and should pick up again when the interruption ends.
  bool _resumeAfterInterruption = false;

  static Future<AudioServiceSession> start() async {
    final commands = StreamController<MediaCommand>.broadcast();
    final handler = await service.AudioService.init(
      builder: () => _Handler(commands),
      config: const service.AudioServiceConfig(
        androidNotificationChannelId: 'com.modulomusic.modulo.playback',
        androidNotificationChannelName: 'Playback',
        // The status bar shows only an icon's shape, so the launcher
        // icon, a full square, would be a white block there.
        androidNotificationIcon: 'drawable/ic_stat_modulo',
        // Stay a foreground service while paused. Android 12 and later
        // refuse to let a backgrounded app start one again, so leaving the
        // foreground on pause would break resuming from the notification.
        androidStopForegroundOnPause: false,
      ),
    );

    AudioSession? audioFocus;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      audioFocus = await AudioSession.instance;
      await audioFocus.configure(const AudioSessionConfiguration.music());
    }
    final session = AudioServiceSession._(handler, commands, audioFocus);
    session._followAudioFocus();
    return session;
  }

  @override
  Stream<MediaCommand> get commands => _commands.stream;

  /// Turns what Android tells every well-behaved audio app into commands.
  void _followAudioFocus() {
    final audioFocus = _audioFocus;
    if (audioFocus == null) return;

    // Headphones were unplugged or disconnected: do not carry on out loud.
    audioFocus.becomingNoisyEventStream.listen((_) {
      _commands.add(const Pause());
    });

    audioFocus.interruptionEventStream.listen((event) {
      // Being asked to duck (a navigation prompt, say) is left to the
      // system, which lowers the volume by itself.
      if (event.type == AudioInterruptionType.duck) return;
      if (event.begin) {
        _resumeAfterInterruption = _playing;
        _commands.add(const Pause());
      } else {
        // Only a temporary interruption hands playback back. After a
        // lasting one, such as another music app starting, stay paused.
        if (_resumeAfterInterruption &&
            event.type == AudioInterruptionType.pause) {
          _commands.add(const Play());
        }
        _resumeAfterInterruption = false;
      }
    });
  }

  @override
  Future<void> publish(NowPlayingInfo? nowPlaying) async {
    final startedPlaying = (nowPlaying?.playing ?? false) && !_playing;
    _playing = nowPlaying?.playing ?? false;

    if (nowPlaying == null) {
      if (_loaded && _android) {
        // First, while the playback service still holds the app.
        await AndroidPresence.audio(false);
      }
      _loaded = false;
      _handler.mediaItem.add(null);
      _handler.playbackState.add(service.PlaybackState());
      return;
    }

    _handler.mediaItem.add(
      service.MediaItem(
        id: nowPlaying.id,
        title: nowPlaying.title,
        artist: nowPlaying.artist,
        album: nowPlaying.album,
        duration: nowPlaying.duration,
        artUri: nowPlaying.artwork,
      ),
    );
    final controls = [
      service.MediaControl.skipToPrevious,
      if (nowPlaying.playing)
        service.MediaControl.pause
      else
        service.MediaControl.play,
      if (nowPlaying.hasNext) service.MediaControl.skipToNext,
    ];
    _handler.playbackState.add(
      service.PlaybackState(
        controls: controls,
        // The collapsed Android notification has room for three buttons.
        androidCompactActionIndices: [
          for (var index = 0; index < controls.length; index++) index,
        ],
        systemActions: const {service.MediaAction.seek},
        processingState: service.AudioProcessingState.ready,
        playing: nowPlaying.playing,
        updatePosition: nowPlaying.position,
      ),
    );

    if (startedPlaying && !_loaded) {
      _loaded = true;
      if (_android) unawaited(AndroidPresence.audio(true));
    }
    if (startedPlaying) {
      // Ask Android for the audio focus. If it says no, for instance during
      // a phone call, playback must not go on.
      final granted = await _audioFocus?.setActive(true) ?? true;
      if (!granted) _commands.add(const Refused());
    }
  }
}

/// Receives what the system asks for and passes it on as commands.
class _Handler extends service.BaseAudioHandler {
  _Handler(this._commands);

  final StreamController<MediaCommand> _commands;

  @override
  Future<void> play() async => _commands.add(const Play());

  @override
  Future<void> pause() async => _commands.add(const Pause());

  @override
  Future<void> skipToNext() async => _commands.add(const Next());

  @override
  Future<void> skipToPrevious() async => _commands.add(const Previous());

  @override
  Future<void> seek(Duration position) async => _commands.add(SeekTo(position));

  @override
  Future<void> stop() async {
    _commands.add(const Stop());
    await super.stop();
  }
}
