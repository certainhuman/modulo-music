// Keeping a device's sound in step with another's: against an engine that
// plays in (simulated) real time, whose clock runs a little fast or slow,
// whose seeks and starts take a while to be heard, and which says where its
// sound is a little unevenly.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party_follow.dart';

/// An engine playing one long track as time passes, by [now].
class _Sound implements PlaybackEngine {
  _Sound({
    this.drift = 0,
    this.seekTakes = const Duration(milliseconds: 40),
    this.startTakes = const Duration(milliseconds: 60),
  });

  /// How much faster than it should its audio clock runs, as 50e-6.
  final double drift;
  final Duration seekTakes;
  final Duration startTakes;

  /// How unevenly it says where its sound is, either way.
  static const jitter = Duration(microseconds: 100);

  /// How much its audio output holds: what a change of rate takes to be
  /// heard, meanwhile said wrong, as libmpv does (a little less than
  /// [InStep.held] allows for).
  static const held = Duration(milliseconds: 300);

  static final _began = DateTime.utc(2026, 12, 15, 12);
  DateTime now = _began;
  final _random = math.Random(7);

  bool sounds = true;
  double rate = 1;
  final seeks = <Duration>[];
  final rates = <double>[];

  /// The sound is at [_from] at [_since], and before then is not heard.
  Duration _from = const Duration(seconds: 30);
  DateTime _since = _began;
  double _rateBefore = 1;
  DateTime? _rateAt;

  DateTime get _start => _since;

  /// Where the sound truly is at [at].
  Duration truly(DateTime at) {
    if (!sounds || at.isBefore(_start)) return _from;
    final micros = at.difference(_start).inMicroseconds * rate * (1 + drift);
    return _from + Duration(microseconds: micros.round());
  }

  void _anchor() {
    _from = truly(now);
    _since = now;
  }

  /// Unheard, its sound jumps to [to], which a wait spent [missing] it.
  void jumpBy(Duration by) {
    _anchor();
    _from += by;
  }

  @override
  Future<Duration?> sounding() async {
    if (!sounds || now.isBefore(_start)) return null;
    var said = truly(now);
    // What the output held was played at the rate before.
    if (_rateAt case final at?) {
      final since = now.difference(at);
      if (since < held) {
        final left = held - since;
        said -= Duration(
          microseconds: (left.inMicroseconds * (rate - _rateBefore)).round(),
        );
      }
    }
    final noise = (_random.nextDouble() * 2 - 1) * jitter.inMicroseconds;
    return said + Duration(microseconds: noise.round());
  }

  @override
  Future<void> setRate(double rate) async {
    _anchor();
    _rateBefore = this.rate;
    _rateAt = now;
    this.rate = rate;
    rates.add(rate);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _from = position;
    _since = now.add(sounds ? seekTakes : Duration.zero);
  }

  @override
  Future<void> play() async {
    if (sounds) return;
    sounds = true;
    _since = now.add(startTakes);
  }

