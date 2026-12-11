// Edits made without the server: shown at once and marked as waiting, sent
// once on return, not made twice when an answer was lost, and undone, and
// said so in place, when the server refuses them. And plays the server
// refuses costing only themselves.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/sidebar_pins.dart';
import 'package:modulo/widgets/availability.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/lossy_server.dart';
import 'support/offline_restart.dart';

final _pending = find.byType(PendingMark);

/// What waits to be sent.
List<Pending> _waiting(WidgetTester tester) =>
    containerOf(tester).read(outboxProvider).value ?? const [];

Future<void> _albumMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Album options').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

/// Has what waits sent again, as it is after an answer lost on its way
/// back: once the app finds the server again if it went offline, or after
/// a while if it did not.
Future<void> _sendAgain(WidgetTester tester, TestApp app) async {
  if (!containerOf(tester).read(onlineProvider)) await backOnline(tester, app);
  await tester.pump(Outbox.retryAfter.last);
  await tester.pumpAndSettle();
}

/// Opens the playlist [name] from the library's playlists.
Future<void> _openPlaylist(WidgetTester tester, String name) async {
  await tester.tap(inNavigation('Library'));
  await tester.pumpAndSettle();
  await tapChip(tester, 'Playlists');
  await tester.pumpAndSettle();
  await tester.tap(find.text(name).first);
  await tester.pumpAndSettle();
}

/// Opens "Mix" while the server is there, so that it is saved.
Future<void> _seeMix(WidgetTester tester) async {
  await _openPlaylist(tester, 'Mix');
  expect(inHeader('Mix'), findsWidgets);
}

