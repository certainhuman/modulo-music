import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes.dart';

/// A server whose pictures can be held back until [release], or refused
/// with [failWith], while the rest of it answers as usual.
class HeldPicturesServer extends FakeServer {
  /// Whether pictures asked for are held back until [release].
  bool holding = false;

  /// When set, every picture is refused with this HTTP status.
  int? failWith;

  final _held = <Completer<void>>[];

  /// How many pictures are being held back.
  int get held => _held.length;

  /// Lets every picture held back be answered.
  void release() {
    for (final waiting in _held) {
      waiting.complete();
    }
    _held.clear();
  }

  static bool _isPicture(Uri url) {
    final path = url.pathSegments;
    return (path.length > 2 && path[2] == 'art') ||
        (path.isNotEmpty && path.last == 'art');
  }

  late final http.Client _wrapped = MockClient((request) async {
    if (_isPicture(request.url) && !unreachable) {
      if (failWith case final status?) {
        return http.Response(
          '{"error":{"code":"broken","message":"the picture could not be made"}}',
          status,
          headers: {'content-type': 'application/json'},
        );
      }
      if (holding) {
        final waiting = Completer<void>();
        _held.add(waiting);
        await waiting.future;
      }
    }
    final again = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    return http.Response.fromStream(await super.client.send(again));
  });

  @override
  http.Client get client => _wrapped;
}
