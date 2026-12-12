import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/export_reader.dart';
import 'package:modulo/features/imports/import_sender.dart';
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

import 'support/fakes.dart';

final _base = Uri.parse('http://server.test:4650');

ServerApi _apiOf(FakeServer server) => ServerApi(
  baseUrl: _base,
  client: server.client,
  token: FakeServer.adminToken,
);

ImportedPlay _play(int n) => ImportedPlay(
  at: DateTime.utc(2024).add(Duration(minutes: 4 * n)),
  listened: const Duration(minutes: 3),
  ended: Ended.finished,
  title: 'Song $n',
  artist: 'Someone',
  extId: 'spotify:track:$n',
);

ImportedItem _item(int n) => ImportedItem(
  title: 'Song $n',
  artist: 'Someone',
  extId: 'spotify:track:$n',
);

/// An export of [plays] listens, a playlist of [songs] songs and three
/// liked ones.
ExportReading _reading({int plays = 2500, int songs = 1200}) => ExportReading(
  service: ExportService.spotify,
  plays: [for (var n = 0; n < plays; n++) _play(n)],
  lists: [
    ImportedList(
      key: 'playlist:0',
      kind: ImportedListKind.playlist,
      name: 'Road Trip',
      items: [for (var n = 0; n < songs; n++) _item(n)],
    ),
    ImportedList(
      key: 'liked',
      kind: ImportedListKind.liked,
      items: [for (var n = 0; n < 3; n++) _item(n)],
    ),
  ],
);

/// A container whose requests go to [server], signed in and online.
ProviderContainer _containerFor(
  FakeServer server, {
  List<ChosenFile> chosen = const [],
}) {
  final container = ProviderContainer(
    overrides: [
      offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
      serverUrlProvider.overrideWithBuild((ref, notifier) => _base),
      serverApiProvider.overrideWithValue(_apiOf(server)),
      exportChooserProvider.overrideWithValue(() async => chosen),
    ],
  );
  addTearDown(container.dispose);
  container.read(onlineProvider.notifier).set(online: true);
  return container;
}

