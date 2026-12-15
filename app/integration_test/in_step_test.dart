// Two real audio engines, the second kept in step with the first as a
// device listening to a listen party is kept in step with its host (see
// InStep), without the server between them: how exactly the engine says
// where its sound is, how it takes small changes of rate, and how near the
// two keep through a late start, a seek, a pause and a clock that runs
// fast. Each plays files it makes itself, and needs no Modulo server.
//
//   flutter test integration_test/in_step_test.dart -d windows \
//     --dart-define=MODULO_SILENT=true
//
// On Windows the pair also plays through the computer's own audio output,
// at no volume, whose latency libmpv has to allow for.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/social/in_step.dart';

/// A WAV file of [seconds] of a quiet tone, at CD rate.
Uint8List _tone(int seconds) {
  const rate = 44100;
  final size = rate * 2 * seconds;
  final bytes = Uint8List(44 + size);
  final data = ByteData.sublistView(bytes)
    ..setUint32(0, 0x52494646) // RIFF
    ..setUint32(4, 36 + size, Endian.little)
    ..setUint32(8, 0x57415645) // WAVE
    ..setUint32(12, 0x666d7420) // fmt
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461) // data
    ..setUint32(40, size, Endian.little);
  for (var sample = 0; sample < rate * seconds; sample++) {
    final level = (math.sin(sample * 2 * math.pi * 440 / rate) * 200).round();
    data.setInt16(44 + sample * 2, level, Endian.little);
  }
  return bytes;
}

