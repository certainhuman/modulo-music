import 'dart:async';
import 'dart:math' as math;

import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/playback_engine.dart';

/// Plays audio through media_kit, which wraps libmpv on every platform.
class MediaKitEngine implements PlaybackEngine {
  MediaKitEngine() {
    // Opens the next track before the current one ends, so one that has to
    // be streamed from a source is ready when it is reached.
    final mpv = _player.platform;
    if (mpv is NativePlayer) {
      unawaited(mpv.setProperty('prefetch-playlist', 'yes'));
      // media_kit gives up on an address after 5 seconds. A track the server
      // streams from a source can take longer than that to start, while the
      // server looks it up, so it is given time.
      unawaited(
        mpv.setProperty('network-timeout', '${networkTimeout.inSeconds}'),
      );
    }
  }

  /// How long a track may take to start sending, or stall, before it fails.
  static const networkTimeout = Duration(seconds: 30);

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
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers = const {},
  }) async {
    for (final url in queue) {
      await _player.add(Media(url.toString(), httpHeaders: headers));
    }
  }

  @override
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
  }) async {
    final end = _player.state.playlist.medias.length;
    await _player.add(Media(url.toString(), httpHeaders: headers));
    if (index < end) await _player.move(end, index);
  }

  // mpv puts the moved item before the one at the place given, so moving
  // down the list names the place after where it is to end up.
  @override
  Future<void> move(int from, int to) =>
      _player.move(from, from < to ? to + 1 : to);

  @override
  Future<void> remove(int index) => _player.remove(index);

  @override
  Future<void> jump(int index) => _player.jump(index);

  @override
  Future<void> setRepeat(Repeat mode) => _player.setPlaylistMode(switch (mode) {
    Repeat.off => PlaylistMode.none,
    Repeat.all => PlaylistMode.loop,
    Repeat.one => PlaylistMode.single,
  });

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

  /// The gain and volume set last, which share mpv's `volume` where it
  /// has no `volume-gain`.
  double _gain = 0;
  double _level = 1;

  /// Whether libmpv has `volume-gain`, finding out the first time.
  Future<bool> _volumeGain(NativePlayer mpv) async {
    if (_hasVolumeGain case final known?) return known;
    final has = (await mpv.getProperty('volume-gain')).isNotEmpty;
    if (!has) {
      // Room for the largest boost leveling asks for, 12 dB.
      await mpv.setProperty('volume-max', '400');
    }
    return _hasVolumeGain = has;
  }

  @override
  Future<void> setGain(double decibels) async {
    _gain = decibels;
    final mpv = _player.platform;
    if (mpv is! NativePlayer) return;
    if (await _volumeGain(mpv)) {
      await mpv.setProperty('volume-gain', decibels.toStringAsFixed(2));
    } else {
      await _setSharedVolume(mpv);
    }
  }

  @override
  Future<void> setVolume(double level) async {
    _level = level.clamp(0.0, 1.0);
    final mpv = _player.platform;
    if (mpv is! NativePlayer) return;
    if (await _volumeGain(mpv)) {
      // mpv's volume is on a cubic scale already, which is how loudness is
      // heard: halfway along sounds about half as loud.
      await mpv.setProperty('volume', (_level * 100).toStringAsFixed(3));
    } else {
      await _setSharedVolume(mpv);
    }
  }

  /// Both the gain and the volume, through `volume` alone.
  Future<void> _setSharedVolume(NativePlayer mpv) =>
      mpv.setProperty('volume', (volumeFor(_gain) * _level).toStringAsFixed(3));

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

  /// The address of what libmpv is playing, for tests.
  String? get playingUrl {
    final playlist = _player.state.playlist;
    final index = playlist.index;
    return index >= 0 && index < playlist.medias.length
        ? playlist.medias[index].uri
        : null;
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
