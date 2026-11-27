import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/stream_proxy.dart';

/// A file's bytes, each telling where it is.
Uint8List _file(int length) => Uint8List.fromList([
  for (var i = 0; i < length; i++) (i * 7 + i ~/ 251) & 0xff,
]);

/// A server that sends parts of files and notes what it was asked.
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
  final files = <String, Uint8List>{};

  /// Every range asked for, as `path range`.
  final asked = <String>[];

  /// The connections requests came over, by the port they came from.
  final connections = <int>{};

  /// Whether every request carried the sign-in.
  var allSignedIn = true;

  /// Whether parts are sent, or the whole file whatever is asked.
  var sendsParts = true;

  /// How many answers are to break off half way, as a dropped connection.
  var breakOff = 0;

  /// What to refuse with, instead of sending anything.
  (int, String)? refusal;

  /// What the server says of a file besides sending it, by its path: that
  /// it is streamed from a source, or which rendition it is.
  final says = <String, Map<String, String>>{};

  /// The renditions that can be asked for by name, by path and then name.
  final renditions = <String, Map<String, Uint8List>>{};

  /// What a file is converted to for `?max_kbps=`, by path and then kbps.
  final converted = <String, Map<int, Uint8List>>{};

  Uri url(String path) => Uri.parse('http://127.0.0.1:${_server.port}/$path');

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final path = request.uri.path.substring(1);
    final rendition = request.uri.queryParameters['rendition'];
    final maxKbps = int.tryParse(request.uri.queryParameters['max_kbps'] ?? '');
    asked.add(
      '$path${maxKbps == null ? '' : '?max_kbps=$maxKbps'}'
      '${rendition == null ? '' : '?rendition=$rendition'} '
      '${range ?? 'all'}',
    );
    connections.add(request.connectionInfo!.remotePort);
    if (request.headers.value('authorization') != 'Bearer secret') {
      allSignedIn = false;
    }
    final response = request.response;
    if (refusal case (final status, final body)) {
      response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(body);
      await response.close();
      return;
    }
    if (rendition != null && renditions[path]?[rendition] == null) {
      response
        ..statusCode = 404
        ..headers.contentType = ContentType.json
        ..write(
          '{"error": {"code": "not_found", "message": "no such rendition"}}',
        );
      await response.close();
      return;
    }
    final file =
        converted[path]?[maxKbps] ??
        (rendition == null ? files[path]! : renditions[path]![rendition]!);
    var start = 0;
    var end = file.length - 1;
    final match = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range ?? '');
    final partial = sendsParts && match != null;
    if (partial) {
      if (match[1]!.isEmpty) {
        start = (file.length - int.parse(match[2]!)).clamp(0, file.length);
      } else {
        start = int.parse(match[1]!);
        if (match[2]!.isNotEmpty) {
          end = int.parse(match[2]!).clamp(0, file.length - 1);
        }
      }
    }
    final said = {
      ...?says[path],
      'x-modulo-rendition': ?rendition,
      if (converted[path]?[maxKbps] != null) 'x-modulo-kbps': '$maxKbps',
    };
    final head = [
      if (partial) 'HTTP/1.1 206 Partial Content' else 'HTTP/1.1 200 OK',
      'Content-Type: audio/ogg',
      'Content-Length: ${end - start + 1}',
      if (partial) 'Content-Range: bytes $start-$end/${file.length}',
      'Accept-Ranges: bytes',
    ].join('\r\n');
    if (breakOff > 0) {
      breakOff--;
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
    response.statusCode = partial ? 206 : 200;
    response.headers
      ..contentType = ContentType('audio', 'ogg')
      ..contentLength = end - start + 1
      ..set('accept-ranges', 'bytes');
    if (partial) {
      response.headers.set('content-range', 'bytes $start-$end/${file.length}');
    }
    said.forEach(response.headers.set);
    response.add(Uint8List.sublistView(file, start, end + 1));
    await response.close();
  }
}

/// What libmpv got from one request: the answer's status and headers, and
/// as many bytes as it read before going on.
class _Read {
  _Read(this.status, this.headers, this.bytes);