/// The middle of [values], and the one [part] of the way up.
int _middle(List<int> values) => (values.toList()..sort())[values.length ~/ 2];
int _part(List<int> values, double part) {
  final sorted = values.toList()..sort();
  return sorted[((sorted.length - 1) * part).round()];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late Uri song;

  setUpAll(() async {
    MediaKit.ensureInitialized();
    folder = await Directory.systemTemp.createTemp('modulo-in-step');
    song = (File('${folder.path}/tone.wav')..writeAsBytesSync(_tone(120))).uri;
  });

  tearDownAll(() async {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // libmpv may hold the file a moment longer.
    }
  });

  setUp(() {
    InStep.seekTakes = const Duration(milliseconds: 30);
    InStep.startTakes = const Duration(milliseconds: 30);
  });

  /// Where [engine]'s sound is, heard now.
  Future<Heard> heard(MediaKitEngine engine) async {
    for (var tries = 0; tries < 40; tries++) {
      if (await hear(engine, DateTime.now) case final heard?) return heard;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    throw StateError('The engine never said where its sound is.');
  }

  testWidgets('the engine says where its sound is, to within a '
      'millisecond, while it plays, and only then', (tester) async {
    await tester.runAsync(() async {
      final engine = MediaKitEngine();
      addTearDown(engine.dispose);
      await engine.open([song], startAt: 0);
      await heard(engine);
      // Against the clock: a straight line, one second a second.
      final first = await heard(engine);
      final residuals = <int>[];
      for (var sample = 0; sample < 60; sample++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        final now = await heard(engine);
        final expected = first.position + now.at.difference(first.at);
        residuals.add((now.position - expected).inMicroseconds.abs());
      }
      expect(_part(residuals, 0.9), lessThan(1000), reason: '$residuals');

      await engine.pause();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await engine.sounding(), isNull);
    });
  });

  testWidgets('a little faster or slower, it plays at just that rate', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final engine = MediaKitEngine();
      addTearDown(engine.dispose);
      await engine.open([song], startAt: 0);
      await heard(engine);
      for (final rate in [1.01, 0.995, 1.0]) {
        await engine.setRate(rate);
        // What the output held was played at the rate before.
        await Future<void>.delayed(InStep.held * 1.5);
        final from = await heard(engine);
        await Future<void>.delayed(const Duration(seconds: 2));
        final to = await heard(engine);
        final played = (to.position - from.position).inMicroseconds;
        final took = to.at.difference(from.at).inMicroseconds;
        expect(played / took, closeTo(rate, 0.0005), reason: 'at $rate');
      }
    });
  });

  for (final silent in [true, if (Platform.isWindows) false]) {
    final through = silent ? 'into nothing' : 'through the audio output';

    testWidgets('kept in step, $through: started late, sought, paused and '
        'played again, and with a clock that runs fast', (tester) async {
      await tester.runAsync(() async {
        final host = MediaKitEngine(silent: silent);
        final member = MediaKitEngine(silent: silent);
        addTearDown(host.dispose);
        addTearDown(member.dispose);
        if (!silent) {
          await host.setVolume(0);
          await member.setVolume(0);
        }
        final inStep = InStep(
          engine: member,
          clock: DateTime.now,
          seek: member.seek,
          play: member.play,
        );

        // The host's word on where it is, as it would send it: renewed as
        // the member steps, as the host's reports are.
        late Heard word;
        var hostRate = 1.0;
        Duration hostAt(DateTime at) {
          final micros = at.difference(word.at).inMicroseconds * hostRate;
          return word.position + Duration(microseconds: micros.round());
        }

        /// Steps for [span], returning how far out the member was heard to
        /// be each time, in microseconds, as both engines say.
        Future<List<int>> follow(Duration span) async {
          final offs = <int>[];
          final end = DateTime.now().add(span);
          while (DateTime.now().isBefore(end)) {
            word = await heard(host);
            await inStep.step(hostAt);
            await Future<void>.delayed(const Duration(milliseconds: 250));
            final there = await heard(host);
            final here = await heard(member);
            final hostThen =
                there.position +
                Duration(
                  microseconds:
                      (here.at.difference(there.at).inMicroseconds * hostRate)
                          .round(),
                );
            offs.add((here.position - hostThen).inMicroseconds);
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
          return offs;
        }

        String said(List<int> offs) =>
            'middle ${_middle(offs.map((off) => off.abs()).toList())} us, '
            'worst ${offs.map((off) => off.abs()).reduce(math.max)} us';

        // The host plays a while before the member joins, opened paused
        // where the host is, and started in step.
        await host.open([song], startAt: 0);
        await Future<void>.delayed(const Duration(seconds: 2));
        word = await heard(host);
        await member.open(
          [song],
          startAt: 0,
          at: hostAt(DateTime.now()),
          play: false,
        );
        word = await heard(host);
        await inStep.start(hostAt);
        var offs = await follow(const Duration(seconds: 12));
        final settled = offs.sublist(offs.length - 8);
        // ignore: avoid_print
        print(
          'IN STEP $through, joined: ${said(settled)}; '
          'starts take ${InStep.startTakes.inMicroseconds} us',
        );
        expect(
          _middle(settled.map((off) => off.abs()).toList()),
          lessThan(1000),
        );

        // The host seeks.
        await host.seek(const Duration(seconds: 70));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        offs = await follow(const Duration(seconds: 10));
        final afterSeek = offs.sublist(offs.length - 8);
        // ignore: avoid_print
        print(
          'IN STEP $through, after a seek: ${said(afterSeek)}; '
          'seeks take ${InStep.seekTakes.inMicroseconds} us',
        );
        expect(
          _middle(afterSeek.map((off) => off.abs()).toList()),
          lessThan(1000),
        );

        // The host pauses, and plays on: the member pauses as it is told,
        // at its own pace, and starts in step.
        await host.pause();
        await inStep.stop();
        await member.pause();
        await Future<void>.delayed(const Duration(seconds: 1));
        await host.play();
        word = await heard(host);
        await inStep.start(hostAt);
        offs = await follow(const Duration(seconds: 10));
        final afterPause = offs.sublist(offs.length - 8);
        // ignore: avoid_print
        print('IN STEP $through, after a pause: ${said(afterPause)}');
        expect(
          _middle(afterPause.map((off) => off.abs()).toList()),
          lessThan(1000),
        );

        // The host's clock runs a fifth of a millisecond a second fast:
        // the member keeps up, and learns to.
        hostRate = 1.0002;
        await host.setRate(hostRate);
        offs = await follow(const Duration(seconds: 25));
        final drifting = offs.sublist(offs.length - 12);
        // ignore: avoid_print
        print(
          'IN STEP $through, host 200 ppm fast: ${said(drifting)}; '
          'rate ${inStep.rate}',
        );
        expect(
          _middle(drifting.map((off) => off.abs()).toList()),
          lessThan(1000),
        );
        expect(inStep.rate, closeTo(hostRate, 0.0003));
      });
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