void main() {
  group('the library', () {
    for (final (name, size) in [('desktop', desktop), ('phone', phone)]) {
      testWidgets('on a $name, an album taken out offline is out at once, '
          'marked, and taken out once on return, its download with it', (
        tester,
      ) async {
        final app = await restartOffline(tester, size);
        await tester.tap(find.text('OK Computer'));
        await tester.pumpAndSettle();

        await _albumMenu(tester, 'Remove from library');

        expect(find.byTooltip('Add to your library'), findsOneWidget);
        expect(_pending, findsOneWidget);
        expect(app.server.libraryChanges, isEmpty);
        // Kept until the server has it out.
        expect(app.offline.audio.keys, [paranoidAndroid]);
        expect(
          find.byTooltip('To send when your server is back: 1 change'),
          findsOneWidget,
        );

        await backOnline(tester, app);

        expect(app.server.libraryChanges, ['remove $okComputerAlbumId']);
        expect(app.offline.audio, isEmpty);
        expect(_pending, findsNothing);
        expect(_waiting(tester), isEmpty);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('OK Computer'), findsNothing);
      });
    }

    testWidgets('taken out and put back offline, only the last is sent', (
      tester,
    ) async {
      final app = await restartOffline(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await _albumMenu(tester, 'Remove from library');
      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Remove from your library'), findsOneWidget);
      expect(_waiting(tester), hasLength(1));

      await backOnline(tester, app);

      // Saving an album the library has is as nothing.
      expect(app.server.libraryChanges, ['save $okComputerAlbumId']);
      expect(app.server.library, contains(okComputerAlbumId));
      expect(app.offline.audio.keys, [paranoidAndroid]);
    });

    testWidgets('a change the server refuses is undone, and said so there', (
      tester,
    ) async {
      final server = LossyServer();
      final app = await restartOffline(tester, desktop, server: server);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await _albumMenu(tester, 'Remove from library');
      server.refusing.add((
        when: (request) => asks(request, 'DELETE', okComputerAlbumId),
        status: 403,
        why: 'not on this server',
      ));

      await backOnline(tester, app);

      expect(find.byTooltip('Remove from your library'), findsOneWidget);
      expect(_pending, findsNothing);
      final said = find.text(
        'Couldn\'t remove "OK Computer" from your library. Not on this '
        'server.',
      );
      expect(said, findsOneWidget);
      expect(app.offline.audio.keys, [paranoidAndroid]);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();
      expect(said, findsNothing);
    });
  });

  group('playlists', () {
    testWidgets('a track added offline shows at once, marked, and is added '
        'once on return', (tester) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix');
      final app = await restartOffline(
        tester,
        phone,
        server: server,
        online: (_) => _seeMix(tester),
      );
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add to playlist'));
      await tester.pumpAndSettle();
      // Making one is the server's doing.
      expect(find.text('New playlist needs the server'), findsOneWidget);
      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Added "Paranoid Android" to "Mix". Sent when your server is back.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await _openPlaylist(tester, 'Mix');
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(_pending, findsOneWidget);
      expect(inHeader('1 track'), findsOneWidget);
      expect(mix.trackIds, isEmpty);

      await backOnline(tester, app);

      expect(mix.trackIds, [paranoidAndroid]);
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(_pending, findsNothing);
      expect(_waiting(tester), isEmpty);
    });

    testWidgets('one whose answer was lost is not added twice', (tester) async {
      final server = LossyServer();
      final mix = server.addPlaylist('Mix');
      final app = await restartOffline(
        tester,
        desktop,
        server: server,
        online: (_) => _seeMix(tester),
      );
      await containerOf(tester)
          .read(playlistEditorProvider)
          .addAll(mix.id, [paranoidAndroid]);
      await tester.pumpAndSettle();
      server.losing.add(
        (request) => asks(request, 'POST', 'playlists/${mix.id}/tracks'),
      );

      // It got there, but its answer did not get back.
      await backOnline(tester, app);
      expect(mix.trackIds, [paranoidAndroid]);
      expect(_waiting(tester), hasLength(1));

      await _sendAgain(tester, app);

      expect(mix.trackIds, [paranoidAndroid]);
      expect(_waiting(tester), isEmpty);
      await _openPlaylist(tester, 'Mix');
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(_pending, findsNothing);
    });

    testWidgets('one sent while the server seemed there, its answer lost, '
        'is not added twice', (tester) async {
      final server = LossyServer();
      final mix = server.addPlaylist('Mix');
      final app = await pumpApp(tester, desktop, server: server);
      await _seeMix(tester);
      server.losing.add(
        (request) => asks(request, 'POST', 'playlists/${mix.id}/tracks'),
      );

      final sent = await containerOf(tester)
          .read(playlistEditorProvider)
          .addAll(mix.id, [paranoidAndroid, nightDrive]);
      await tester.pumpAndSettle();

      expect(sent, isFalse);
      expect(mix.trackIds, [paranoidAndroid]);
      expect(_waiting(tester), hasLength(2));

      await backOnline(tester, app);

      expect(mix.trackIds, [paranoidAndroid, nightDrive]);
      expect(_waiting(tester), isEmpty);
    });

    testWidgets('one the server refuses is undone, and said so there', (
      tester,
    ) async {
      final server = LossyServer();
      final mix = server.addPlaylist('Mix');
      final app = await restartOffline(
        tester,
        desktop,
        server: server,
        online: (_) => _seeMix(tester),
      );
      await containerOf(tester)
          .read(playlistEditorProvider)
          .addAll(mix.id, [paranoidAndroid]);
      await _openPlaylist(tester, 'Mix');
      expect(find.text('Paranoid Android'), findsOneWidget);
      server.refusing.add((
        when: (request) => asks(request, 'POST', 'playlists/${mix.id}/tracks'),
        status: 403,
        why: 'this playlist is shared with you to listen to, not to change',
      ));

      await backOnline(tester, app);

      expect(mix.trackIds, isEmpty);
      expect(find.text('Paranoid Android'), findsNothing);
      expect(
        find.text(
          'Couldn\'t add "Paranoid Android" to "Mix". This playlist is '
          'shared with you to listen to, not to change.',
        ),
        findsOneWidget,
      );
      expect(_waiting(tester), isEmpty);
    });

    testWidgets('a track taken out offline goes at once, and once on '
        'return, an answer lost or not', (tester) async {
      final server = LossyServer();
      final mix = server.addPlaylist('Mix', [paranoidAndroid, nightDrive]);
      final app = await restartOffline(
        tester,
        phone,
        server: server,
        online: (_) => _seeMix(tester),
      );
      await _openPlaylist(tester, 'Mix');

      await tester.longPress(find.text('Night Drive'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from this playlist'));
      await tester.pumpAndSettle();

      expect(find.text('Night Drive'), findsNothing);
      expect(inHeader('1 track'), findsOneWidget);
      expect(mix.trackIds, [paranoidAndroid, nightDrive]);

      final place = mix.entries[1].$1;
      server.losing.add((request) => asks(request, 'DELETE', place));
      await backOnline(tester, app);
      expect(mix.trackIds, [paranoidAndroid]);
      // Its answer lost: the place is gone the second time, which is done.
      await _sendAgain(tester, app);

      expect(mix.trackIds, [paranoidAndroid]);
      expect(_waiting(tester), isEmpty);
      expect(containerOf(tester).read(refusalsProvider), isEmpty);
      expect(find.text('Night Drive'), findsNothing);
    });

    testWidgets('a removal the server refuses puts the track back', (
      tester,
    ) async {
      final server = LossyServer();
      final mix = server.addPlaylist('Mix', [paranoidAndroid, nightDrive]);
      final app = await restartOffline(
        tester,
        desktop,
        server: server,
        online: (_) => _seeMix(tester),
      );
      await _openPlaylist(tester, 'Mix');
      await containerOf(tester)
          .read(playlistEditorProvider)
          .remove(mix.id, mix.entries[1].$1, title: 'Night Drive');
      await tester.pumpAndSettle();
      expect(find.text('Night Drive'), findsNothing);
      server.refusing.add((
        when: (request) => asks(request, 'DELETE', mix.entries[1].$1),
        status: 403,
        why: 'this playlist is shared with you to listen to, not to change',
      ));

      await backOnline(tester, app);

      expect(mix.trackIds, [paranoidAndroid, nightDrive]);
      expect(find.text('Night Drive'), findsOneWidget);
      expect(
        find.textContaining('Couldn\'t remove "Night Drive" from "Mix".'),
        findsOneWidget,
      );
    });

    testWidgets('a track added offline and taken out again is never sent', (
      tester,
    ) async {
      final server = FakeServer();
      final mix = server.addPlaylist('Mix');
      final app = await restartOffline(
        tester,
        desktop,
        server: server,
        online: (_) => _seeMix(tester),
      );
      final editor = containerOf(tester).read(playlistEditorProvider);
      await editor.addAll(mix.id, [paranoidAndroid]);
      await _openPlaylist(tester, 'Mix');
      final pending = (_waiting(tester).single as PlaylistAdd).entryId;

      await editor.remove(mix.id, pending, title: 'Paranoid Android');
      await tester.pumpAndSettle();

      expect(find.text('Paranoid Android'), findsNothing);
      expect(_waiting(tester), isEmpty);
      await backOnline(tester, app);
      expect(mix.trackIds, isEmpty);
    });
  });

  group('pins', () {
    testWidgets('pinned offline shows at once, marked, and the last of the '
        'pins is sent once on return', (tester) async {
      final app = await restartOffline(tester, desktop, sidebarFolded: false);
      Finder inSidebar(String text) =>
          find.descendant(of: find.byType(Sidebar), matching: find.text(text));
      final pins = containerOf(tester).read(sidebarPinsProvider.notifier);

      await pins.pin(const Pin(PinKind.album, okComputerAlbumId));
      await tester.pumpAndSettle();
      expect(inSidebar('OK Computer'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(Sidebar), matching: _pending),
        findsOneWidget,
      );
      await pins.change(const [
        Pin(PinKind.album, okComputerAlbumId),
        Pin.favorites(),
      ]);
      await tester.pumpAndSettle();
      expect(_waiting(tester), hasLength(1));
      expect(app.server.pinsOf('admin'), [
        {'kind': 'favorites'},
      ]);

      await backOnline(tester, app);

      expect(app.server.pinsOf('admin'), [
        {'kind': 'album', 'id': okComputerAlbumId},
        {'kind': 'favorites'},
      ]);
      expect(
        find.descendant(of: find.byType(Sidebar), matching: _pending),
        findsNothing,
      );
      final top = tester.getTopLeft(inSidebar('OK Computer')).dy;
      expect(top, lessThan(tester.getTopLeft(inSidebar('Favorite songs')).dy));
    });
  });

  group('plays', () {
    testWidgets('one the server refuses costs only itself, not its batch', (
      tester,
    ) async {
      final server = LossyServer()..impossiblePlays.add(nightDrive);
      final app = await restartOffline(tester, desktop, server: server);
      PlayReport play(String track, int minute) => PlayReport(
        trackId: track,
        playedAt: DateTime.utc(2026, 12, 10, 12, minute),
        listened: const Duration(minutes: 2),
      );
      await containerOf(tester).read(outboxProvider.notifier).addAll([
        play(paranoidAndroid, 1),
        play(nightDrive, 2),
        play(paranoidAndroid, 3),
        play(paranoidAndroid, 4),
      ]);
      await tester.pumpAndSettle();
      server.playRequests = 0;

      await backOnline(tester, app);

      expect(
        [for (final sent in server.plays) sent['played_at']],
        [
          for (final minute in [1, 3, 4])
            DateTime.utc(2026, 12, 10, 12, minute).millisecondsSinceEpoch,
        ],
      );
      expect(_waiting(tester), isEmpty);
      // The whole, then halves, down to the one refused.
      expect(server.playRequests, 5);
    });
  });

  testWidgets('the library list shows an album saved offline, marked', (
    tester,
  ) async {
    final app = await restartOffline(
      tester,
      desktop,
      libraryView: LibraryView.albums,
    );
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await _albumMenu(tester, 'Remove from library');
    await tester.tap(find.byTooltip('Add to your library'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('OK Computer'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Icon &&
            widget.icon == PendingMark.icon &&
            widget.semanticLabel == PendingMark.words,
      ),
      findsOneWidget,
    );
    await backOnline(tester, app);
  });
}
