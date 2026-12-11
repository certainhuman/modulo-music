import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:modulo/server/server_api.dart'
    show ServerUnreachableException, isStandIn;

/// Stands between libmpv and the server, on this device's loopback.
///
/// libmpv's FFmpeg opens a new connection for every jump within a file, and
/// opening an audio file takes several: an Ogg file is read at its start,
/// then at its end for its length, then twice more back near the start. An
/// MP3's tags are at its end too. Through a TLS proxy such as Cloudflare
/// each new connection costs several round trips before the first byte,
/// which on a phone add up to seconds before a song starts.
///
/// libmpv's connections to this proxy cost nothing. The proxy asks the
/// server for what libmpv reads over connections it keeps open, a bounded
/// part at a time, so that each answer is read to its end and its
/// connection can be used again. It keeps the start and end of the files it
/// fetched recently, which is where a player jumps about when opening one,
/// and fetches both before they are asked for when told what will play.
///
/// What it keeps of a file is checked when the file is opened again: a song
/// streamed from a source is kept by the server as it plays, and from then
/// on the same address sends the server's own file, which is another file
/// altogether. A part of one must never follow a part of the other, which
/// libmpv cannot read and takes for the end of the song. So a song that is
/// streamed from a source is asked for whole as soon as its first part
/// comes, in one answer, which is of one file: the server keeps its copy
/// seconds later, when a player fetching part by part is still at it.
///
/// A file the server keeps can change too, as when better audio replaces
/// it. Once the server has said which of the track's renditions it is
/// sending, the rest of the file is asked for of that rendition, until the
/// file is opened afresh; and no answer to libmpv ever carries parts of two
/// files, whatever the server sends.
///
/// A file can be asked for at fewer kbps than it has, as [ceiling] says:
/// `?max_kbps=`, which the server answers with the song converted. That is
/// settled when the file is first fetched, and again only when it is
/// opened to play from the start ([prefetch]) or [requality] asks, never
/// part way through: the converted file is another file. How fast the
/// server's parts arrive goes to [onThroughput], to choose by.
///
/// When the server cannot be reached for a part, as when the connection is
/// refused or drops, or something else answers for the server, and asking
/// again at once does no better, that goes to [onUnreachable] as any
/// request's failure does, so that the app goes offline; and [outOfReach]
/// says so until a part arrives. A part of a file the server has begun to
/// send is then asked
/// for again, waiting longer each time, for [keepTrying]: libmpv plays on
/// from what it has meanwhile, and a moment without signal costs nothing.
/// Only after that does the answer end.
///
/// It listens on the loopback only, at a random path, and fetches only the
/// addresses it was given: other apps on the device must not be able to use
/// it to fetch through the person's sign-in.
class StreamProxy {
  StreamProxy({
    HttpClient? client,
    this.freshFor = const Duration(seconds: 10),
    this.ceiling,
    this.onThroughput,
    this.onUnreachable,
    this.keepTrying = const Duration(seconds: 30),
    this.firstRetry = const Duration(seconds: 1),
  }) : _client =
           client ??
           (HttpClient()
             // Long enough that the next song, or a seek a minute later,
             // still finds a connection open.
             ..idleTimeout = const Duration(seconds: 90)
             ..connectionTimeout = const Duration(seconds: 30)
             ..autoUncompress = false);

  final HttpClient _client;

  /// How long the start of a file is trusted to be the server's current
  /// one. Opening a file again later fetches its start afresh, and if the
  /// server's answer shows the file has changed, the rest kept of it goes.
  final Duration freshFor;

  /// The most kbps a file is to be asked for at as it is first fetched, or
  /// `null` for as it is.
  final int? Function()? ceiling;

  /// Told how many bytes of a part of a stored file arrived and how long
  /// they took, from the first, for parts of at least [measuredFrom].
  final void Function(int bytes, Duration took)? onThroughput;

  /// Told each time the server could not be reached for a part.
  final void Function(ServerUnreachableException error)? onUnreachable;

  /// How long a part of a file the server has begun to send is asked for
  /// again after the server could not be reached for it: about as long as
  /// libmpv waits for more before it gives up on the file.
  final Duration keepTrying;

  /// How long it waits before asking again the first time; twice as long
  /// each time after, up to [_longestWait].
  final Duration firstRetry;

  static const _longestWait = Duration(seconds: 4);

  /// How long the server may take to answer a request for a part, and to
  /// send the next bytes of one, before it is taken to be out of reach.
  static const answerTimeout = Duration(seconds: 30);
  static const stallTimeout = Duration(seconds: 20);