  @override
  Future<void> pause() async {
    _anchor();
    sounds = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The other device: at 30 s of its track at [_hostStart], playing on in
/// real time, [ahead] of where this device's sound starts.
Duration Function(DateTime) _host(
  _Sound sound, {
  Duration ahead = Duration.zero,
}) {
  final start = sound.now;
  return (at) => const Duration(seconds: 30) + ahead + at.difference(start);
}

/// Steps as a follower does for [span], returning the furthest out heard
/// over the last [settled] of it, in microseconds.
Future<int> _run(
  InStep inStep,
  _Sound sound,
  Duration Function(DateTime) host,
  Duration span, {
  Duration settled = const Duration(seconds: 10),
  bool exact = true,
}) async {
  final end = sound.now.add(span);
  var worst = 0;
  while (sound.now.isBefore(end)) {
    sound.now = sound.now.add(PartyFollower.stepEvery);
    await inStep.step(host, exact: exact);
    if (end.difference(sound.now) <= settled) {
      final off = (sound.truly(sound.now) - host(sound.now)).inMicroseconds;
      worst = math.max(worst, off.abs());
    }
  }
  return worst;
}

InStep _inStep(_Sound sound) => InStep(
  engine: sound,
  clock: () => sound.now,
  seek: sound.seek,
  play: sound.play,
);

void main() {
  setUp(() {
    InStep.seekTakes = const Duration(milliseconds: 30);
    InStep.startTakes = const Duration(milliseconds: 30);
  });

  test('a little behind, it plays a little faster until it is in step, '
      'without a seek', () async {
    final sound = _Sound();
    final inStep = _inStep(sound);
    final host = _host(sound, ahead: const Duration(milliseconds: 40));

    final worst = await _run(inStep, sound, host, const Duration(seconds: 30));

    expect(sound.seeks, isEmpty);
    expect(worst, lessThan(500), reason: 'within half a millisecond');
    expect(
      sound.rates.every((rate) => (rate - 1).abs() <= InStep.furthest + 1e-9),
      isTrue,
    );
    expect(sound.rates.reduce(math.max), greaterThan(1));
  });

  test(
    'its clock running fast, it keeps in step for as long as it plays',
    () async {
      // A fifth of a millisecond out every second, left to itself.
      final sound = _Sound(drift: 200e-6);
      final inStep = _inStep(sound);

      final worst = await _run(
        inStep,
        sound,
        _host(sound),
        const Duration(minutes: 5),
        settled: const Duration(minutes: 4),
      );

      expect(sound.seeks, isEmpty);
      expect(worst, lessThan(500));
      expect(inStep.rate, closeTo(1 - 200e-6, 2e-4));
    },
  );

  test('far out, it seeks, aiming where the other will be by the time the '
      'seek is heard, which it learns', () async {
    final sound = _Sound(seekTakes: const Duration(milliseconds: 120));
    final inStep = _inStep(sound);
    final host = _host(sound, ahead: const Duration(seconds: 2));

    final worst = await _run(inStep, sound, host, const Duration(seconds: 25));

    // The last lands where it is told just after the one before.
    expect(sound.seeks.length, inInclusiveRange(1, 3));
    expect(worst, lessThan(500));
    expect(
      InStep.seekTakes.inMilliseconds,
      closeTo(120, 25),
      reason: 'learned how long its seeks take',
    );

    // The next is aimed close enough to need no other.
    sound.jumpBy(const Duration(seconds: -3));
    final again = await _run(
      inStep,
      sound,
      host,
      const Duration(seconds: 20),
      settled: const Duration(seconds: 10),
    );
    expect(sound.seeks.length, lessThanOrEqualTo(4));
    expect(again, lessThan(500));
  });

  test('started from paused, it starts where the other will be as its '
      'sound begins', () async {
    final sound = _Sound(startTakes: const Duration(milliseconds: 80))
      ..sounds = false;
    final inStep = _inStep(sound);
    final host = _host(sound, ahead: const Duration(seconds: 12));

    await inStep.start(host);
    expect(sound.sounds, isTrue);
    expect(sound.seeks.single.inMilliseconds, closeTo(42030, 1));
    final worst = await _run(inStep, sound, host, const Duration(seconds: 25));
    expect(worst, lessThan(500));
    expect(InStep.startTakes.inMilliseconds, closeTo(80, 30));
  });

  test('landing a few tens of milliseconds out just after it moved, it '
      'seeks once more rather than take seconds to make it up', () async {
    final sound = _Sound(startTakes: const Duration(milliseconds: 70))
      ..sounds = false;
    final inStep = _inStep(sound);
    final host = _host(sound, ahead: const Duration(seconds: 5));

    // It lands 40 ms behind, aimed by the 30 ms it thought starts take.
    await inStep.start(host);
    final worst = await _run(
      inStep,
      sound,
      host,
      const Duration(seconds: 4),
      settled: const Duration(seconds: 2),
    );
    expect(sound.seeks, hasLength(2));
    expect(worst, lessThan(1000));
  });

  test("the other's word moving, as from rough to exact, lands it again "
      'at once, and only once', () async {
    final sound = _Sound();
    final inStep = _inStep(sound);
    // In step by a word 40 ms out.
    final rough = _host(sound);
    await _run(inStep, sound, rough, const Duration(seconds: 10));
    Duration exact(DateTime at) => rough(at) + const Duration(milliseconds: 40);
    expect(sound.seeks, isEmpty);

    inStep.wordMoved();
    final worst = await _run(
      inStep,
      sound,
      exact,
      const Duration(seconds: 4),
      settled: const Duration(seconds: 2),
    );
    expect(sound.seeks, hasLength(1));
    expect(worst, lessThan(1000));

    // Without its word moving, a few milliseconds are made up as ever.
    await _run(
      inStep,
      sound,
      (at) => exact(at) + const Duration(milliseconds: 10),
      const Duration(seconds: 2),
    );
    expect(sound.seeks, hasLength(1));
  });

  test('heard far out once, at a bad moment, it does not seek', () async {
    final sound = _Sound();
    final inStep = _inStep(sound);
    final host = _host(sound);
    await _run(inStep, sound, host, const Duration(seconds: 5));

    // One reading a third of a second out, then as it was.
    var once = true;
    Duration hostOnce(DateTime at) {
      if (!once) return host(at);
      once = false;
      return host(at) - const Duration(milliseconds: 300);
    }

    await _run(inStep, sound, hostOnce, const Duration(seconds: 5));
    expect(sound.seeks, isEmpty);
  });

  test('told only roughly where the other is, it seeks only when far out, '
      'and plays at its own pace', () async {
    final sound = _Sound();
    final inStep = _inStep(sound);

    await _run(
      inStep,
      sound,
      _host(sound, ahead: const Duration(milliseconds: 150)),
      const Duration(seconds: 5),
      exact: false,
    );
    expect(sound.seeks, isEmpty);
    expect(inStep.rate, 1);

    final worst = await _run(
      inStep,
      sound,
      _host(sound, ahead: const Duration(milliseconds: 500)),
      const Duration(seconds: 5),
      settled: const Duration(seconds: 3),
      exact: false,
    );
    expect(sound.seeks, hasLength(1));
    expect(worst, lessThan(InStep.roughlyBeyond.inMicroseconds));
  });

  test(
    'where seeking never brings it in step, it seeks only now and then',
    () async {
      // An engine that can't seek exactly: always lands a quarter of a
      // second out.
      final sound = _Sound(seekTakes: const Duration(milliseconds: 280));
      final inStep = _inStep(sound);
      InStep.seekTakes = Duration.zero;

      await _run(
        inStep,
        sound,
        _host(sound, ahead: const Duration(seconds: 1)),
        const Duration(seconds: 10),
      );
      expect(sound.seeks.length, lessThanOrEqualTo(InStep.seeksAtMost + 1));
    },
  );

  test('stopped, it plays at its own pace again', () async {
    final sound = _Sound();
    final inStep = _inStep(sound);
    await _run(
      inStep,
      sound,
      _host(sound, ahead: const Duration(milliseconds: 30)),
      const Duration(seconds: 1),
    );
    expect(sound.rate, isNot(1));

    await inStep.stop();
    expect(sound.rate, 1);
    expect(inStep.rate, 1);
  });

  test("what it can't hear, it leaves be", () async {
    final sound = _Sound()..sounds = false;
    final inStep = _inStep(sound);
    expect(await inStep.step(_host(sound)), isNull);
    expect(sound.seeks, isEmpty);
    expect(sound.rates, isEmpty);
  });
}