void main() {
  late FakeServer server;
  late ServerApi api;

  setUp(() {
    server = FakeServer();
    api = _apiOf(server);
  });

  group('sending', () {
    test('listens go a thousand at a time and lists in pieces, and then it '
        'is finished', () async {
      final sender = ImportSender(api, _reading());
      final seen = <ImportProgress>[];

      final id = await sender.send(onProgress: seen.add);

      final import = server.broughtIn.single;
      expect(import.id, id);
      expect(import.service, 'spotify');
      expect(import.state, 'matching');
      expect(sender.finished, isTrue);
      // 1,000 + 1,000 + 500 listens, 1,000 + 200 of the playlist, the liked.
      expect(import.requests, 6);
      expect(import.plays, hasLength(2500));
      expect(import.plays.first, _play(0).toJson());
      final playlist = import.lists['playlist:0']!;
      expect((playlist.kind, playlist.name), ('playlist', 'Road Trip'));
      expect(
        [for (final item in playlist.inOrder) item['title']],
        [for (var n = 0; n < 1200; n++) 'Song $n'],
      );
      expect(import.lists['liked']!.items, hasLength(3));
      expect(import.lists['liked']!.name, isNull);

      expect(seen.first.fraction, 0);
      expect(seen.last.fraction, 1);
      expect((seen.last.plays, seen.last.items), (2500, 1203));
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i].fraction, greaterThanOrEqualTo(seen[i - 1].fraction));
      }
    });

    test('no request comes near what the server will read', () async {
      var largest = 0;
      final watched = ServerApi(
        baseUrl: _base,
        token: FakeServer.adminToken,
        client: _Measuring(server.client, (bytes) {
          if (bytes > largest) largest = bytes;
        }),
      );

      await ImportSender(watched, _reading()).send();

      expect(largest, greaterThan(0));
      expect(largest, lessThan(1024 * 1024));
    });

    test(
      'a piece that fails is sent again, and nothing is kept twice',
      () async {
        final sender = ImportSender(api, _reading());

        // The second thousand of the listens is refused once.
        await expectLater(
          sender.send(
            onProgress: (progress) {
              if (progress.playsSent == 1000) server.importPiecesToFail = 1;
            },
          ),
          throwsA(
            isA<ServerException>().having(
              (e) => e.temporary,
              'temporary',
              true,
            ),
          ),
        );
        expect(sender.progress.playsSent, 1000);
        expect(sender.finished, isFalse);
        expect(server.broughtIn.single.state, 'receiving');

        final id = await sender.send();

        expect(server.broughtIn.single.id, id);
        expect(server.broughtIn.single.plays, hasLength(2500));
        expect(
          server.broughtIn.single.lists['playlist:0']!.items,
          hasLength(1200),
        );
        expect(server.broughtIn.single.state, 'matching');
        // The same again changes nothing, and asks nothing more.
        final requests = server.broughtIn.single.requests;
        expect(await sender.send(), id);
        expect(server.broughtIn.single.requests, requests);
      },
    );

    test('a piece the server already has adds nothing', () async {
      final id = await api.startImport('spotify');
      final piece = [for (var n = 0; n < 10; n++) _play(n).toJson()];

      expect(await api.sendImportPlays(id, piece), 10);
      expect(await api.sendImportPlays(id, piece), 0);
      final list = {
        'key': 'playlist:0',
        'kind': 'playlist',
        'name': 'Road Trip',
        'from': 0,
        'items': [for (var n = 0; n < 5; n++) _item(n).toJson()],
      };
      expect(await api.sendImportLists(id, [list]), 5);
      expect(await api.sendImportLists(id, [list]), 0);
      expect(
        await api.sendImportLists(id, [
          {
            ...list,
            'from': 5,
            'items': [_item(5).toJson()],
          },
        ]),
        1,
      );
      expect(server.broughtIn.single.lists['playlist:0']!.items, hasLength(6));
    });

    test('only the parts chosen are sent', () async {
      final sender = ImportSender(
        api,
        _reading(plays: 30, songs: 4),
        parts: {ExportPart.playlists},
      );

      await sender.send();

      final import = server.broughtIn.single;
      expect(import.plays, isEmpty);
      expect(import.lists.keys, ['playlist:0']);
      expect(sender.progress.plays, 0);
      expect(sender.progress.items, 4);
    });
  });

  group('the server', () {
    test('says what it has brought in, newest first', () async {
      await ImportSender(api, _reading(plays: 3, songs: 2)).send();
      final second = await api.startImport('youtube_music');
      final first = server.broughtIn.first
        ..state = 'done'
        ..missing.add({
          'title': 'Song 1',
          'artist': 'Someone',
          'album': null,
          'list': 'list-1',
        });

      final imports = await api.imports();

      expect([for (final one in imports) one.id], [second, first.id]);
      expect(imports.first.state, Import.receiving);
      expect(imports.first.busy, isTrue);
      expect(imports.first.plays, 0);
      expect(imports.first.firstPlay, isNull);

      final done = imports.last;
      expect(done.service, 'spotify');
      expect(done.busy, isFalse);
      expect(done.plays, 3);
      expect(done.firstPlay, DateTime.utc(2024));
      expect(done.lastPlay, DateTime.utc(2024, 1, 1, 0, 8));
      expect(done.songs.missing, 1);
      expect(done.songs.waiting, 0);
      final playlist = done.lists.first;
      expect(
        (playlist.kind, playlist.name, playlist.items),
        ('playlist', 'Road Trip', 2),
      );
      expect((playlist.counts.found, playlist.counts.missing), (1, 1));
      expect(playlist.made, isTrue);
      expect(playlist.playlistId, isNotNull);
      expect(done.lists.last.kind, 'liked');

      final missing = await api.missingOfImport(first.id, list: 'list-1');
      expect(missing.single.title, 'Song 1');
      expect(missing.single.artist, 'Someone');
      expect(await api.missingOfImport(first.id, list: 'list-2'), isEmpty);
      expect(await api.missingOfImport(first.id), hasLength(1));
    });

    test(
      'forgets an import that is removed, and refuses what is not there',
      () async {
        final id = await api.startImport('apple_music');

        await api.removeImport(id);

        expect(await api.imports(), isEmpty);
        await expectLater(
          api.removeImport(id),
          throwsA(
            isA<ServerException>().having((e) => e.status, 'status', 404),
          ),
        );
        await expectLater(
          api.startImport('napster'),
          throwsA(
            isA<ServerException>().having((e) => e.status, 'status', 400),
          ),
        );
      },
    );

    test('takes nothing more of an import once it is finished', () async {
      final id = await api.startImport('spotify');
      await api.finishImport(id);

      await expectLater(
        api.sendImportPlays(id, [_play(0).toJson()]),
        throwsA(
          isA<ServerException>().having(
            (e) => e.code,
            'code',
            'import_finished',
          ),
        ),
      );
    });

    test('says whether it can bring anything in', () async {
      expect(
        Capabilities.fromJson(await api.capabilitiesDocument()).imports,
        isTrue,
      );
      server.importsAvailable = false;
      expect(
        Capabilities.fromJson(await api.capabilitiesDocument()).imports,
        isFalse,
      );
    });
  });

  group('what was brought in', () {
    testWidgets('is asked after again while the server finds its songs', (
      tester,
    ) async {
      final container = _containerFor(server);
      int asked() => server.requests
          .where((url) => url.path == '/api/v1/me/imports')
          .length;
      late final String id;
      await tester.runAsync(() async {
        id = await ImportSender(api, _reading(plays: 3, songs: 2)).send();
        await container.read(capabilitiesProvider.future);
      });
      final before = asked();
      final listening = container.listen(importsProvider, (_, _) {});
      addTearDown(listening.close);
      await tester.pump();
      await tester.pump();

      expect(container.read(importsProvider).value!.single.id, id);
      expect(asked(), before + 1);

      await tester.pump(importsPollMatching);
      await tester.pump();
      expect(asked(), before + 2);

      // Once it is done there is nothing more to hear.
      server.broughtIn.single.state = 'done';
      await tester.pump(importsPollMatching);
      await tester.pump();
      expect(asked(), before + 3);
      expect(container.read(importsProvider).value!.single.busy, isFalse);
      await tester.pump(const Duration(minutes: 5));
      expect(asked(), before + 3);
    });

    test('is nothing where the server brings nothing in', () async {
      server.importsAvailable = false;
      final container = _containerFor(server);
      await container.read(capabilitiesProvider.future);
      final listening = container.listen(importsProvider, (_, _) {});
      addTearDown(listening.close);

      expect(await container.read(importsProvider.future), isEmpty);
      expect(container.read(canImportProvider), isFalse);
      expect(
        server.requests.where((url) => url.path == '/api/v1/me/imports'),
        isEmpty,
      );
    });
  });

  group('bringing an export in', () {
    final files = [
      ChosenFile.bytes(
        'Streaming_History_Audio_2023_1.json',
        utf8.encode(
          jsonEncode([
            {
              'ts': '2023-03-04T12:05:18Z',
              'ms_played': 318000,
              'master_metadata_track_name': 'Weird Fishes / Arpeggi',
              'master_metadata_album_artist_name': 'Radiohead',
              'reason_end': 'trackdone',
            },
          ]),
        ),
      ),
      ChosenFile.bytes(
        'Playlist1.json',
        utf8.encode(
          jsonEncode({
            'playlists': [
              {
                'name': 'Road Trip',
                'items': [
                  {
                    'track': {
                      'trackName': 'Teardrop',
                      'artistName': 'Massive Attack',
                    },
                  },
                ],
              },
            ],
          }),
        ),
      ),
    ];

    test('reads what was chosen, shows it, and sends what is ticked', () async {
      final container = _containerFor(server, chosen: files);
      final seen = <BringIn>[];
      container.listen(bringInProvider, (_, now) => seen.add(now));
      final bringIn = container.read(bringInProvider.notifier);
      expect(container.read(bringInProvider), isA<NothingChosen>());

      await bringIn.choose();

      final read = container.read(bringInProvider) as ExportRead;
      expect(seen.first, isA<ReadingExport>());
      expect(read.reading.service, ExportService.spotify);
      expect(read.parts, {ExportPart.plays, ExportPart.playlists});
      expect(server.broughtIn, isEmpty);

      bringIn.setPart(ExportPart.plays, bringIn: false);
      // A part there is nothing of cannot be ticked.
      bringIn.setPart(ExportPart.albums, bringIn: true);
      expect((container.read(bringInProvider) as ExportRead).parts, {
        ExportPart.playlists,
      });

      await bringIn.send();

      final sent = container.read(bringInProvider) as ExportSent;
      expect(sent.importId, server.broughtIn.single.id);
      expect(server.broughtIn.single.plays, isEmpty);
      expect(server.broughtIn.single.lists.keys, ['playlist:0']);
      expect(seen.whereType<SendingExport>(), isNotEmpty);

      bringIn.clear();
      expect(container.read(bringInProvider), isA<NothingChosen>());
    });

    test('goes on from where sending stopped', () async {
      final container = _containerFor(server, chosen: files);
      final bringIn = container.read(bringInProvider.notifier);
      await bringIn.choose();
      server.importPiecesToFail = 1;

      await bringIn.send();

      final failed = container.read(bringInProvider) as SendFailed;
      expect(failed.error, isA<ServerException>());
      expect(failed.progress.playsSent, 0);

      await bringIn.send();

      expect(container.read(bringInProvider), isA<ExportSent>());
      expect(server.broughtIn, hasLength(1));
      expect(server.broughtIn.single.plays, hasLength(1));
      expect(server.broughtIn.single.state, 'matching');
    });

    test(
      'choosing nothing, or nothing that is an export, sends nothing',
      () async {
        final none = _containerFor(server);
        await none.read(bringInProvider.notifier).choose();
        expect(none.read(bringInProvider), isA<NothingChosen>());

        final other = _containerFor(
          server,
          chosen: [ChosenFile.bytes('holiday.txt', utf8.encode('hello'))],
        );
        final bringIn = other.read(bringInProvider.notifier);
        await bringIn.choose();
        final read = other.read(bringInProvider) as ExportRead;
        expect(read.reading.service, isNull);
        await bringIn.send();
        expect(other.read(bringInProvider), isA<ExportRead>());
        expect(server.broughtIn, isEmpty);
      },
    );
  });
}

/// Tells [seen] how large each request's body is, on its way to [_inner].
class _Measuring extends http.BaseClient {
  _Measuring(this._inner, this.seen);

  final http.Client _inner;
  final void Function(int bytes) seen;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request is http.Request) seen(request.bodyBytes.length);
    return _inner.send(request);
  }
}
