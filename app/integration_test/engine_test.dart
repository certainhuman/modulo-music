// What the real audio engine does when asked one thing while it still does
// another: opens a queue as another is jumped in, or paused; how much of a
// song it waits for as it opens one from a slow server; and what it does
// when its sound has nowhere to go, as in a Remote Desktop session that
// was disconnected. It plays files that it makes itself, and needs no
// Modulo server.
//
//   flutter test integration_test/engine_test.dart -d windows \
//     --dart-define=MODULO_SILENT=true
//
// The tests of an audio output that goes use the computer's own, on
// Windows, at no volume: one that is not there stands in for an output
// that cannot be opened.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_engine.dart';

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

/// The CRC of an Ogg page: polynomial 0x04c11db7, unreflected, from zero.
final _oggCrcTable = List<int>.generate(256, (index) {
  var crc = index << 24;
  for (var bit = 0; bit < 8; bit++) {
    crc = (crc & 0x80000000) != 0 ? (crc << 1) ^ 0x04c11db7 : crc << 1;
    crc &= 0xffffffff;
  }
  return crc;
});

int _oggCrc(Uint8List page) {
  var crc = 0;
  for (final byte in page) {
    crc = ((crc << 8) & 0xffffffff) ^ _oggCrcTable[((crc >> 24) & 0xff) ^ byte];
  }
  return crc;
}

/// An Ogg page of [packets], each whole, the last ending at [granule].
Uint8List _oggPage(
  List<Uint8List> packets, {
  required int sequence,
  int granule = 0,
  int type = 0,
}) {
  final lacing = [
    for (final packet in packets) ...[
      for (var left = packet.length; left >= 255; left -= 255) 255,
      packet.length % 255,
    ],
  ];
  final body = packets.fold(0, (sum, packet) => sum + packet.length);
  final page = Uint8List(27 + lacing.length + body)
    ..setAll(0, 'OggS'.codeUnits)
    ..[5] = type
    ..[26] = lacing.length
    ..setAll(27, lacing);
  ByteData.sublistView(page)
    ..setUint64(6, granule, Endian.little)
    ..setUint32(14, 1, Endian.little)
    ..setUint32(18, sequence, Endian.little);
  var at = 27 + lacing.length;
  for (final packet in packets) {
    page.setAll(at, packet);
    at += packet.length;
  }
  ByteData.sublistView(page).setUint32(22, _oggCrc(page), Endian.little);
  return page;
}

/// An Ogg Opus file of [seconds] of 20 ms packets of [packetSize] bytes, as
/// large as a song the server keeps: its length is in its last page, which
/// a player reads as it opens it.
Uint8List _oggOpus(int seconds, {int packetSize = 1000}) {
  final head = Uint8List(19)..setAll(0, 'OpusHead'.codeUnits);
  ByteData.sublistView(head)
    ..setUint8(8, 1)
    ..setUint8(9, 1)
    ..setUint32(12, 48000, Endian.little);
  final tags = Uint8List(8 + 4 + 6 + 4)..setAll(0, 'OpusTags'.codeUnits);
  ByteData.sublistView(tags).setUint32(8, 6, Endian.little);
  tags.setAll(12, 'modulo'.codeUnits);
  // CELT, full band, 20 ms, one channel, one frame.
  final packet = Uint8List(packetSize)..[0] = 0xf8;
  final out = BytesBuilder(copy: false)
    ..add(_oggPage([head], sequence: 0, type: 0x02))
    ..add(_oggPage([tags], sequence: 1));
  final count = seconds * 50;
  const perPage = 60;
  var sequence = 2;
  for (var done = 0; done < count; done += perPage) {
    final here = math.min(perPage, count - done);
    out.add(
      _oggPage(
        List.filled(here, packet),
        sequence: sequence++,
        granule: (done + here) * 960,
        type: done + here == count ? 0x04 : 0,
      ),
    );
  }
  return out.takeBytes();
}

/// Serves [bytes] at [bytesPerSecond], parts of it as asked, as a server
/// over a slow connection does.
class _SlowServer {
  _SlowServer(this.bytes, {required this.bytesPerSecond});

