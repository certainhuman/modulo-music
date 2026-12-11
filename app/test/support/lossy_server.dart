import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes.dart';

/// A [FakeServer] whose answers can be lost on the way back after it has
/// done what it was asked, as when the connection drops mid-request, and
/// which can refuse what a test says it should.
class LossyServer extends FakeServer {
  /// Requests whose answer is lost after the server has dealt with them,
  /// once each: a proxy's page comes back instead, as from Cloudflare when
  /// the connection behind it drops. Taken out as they are used.
  final losing = <bool Function(http.Request request)>[];

  /// Requests the server refuses, with the status and message it gives.
  final refusing =
      <({bool Function(http.Request request) when, int status, String why})>[];

  /// Plays of these tracks are impossible, as one in the future is to the
  /// real server: a request with any of them is refused whole, as it
  /// refuses it.
  final impossiblePlays = <String>{};

  /// How many requests recorded plays, refused or not.
  int playRequests = 0;

  late final http.Client _lossy = MockClient((request) async {
    if (request.method == 'POST' &&
        request.url.pathSegments.join('/') == 'api/v1/plays' &&
        !unreachable) {
      playRequests++;
      final plays = (jsonDecode(request.body) as Map)['plays'] as List;
      if (plays.any((play) => impossiblePlays.contains(play['track_id']))) {
        return _error(
          400,
          'bad_request',
          'a play cannot be in the future, or last less than nothing',
        );
      }
    }
    for (final refusal in refusing) {
      if (!unreachable && refusal.when(request)) {
        return _error(refusal.status, 'not_allowed', refusal.why);
      }
    }
    final again = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    final answer = await http.Response.fromStream(
      await super.client.send(again),
    );
    final lose = losing.where((matches) => matches(request)).firstOrNull;
    if (lose != null && !unreachable) {
      losing.remove(lose);
      return http.Response(
        '<!DOCTYPE html><html><body><h1>502 Bad Gateway</h1></body></html>',
        502,
        headers: {'content-type': 'text/html; charset=UTF-8'},
      );
    }
    return answer;
  });

  static http.Response _error(int status, String code, String message) =>
      http.Response(
        jsonEncode({
          'error': {'code': code, 'message': message},
        }),
        status,
        headers: {'content-type': 'application/json'},
      );

  @override
  http.Client get client => _lossy;
}

/// Whether [request] is [method] to a path ending in [ending], as
/// `playlists/<id>/tracks`.
bool asks(http.Request request, String method, String ending) =>
    request.method == method &&
    request.url.pathSegments.join('/').endsWith(ending);