  final int status;
  final HttpHeaders headers;
  final Uint8List bytes;
}

/// Asks [url] for [range] as libmpv would, over a connection of its own,
/// and reads [most] bytes of the answer before leaving, or all of it.
Future<_Read> _read(Uri url, {String? range, int? most}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    final done = Completer<void>();
    late final StreamSubscription<List<int>> subscription;
    subscription = response.listen(
      (chunk) {
        bytes.add(chunk);
        if (most != null && bytes.length >= most) {
          unawaited(subscription.cancel());
          if (!done.isCompleted) done.complete();
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error) {
        if (!done.isCompleted) done.completeError(error);
      },
    );
    await done.future;
    final read = bytes.takeBytes();
    return _Read(
      response.statusCode,
      response.headers,
      most == null || read.length <= most
          ? read
          : Uint8List.sublistView(read, 0, most),
    );
  } finally {
    client.close(force: true);
  }
}

/// Lets requests through to the network, as they go outside tests.
class _RealNetwork extends HttpOverrides {}

void main() {
  late _Upstream upstream;
  late StreamProxy proxy;
  const signedIn = {'Authorization': 'Bearer secret'};

  setUp(() async {
    // Flutter's test setup answers every request itself with "400". These
    // have to go out for real, if only over the loopback.
    final before = HttpOverrides.current;
    HttpOverrides.global = _RealNetwork();
    addTearDown(() => HttpOverrides.global = before);
    upstream = await _Upstream.start();
    proxy = StreamProxy();
    addTearDown(() async {
      await proxy.close();
      await upstream.close();
    });
  });

  /// libmpv opening an Ogg file, as it did against a test server: from the
  /// start, then the end for its length, then back twice before playing.
  Future<List<_Read>> openLikeLibmpv(Uri local, int length) async => [
    await _read(local, range: 'bytes=0-', most: 32768),
    await _read(local, range: 'bytes=${length - 65307}-'),
    await _read(local, range: 'bytes=25791-', most: 16384),
    await _read(local, range: 'bytes=8294-'),
  ];

  test('opening a stored file asks the server for bounded parts over few '
      'connections, and sends libmpv the right bytes', () async {
    final file = _file(1500000);
    upstream.files['song.opus'] = file;
    final local = await proxy.address(
      upstream.url('song.opus'),
      headers: signedIn,
      stored: true,
    );

    proxy.prefetch(local);
    final reads = await openLikeLibmpv(local, file.length);

    expect(reads.map((read) => read.status), [206, 206, 206, 206]);
    expect(reads[0].bytes, file.sublist(0, 32768));
    expect(
      reads[1].headers.value('content-range'),
      'bytes ${file.length - 65307}-${file.length - 1}/${file.length}',
    );
    expect(reads[1].bytes, file.sublist(file.length - 65307));
    expect(reads[2].bytes, file.sublist(25791, 25791 + 16384));
    expect(reads[3].bytes, file.sublist(8294));
    expect(reads[3].headers.value('content-type'), 'audio/ogg');

    // Its start and end were asked for at once, and every request named
    // where it stops, so each answer was read to its end and its
    // connection used again.
    expect(
      upstream.asked.take(2),
      unorderedEquals(['song.opus bytes=0-262143', 'song.opus bytes=-131072']),
    );
    expect(
      upstream.asked.every((asked) => RegExp(r'=\d*-\d+$').hasMatch(asked)),
      isTrue,
    );
    // Two, for the start and end at once; a third when the next part is
    // asked for while both are still busy, as on a loaded machine.
    expect(upstream.connections.length, lessThanOrEqualTo(3));
    expect(upstream.allSignedIn, isTrue);
  });

  test(
    'a file streamed from a source is only fetched where libmpv asks',
    () async {
      final file = _file(600000);
      upstream.files['source'] = file;
      final local = await proxy.address(
        upstream.url('source'),
        headers: signedIn,
      );

      proxy.prefetch(local);
      final start = await _read(local, range: 'bytes=0-', most: 32768);
      final end = await _read(local, range: 'bytes=${file.length - 65307}-');

      expect(start.bytes, file.sublist(0, 32768));
      expect(end.bytes, file.sublist(file.length - 65307));
      // Nothing at its end before libmpv asked for it there.
      expect(upstream.asked.first, 'source bytes=0-262143');
      expect(upstream.asked, isNot(contains('source bytes=-131072')));
    },
  );

  test('a file shorter than the first part is sent whole', () async {
    final file = _file(70000);
    upstream.files['short'] = file;
    final local = await proxy.address(
      upstream.url('short'),
      headers: signedIn,
      stored: true,
    );

    proxy.prefetch(local);
    final reads = await openLikeLibmpv(local, file.length);
    final past = await _read(local, range: 'bytes=${file.length}-');

    expect(reads[0].bytes, file.sublist(0, 32768));
    expect(reads[1].bytes, file.sublist(file.length - 65307));
    expect(reads[3].bytes, file.sublist(8294));
    expect(past.status, 416);
    expect(past.headers.value('content-range'), 'bytes */${file.length}');
  });

  test('without a range, the whole file is sent', () async {
    final file = _file(400000);
    upstream.files['whole'] = file;
    final local = await proxy.address(upstream.url('whole'), headers: signedIn);

    final read = await _read(local);

    expect(read.status, 200);
    expect(read.headers.value('content-range'), isNull);
    expect(read.bytes, file);
  });

  test("the server's refusal reaches libmpv as it was sent", () async {
    upstream.refusal = (503, '{"error":"stream_failed","message":"No."}');
    final local = await proxy.address(upstream.url('gone'), headers: signedIn);

    final read = await _read(local, range: 'bytes=0-');

    expect(read.status, 503);
    expect(read.headers.contentType?.mimeType, 'application/json');
    expect(
      utf8.decode(read.bytes),
      '{"error":"stream_failed","message":"No."}',
    );
  });

  test(
    'from a server that does not send parts, libmpv gets what it sends',
    () async {
      final file = _file(300000);
      upstream
        ..files['all'] = file
        ..sendsParts = false;
      final local = await proxy.address(upstream.url('all'), headers: signedIn);

      final read = await _read(local, range: 'bytes=0-');

      expect(read.status, 200);
      expect(read.bytes, file);
    },
  );

  test('a part broken off is fetched again from where it got to', () async {
    final file = _file(500000);
    upstream
      ..files['flaky'] = file
      ..breakOff = 1;
    final local = await proxy.address(upstream.url('flaky'), headers: signedIn);

    final read = await _read(local, range: 'bytes=0-');

    expect(read.bytes, file);
    // The next part may have been asked for meanwhile.
    expect(upstream.asked.first, 'flaky bytes=0-262143');
    expect(upstream.asked, contains('flaky bytes=131072-262143'));
  });

  test('a song opened again soon after plays from what was kept', () async {
    final file = _file(900000);
    upstream.files['song.opus'] = file;
    final local = await proxy.address(
      upstream.url('song.opus'),
      headers: signedIn,
      stored: true,
    );
    proxy.prefetch(local);
    await openLikeLibmpv(local, file.length);
    final asked = upstream.asked.length;

    proxy.prefetch(local);
    final again = await openLikeLibmpv(local, file.length);

    expect(again[0].bytes, file.sublist(0, 32768));
    expect(again[1].bytes, file.sublist(file.length - 65307));
    expect(upstream.asked.length, asked);
  });

  test(
    'a file that has changed since is fetched afresh when opened again',
    () async {
      // A song streamed from a source, then kept by the server as its own
      // file, which is another file at the same address.
      final before = _file(700000);
      final after = Uint8List.fromList([
        for (final byte in _file(900000)) byte ^ 0x5a,
      ]);
      upstream.files['song'] = before;
      await proxy.close();
      proxy = StreamProxy(freshFor: Duration.zero);
      final local = await proxy.address(
        upstream.url('song'),
        headers: signedIn,
        stored: true,
      );
      proxy.prefetch(local);
      await openLikeLibmpv(local, before.length);

      upstream.files['song'] = after;
      proxy.prefetch(local);
      final again = await openLikeLibmpv(local, after.length);

      expect(
        again[0].headers.value('content-range'),
        'bytes 0-${after.length - 1}/${after.length}',
      );
      expect(again[0].bytes, after.sublist(0, 32768));
      expect(again[1].bytes, after.sublist(after.length - 65307));
      expect(again[2].bytes, after.sublist(25791, 25791 + 16384));
      expect(again[3].bytes, after.sublist(8294));
    },
  );

  test('a song the server keeps while it is still being read is read to '
      'its end as it began', () async {
    // A song streamed for the first time: a few seconds in, the server
    // keeps a copy of its own, and from then on the same address sends
    // that copy, which is another file altogether.
    final streamed = _file(6000000);
    final kept = Uint8List.fromList([
      for (final byte in _file(5200000)) byte ^ 0x5a,
    ]);
    upstream
      ..files['song'] = streamed
      ..says['song'] = {'x-modulo-streamed': 'true'};
    final local = await proxy.address(upstream.url('song'), headers: signedIn);

    // libmpv reads on from the start, and has the first of it...
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(local);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final response = await request.close();
    final read = BytesBuilder(copy: false);
    final chunks = StreamIterator(response);
    while (read.length < 300000 && await chunks.moveNext()) {
      read.add(chunks.current);
    }
    // ...when the server keeps its copy.
    upstream
      ..files['song'] = kept
      ..says['song'] = {'x-modulo-rendition': 'kept'};
    while (await chunks.moveNext()) {
      read.add(chunks.current);
    }

    // Every byte of it is the stream's: no part of the copy follows.
    final bytes = read.takeBytes();
    expect(bytes.length, streamed.length);
    expect(bytes, streamed);
    // All of it after its first part was asked for in one go, as soon as
    // that part's answer said it was streamed: one answer is of one file.
    expect(upstream.asked, [
      'song bytes=0-262143',
      'song bytes=262144-${streamed.length - 1}',
    ]);
  });

  group('a stored song upgraded while it is read', () {
    final first = _file(3000000);
    final better = Uint8List.fromList([
      for (final byte in _file(2500000)) byte ^ 0x5a,
    ]);

    /// libmpv reading on from the start of the song, which the server
    /// replaces with [better] once 300000 bytes have been read, after which
    /// [stillThere] says whether the first rendition can still be had.
    Future<Uint8List> readWhileUpgraded(
      Uri local, {
      required bool stillThere,
    }) async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(local);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final response = await request.close();
      final read = BytesBuilder(copy: false);
      final chunks = StreamIterator(response);
      try {
        while (read.length < 300000 && await chunks.moveNext()) {
          read.add(chunks.current);
        }
        upstream
          ..files['song'] = better
          ..says['song'] = {'x-modulo-rendition': 'better'}
          ..renditions['song'] = {
            if (stillThere) 'first': first,
            'better': better,
          };
        while (await chunks.moveNext()) {
          read.add(chunks.current);
        }
      } on HttpException {
        // Broken off.
      }
      return read.takeBytes();
    }

    setUp(() {
      upstream
        ..files['song'] = first
        ..says['song'] = {'x-modulo-rendition': 'first'}
        ..renditions['song'] = {'first': first};
    });

    test('is read to its end as it began', () async {
      final local = await proxy.address(
        upstream.url('song'),
        headers: signedIn,
        stored: true,
      );

      final bytes = await readWhileUpgraded(local, stillThere: true);

      expect(bytes.length, first.length);
      expect(bytes, first);
      // After its first part, the rest was asked for of that rendition.
      expect(upstream.asked.first, 'song bytes=0-262143');
      expect(
        upstream.asked.skip(1),
        everyElement(startsWith('song?rendition=first ')),
      );
    });

    test('ends where its rendition went, and plays the new one when opened '
        'again', () async {
      await proxy.close();
      proxy = StreamProxy(freshFor: Duration.zero);
      final local = await proxy.address(
        upstream.url('song'),
        headers: signedIn,
        stored: true,
      );

      final bytes = await readWhileUpgraded(local, stillThere: false);

      // Only the first rendition's bytes, as far as they went.
      expect(bytes.length, lessThan(first.length));
      expect(bytes, first.sublist(0, bytes.length));

      final again = await _read(local, range: 'bytes=0-');
      expect(again.bytes, better);
    });
  });

  test('only what the proxy gave out can be fetched through it', () async {
    upstream.files['song.opus'] = _file(1000);
    final local = await proxy.address(
      upstream.url('song.opus'),
      headers: signedIn,
    );

    final guessed = await _read(
      local.replace(pathSegments: ['guess', ...local.pathSegments.skip(1)]),
      range: 'bytes=0-',
    );
    final unknown = await _read(
      local.replace(pathSegments: [local.pathSegments.first, '99']),
      range: 'bytes=0-',
    );

    expect(local.host, '127.0.0.1');
    expect((guessed.status, unknown.status), (404, 404));
    expect(upstream.asked, isEmpty);
  });

  test("libmpv's messages name the server's own addresses", () async {
    final song = upstream.url('song.opus');
    final local = await proxy.address(song, headers: signedIn);

    expect(proxy.restore('Failed to open $local.'), 'Failed to open $song.');
    expect(proxy.upstreamOf(local), song);
    expect(proxy.restore('Nothing to see'), 'Nothing to see');
  });

  group('at fewer kbps', () {
    int? ceiling = 192;
    final arrivals = <int>[];
    late StreamProxy lowering;
    late Uint8List original, high, low;

    setUp(() {
      ceiling = 192;
      arrivals.clear();
      lowering = StreamProxy(
        ceiling: () => ceiling,
        onThroughput: (bytes, took) => arrivals.add(bytes),
      );
      addTearDown(lowering.close);
      original = _file(3000000);
      high = Uint8List.fromList(_file(900000).reversed.toList());
      low = Uint8List.fromList([for (final b in _file(500000)) b ^ 0x55]);
      upstream.files['song.flac'] = original;
      upstream.converted['song.flac'] = {192: high, 96: low};
    });

    test('a file is asked for at the ceiling as it is first fetched, and '
        'kept at it to its end however the ceiling changes', () async {
      final local = await lowering.address(
        upstream.url('song.flac'),
        headers: signedIn,
        stored: true,
      );
      expect(lowering.begun(local), isFalse);

      final reads = await openLikeLibmpv(local, high.length);
      expect(reads[0].bytes, high.sublist(0, 32768));
      expect(reads[3].bytes, high.sublist(8294));
      expect(lowering.begun(local), isTrue);
      expect(upstream.asked, everyElement(contains('?max_kbps=192 ')));

      // Part way through, it is still the file it began as.
      ceiling = 96;
      final later = await _read(local, range: 'bytes=600000-600999');
      expect(later.bytes, high.sublist(600000, 601000));
      expect(upstream.asked, everyElement(contains('?max_kbps=192 ')));
    });

    test('played from its start again, it is asked for at the ceiling now, '
        'and none of what was kept at the old one is sent', () async {
      final local = await lowering.address(
        upstream.url('song.flac'),
        headers: signedIn,
        stored: true,
      );
      lowering.prefetch(local);
      await openLikeLibmpv(local, high.length);

      ceiling = 96;
      lowering.prefetch(local);
      final again = await openLikeLibmpv(local, low.length);
      expect(again[0].bytes, low.sublist(0, 32768));
      expect(again[1].bytes, low.sublist(low.length - 65307));
      expect(again[3].bytes, low.sublist(8294));

      // As it is, once no ceiling is asked for.
      ceiling = null;
      expect(lowering.requality(local), isTrue);
      expect(lowering.requality(local), isFalse);
      final whole = await _read(local, range: 'bytes=0-99999');
      expect(whole.bytes, original.sublist(0, 100000));
      expect(upstream.asked.last, startsWith('song.flac bytes='));
    });

    test('how fast large parts arrive is told', () async {
      final local = await lowering.address(
        upstream.url('song.flac'),
        headers: signedIn,
        stored: true,
      );
      lowering.prefetch(local);
      await _read(local, range: 'bytes=0-');

      expect(arrivals, isNotEmpty);
      expect(arrivals, everyElement(greaterThanOrEqualTo(256 * 1024)));
    });
  });
}