  final Uint8List bytes;
  final int bytesPerSecond;
  late final HttpServer _server;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/song.opus');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) => unawaited(_answer(request)));
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    var start = 0;
    var end = bytes.length - 1;
    final range = RegExp(r'bytes=(\d*)-(\d*)')
        .firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    if (range != null) {
      if (range[1]!.isEmpty) {
        start = math.max(0, bytes.length - int.parse(range[2]!));
      } else {
        start = int.parse(range[1]!);
        if (range[2]!.isNotEmpty) {
          end = math.min(end, int.parse(range[2]!));
        }
      }
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${bytes.length}',
        );
    }
    response.headers
      ..contentType = ContentType('audio', 'ogg')
      ..contentLength = end - start + 1
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    const chunk = 16 * 1024;
    final pause = Duration(microseconds: chunk * 1000000 ~/ bytesPerSecond);
    try {
      for (var at = start; at <= end; at += chunk) {
        final to = math.min(at + chunk, end + 1);
        response.add(bytes.sublist(at, to));
        await response.flush();
        await Future<void>.delayed(pause);
      }
      await response.close();
    } on Object {
      // Let go of by the player or the proxy.
    }
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late List<Uri> first;
  late List<Uri> second;
  late MediaKitEngine engine;

  /// A server the test started: closed once the engine is, which may still
  /// be fetching from it.
  _SlowServer? server;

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
    await server?.close();
    server = null;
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

  testWidgets('a song from a slow server is open once its start and end '
      'have come, not all of it', (tester) async {
    await tester.runAsync(() async {
      // About 900 KB: all of it takes 14 seconds to come at 64 KB a second.
      // FFmpeg reads on to a place in a file rather than ask for it afresh
      // if it is less far than the connection's receive buffer: a few
      // megabytes on a phone, so a whole song, and 1 MB on an emulator.
      final slow = server = _SlowServer(
        _oggOpus(18),
        bytesPerSecond: 64 * 1024,
      );
      await slow.start();
      final timer = Stopwatch()..start();
      final known = engine.duration.firstWhere(
        (duration) => duration > Duration.zero,
      );
      await engine.open(
        [slow.url],
        startAt: 0,
        stored: {slow.url},
        play: false,
      );
      final duration = await known.timeout(const Duration(seconds: 30));
      timer.stop();
      expect(duration.inSeconds, 18);
      // Its start, its end, and what was on its way meanwhile: an Ogg
      // file's length is in its last page, which a player that reads on
      // through the file to reach finds only once all of it has come.
      expect(timer.elapsed, lessThan(const Duration(seconds: 6)));
    });
  });

  group('with no audio output', () {
    /// An output libmpv cannot open, as none can be in a Remote Desktop
    /// session that was disconnected.
    const missing = 'wasapi/{00000000-0000-0000-0000-000000000000}';

    /// An engine that plays into the computer's own audio output, as the
    /// app does, but at no volume; and what it says.
    Future<_Heard> loud(WidgetTester tester) async {
      final heard = _Heard(MediaKitEngine(silent: false));
      await heard.engine.setVolume(0);
      addTearDown(heard.close);
      return heard;
    }

    testWidgets('to open, a queue waits paused at its first song and says so, '
        'rather than pass over every song; Play and Next leave it there, '
        'and Play plays once there is one', (tester) async {
      await tester.runAsync(() async {
        final heard = await loud(tester);
        final engine = heard.engine;
        await engine.useAudioDevice(missing);
        await engine.open([...first, ...second], startAt: 0);
        await heard.until('a word of it', () => heard.errors.isNotEmpty);
        expect(heard.errors, [NoAudioOutput.message]);
        expect(heard.playing, isFalse);
        expect(engine.playingUrl, contains('first-0'));
        expect(heard.indexes, {0});
        expect(await engine.audioOutput(), 'null');

        await expectLater(engine.play(), throwsA(isA<NoAudioOutput>()));
        await expectLater(engine.next(), throwsA(isA<NoAudioOutput>()));
        await moment();
        expect(heard.playing, isFalse);
        expect(engine.playingUrl, contains('first-0'));
        expect(heard.indexes, {0});

        await engine.useAudioDevice('auto');
        await moment(500);
        await engine.play();
        await heard.until(
          'it to play on',
          () => heard.playing && heard.position > Duration.zero,
        );
        expect(engine.playingUrl, contains('first-0'));
        expect(await engine.audioOutput(), isNot('null'));
        expect(heard.errors, [NoAudioOutput.message]);
      });
    }, skip: !Platform.isWindows);

    testWidgets(
      'gone as a song plays, it pauses there and says so, passing over '
      'nothing; Play plays on from there once there is one',
      (tester) async {
        await tester.runAsync(() async {
          final heard = await loud(tester);
          final engine = heard.engine;
          await engine.open(first, startAt: 0);
          await heard.until(
            'two seconds in',
            () => heard.position > const Duration(seconds: 2),
          );
          expect(await engine.audioOutput(), isNot('null'));

          await engine.useAudioDevice(missing);
          await heard.until('it to pause', () => !heard.playing);
          final at = heard.position;
          await heard.until('a word of it', () => heard.errors.isNotEmpty);
          await moment();
          expect(heard.errors, [NoAudioOutput.message]);
          expect(heard.playing, isFalse);
          expect(engine.playingUrl, contains('first-0'));
          expect(heard.indexes, {0});
          expect(heard.position - at, lessThan(const Duration(seconds: 1)));

          await engine.useAudioDevice('auto');
          await moment(500);
          await engine.play();
          await heard.until(
            'it to play on',
            () => heard.playing && heard.position > at,
          );
          expect(engine.playingUrl, contains('first-0'));
          expect(heard.indexes, {0});
        });
      },
      skip: !Platform.isWindows,
    );

    testWidgets(
      'gone for a moment as a song plays, as when the system changes its '
      'default output, it plays on by itself, saying nothing',
      (tester) async {
        await tester.runAsync(() async {
          final heard = await loud(tester);
          final engine = heard.engine;
          await engine.open(first, startAt: 0);
          await heard.until(
            'two seconds in',
            () => heard.position > const Duration(seconds: 2),
          );

          await engine.useAudioDevice(missing);
          await heard.until('it to pause', () => !heard.playing);
          final at = heard.position;
          await moment(150);
          await engine.useAudioDevice('auto');
          await heard.until(
            'it to play on',
            () => heard.playing && heard.position > at,
          );
          await moment(4000);
          expect(heard.playing, isTrue);
          expect(heard.errors, isEmpty);
          expect(engine.playingUrl, contains('first-0'));
          expect(heard.indexes, {0});
        });
      },
      skip: !Platform.isWindows,
    );

    testWidgets(
      'a song that cannot be opened is still passed over for the next',
      (tester) async {
        await tester.runAsync(() async {
          final heard = await loud(tester);
          final engine = heard.engine;
          final broken = File('${folder.path}/broken.wav');
          await broken.writeAsString('<html>Not a song</html>');
          await engine.open([broken.uri, first[0]], startAt: 0);
          await heard.until(
            'the next song to play',
            () => heard.playing && heard.position > const Duration(seconds: 1),
          );
          expect(engine.playingUrl, contains('first-0'));
          expect(heard.errors, isNot(contains(NoAudioOutput.message)));
        });
      },
      skip: !Platform.isWindows,
    );
  });
}

/// What [engine] says: whether it plays, where, at which song, and its
/// failures.
class _Heard {
  _Heard(this.engine) {
    _listening = [
      engine.playing.listen((value) => playing = value),
      engine.position.listen((value) => position = value),
      engine.index.listen(indexes.add),
      engine.errors.listen(errors.add),
    ];
  }

  final MediaKitEngine engine;
  late final List<StreamSubscription<void>> _listening;

  var playing = false;
  var position = Duration.zero;
  final indexes = <int>{};
  final errors = <String>[];

  Future<void> until(
    String what,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail(
          'Timed out waiting for $what: playing $playing at $position, '
          'songs $indexes, errors $errors',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> close() async {
    for (final subscription in _listening) {
      await subscription.cancel();
    }
    await engine.dispose();
  }
}
