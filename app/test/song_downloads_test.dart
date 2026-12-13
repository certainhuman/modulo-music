// One song downloaded on its own, from its menu: in a list's row, on its
// album's page or in the player. It stays apart from album, playlist and
// favorite downloads: each keeps what it asked for, and a song goes only
// once nothing keeps it.

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

final _server = Uri.parse('http://server.test:4650');

const _paranoidAndroid = paranoidAndroidTrackId;
const _okComputerCover = 'album-$okComputerAlbumId-500';

void main() {
  group('kept on its own', () {
    late FakeServer server;
    late MemoryOfflineStore store;
    late SharedPreferences preferences;
    late ProviderContainer container;

    Future<ProviderContainer> startApp() async {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          serverUrlProvider.overrideWithBuild((ref, notifier) => _server),
          httpClientProvider.overrideWithValue(server.client),
          offlineStoreProvider.overrideWithValue(store),
          tokenStoreProvider.overrideWithValue(
            MemoryTokenStore({_server: FakeServer.adminToken}),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(sessionProvider, (_, _) {});
      await container.read(sessionProvider.future);
      container.listen(downloadsProvider, (_, _) {});
      return container;
    }

    Future<void> settle() async {
      for (var round = 0; round < 100; round++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    setUp(() async {
      server = FakeServer()
        ..pictures['album:$okComputerAlbumId'] = Uint8List.fromList([1, 2])
        ..levelsOf[_paranoidAndroid] = levelsBytes(frames: 4)
        ..lyricsOf[_paranoidAndroid] = {
          'lines': <Object>[],
          'plain': 'Words',
          'instrumental': false,
          'source': 'lrclib',
        };
      store = MemoryOfflineStore();
      SharedPreferences.setMockInitialValues({});
      preferences = await SharedPreferences.getInstance();
      container = await startApp();
      await settle();
    });

    DownloadsState downloads() => container.read(downloadsProvider);
    Downloads downloader() => container.read(downloadsProvider.notifier);

    Future<AlbumDetail> okComputer() =>
        container.read(libraryRepositoryProvider).album(okComputerAlbumId);

    Future<ListedTrack> paranoidAndroid() async {
      final album = await okComputer();
      return ListedTrack(
        track: album.tracks
            .firstWhere((entry) => entry.track.id == _paranoidAndroid)
            .track,
        album: AlbumRef(id: album.album.id, title: album.album.title),
      );
    }

    test('is downloaded with all that goes with it', () async {
      await downloader().keepSong(await paranoidAndroid());
      await settle();

      expect(store.audio.keys, [_paranoidAndroid]);
      expect(downloads().keepsSong(_paranoidAndroid), isTrue);
      expect(downloads().wanted, isEmpty);
      expect(store.keptArt, {
        _okComputerCover,
        'album-$okComputerAlbumId-1200',
      });
      expect(store.documents, contains('lyrics-$_paranoidAndroid'));
      expect(
        await Downloads.keptDocuments(store),
        contains('lyrics-$_paranoidAndroid'),
      );
    });

    test('is still kept on the next run, as it was listed', () async {
      await downloader().keepSong(await paranoidAndroid());
      await settle();

      container = await startApp();
      await settle();

      final kept = downloads().songs[_paranoidAndroid];
      expect(kept?.track.title, 'Paranoid Android');
      expect(kept?.album?.id, okComputerAlbumId);
      expect(downloads().isSaved(_paranoidAndroid), isTrue);
    });

    test('goes, with what went with it, when removed', () async {
      await downloader().keepSong(await paranoidAndroid());
      await settle();

      await downloader().removeSong(_paranoidAndroid);
      await settle();

      expect(store.audio, isEmpty);
      expect(downloads().songs, isEmpty);
      expect(store.keptArt, isEmpty);
      expect(store.documents, isNot(contains('lyrics-$_paranoidAndroid')));
    });

    test('stays when its album\'s download goes, and the album\'s stays when '
        'it goes', () async {
      await downloader().keepAlbum(await okComputer());
      await downloader().keepSong(await paranoidAndroid());
      await settle();
      // Downloaded once.
      expect(server.audioRequests, hasLength(1));

      await downloader().removeAlbum(okComputerAlbumId);
      await settle();
      expect(store.audio.keys, [_paranoidAndroid]);
      expect(store.keptArt, contains(_okComputerCover));

      await downloader().keepAlbum(await okComputer());
      await downloader().removeSong(_paranoidAndroid);
      await settle();
      expect(store.audio.keys, [_paranoidAndroid]);
      expect(downloads().album(okComputerAlbumId).isComplete, isTrue);
    });

    test('goes with every other download', () async {
      await downloader().keepSong(await paranoidAndroid());
      await settle();

      await downloader().removeAll();
      await settle();

      expect(store.audio, isEmpty);
      expect(downloads().songs, isEmpty);
    });
  });

  group('from its menu', () {
    /// A row of an open desktop menu, by its own label.
    Finder item(String label) => find.byWidgetPredicate(
      (widget) => switch (widget) {
        MenuItemButton(child: Text(:final data)) => data == label,
        _ => false,
      },
    );

    Finder inSheet(String text) => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text(text),
    );

    DownloadsState downloads(WidgetTester tester) => ProviderScope.containerOf(
      tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
    ).read(downloadsProvider);

    Future<void> openOkComputer(WidgetTester tester) async {
      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();
    }

    Future<void> rightClick(WidgetTester tester, Finder target) async {
      await tester.tapAt(
        tester.getCenter(target),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
    }

    /// The mark of where the song's audio is, in its row.
    Finder mark(Availability availability) => find.byWidgetPredicate(
      (widget) =>
          widget is AvailabilityMark && widget.availability == availability,
    );

    testWidgets('on a desktop, a row on its album\'s page downloads it and '
        'says so in place', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openOkComputer(tester);
      expect(mark(Availability.downloaded), findsNothing);

      await rightClick(tester, find.text('Paranoid Android'));
      await tester.tap(item('Download'));
      await tester.pumpAndSettle();

      expect(app.offline.audio.keys, [_paranoidAndroid]);
      expect(downloads(tester).keepsSong(_paranoidAndroid), isTrue);
      expect(mark(Availability.downloaded), findsOneWidget);

      // And the same menu takes it back.
      await rightClick(tester, find.text('Paranoid Android'));
      expect(item('Download'), findsNothing);
      await tester.tap(item('Remove download'));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(mark(Availability.downloaded), findsNothing);
    });

    testWidgets('a song its album\'s download keeps says so, and is not '
        'offered again', (tester) async {
      await pumpApp(tester, desktop);
      await openOkComputer(tester);
      await tester.tap(find.byTooltip('Download album'));
      await tester.pumpAndSettle();

      await rightClick(tester, find.text('Paranoid Android'));

      expect(item('Download'), findsNothing);
      expect(item('Remove download'), findsNothing);
      final downloaded = tester.widget<MenuItemButton>(item('Downloaded'));
      expect(downloaded.onPressed, isNull);
    });

    testWidgets('on a phone, the player\'s menu downloads what is playing', (
      tester,
    ) async {
      final app = await pumpApp(tester, phone);
      await openOkComputer(tester);
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);

      await tester.longPress(
        find
            .descendant(
              of: find.byType(FullPlayer),
              matching: find.text('Paranoid Android'),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(inSheet('Download'));
      await tester.pumpAndSettle();

      expect(app.offline.audio.keys, [_paranoidAndroid]);
      expect(downloads(tester).keepsSong(_paranoidAndroid), isTrue);
    });

    testWidgets('without the server, it is offered grayed out', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openOkComputer(tester);
      app.server.unreachable = true;
      ProviderScope.containerOf(
        tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
      ).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      await rightClick(tester, find.text('Paranoid Android').first);

      final download = tester.widget<MenuItemButton>(item('Download'));
      expect(download.onPressed, isNull);
    });
  });
}
