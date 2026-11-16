import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/playback_engine.dart';

/// Plays audio through media_kit, which wraps libmpv on every platform.
class MediaKitEngine implements PlaybackEngine {
  final Player _player = Player();

  @override
  Stream<bool> get playing => _player.stream.playing;

  @override
  Stream<Duration> get position => _player.stream.position;

  @override
  Stream<Duration> get duration => _player.stream.duration;

  @override
  Stream<int> get index =>
      _player.stream.playlist.map((playlist) => playlist.index).distinct();

  @override
  Stream<String> get errors => _player.stream.error;

  @override
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers = const {},
  }) => _player.open(
    Playlist([
      for (final url in queue) Media(url.toString(), httpHeaders: headers),
    ], index: startAt),
  );

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> next() => _player.next();

  @override
  Future<void> previous() => _player.previous();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}