  /// The least of a part whose arrival is timed: less says more about how
  /// long the server takes to answer than about how fast it sends.
  static const measuredFrom = 256 * 1024;

  /// The first part of a file asked for, and the most asked for in one go
  /// after it doubles with each part read in a row.
  static const firstPart = 256 * 1024;
  static const largestPart = 4 * 1024 * 1024;

  /// How much of a file's end is fetched ahead: enough for the last Ogg
  /// page, which a player reads for the length, and for tags at the end.
  static const endPart = 128 * 1024;

  /// How much libmpv reads of one answer before it is taken to be reading
  /// on. Opening a file, it reads a little at each place it looks.
  static const readingOn = 96 * 1024;

  /// How many bytes of finished parts are kept in all, before the parts of
  /// the files played longest ago are let go.
  static const kept = 48 * 1024 * 1024;

  /// The most of a song streamed from a source that is asked for in one go
  /// after its first part: a song, not a recording hours long, which is
  /// still read part by part.
  static const restOfStreamed = 24 * 1024 * 1024;

  /// Whether the server could not be reached the last time a part was
  /// asked of it: until one arrives again.
  bool get outOfReach => _outOfReach;
  bool _outOfReach = false;

  final String _secret = _randomPath();
  final _byId = <String, _Resource>{};
  final _byUpstream = <String, _Resource>{};
  Future<HttpServer>? _server;
  bool _closed = false;

