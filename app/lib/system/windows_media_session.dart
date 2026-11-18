import 'package:modulo/src/rust/api/media_controls.dart' as rust;
import 'package:modulo/system/system_media_session.dart';

/// Windows' media flyout, lock screen and media keys, driven through the
/// Rust bridge.
class WindowsMediaSession implements SystemMediaSession {
  WindowsMediaSession()
    : commands = rust.mediaControlsEvents().map(_toCommand).asBroadcastStream();

  @override
  final Stream<MediaCommand> commands;

  static MediaCommand _toCommand(rust.MediaControlEvent event) =>
      switch (event.control) {
        rust.MediaControl.play => const Play(),
        rust.MediaControl.pause => const Pause(),
        rust.MediaControl.next => const Next(),
        rust.MediaControl.previous => const Previous(),
        rust.MediaControl.stop => const Stop(),
        rust.MediaControl.seek => SeekTo(
          Duration(milliseconds: event.positionMs ?? 0),
        ),
      };

  @override
  Future<void> publish(NowPlayingInfo? nowPlaying) => rust.mediaControlsUpdate(
    nowPlaying: nowPlaying == null
        ? null
        : rust.NowPlaying(
            title: nowPlaying.title,
            artist: nowPlaying.artist,
            album: nowPlaying.album,
            playing: nowPlaying.playing,
            hasNext: nowPlaying.hasNext,
            positionMs: nowPlaying.position.inMilliseconds,
            durationMs: nowPlaying.duration?.inMilliseconds,
            artworkPath: switch (nowPlaying.artwork) {
              final file? when file.isScheme('file') => file.toFilePath(),
              _ => null,
            },
          ),
  );
}
