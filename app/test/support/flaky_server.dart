import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes.dart';

/// A [FakeServer] that can be hidden behind a proxy answering for it, or
/// can take requests and never answer them.
class FlakyServer extends FakeServer {
  /// A proxy in front answers 502 with a page of its own, as Cloudflare
  /// does with the server behind it down.
  bool gateway = false;

  /// Requests are taken and never answered, as on a network that lets
  /// nothing through.
  bool hung = false;

  late final http.Client _flaky = MockClient((request) async {
    if (hung) return Completer<http.Response>().future;
    if (gateway) {
      requests.add(request.url);
      return http.Response(
        '<!DOCTYPE html><html><body><h1>502 Bad Gateway</h1></body></html>',
        502,
        headers: {'content-type': 'text/html; charset=UTF-8'},
      );
    }
    final again = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    return http.Response.fromStream(await super.client.send(again));
  });

  @override
  http.Client get client => _flaky;
}
