// Checks that the real audio engine takes the gain that evens out loudness.
// Needs no server:
//
//   flutter test integration_test/leveling_test.dart -d windows

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:path_provider/path_provider.dart';

/// Two seconds of a quiet 1 kHz stereo tone as a 16-bit WAV file.
Uint8List _tone() {
  const rate = 48000;
  const frames = rate * 2;
  final data = ByteData(frames * 4);
  for (var frame = 0; frame < frames; frame++) {
    final value = (0.1 * math.sin(2 * math.pi * 1000 * frame / rate) * 32767)
        .round();
    data.setInt16(frame * 4, value, Endian.little);
    data.setInt16(frame * 4 + 2, value, Endian.little);
  }
  final header = ByteData(44);
  void text(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      header.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  header.setUint32(4, 36 + data.lengthInBytes, Endian.little);
  text(8, 'WAVEfmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 2, Endian.little);
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate * 4, Endian.little);
  header.setUint16(32, 4, Endian.little);
  header.setUint16(34, 16, Endian.little);
  text(36, 'data');
  header.setUint32(40, data.lengthInBytes, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...data.buffer.asUint8List(),
  ]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the real engine plays at the gain it is given', (tester) async {
    MediaKit.ensureInitialized();
    final folder = await Directory(
      '${(await getTemporaryDirectory()).path}/modulo_leveling_e2e',
    ).create(recursive: true);
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/tone.wav')..writeAsBytesSync(_tone());

    final engine = MediaKitEngine();
    addTearDown(engine.dispose);
    await engine.open([file.uri], startAt: 0);

    // ignore: avoid_print
    print('libmpv: ${await engine.mpvVersion()}');
    for (final gain in [-6.5, 9.0, -12.0, 0.0]) {
      await engine.setGain(gain);
      expect(
        await engine.appliedGain(),
        closeTo(gain, 0.01),
        reason: '$gain dB',
      );
    }
  });

  testWidgets('a gain makes what comes out that much louder or quieter', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final folder = await Directory(
      '${(await getTemporaryDirectory()).path}/modulo_leveling_pcm',
    ).create(recursive: true);
    addTearDown(() => folder.delete(recursive: true));
    final input = File('${folder.path}/tone.wav')..writeAsBytesSync(_tone());

    /// Plays the tone through libmpv into a WAV file, at [gain] dB, and
    /// returns the peak of what came out, as a fraction of full scale.
    Future<double> peakOut(double gain) async {
      final output = File('${folder.path}/out_$gain.wav');
      final player = Player();
      final mpv = player.platform as NativePlayer;
      await mpv.setProperty('ao', 'pcm');
      await mpv.setProperty('ao-pcm-file', output.path);
      await mpv.setProperty('volume-max', '400');
      await mpv.setProperty(
        'volume',
        MediaKitEngine.volumeFor(gain).toStringAsFixed(3),
      );
      await player.open(Media(input.uri.toString()));
      await player.stream.completed.firstWhere((completed) => completed);
      await player.dispose();

      final bytes = ByteData.sublistView(output.readAsBytesSync());
      // Find the data chunk; the PCM writer may add others first.
      var offset = 12;
      while (offset + 8 <= bytes.lengthInBytes) {
        final id = String.fromCharCodes(
          output.readAsBytesSync().sublist(offset, offset + 4),
        );
        final size = bytes.getUint32(offset + 4, Endian.little);
        if (id == 'data') break;
        offset += 8 + size;
      }
      final format = bytes.getUint16(20, Endian.little);
      final bits = bytes.getUint16(34, Endian.little);
      var peak = 0.0;
      for (
        var at = offset + 8;
        at + bits ~/ 8 <= bytes.lengthInBytes;
        at += bits ~/ 8
      ) {
        final sample = switch ((format, bits)) {
          (3, 32) => bytes.getFloat32(at, Endian.little),
          (_, 16) => bytes.getInt16(at, Endian.little) / 32768,
          (_, 32) => bytes.getInt32(at, Endian.little) / 2147483648,
          _ => throw StateError(
            'unexpected output: format $format, $bits bits',
          ),
        };
        peak = math.max(peak, sample.abs());
      }
      return peak;
    }

    final asIs = await peakOut(0);
    final quieter = await peakOut(-6.0206);
    final louder = await peakOut(6.0206);
    // ignore: avoid_print
    print('peaks out: as is $asIs, -6 dB $quieter, +6 dB $louder');

    expect(asIs, closeTo(0.1, 0.005));
    expect(quieter / asIs, closeTo(0.5, 0.01));
    expect(louder / asIs, closeTo(2.0, 0.04));
  });
}
