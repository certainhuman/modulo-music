// The row at the top of an album's and a playlist's page: the same on both,
// in the library or not, and downloading either, which keeps it and has the
// server get the audio it lacks.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

DownloadsState _downloads(WidgetTester tester) =>
    _container(tester).read(downloadsProvider);

Finder _inHeader(Finder finder) =>
    find.descendant(of: find.byType(CollectionHeader), matching: finder);

/// Lets answers from the server arrive and the page redraw. `pumpAndSettle`
/// will not do while the server is getting audio: the spinner keeps going.
Future<void> _redraw(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Opens what the library shows as [title], among its [view].
Future<void> _open(
  WidgetTester tester,
  String title, {
  String view = 'Albums',
}) async {
  await tester.tap(chip(view));
  await tester.pumpAndSettle();
  await tester.tap(
    find
        .ancestor(
          of: find.text(title),
          matching: find.byWidgetPredicate(
            (widget) => widget is ListTile || widget is CoverTile,
          ),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('albums and playlists have the same row', (tester) async {
    final server = FakeServer()..addPlaylist('Mix', [paranoidAndroidTrackId]);
    await pumpApp(tester, desktop, server: server);

    await _open(tester, 'OK Computer');
    for (final tooltip in [
      'Play OK Computer',
      'Shuffle',
      'Remove from your library',
      'Download album',
      'Album options',
    ]) {
      expect(
        _inHeader(find.byTooltip(tooltip)),
        findsOneWidget,
        reason: tooltip,
      );
    }

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await _open(tester, 'Mix', view: 'Playlists');
    for (final tooltip in [
      'Play Mix',
      'Shuffle',
      'Delete "Mix"',
      'Download playlist',
      'Playlist options',
    ]) {
      expect(
        _inHeader(find.byTooltip(tooltip)),
        findsOneWidget,
        reason: tooltip,
      );
    }

    // Its menu queues it, as an album's does.
    await tester.tap(find.byTooltip('Playlist options'));
    await tester.pumpAndSettle();
    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Add to queue'), findsOneWidget);
  });

  testWidgets('shuffle plays all of a playlist', (tester) async {
    final server = FakeServer()
      ..addPlaylist('Mix', [nightDriveTrackId, paranoidAndroidTrackId]);
    final app = await pumpApp(tester, desktop, server: server);
    await _open(tester, 'Mix', view: 'Playlists');

    await tester.tap(_inHeader(find.byTooltip('Shuffle')));
    await tester.pumpAndSettle();

    expect(
      app.engine.queue.map((url) => url.path),
      unorderedEquals([
        '/api/v1/catalog/tracks/$nightDriveTrackId/stream',
        '/api/v1/catalog/tracks/$paranoidAndroidTrackId/stream',
      ]),
    );
  });

  testWidgets('an album not in the library is added as it is downloaded, '
      'and the rest comes as the server gets it, page open or not', (
    tester,
  ) async {
    final server = FakeServer()
      ..librariesOf['admin'] = [(fixturesAlbumId, 2000)]
      ..fetchAvailable = true;
    await pumpApp(tester, desktop, server: server);
    await tester.tap(inNavigation('Search'));
    await tester.pumpAndSettle();
    await tester.tap(chip('Albums'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'radiohead');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(_inHeader(find.byTooltip('Add to your library')), findsOneWidget);

    await tester.tap(find.byTooltip('Download album'));
    await _redraw(tester);

    expect(server.libraryChanges, ['save $okComputerAlbumId']);
    expect(server.fetchRequests, [okComputerAlbumId]);
    expect(_inHeader(find.byTooltip('Remove from your library')), findsOne);
    expect(find.text('11 to go'), findsOneWidget);
    expect(_downloads(tester).wanted[okComputerAlbumId], [
      paranoidAndroidTrackId,
    ]);

    // Away from its page, what the server gets is downloaded all the same.
    await tester.tap(find.byTooltip('Back'));
    await _redraw(tester);
    for (final trackId in server.fetching.keys.toList()) {
      server.fetchSucceeds(trackId);
    }
    await tester.pump(fetchFollowEvery);
    await _redraw(tester);

    expect(_downloads(tester).wanted[okComputerAlbumId], hasLength(12));
  });

  testWidgets('a playlist downloads, and the server gets the audio it lacks', (
    tester,
  ) async {
    final server = FakeServer()..fetchAvailable = true;
    final mix = server.addPlaylist('Mix', [
      paranoidAndroidTrackId,
      airbagTrackId,
    ]);
    await pumpApp(tester, desktop, server: server);
    await _open(tester, 'Mix', view: 'Playlists');

    await tester.tap(find.byTooltip('Download playlist'));
    await _redraw(tester);

    expect(server.playlistFetchRequests, [mix.id]);
    expect(find.text('1 to go'), findsOneWidget);
    expect(_downloads(tester).playlists[mix.id], [paranoidAndroidTrackId]);

    server.fetchSucceeds(airbagTrackId);
    await tester.pump(fetchPollInterval);
    await _redraw(tester);

    expect(find.textContaining('to go'), findsNothing);
    expect(_downloads(tester).playlists[mix.id], [
      paranoidAndroidTrackId,
      airbagTrackId,
    ]);
    expect(find.byTooltip('Remove download'), findsOneWidget);
    // The download no longer waits on the server.
    await tester.pump(fetchFollowEvery);
    await _redraw(tester);
  });
}
