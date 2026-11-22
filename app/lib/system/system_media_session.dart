import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the operating system should show as playing.
class NowPlayingInfo {
  const NowPlayingInfo({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.playing,
    required this.hasNext,
    required this.position,
    this.duration,
    this.artwork,
  });

  /// Identifies the track; changes exactly when the track does.
  final String id;
  final String title;
  final String artist;
  final String album;
  final bool playing;
  final bool hasNext;

  /// Where playback was when this was published. The system works out the
  /// position from then on by itself.
  final Duration position;

  /// `null` while the length of the track is not known.
  final Duration? duration;

  /// A file on the device with a picture to show beside it, such as its
  /// album's cover.
  final Uri? artwork;

  /// Whether [other] says the same thing apart from the position, which
  /// moves all the time and is not worth telling the system about again.
  bool sameExceptPosition(NowPlayingInfo? other) =>
      other != null &&
      id == other.id &&
      title == other.title &&
      artist == other.artist &&
      album == other.album &&
      playing == other.playing &&
      hasNext == other.hasNext &&
      duration == other.duration &&
      artwork == other.artwork;

  @override
  String toString() =>
      'NowPlayingInfo($title, ${playing ? 'playing' : 'paused'} at $position '
      'of $duration, hasNext: $hasNext)';
}

/// Something the operating system asks of playback: a media key, a button on
/// the lock screen or in a notification, a headset button, or the system
/// itself pausing for a phone call.
sealed class MediaCommand {
  const MediaCommand();
}

final class Play extends MediaCommand {
  const Play();
}

final class Pause extends MediaCommand {
  const Pause();
}

final class Next extends MediaCommand {
  const Next();
}

final class Previous extends MediaCommand {
  const Previous();
}

final class Stop extends MediaCommand {
  const Stop();
}

/// The system would not let playback start: Android refuses the audio focus
/// during a call, and to an app off screen without its playback service.
final class Refused extends MediaCommand {
  const Refused();

  static const message =
      "Android won't let Modulo play just now. It may have to be open on "
      'screen first.';
}

final class SeekTo extends MediaCommand {
  const SeekTo(this.position);

  final Duration position;
}

/// The operating system's view of playback: its media controls, lock screen
/// and notification, and on Android the service that keeps audio alive while
/// the app is in the background.
///
/// Each platform has its own implementation. Playback only talks to this
/// interface, and works without one.
abstract interface class SystemMediaSession {
  Stream<MediaCommand> get commands;

  /// Tells the system what is playing, or with `null` that nothing is.
  Future<void> publish(NowPlayingInfo? nowPlaying);
}

/// For platforms without media controls, and for tests.
class NoSystemMediaSession implements SystemMediaSession {
  const NoSystemMediaSession();

  @override
  Stream<MediaCommand> get commands => const Stream.empty();

  @override
  Future<void> publish(NowPlayingInfo? nowPlaying) async {}
}

/// Started before the app and supplied through an override in `main`.
final systemMediaSessionProvider = Provider<SystemMediaSession>(
  (ref) => const NoSystemMediaSession(),
);
