// What the real audio engine does when a song arrives slower than it
// plays: it waits, then opens the song again at fewer kbps, from where it
// had got to, and the slow file stops being fetched. A server on the
// loopback sends the song as it is slowly, and converted at once.
//
//   flutter test integration_test/stream_quality_test.dart -d windows

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/stream_quality.dart';

/// A WAV file of [seconds] of a quiet tone.
Uint8List _wav({required int seconds, required int rate, int channels = 1}) {
  final size = rate * 2 * channels * seconds;
  final bytes = Uint8List(44 + size);
  final data = ByteData.sublistView(bytes)
    ..setUint32(0, 0x52494646) // RIFF
    ..setUint32(4, 36 + size, Endian.little)
    ..setUint32(8, 0x57415645) // WAVE
    ..setUint32(12, 0x666d7420) // fmt
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, channels, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2 * channels, Endian.little)
    ..setUint16(32, 2 * channels, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461) // data
    ..setUint32(40, size, Endian.little);
  for (var i = 0; i < size ~/ 2; i++) {
    data.setInt16(44 + i * 2, ((i % 100) - 50) * 20, Endian.little);
  }
  return bytes;
}

/// Sends [original] at once up to [fastUntil], about five seconds of it,
/// and slowly after, about 16 KB a second; and [converted] at once for
/// `?max_kbps=`; in the parts asked for.
class _Server {
  _Server._(this._server, this.original, this.converted);

  static Future<_Server> start(Uint8List original, Uint8List converted) async {
    final server = _Server._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      original,
      converted,
    );
    server._server.listen((request) => unawaited(server._answer(request)));
    return server;
  }

  static const fastUntil = 900 * 1024;

  final HttpServer _server;
  final Uint8List original;
  final Uint8List converted;

  /// The `max_kbps` of each request, or "none".
  final asked = <String>[];

  /// How each slow answer ended, and when: "sent" or "left".
  final originals = <String>[];
  final _clock = Stopwatch()..start();

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/song');

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final kbps = request.uri.queryParameters['max_kbps'];
    asked.add(kbps ?? 'none');
    final file = kbps == null ? original : converted;
    var start = 0;
    var end = file.length - 1;
    final range = RegExp(r'bytes=(\d*)-(\d*)')
        .firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    if (range != null) {
      if (range[1]!.isEmpty) {
        start = file.length - int.parse(range[2]!);
      } else {
        start = int.parse(range[1]!);
        if (range[2]!.isNotEmpty) end = int.parse(range[2]!);
      }
      if (start >= file.length) {
        request.response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set('content-range', 'bytes */${file.length}');
        await request.response.close();
        return;
      }
      end = end.clamp(start, file.length - 1);
    }
    final response = request.response
      ..statusCode = range == null ? 200 : 206
      ..contentLength = end - start + 1;
    response.headers
      ..contentType = ContentType('audio', 'wav')
      ..set('accept-ranges', 'bytes')
      ..set('x-modulo-rendition', 'r1');
    if (range != null) {
      response.headers.set('content-range', 'bytes $start-$end/${file.length}');
    }
    if (kbps != null) response.headers.set('x-modulo-kbps', kbps);
    final part = Uint8List.sublistView(file, start, end + 1);
    if (kbps != null) {
      response.add(part);
      await response.close();
      return;
    }
    // Written to the connection itself, which says when the other end
    // closes it.
    final socket = await response.detachSocket();
    var left = false;
    socket.listen(
      (_) {},
      onDone: () => left = true,
      onError: (_) => left = true,
    );
    try {
      var sent = (fastUntil - start).clamp(0, part.length);
      socket.add(Uint8List.sublistView(part, 0, sent));
      while (sent < part.length && !left) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final next = (sent + 4096).clamp(0, part.length);
        socket.add(Uint8List.sublistView(part, sent, next));
        sent = next;
      }
      if (!left) {
        await socket.flush();
        await socket.close();
      }
      originals.add(
        '${left ? 'left' : 'sent'} ${_clock.elapsed.inMilliseconds} ms',
      );
    } on Object {
      originals.add('left ${_clock.elapsed.inMilliseconds} ms');
    } finally {
      socket.destroy();
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a song that stalls is opened again at fewer kbps where it '
      'had got to', (tester) async {
    await tester.runAsync(() async {
      MediaKit.ensureInitialized();
      final server = await _Server.start(
        _wav(seconds: 40, rate: 44100, channels: 2),
        _wav(seconds: 40, rate: 8000),
      );
      final engine = MediaKitEngine();
      addTearDown(() async {
        await engine.dispose();
        await server.close();
      });
      var position = Duration.zero;
      final watching = engine.position.listen((at) => position = at);
      addTearDown(watching.cancel);

      // Fast enough for songs as they are, as far as it has seen.
      await engine.setQuality(StreamQuality.auto);
      engine.quality.measured(100000000, const Duration(seconds: 1));
      expect(engine.quality.ceiling, isNull);

      await engine.open([server.url], startAt: 0, stored: {server.url});

      final stopwatch = Stopwatch()..start();
      var reached = Duration.zero;
      while (stopwatch.elapsed < const Duration(seconds: 40) &&
          !server.asked.contains('192')) {
        if (position > reached) reached = position;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final reopened = stopwatch.elapsed;
      // Long enough to play a second on from where it was, not to play
      // that far again from the start.
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      // ignore: avoid_print
      print(
        'asked ${server.asked}; reached $reached, reopened after $reopened, '
        'at $position 2.5 s later; slow answers: ${server.originals}',
      );
      expect(server.asked.first, 'none');
      expect(server.asked, contains('192'));
      expect(engine.quality.ceiling, 192);
      expect(reached, greaterThan(const Duration(seconds: 4)));
      expect(position, greaterThan(reached + const Duration(seconds: 1)));
      // Nothing more of the slow file is asked for after the conversion.
      final converted = server.asked.indexOf('192');
      expect(server.asked.skip(converted), everyElement('192'));
      // And what was arriving of it stops, long before it would have
      // been sent.
      expect(server.originals, contains(startsWith('left')));
    });
  });
}
