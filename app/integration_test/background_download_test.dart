// Downloads through Android's own background work, from a real server.
//
// Android only, and skipped unless given a running test server (see
// `support/sign_in.dart`) whose first album has audio:
//
//   flutter test integration_test/background_download_test.dart \
//     -d emulator-5554 --dart-define=MODULO_TEST_SERVER=http://10.0.2.2:4651

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:modulo/offline/background_transport.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/server/server_api.dart';
import 'package:path_provider/path_provider.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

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
      final transport = BackgroundTransport(api: () => api, store: () => store);
      addTearDown(transport.reset);

      final progress = <double?>[];
      final location = await transport.fetch(
        job,
        onProgress: progress.add,
        isCancelled: () => false,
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
}
