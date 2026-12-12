// What the real audio engine does when asked one thing while it still does
// another: opens a queue as another is jumped in, or paused. It plays short
// files of silence that it makes itself, and needs no server.
//
//   flutter test integration_test/engine_test.dart -d windows

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/media_kit_engine.dart';

/// A WAV file of [seconds] of silence.
Uint8List _silence(int seconds) {
  const rate = 8000;
  final size = rate * 2 * seconds;
  final bytes = Uint8List(44 + size);
  ByteData.sublistView(bytes)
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
  return bytes;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late List<Uri> first;
  late List<Uri> second;
  late MediaKitEngine engine;

  setUp(() async {
    MediaKit.ensureInitialized();
    folder = await Directory.systemTemp.createTemp('modulo-engine');
    final silence = _silence(30);
    Future<Uri> file(String name) async {
      final file = File('${folder.path}/$name.wav');
      await file.writeAsBytes(silence);
      return file.uri;
    }

    first = [await file('first-0'), await file('first-1')];
    second = [await file('second-0'), await file('second-1')];
    engine = MediaKitEngine();
  });

  tearDown(() async {
    await engine.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Still held by libmpv: the system clears its temporary folder.
    }
  });

  Future<void> moment([int ms = 1500]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  testWidgets('songs taken out after what plays and others put in their '
      'place, as autoplay picks again, leave it playing, and then play in '
      'order', (tester) async {
    await tester.runAsync(() async {
      await engine.open(first, startAt: 0);
      await moment();
      // Autoplay's first pick, after the songs chosen.
      for (final (at, url) in second.indexed) {
        await engine.insert(2 + at, url);
      }
      await moment(500);
      // Picked again: its songs go, from the end, and new ones come.
      for (var at = 3; at >= 2; at--) {
        await engine.remove(at);
      }
      for (final (at, url) in second.reversed.indexed) {
        await engine.insert(2 + at, url);
      }
      await moment();
      expect(engine.playingUrl, contains('first-0'));

      await engine.next();
      await moment();
      expect(engine.playingUrl, contains('first-1'));
      await engine.next();
      await moment();
      expect(engine.playingUrl, contains('second-1'));
      await engine.next();
      await moment();
      expect(engine.playingUrl, contains('second-0'));
    });
  });

  testWidgets('a jump as another queue opens does not stop it opening', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await engine.open(first, startAt: 0);
      await moment();

      final opened = engine.open(second, startAt: 0);
      final jumped = engine.jump(1);
      await Future.wait([opened, jumped]);
      await moment();
      expect(engine.playingUrl, contains('second-'));
    });
  });

  testWidgets('a pause as a queue opens part way in wins', (tester) async {
    await tester.runAsync(() async {
      var playing = false;
      var position = Duration.zero;
      final listening = [
        engine.playing.listen((value) => playing = value),
        engine.position.listen((value) => position = value),
      ];
      final opened = engine.open(
        second,
        startAt: 0,
        at: const Duration(seconds: 10),
      );
      final paused = engine.pause();
      await Future.wait([opened, paused]);
      await moment();
      expect(playing, isFalse);
      expect(position.inSeconds, inInclusiveRange(9, 11));
      for (final subscription in listening) {
        await subscription.cancel();
      }
    });
  });
}
