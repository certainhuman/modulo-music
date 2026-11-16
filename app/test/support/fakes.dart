import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/playback/playback_engine.dart';

/// A response the real server gave, saved under `test/fixtures`.
String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

/// IDs of the albums in `albums.json`.
const fixturesAlbumId = '01a1e33e-1a8a-70e4-b070-701cf85b665c';
const okComputerAlbumId = '01a1e33e-1a88-7148-9dac-88eb92c7c10a';

/// Stands in for the Modulo server, answering with recorded responses.
class FakeServer {
  /// When set, every request fails as if the server were unreachable.
  bool unreachable = false;

  /// Every URL requested, in order.
  final requests = <Uri>[];

  late final http.Client client = MockClient((request) async {
    requests.add(request.url);
    if (unreachable) throw http.ClientException('Connection refused');

    final body = switch (request.url.pathSegments) {
      ['health'] => fixture('health.json'),
      ['api', 'v1', 'catalog', 'albums'] => fixture('albums.json'),
      ['api', 'v1', 'catalog', 'albums', fixturesAlbumId] => fixture(
        'album_fixtures.json',
      ),
      ['api', 'v1', 'catalog', 'albums', okComputerAlbumId] => fixture(
        'album_ok_computer.json',
      ),
      _ => null,
    };
    const headers = {'content-type': 'application/json; charset=utf-8'};
    return body == null
        ? http.Response(
            '{"error":{"code":"not_found","message":"no such thing"}}',
            404,
            headers: headers,
          )
        : http.Response(body, 200, headers: headers);
  });
}

/// An audio engine that plays nothing, records what it was asked to do, and
/// reports state changes the way a real one would.
class FakeEngine implements PlaybackEngine {
  final _playing = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _index = StreamController<int>.broadcast();
  final _errors = StreamController<String>.broadcast();

  /// Everything asked of the engine after [open], e.g. `pause`, `seek 1500`.
  final calls = <String>[];
  List<Uri> queue = const [];
  int _current = 0;

  void reportPosition(Duration position) => _position.add(position);

  void reportDuration(Duration duration) => _duration.add(duration);

  void reportError(String message) => _errors.add(message);

  @override
  Stream<bool> get playing => _playing.stream;

  @override
  Stream<Duration> get position => _position.stream;

  @override
  Stream<Duration> get duration => _duration.stream;

  @override
  Stream<int> get index => _index.stream;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> open(List<Uri> queue, {required int startAt}) async {
    this.queue = queue;
    _current = startAt;
    _index.add(startAt);
    _playing.add(true);
  }

  @override
  Future<void> play() async {
    calls.add('play');
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek ${position.inMilliseconds}');
    _position.add(position);
  }

  @override
  Future<void> next() async {
    calls.add('next');
    _index.add(++_current);
  }

  @override
  Future<void> previous() async {
    calls.add('previous');
    _index.add(--_current);
  }

  @override
  Future<void> dispose() async {}
}
