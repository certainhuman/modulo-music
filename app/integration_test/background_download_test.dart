// Downloads through Android's own background work.
//
// Android only. The first test needs a running test server (see
// `support/sign_in.dart`) whose first album has audio, and is skipped
// without one; the others bring their own:
//
//   flutter test integration_test/background_download_test.dart \
//     -d emulator-5554 --dart-define=MODULO_TEST_SERVER=http://10.0.2.2:4651

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:modulo/offline/background_transport.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_api.dart';
import 'package:path_provider/path_provider.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// What each test downloads from and into.
late ServerApi _api;
late OfflineStore _store;

/// One for every test, as the app has one: the system's downloader tells
/// only one listener how its downloads go.
final _transport = BackgroundTransport(api: () => _api, store: () => _store);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a track is downloaded by the system and moved into the store',
    skip: _server.isEmpty || !Platform.isAndroid,
    (tester) async {
      final client = http.Client();
      addTearDown(client.close);
      final base = Uri.parse(_server);
      final signedIn = await ServerApi(baseUrl: base, client: client).signIn(
        username: testUsername,
        password: testPassword,
        deviceName: 'background download test',
      );
      final api = ServerApi(
        baseUrl: base,
        client: client,
        token: signedIn.token,
      );
      addTearDown(api.signOut);

      final albums = await api.albums();
      final album = await api.album(albums.first.id);
      final job = album.tracks
          .map((entry) => DownloadJob.best(entry.track))
          .whereType<DownloadJob>()
          .first;

      final folder = Directory(
        '${(await getApplicationSupportDirectory()).path}/background_test',
      );
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      addTearDown(() {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      });
      final store = FileOfflineStore(folder);
      _api = api;
      _store = store;
      final transport = _transport;
      addTearDown(transport.reset);

      final progress = <double?>[];
      final location = await transport.fetch(
        job,
        onProgress: progress.add,
        isCanceled: () => false,
      );

      final file = File.fromUri(location);
      expect(file.existsSync(), isTrue);
      expect(file.lengthSync(), greaterThan(1000));
      expect(file.path, endsWith('.${job.extension}'));
      expect((await store.savedTracks()).keys, [job.trackId]);
      // Nothing is left for the next start to take in twice.
      expect(await transport.collectFinished(), isEmpty);
    },
  );
  testWidgets(
    'the system downloads a few tracks at once, in the order asked, and '
    'the rest wait their turn',
    skip: !Platform.isAndroid,
    (tester) async {
      final server = await _SlowServer.start();
      addTearDown(server.close);
      final client = http.Client();
      addTearDown(client.close);
      final api = ServerApi(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        client: client,
        token: 'test',
      );
      final folder = Directory(
        '${(await getApplicationSupportDirectory()).path}/concurrency_test',
      );
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      addTearDown(() {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      });
      final store = FileOfflineStore(folder);
      _api = api;
      _store = store;
      final transport = _transport;
      await transport.reset();
      addTearDown(transport.reset);

      final jobs = [
        for (var index = 0; index < 12; index++)
          DownloadJob(
            trackId: 'track-$index',
            renditionId: 'rendition-$index',
            codec: 'flac',
          ),
      ];
      // As the app hands them over: each in turn, then all those after it.
      for (final (index, job) in jobs.indexed) {
        await transport.prepare(jobs.sublist(index));
        await transport.fetch(job, onProgress: (_) {}, isCanceled: () => false);
      }

      expect(
        (await store.savedTracks()).keys,
        unorderedEquals([for (final job in jobs) job.trackId]),
      );
      // Printed for whoever measures it.
      // ignore: avoid_print
      print(
        'At most ${server.most} downloads ran at once; they began in '
        'the order ${server.began.join(', ')}.',
      );
      expect(server.most, BackgroundTransport.atOnce);
      // About in the order asked. The first few go first, the track the
      // app waits for among them; the system starts those it is handed
      // together in an order of its own, so the rest only stay near their
      // places.
      const atOnce = BackgroundTransport.atOnce;
      expect(
        server.began.take(atOnce),
        unorderedEquals([for (final job in jobs.take(atOnce)) job.trackId]),
      );
      for (final (index, track) in server.began.indexed) {
        final asked = int.parse(track.split('-').last);
        expect((asked - index).abs(), lessThan(2 * atOnce), reason: track);
      }
    },
  );
}

/// Sends audio slowly enough that downloads overlap, and counts how many
/// are under way at once.
class _SlowServer {
  _SlowServer._(this._server) {
    _server.listen(_answer);
  }

  static Future<_SlowServer> start() async =>
      _SlowServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  int _now = 0;

  /// The most downloads under way at once.
  int most = 0;

  /// The tracks, in the order their downloads began.
  final began = <String>[];

  int get port => _server.port;

  Future<void> _answer(HttpRequest request) async {
    // /api/v1/catalog/tracks/<id>/stream
    final track = request.uri.pathSegments[4];
    began.add(track);
    most = max(most, ++_now);
    try {
      const chunk = 16 * 1024;
      const chunks = 40;
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('audio', 'flac')
        ..contentLength = chunk * chunks;
      for (var index = 0; index < chunks; index++) {
        request.response.add(List.filled(chunk, index));
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await request.response.close();
    } finally {
      _now--;
    }
  }

  Future<void> close() => _server.close(force: true);
}
