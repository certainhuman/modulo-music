// The stream proxy when the server cannot be reached part way through a
// song: it says so, as any request does, so that the app goes offline; it
// asks again for a while, so that a moment without signal costs nothing
// while libmpv plays what it has; and only then ends what it sends.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/stream_proxy.dart';
import 'package:modulo/server/server_api.dart';

/// A file's bytes, each telling where it is.
Uint8List _file(int length) => Uint8List.fromList([
  for (var i = 0; i < length; i++) (i * 7 + i ~/ 251) & 0xff,
]);

/// A server of one stored file, in parts, which can go out of reach.
class _Upstream {
  _Upstream._(this._server);

  static Future<_Upstream> start() async {
    final upstream = _Upstream._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    upstream._server.listen(upstream._answer);
    return upstream;
  }

  final HttpServer _server;
  final file = _file(1500000);

  /// How many requests for parts after the first are answered by a proxy's
  /// page instead, as when the server behind it is down. Below zero, all.
  var gatewayPages = 0;

  /// Whether a proxy's page answers every request, the first part's too.
  var gatewayFromTheStart = false;

  /// For how long, from the first part after the first asked for, every
  /// answer breaks off half way, as when the connection keeps dropping.
  Duration breaking = Duration.zero;
  Stopwatch? _broken;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/song.opus');

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final match = RegExp(r'bytes=(\d*)-(\d*)')
        .firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    var start = 0;
    var end = file.length - 1;
    if (match != null) {
      if (match[1]!.isEmpty) {
        start = file.length - int.parse(match[2]!);
      } else {
        start = int.parse(match[1]!);
        if (match[2]!.isNotEmpty) end = int.parse(match[2]!);
      }
    }
    end = end.clamp(0, file.length - 1);
    final later = start > 0 && start < file.length - StreamProxy.endPart;
    if (gatewayFromTheStart || (later && gatewayPages != 0)) {
      if (gatewayPages > 0) gatewayPages--;
      response
        ..statusCode = 502
        ..headers.contentType = ContentType.html
        ..write('<html><body><h1>502 Bad Gateway</h1></body></html>');
      await response.close();
      return;
    }
    final head = [
      'HTTP/1.1 206 Partial Content',
      'Content-Type: audio/ogg',
      'Content-Length: ${end - start + 1}',
      'Content-Range: bytes $start-$end/${file.length}',
      'Accept-Ranges: bytes',
    ].join('\r\n');
    if (later && breaking > Duration.zero) {
      _broken ??= Stopwatch()..start();
    }
    if (later && (_broken?.elapsed ?? breaking) < breaking) {
      final socket = await response.detachSocket(writeHeaders: false);
      socket
        ..write('$head\r\n\r\n')
        ..add(
          Uint8List.sublistView(file, start, start + (end - start + 1) ~/ 2),
        );
      await socket.flush();
      socket.destroy();
      return;
    }
    response
      ..statusCode = 206
      ..headers.contentType = ContentType('audio', 'ogg')
      ..contentLength = end - start + 1
      ..headers.set('content-range', 'bytes $start-$end/${file.length}')
      ..headers.set('accept-ranges', 'bytes')
      ..add(Uint8List.sublistView(file, start, end + 1));
    await response.close();
  }
}

/// What libmpv got of [url] from its start: the answer's status, the bytes
/// that came, and whether the answer ended before all of them did.
Future<({int status, Uint8List bytes, bool cut})> _readAll(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    var cut = false;
    try {
      await for (final chunk in response) {
        bytes.add(chunk);
      }
    } on HttpException {
      cut = true;
    }
    final read = bytes.takeBytes();
    if (response.contentLength >= 0 && read.length < response.contentLength) {
      cut = true;
    }
    return (status: response.statusCode, bytes: read, cut: cut);
  } finally {
    client.close(force: true);
  }
}

/// Lets requests through to the network, as they go outside tests.
class _RealNetwork extends HttpOverrides {}

void main() {
  late _Upstream upstream;
  late List<ServerUnreachableException> told;

  StreamProxy proxyFor({Duration keepTrying = const Duration(seconds: 5)}) {
    final proxy = StreamProxy(
      onUnreachable: told.add,
      keepTrying: keepTrying,
      firstRetry: const Duration(milliseconds: 20),
    );
    addTearDown(proxy.close);
    return proxy;
  }

  setUp(() async {
    final before = HttpOverrides.current;
    HttpOverrides.global = _RealNetwork();
    addTearDown(() => HttpOverrides.global = before);
    upstream = await _Upstream.start();
    addTearDown(upstream.close);
    told = [];
  });

  test('a connection that keeps dropping part way through is asked again '
      'until the file has come, and the app is told each time', () async {
    final proxy = proxyFor();
    // Long enough that one part is asked for several times.
    upstream.breaking = const Duration(milliseconds: 400);
    final local = await proxy.address(upstream.url, stored: true);

    final read = await _readAll(local);

    expect(read.cut, isFalse);
    expect(read.bytes, upstream.file);
    expect(told, isNotEmpty);
    expect(told.every((error) => error.status == null), isTrue);
  });

  test('a proxy answering for the server part way through is the server out '
      'of reach for now, not its refusal of the rest', () async {
    final proxy = proxyFor();
    upstream.gatewayPages = 3;
    final local = await proxy.address(upstream.url, stored: true);

    final read = await _readAll(local);

    expect(read.cut, isFalse);
    expect(read.bytes, upstream.file);
    expect(told.map((error) => error.status), contains(502));
  });

  test('out of reach for longer than it keeps trying, the answer ends, '
      'having sent what came', () async {
    final proxy = proxyFor(keepTrying: const Duration(milliseconds: 300));
    upstream.gatewayPages = -1;
    final local = await proxy.address(upstream.url, stored: true);

    final read = await _readAll(local);

    expect(read.cut, isTrue);
    expect(read.bytes, isNotEmpty);
    expect(read.bytes, upstream.file.sublist(0, read.bytes.length));
    expect(told, isNotEmpty);
  });

  test("a proxy's page in place of the first part reaches libmpv at once, "
      'and the app is told', () async {
    final proxy = proxyFor();
    upstream.gatewayFromTheStart = true;
    final local = await proxy.address(upstream.url, stored: true);

    final read = await _readAll(local);

    expect(read.status, 502);
    expect(told.map((error) => error.status), contains(502));
  });
}
