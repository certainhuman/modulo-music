// Exercises the real Rust core through the bridge, so it has to run on a
// device or desktop target: `flutter test integration_test -d windows`.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:modulo/src/rust/api/library.dart';
import 'package:modulo/src/rust/frb_generated.dart';

/// One second of 8 kHz, 8-bit, mono PCM silence in a WAV container.
Uint8List _silentWav() {
  const sampleRate = 8000;
  const dataLength = sampleRate;
  final header = ByteData(44)
    ..setUint32(0, 0x52494646) // "RIFF"
    ..setUint32(4, 36 + dataLength, Endian.little)
    ..setUint32(8, 0x57415645) // "WAVE"
    ..setUint32(12, 0x666d7420) // "fmt "
    ..setUint32(16, 16, Endian.little) // fmt chunk size
    ..setUint16(20, 1, Endian.little) // PCM
    ..setUint16(22, 1, Endian.little) // channels
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate, Endian.little) // byte rate
    ..setUint16(32, 1, Endian.little) // block align
    ..setUint16(34, 8, Endian.little) // bits per sample
    ..setUint32(36, 0x64617461) // "data"
    ..setUint32(40, dataLength, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...List.filled(dataLength, 0x80),
  ]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  test('reports the core version', () {
    expect(coreVersion(), matches(RegExp(r'^\d+\.\d+\.\d+')));
  });

  test('reads the duration of a real audio file', () async {
    final dir = await Directory.systemTemp.createTemp('modulo_bridge_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/silence.wav');
    await file.writeAsBytes(_silentWav());

    final tags = await readTrackTags(path: file.path);

    expect(tags.durationMs, 1000);
    expect(tags.title, isNull);
  });

  test('a missing file surfaces as an exception', () async {
    await expectLater(
      readTrackTags(path: 'does/not/exist.flac'),
      throwsA(isA<AnyhowException>()),
    );
  });
}