  /// The address libmpv can fetch [upstream] from, which this proxy fetches
  /// with [headers].
  ///
  /// A [stored] file is one the server sends from a file of its own, rather
  /// than streaming it from a source as it goes: its end can be fetched
  /// ahead without costing the server a source's time.
  Future<Uri> address(
    Uri upstream, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {
    final server = await _start();
    final key = upstream.toString();
    final resource = _byUpstream[key] ??= _Resource(
      upstream,
      id: '${_byUpstream.length}',
    );
    _byId[resource.id] = resource;
    resource
      ..headers = Map.of(headers)
      ..stored = stored;
    return Uri(
      scheme: 'http',
      host: server.address.address,
      port: server.port,
      pathSegments: [_secret, resource.id],
    );
  }

  /// Starts fetching the start of the file at [local], an address this
  /// proxy gave out, and the end of a stored one, before libmpv asks.
  void prefetch(Uri local) {
    final resource = _resourceAt(local);
    if (resource == null || !resource.ranged) return;
    // About to play from its start, whatever libmpv still reads of it: at
    // what it would be asked for at now.
    _settleCeiling(resource, ceiling?.call());
    resource
      ..touch()
      ..reopen(freshFor);
    if (resource.pieceAt(0) == null) _startPiece(resource, 0, firstPart);
    if (resource.stored) _fetchEnd(resource).ignore();
  }

  /// Has the file at [local], an address this proxy gave out, asked for at
  /// what [ceiling] says now, letting go of what was kept of it at any
  /// other, as when it is to be opened again after it stalled. Says whether
  /// that changed what it is asked for at.
  bool requality(Uri local) {
    final resource = _resourceAt(local);
    if (resource == null) return false;
    return _settleCeiling(resource, ceiling?.call());
  }

  /// Whether the server has begun answering for the file at [local]: until
  /// then, waiting says nothing of how fast it sends.
  bool begun(Uri local) => _resourceAt(local)?.identity != null;

  /// The server's own address for [local], if it is an address this proxy
  /// gave out.
  Uri? upstreamOf(Uri local) => _resourceAt(local)?.upstream;

  /// [text] with every address this proxy gave out put back as the
  /// server's own, as in libmpv's messages about what it could not play.
  String restore(String text) {
    if (!text.contains(_secret)) return text;
    return text.replaceAllMapped(
      RegExp('http://[^/\\s]+/${RegExp.escape(_secret)}/(\\d+)'),
      (match) => _byId[match[1]]?.upstream.toString() ?? match[0]!,
    );
  }

  Future<void> close() async {
    _closed = true;
    final server = _server;
    _server = null;
    if (server != null) await (await server).close(force: true);
    _client.close(force: true);
  }

  Future<HttpServer> _start() {
    if (_closed) throw StateError('The stream proxy has been closed');
    return _server ??= HttpServer.bind(InternetAddress.loopbackIPv4, 0).then((
      server,
    ) {
      server.listen((request) => unawaited(_serve(request)));
      return server;
    });
  }

  _Resource? _resourceAt(Uri local) {
    final segments = local.pathSegments;
    if (segments.length != 2 || segments[0] != _secret) return null;
    return _byId[segments[1]];
  }

  // --- Answering libmpv -----------------------------------------------------

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final resource = _resourceAt(request.uri);
      if (resource == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (request.method != 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      resource.touch();
      final header = request.headers.value(HttpHeaders.rangeHeader);
      final asked = _Range.parse(header);
      if (!resource.ranged || asked == null) {
        await _pass(resource, request);
        return;
      }
      // From its start is how libmpv opens a file.
      if (asked.start == 0) resource.reopen(freshFor);
      await _answer(resource, asked, request, whole: header == null);
    } on Object {
      // libmpv went away, or the server could not be reached part way:
      // all that is left is to end the answer, which libmpv reads as such.
      try {
        // Only if nothing was sent yet.
        response.statusCode = HttpStatus.badGateway;
      } on StateError {
        // The answer had begun.
      }
      try {
        await response.close();
      } on Object {
        // Already gone.
      }
    } finally {
      _letGo();
    }
  }

  /// Answers [asked] from the parts of [resource] kept or fetched now, or
  /// with all of it if libmpv asked for the [whole] file, without a range.
  Future<void> _answer(
    _Resource resource,
    _Range asked,
    HttpRequest request, {
    required bool whole,
  }) async {
    final response = request.response;
    // Where an end asked for before the length was known starts, in case
    // that is what this wants.
    if (resource.pieceAt(asked.start ?? -1) == null) {
      await resource.endArriving;
    }

    var length = resource.length;
    if (length == null) {
      // Nothing is known of it yet: the first part fetched says how long
      // it is, or that the server will not send parts, or why it will not
      // send it at all.
      final start = asked.start ?? 0;
      final first = asked.start == null
          ? await _fetchEnd(resource, size: asked.suffix!)
          : resource.pieceAt(start) ?? _startPiece(resource, start, firstPart);
      final outcome = await first.answered;
      if (outcome is _Refused) {
        await _refuse(response, outcome);
        return;
      }
      if (!resource.ranged) {
        await _pass(resource, request);
        return;
      }
      length = resource.length!;
    }
    // What the server said of the file whose length this answer gives: every
    // part sent in it must be of that file.
    final identity = resource.identity;
    final forgotten = resource.forgotten;

    final start = asked.start ?? math.max(0, length - asked.suffix!);
    final end = math.min(asked.end ?? length - 1, length - 1);
    if (start >= length || end < start) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      await response.close();
      return;
    }

    response
      ..statusCode = whole ? HttpStatus.ok : HttpStatus.partialContent
      ..contentLength = end - start + 1
      ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (!whole) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$length',
      );
    }
    if (resource.contentType case final type?) {
      response.headers.set(HttpHeaders.contentTypeHeader, type);
    }

    var position = start;
    var size = firstPart;
    var sent = 0;
    while (position <= end) {
      if (resource.forgotten != forgotten) {
        // Let go of to be asked for at another bitrate: what is asked for
        // now is another file.
        throw HttpException('The file was let go of while it was sent');
      }
      var kept = resource.pieceAt(position);
      if (kept != null &&
          await kept.answered is! _Refused &&
          kept.identity != identity) {
        // Kept of the file as it was, while something still read it.
        resource.pieces.remove(kept);
        kept = null;
      }
      final piece = kept ?? _startPiece(resource, position, size);
      if (await piece.answered case final _Refused refused) {
        throw HttpException('The server refused a part: ${refused.status}');
      }
      if (piece.identity != identity) {
        // Ended here, rather than go on with another file.
        throw HttpException('The file changed while it was being sent');
      }
      final after = piece.end;
      piece.readers++;
      try {
        await for (final bytes in piece.read(
          position,
          math.min(after, end + 1),
        )) {
          response.add(bytes);
          sent += bytes.length;
          // Once libmpv is reading on rather than looking about the file,
          // the next part is asked for while this one is sent.
          if (sent >= readingOn &&
              resource.forgotten == forgotten &&
              after <= end &&
              after < length &&
              resource.pieceAt(after) == null) {
            size = math.min(size * 2, largestPart);
            _startPiece(resource, after, size);
          }
          await response.flush();
        }
      } finally {
        piece.readers--;
      }
      position = after;
      resource.trimMiddle(keepingAround: position);
    }
    await response.close();
  }

  /// Hands the server's refusal on to libmpv as it came.
  Future<void> _refuse(HttpResponse response, _Refused refused) async {
    response.statusCode = refused.status;
    if (refused.contentType case final type?) {
      response.headers.set(HttpHeaders.contentTypeHeader, type);
    }
    response.add(refused.body);
    await response.close();
  }

  /// Passes libmpv's request on as it is, and the server's answer back, for
  /// a server that does not send parts of files.
  Future<void> _pass(_Resource resource, HttpRequest request) async {
    _firstFetch(resource);
    final upstream = await _client.getUrl(resource.asked);
    _ask(upstream, resource, request.headers.value(HttpHeaders.rangeHeader));
    final answer = await upstream.close();
    final response = request.response..statusCode = answer.statusCode;
    for (final name in const [
      HttpHeaders.contentTypeHeader,
      HttpHeaders.contentRangeHeader,
      HttpHeaders.acceptRangesHeader,
    ]) {
      if (answer.headers.value(name) case final value?) {
        response.headers.set(name, value);
      }
    }
    if (answer.contentLength >= 0) {
      response.contentLength = answer.contentLength;
    }
    await response.addStream(answer);
    await response.close();
  }

  // --- Asking the server ------------------------------------------------------

  /// Settles the most kbps [resource] is asked for at, if not yet.
  void _firstFetch(_Resource resource) {
    if (!resource.decided) _settleCeiling(resource, ceiling?.call());
  }

  /// Has [resource] asked for at [kbps] from now on, and says whether that
  /// changed it.
  bool _settleCeiling(_Resource resource, int? kbps) {
    final changed = resource.decided && resource.maxKbps != kbps;
    resource
      ..decided = true
      ..maxKbps = kbps;
    if (changed) resource.forget();
    return changed;
  }

  void _ask(HttpClientRequest upstream, _Resource resource, String? range) {
    upstream.followRedirects = true;
    resource.headers.forEach(upstream.headers.set);
    upstream.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (range != null) upstream.headers.set(HttpHeaders.rangeHeader, range);
  }

  /// Starts fetching [size] bytes of [resource] from [start], or fewer where
  /// the file, or a part already kept, ends first.
  _Piece _startPiece(_Resource resource, int start, int size) {
    var end = start + size;
    if (resource.length case final length?) end = math.min(end, length);
    if (resource.nextPieceAfter(start) case final next?) {
      end = math.min(end, next.start);
    }
    final piece = _Piece(start, end, opening: resource.opening);
    resource.pieces.add(piece);
    unawaited(_fill(resource, piece, 'bytes=$start-${end - 1}'));
    return piece;
  }

  /// Asks for all of [resource] after [from] in one go, if it is a song the
  /// server streams from a source and nothing is kept or arriving there.
  void _fetchRestOfStreamed(_Resource resource, int from) {
    final length = resource.length;
    if (length == null || from >= length) return;
    if (length - from > restOfStreamed) return;
    if (resource.pieceAt(from) != null) return;
    _startPiece(resource, from, length - from);
  }

  Future<_Piece> _fetchPiece(_Resource resource, int start, int size) async {
    final piece = _startPiece(resource, start, size);
    await piece.answered;
    return piece;
  }

  /// Fetches the end of [resource], [size] bytes of it, unless it is kept.
  ///
  /// While its length is unknown, the end is asked for by its size alone,
  /// and where it starts is only known once the server answers: until then,
  /// [_Resource.endArriving] holds back requests that may want it.
  Future<_Piece> _fetchEnd(_Resource resource, {int size = endPart}) async {
    if (resource.length case final length?) {
      var start = math.max(0, length - size);
      for (
        var kept = resource.pieceAt(start);
        kept != null;
        kept = resource.pieceAt(start)
      ) {
        if (kept.end >= length) return kept;
        start = kept.end;
      }
      return _fetchPiece(resource, start, length - start);
    }
    if (resource.endPiece case final arriving?) return arriving;
    final piece = _Piece.atEnd(size, opening: resource.opening);
    resource
      ..endPiece = piece
      ..pieces.add(piece);
    final placed = Completer<void>();
    resource.endArriving = placed.future;
    unawaited(_fill(resource, piece, 'bytes=-$size'));
    try {
      // Placed once its answer's headers say where it starts.
      await piece.answered;
      return piece;
    } finally {
      placed.complete();
      resource.endPiece = null;
    }
  }

  /// Fetches [piece] of [resource] with the [range] given, and keeps what
  /// arrives in it. If the connection fails it is asked for again from
  /// where it got to: once, or, where the server could not be reached for
  /// a file it has begun to send, for as long as [keepTrying].
  Future<void> _fill(_Resource resource, _Piece piece, String range) async {
    Stopwatch? failing;
    var wait = firstRetry;
    for (var attempt = 1; ; attempt++) {
      try {
        await _fillOnce(resource, piece, range);
        _outOfReach = false;
        return;
      } on _NotRanged catch (error) {
        piece.fail(error);
        resource.pieces.remove(piece);
        return;
      } on _Abandoned catch (error) {
        piece.fail(error);
        return;
      } on Object catch (error) {
        final refused = piece.isAnswered && piece.outcome is _Refused;
        final unreachable = !refused && _unreachable(error);
        // A connection the server had let go of just then fails once, and
        // the next is made at once: only a second failure says anything.
        if (unreachable && attempt >= 2) {
          _outOfReach = true;
          onUnreachable?.call(
            ServerUnreachableException(
              'Could not reach the server for a song.',
              timedOut: error is TimeoutException,
              status: error is _StandIn ? error.status : null,
            ),
          );
        }
        final patient = unreachable && resource.identity != null;
        failing ??= Stopwatch()..start();
        if (refused ||
            _closed ||
            (patient ? failing.elapsed >= keepTrying : attempt >= 2)) {
          piece.fail(error);
          resource.pieces.remove(piece);
          return;
        }
        // Once more at once, as a connection let go of by the server just
        // then needs; after that, a little later each time.
        if (attempt >= 2) {
          await Future<void>.delayed(wait);
          wait = wait * 2 > _longestWait ? _longestWait : wait * 2;
          if (piece.abandoned || _closed) {
            piece.fail(const _Abandoned());
            return;
          }
        }
        // Again from where it got to.
        if (piece.received > 0) {
          range = 'bytes=${piece.start + piece.received}-${piece.end - 1}';
        }
      }
    }
  }

  /// Whether [error], from asking for a part, says that the server could
  /// not be reached: the connection could not be made, dropped or went
  /// quiet, or something else answered for the server.
  static bool _unreachable(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is TlsException ||
      error is _StandIn ||
      error is _Lost ||
      // The client's own, as when the connection closes part way through.
      (error is HttpException && error is! _Mismatch);

  Future<void> _fillOnce(_Resource resource, _Piece piece, String range) async {
    _firstFetch(resource);
    final pinned = resource.rendition;
    final upstream = await _client.getUrl(resource.asked);
    _ask(upstream, resource, range);
    final answer = await upstream.close().timeout(answerTimeout);
    if (piece.abandoned) {
      // Of a file let go of while it was asked for: nothing it says is of
      // the file now.
      await answer.listen(null).cancel();
      throw const _Abandoned();
    }
    final sent = answer.statusCode == HttpStatus.partialContent
        ? _ContentRange.parse(
            answer.headers.value(HttpHeaders.contentRangeHeader),
          )
        : null;
    final rendition = answer.headers.value('x-modulo-rendition');
    final identity = [
      sent?.length,
      rendition,
      answer.headers.value('x-modulo-streamed'),
      answer.headers.value(HttpHeaders.lastModifiedHeader),
    ].join(' ');

    if (piece.isAnswered) {
      // A second attempt: the rest must follow on from what came, of the
      // same file.
      if (answer.statusCode >= 400) {
        final type = answer.headers.value(HttpHeaders.contentTypeHeader);
        if (isStandIn(answer.statusCode, type, await _bodyOf(answer))) {
          throw _StandIn(answer.statusCode);
        }
        throw const _Mismatch('The server did not send the rest of a part');
      }
      if (sent == null ||
          sent.start != piece.start + piece.received ||
          identity != piece.identity) {
        await answer.drain<void>().catchError((_) {});
        throw const _Mismatch('The server did not send the rest of a part');
      }
    } else if (sent != null && sent.length != null) {
      if (piece.isPlaced && sent.start != piece.start) {
        await answer.drain<void>().catchError((_) {});
        throw const _Mismatch('The server sent another part than asked for');
      }
      piece.identity = identity;
      resource.answered(
        identity: identity,
        rendition: rendition,
        length: sent.length!,
        contentType: answer.headers.value(HttpHeaders.contentTypeHeader),
      );
      // All of the end asked for, or less of a part than asked for where
      // the file ends first.
      piece.place(sent.start, sent.end + 1);
      piece.answer(const _Sending());
      if (resource.stored && resource.endPiece == null) {
        // Now that it is known where the end is.
        _fetchEnd(resource).ignore();
      }
      if (answer.headers.value('x-modulo-streamed') != null) {
        // Before the server keeps a copy of it, which is another file.
        _fetchRestOfStreamed(resource, piece.end);
      }
    } else if (answer.statusCode >= 400) {
      final type = answer.headers.value(HttpHeaders.contentTypeHeader);
      final body = await _bodyOf(answer);
      final standIn = isStandIn(answer.statusCode, type, body);
      // Of a file the server has begun to send, something else answering
      // for it means the server is out of reach for now, not that it
      // refuses the rest.
      if (standIn && resource.identity != null) {
        throw _StandIn(answer.statusCode);
      }
      if (pinned != null && resource.rendition == pinned) {
        // Gone, as when better audio replaced it: what the server has now
        // is asked for next.
        resource.rendition = null;
      }
      final refused = _Refused(answer.statusCode, type, body);
      piece.answer(refused);
      if (standIn) {
        // Handed on to libmpv as it came, which fails at once rather than
        // waiting; the app is told why.
        _outOfReach = true;
        onUnreachable?.call(
          ServerUnreachableException(
            'Could not reach the server for a song.',
            status: refused.status,
          ),
        );
      }
      throw HttpException('The server refused a part: ${refused.status}');
    } else {
      // The whole of it, or a part of something whose length is unknown:
      // libmpv's requests are passed on as they are from now on.
      resource.ranged = false;
      piece.answer(const _Sending());
      await answer.drain<void>().catchError((_) {});
      throw const _NotRanged();
    }

    final arriving = Stopwatch();
    final before = piece.received;
    await for (final bytes in answer.timeout(stallTimeout)) {
      // Leaving the answer closes its connection, so that what is asked
      // for instead has it all. libmpv, if it still reads this, is about to
      // open the file again.
      if (piece.abandoned) throw const _Abandoned();
      arriving.start();
      piece.add(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    }
    if (piece.received != piece.end - piece.start) {
      throw const _Lost('The server sent less of a part than it said');
    }
    piece.finish();
    final arrived = piece.received - before;
    // Only of files the server keeps: one it relays from a source comes as
    // fast as the source sends it.
    if (resource.stored && arrived >= measuredFrom) {
      onThroughput?.call(arrived, arriving.elapsed);
    }
  }

  /// The most of an answer that is not the audio that is read: enough to
  /// tell the server's words from a proxy's page.
  static const _bodyLimit = 64 * 1024;

  static Future<Uint8List> _bodyOf(HttpClientResponse answer) async {
    final body = BytesBuilder(copy: false);
    await for (final bytes in answer.timeout(stallTimeout)) {
      body.add(bytes);
      if (body.length >= _bodyLimit) break;
    }
    return body.takeBytes();
  }

  /// Lets go of kept parts beyond [kept], those of the files touched
  /// longest ago first.
  void _letGo() {
    var total = 0;
    for (final resource in _byUpstream.values) {
      total += resource.keptBytes;
    }
    if (total <= kept) return;
    final oldestFirst = _byUpstream.values.toList()
      ..sort((a, b) => a.touched.compareTo(b.touched));
    for (final resource in oldestFirst) {
      if (total <= kept) return;
      total -= resource.letGo();
    }
  }

  static String _randomPath() {
    final random = math.Random.secure();
    return base64Url
        .encode(List.generate(18, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }
}

/// A file libmpv was given the proxy's address for.
class _Resource {
  _Resource(this.upstream, {required this.id});

  final Uri upstream;
  final String id;
  Map<String, String> headers = const {};
  bool stored = false;

  /// How long it is, once the server has said.
  int? length;
  String? contentType;

  /// Whether the server sends parts of it: until found not to, it does.
  bool ranged = true;

  /// The parts kept or arriving, in no particular order.
  final pieces = <_Piece>[];

  /// The end, asked for before its length was known, until it is placed.
  _Piece? endPiece;
  Future<void> endArriving = Future.value();

  /// What the server's answers say about which file it is sending: its
  /// length, its rendition and when it changed.
  String? identity;

  /// The rendition the server last said it was sending, which the rest of
  /// the file is asked for of until it is opened afresh: the server's best
  /// can change part way through, as when better audio replaces it.
  String? rendition;

  /// Whether the most kbps it is asked for at is settled, and what that is:
  /// `null` for the file as it is.
  bool decided = false;
  int? maxKbps;

  /// How many times it was let go of: see [forget].
  int forgotten = 0;

  /// Where parts of it are asked for.
  Uri get asked {
    final query = {
      ...upstream.queryParameters,
      'max_kbps': ?maxKbps?.toString(),
      'rendition': ?rendition,
    };
    return query.length == upstream.queryParameters.length
        ? upstream
        : upstream.replace(queryParameters: query);
  }

  /// Lets go of all that is kept and known of it, so that it is asked for
  /// afresh: it is to be another file. Parts still arriving stop.
  void forget() {
    forgotten++;
    for (final piece in pieces) {
      piece.abandoned = true;
    }
    pieces.clear();
    endPiece = null;
    identity = null;
    length = null;
    rendition = null;
    opening++;
  }

  int touched = 0;
  static int _clock = 0;
  void touch() => touched = ++_clock;

  /// How many times it has been opened afresh: a part asked for before the
  /// last of them may be of the file as it was.
  int opening = 0;

  /// Notes what the server said of the file in answer to a part, and if it
  /// is another file than the one kept, lets go of what was kept of that.
  void answered({
    required String identity,
    required String? rendition,
    required int length,
    required String? contentType,
  }) {
    if (this.identity case final kept? when kept != identity) {
      // Parts of another file go. Of those not answered yet, the ones asked
      // for since it was opened afresh are taken to be of the file as it
      // is; those asked for before, as the rest of a song that was
      // streaming, of the file as it was.
      pieces.removeWhere(
        (piece) =>
            piece.readers == 0 &&
            (piece.isAnswered
                ? piece.identity != identity
                : piece.opening < opening),
      );
    }
    this.identity = identity;
    this.rendition = rendition;
    this.length = length;
    this.contentType = contentType ?? this.contentType;
  }

  /// Lets go of the start of the file if it was fetched longer ago than
  /// [freshFor], along with what is known of its length, so that opening
  /// it again asks the server afresh.
  void reopen(Duration freshFor) {
    final stale = pieces.where(
      (piece) =>
          piece.isPlaced &&
          piece.start == 0 &&
          piece.isDone &&
          piece.readers == 0 &&
          piece.age > freshFor,
    );
    if (stale.isEmpty) return;
    pieces.removeWhere(stale.toList().contains);
    length = null;
    rendition = null;
    opening++;
  }

  _Piece? pieceAt(int position) {
    for (final piece in pieces) {
      if (piece.isPlaced && piece.start <= position && position < piece.end) {
        return piece;
      }
    }
    return null;
  }

  _Piece? nextPieceAfter(int position) {
    _Piece? next;
    for (final piece in pieces) {
      if (piece.isPlaced &&
          piece.start > position &&
          (next == null || piece.start < next.start)) {
        next = piece;
      }
    }
    return next;
  }

  int get keptBytes => pieces.fold(0, (sum, piece) => sum + piece.received);

  /// Lets go of finished parts in the middle of the file, other than the
  /// two nearest ahead of [keepingAround]: libmpv keeps what it has read,
  /// so only its start, its end and what is about to be read are wanted
  /// again.
  void trimMiddle({required int keepingAround}) {
    final length = this.length;
    if (length == null) return;
    final middle =
        [
          for (final piece in pieces)
            if (piece.complete &&
                piece.readers == 0 &&
                piece.start > 0 &&
                piece.end < length)
              piece,
        ]..sort(
          (a, b) => (a.start - keepingAround).abs().compareTo(
            (b.start - keepingAround).abs(),
          ),
        );
    for (final piece in middle.skip(2)) {
      pieces.remove(piece);
    }
  }

  /// Lets go of every finished part no one is reading, and says how many
  /// bytes that freed.
  int letGo() {
    var freed = 0;
    pieces.removeWhere((piece) {
      final idle = piece.isDone && piece.readers == 0;
      if (idle) freed += piece.received;
      return idle;
    });
    return freed;
  }
}

/// What the server said when first asked for a part.
sealed class _Outcome {
  const _Outcome();
}

/// It is sending the part.
class _Sending extends _Outcome {
  const _Sending();
}

/// It would not send it, and why.
class _Refused extends _Outcome {
  const _Refused(this.status, this.contentType, this.body);

  final int status;
  final String? contentType;
  final Uint8List body;
}

class _NotRanged implements Exception {
  const _NotRanged();
}

/// A part of a file let go of: see [_Resource.forget].
class _Abandoned implements Exception {
  const _Abandoned();
}

/// Something other than the server answered for it: see [isStandIn].
class _StandIn implements Exception {
  const _StandIn(this.status);

  final int status;
}

/// The connection ended before all of a part came.
class _Lost extends HttpException {
  const _Lost(super.message);
}

/// The server sent something other than what was asked for.
class _Mismatch extends HttpException {
  const _Mismatch(super.message);
}

/// Bytes `[start, end)` of a file, as they arrive.
class _Piece {
  _Piece(this.start, this.end, {required this.opening}) : _placed = true;

  /// Which opening of its file it was asked for in: see
  /// [_Resource.opening].
  final int opening;

  /// When it was asked for.
  final _asked = Stopwatch()..start();
  Duration get age => _asked.elapsed;

  /// The last [size] bytes of a file whose length is not known yet.
  _Piece.atEnd(int size, {required this.opening})
    : start = -1,
      end = -1,
      _placed = false,
      _size = size;

  int start;
  int end;
  bool _placed;
  int _size = 0;
  bool get isPlaced => _placed;

  final _chunks = <Uint8List>[];
  int received = 0;
  int readers = 0;

  /// Whether its file was let go of: it stops arriving.
  bool abandoned = false;

  /// What the server's answer said of the file this is part of: see
  /// [_Resource.identity].
  String? identity;

  final _answered = Completer<_Outcome>();
  Future<_Outcome> get answered => _answered.future;
  bool get isAnswered => _answered.isCompleted;
  _Outcome? _outcome;
  _Outcome? get outcome => _outcome;

  bool _done = false;
  Object? _error;
  bool get isDone => _done;
  bool get complete => _done && _error == null && received == end - start;

  var _changed = Completer<void>();

  /// Says where the piece is in the file, once the server has: for one
  /// asked for at the end, where it starts, and for one that runs past the
  /// end of the file, where it stops.
  void place(int start, int end) {
    if (_placed) {
      this.end = math.min(this.end, end);
      return;
    }
    assert(end - start <= _size);
    this.start = start;
    this.end = end;
    _placed = true;
  }

  void answer(_Outcome outcome) {
    if (_answered.isCompleted) return;
    _outcome = outcome;
    _answered.complete(outcome);
  }

  void add(Uint8List bytes) {
    _chunks.add(bytes);
    received += bytes.length;
    _signal();
  }

  void finish() {
    _done = true;
    _signal();
  }

  void fail(Object error) {
    _error = error;
    _done = true;
    if (!_answered.isCompleted) {
      _answered.completeError(error);
      // Nobody need be waiting for it.
      _answered.future.ignore();
    }
    _signal();
  }

  void _signal() {
    final changed = _changed;
    _changed = Completer<void>();
    changed.complete();
  }

  /// Bytes `[from, to)` of the file, which this piece covers, as they
  /// arrive.
  Stream<Uint8List> read(int from, int to) async* {
    final outcome = await answered;
    if (outcome is _Refused) {
      throw HttpException('The server refused a part: ${outcome.status}');
    }
    var position = from;
    var chunk = 0;
    var chunkStart = start;
    while (position < to) {
      while (chunk < _chunks.length &&
          chunkStart + _chunks[chunk].length <= position) {
        chunkStart += _chunks[chunk].length;
        chunk++;
      }
      if (chunk < _chunks.length) {
        final bytes = _chunks[chunk];
        final offset = position - chunkStart;
        final count = math.min(bytes.length - offset, to - position);
        yield Uint8List.sublistView(bytes, offset, offset + count);
        position += count;
        continue;
      }
      if (_done) {
        throw _error ?? HttpException('A part ended before it should have');
      }
      await _changed.future;
    }
  }
}

/// A `Range` header's single range: from [start] to [end], inclusive, or
/// the last [suffix] bytes.
class _Range {
  const _Range({this.start, this.end, this.suffix});

  final int? start;
  final int? end;
  final int? suffix;

  static _Range? parse(String? header) {
    if (header == null) return const _Range(start: 0);
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (match == null) return null;
    final start = int.tryParse(match[1]!);
    final end = int.tryParse(match[2]!);
    if (start == null) {
      return end == null || end == 0 ? null : _Range(suffix: end);
    }
    if (end != null && end < start) return null;
    return _Range(start: start, end: end);
  }
}

/// A `Content-Range` header: bytes [start] to [end], inclusive, of [length].
class _ContentRange {
  const _ContentRange(this.start, this.end, this.length);

  final int start;
  final int end;
  final int? length;

  static _ContentRange? parse(String? header) {
    if (header == null) return null;
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$')
        .firstMatch(header.trim());
    if (match == null) return null;
    return _ContentRange(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.tryParse(match[3]!),
    );
  }
}
