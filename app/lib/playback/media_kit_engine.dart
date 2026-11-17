import 'dart:math' as math;

import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/playback_engine.dart';

/// Plays audio through media_kit, which wraps libmpv on every platform.
class MediaKitEngine implements PlaybackEngine {
  final Player _player = Player();

  /// Whether libmpv has the `volume-gain` property (mpv 0.38 and later),
  /// once known. Without it, gain goes through the `volume` property.
  bool? _hasVolumeGain;

  /// The `volume` that plays [decibels] louder than the audio is. mpv's
  /// volume is a percentage on a cubic scale: 100 leaves audio as it is,
  /// and the signal is multiplied by (volume / 100)^3.
  static double volumeFor(double decibels) =>
      100 * math.pow(10, decibels / 60).toDouble();

  /// The gain, in dB, that [volume] plays at.
  static double decibelsOf(double volume) => volume <= 0
      ? double.negativeInfinity
      : 60 * math.log(volume / 100) / math.ln10;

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
  Future<void> setGain(double decibels) async {
    final mpv = _player.platform;
    if (mpv is! NativePlayer) return;
    if (_hasVolumeGain == null) {
      _hasVolumeGain = (await mpv.getProperty('volume-gain')).isNotEmpty;
      if (!_hasVolumeGain!) {
        // Room for the largest boost leveling asks for, 12 dB.
        await mpv.setProperty('volume-max', '400');
      }
    }
    if (_hasVolumeGain!) {
      await mpv.setProperty('volume-gain', decibels.toStringAsFixed(2));
    } else {
      await mpv.setProperty('volume', volumeFor(decibels).toStringAsFixed(3));
    }
  }

  /// The gain libmpv is applying now, in dB, for tests.
  Future<double?> appliedGain() async {
    final mpv = _player.platform;
    if (mpv is! NativePlayer) return null;
    if (_hasVolumeGain ?? true) {
      return double.tryParse(await mpv.getProperty('volume-gain'));
    }
    final volume = double.tryParse(await mpv.getProperty('volume'));
    return volume == null ? null : decibelsOf(volume);
  }

  /// libmpv's version, for tests.
  Future<String> mpvVersion() async {
    final mpv = _player.platform;
    return mpv is NativePlayer ? mpv.getProperty('mpv-version') : '';
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}
