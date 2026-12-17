import 'dart:async';
import 'dart:developer';

import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/libmpv.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/stream_quality.dart';

/// Loads libmpv, which media_kit plays with, before anything plays.
/// Returns why it could not, for an [UnavailableEngine] to say, so that
/// the app opens and says why it can't play rather than not opening.
String? startAudio() {
  try {
    MediaKit.ensureInitialized(libmpv: bundledLibmpv());
    return null;
  } catch (error, stack) {
    log(
      'libmpv did not load',
      name: 'modulo.playback',
      error: error,
      stackTrace: stack,
    );
    return UnavailableEngine.reasonFor(error);
  }
}

/// Stands in for the audio engine when libmpv did not load: what is asked
/// to play waits, paused, saying [why] it can't.
class UnavailableEngine implements PlaybackEngine {
  UnavailableEngine(this.why);

  final String why;

  /// What to say for [error], thrown as libmpv was loaded. Loading a
  /// library names it and then what was wrong, such as another library it
  /// needs that is missing; only what was wrong is kept.
  static String reasonFor(Object error) {
    final text = error is ArgumentError ? '${error.message}' : '$error';
    final named = text.indexOf("': ");
    final detail = named < 0 ? '' : ' (${text.substring(named + 3)})';
    return 'libmpv, which plays sound, did not load$detail.';
  }

  final _errors = StreamController<String>.broadcast();

  void _say() {
    if (!_errors.isClosed) _errors.add(why);
  }

  @override
  Stream<bool> get playing => const Stream.empty();

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<Duration> get duration => const Stream.empty();

  @override
  Stream<int> get index => const Stream.empty();

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Stream<bool> get buffering => const Stream.empty();

  @override
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
    Duration at = Duration.zero,
    bool play = true,
  }) async {
    if (play) _say();
  }

  @override
  Future<void> play() async => _say();

  @override
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
  }) async {}

  @override
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {}

  @override
  Future<void> replace(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {}

  @override
  Future<void> move(int from, int to) async {}

  @override
  Future<void> remove(int index) async {}

  @override
  Future<void> jump(int index) async {}

  @override
  Future<void> setRepeat(Repeat mode) async {}

  @override
  Future<void> setQuality(StreamQuality quality) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<Duration?> sounding() async => null;

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> setGain(double decibels) async {}

  @override
  Future<void> setVolume(double level) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() => _errors.close();
}
