// Having the server fetch audio for an album's tracks that have none, as
// seen from the album page, against a fake server that can be told how the
// fetch is going.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/album_fetch.dart';
import 'package:modulo/offline/connection.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// Lets answers from the server arrive and the page redraw, without waiting
/// long enough for the next look at how the fetch is going.
///
/// `pumpAndSettle` will not do while a fetch is under way: the progress
/// indicator never stops moving.
Future<void> _redraw(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Waits until the app next asks the server how the fetch is going.
Future<void> _nextLook(WidgetTester tester) async {
  await tester.pump(fetchPollInterval);
  await _redraw(tester);
}

Future<TestApp> _openOkComputer(
  WidgetTester tester, {
  Size size = desktop,
  bool fetchAvailable = true,
}) async {
  final server = FakeServer()..fetchAvailable = fetchAvailable;
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  return app;
}

/// How long a menu takes to open or close.
const _menuMoves = Duration(milliseconds: 400);

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Album options'));
  await tester.pump();
  await tester.pump(_menuMoves);
}

Future<void> _askForAudio(WidgetTester tester) async {
  await _openMenu(tester);
  await tester.tap(find.text('Get audio'));
  await tester.pump(_menuMoves);
  await _redraw(tester);
}

/// Whether the album's menu offers to get audio. The menu is closed again.
Future<bool> _offered(WidgetTester tester) async {
  await _openMenu(tester);
  final offered = find.text('Get audio').evaluate().isNotEmpty;
  await tester.tapAt(const Offset(4, 4));
  await tester.pump(_menuMoves);
  return offered;
}

ListTile _tile(WidgetTester tester, String title) => tester.widget(
  find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
);

/// How often the app has asked how the fetch is going.
int _looks(TestApp app) =>
    app.server.requests.where((url) => url.path.endsWith('/fetch')).length;

void main() {
  testWidgets('an album missing audio offers to get it', (tester) async {
    final app = await _openOkComputer(tester);

    expect(await _offered(tester), isTrue);
    // Nothing is asked for until it is chosen.
    expect(app.server.fetchRequests, isEmpty);
    expect(trackStatus('No audio  4:44'), findsOneWidget);
  });

  testWidgets('a server with nowhere to fetch from offers nothing', (
    tester,
  ) async {
    await _openOkComputer(tester, fetchAvailable: false);

    expect(await _offered(tester), isFalse);
    expect(trackStatus('No audio  4:44'), findsOneWidget);
  });

  testWidgets('an album with audio for everything offers nothing', (
    tester,
  ) async {
    final server = FakeServer()..fetchAvailable = true;
    await pumpApp(tester, desktop, server: server);
    await tester.tap(find.text('Fixtures'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Back'), findsOneWidget);
    expect(await _offered(tester), isFalse);
    // It is not even asked about.
    expect(
      server.requests.where((url) => url.path.endsWith('/fetch')),
      isEmpty,
    );
  });

  testWidgets('asking queues the tracks without audio and shows them waiting', (
    tester,
  ) async {
    final app = await _openOkComputer(tester);

    await _askForAudio(tester);

    expect(app.server.fetchRequests, [okComputerAlbumId]);
    expect(find.text('11 to go'), findsOneWidget);
    expect(find.text('Get audio'), findsNothing);
    expect(trackStatus('Waiting  4:44'), findsOneWidget);
    expect(trackStatus('No audio  4:44'), findsNothing);
    // The track that already had audio is as it was.
    expect(trackStatus('FLAC  6:24'), findsOneWidget);
    expect(_tile(tester, 'Airbag').enabled, isFalse);
  });

  testWidgets('a track becomes playable when its audio arrives', (
    tester,
  ) async {
    final app = await _openOkComputer(tester);
    await _askForAudio(tester);

    app.server.fetchStarts(airbagTrackId);
    await _nextLook(tester);
    expect(trackStatus('Getting audio  4:44'), findsOneWidget);
    expect(find.text('11 to go'), findsOneWidget);

    app.server.fetchSucceeds(airbagTrackId);
    await _nextLook(tester);

    expect(trackStatus('OPUS  4:44'), findsOneWidget);
    expect(find.text('10 to go'), findsOneWidget);
    expect(_tile(tester, 'Airbag').enabled, isTrue);

    await tester.tap(find.text('Airbag'));
    await _redraw(tester);
    expect(
      app.engine.queue.first.path,
      '/api/v1/catalog/tracks/$airbagTrackId/stream',
    );
  });

  testWidgets('a track the server could not get audio for says why', (
    tester,
  ) async {
    final app = await _openOkComputer(tester);
    await _askForAudio(tester);
    const reason = 'Nothing on YouTube Music matches this track.';

    app.server.fetchFails(airbagTrackId, reason);
    await _nextLook(tester);

    expect(find.text(reason), findsOneWidget);
    expect(trackStatus('No audio  4:44'), findsOneWidget);
    expect(find.text('10 to go'), findsOneWidget);
    expect(_tile(tester, 'Airbag').enabled, isFalse);
  });

  testWidgets('when the fetch is over, what is still missing can be asked '
      'for again', (tester) async {
    final app = await _openOkComputer(tester);
    await _askForAudio(tester);
    const reason = 'YouTube Music: yt-dlp took too long and was stopped.';

    // Everything arrives except one track.
    for (final trackId in app.server.fetching.keys.toList()) {
      trackId == karmaPoliceTrackId
          ? app.server.fetchFails(trackId, reason)
          : app.server.fetchSucceeds(trackId);
    }
    await _nextLook(tester);
    // Nothing moves any more, so the usual way of waiting works again.
    await tester.pumpAndSettle();

    expect(find.textContaining('to go'), findsNothing);
    expect(trackStatus('OPUS  4:44'), findsOneWidget);
    expect(await _offered(tester), isTrue);
    await scrollTo(tester, find.text(reason));
    expect(find.text(reason), findsOneWidget);
    // The header's: the covers of more by the artist have their own.
    await scrollTo(tester, find.byTooltip('Album options').first, up: true);
    final looks = _looks(app);

    // With nothing waiting, the server is left alone.
    await tester.pump(fetchPollInterval * 3);
    expect(_looks(app), looks);

    await _askForAudio(tester);
    expect(app.server.fetchRequests, hasLength(2));
    expect(find.text('1 to go'), findsOneWidget);
    expect(find.text(reason), findsNothing);

    app.server.fetchSucceeds(karmaPoliceTrackId);
    await _nextLook(tester);
    await tester.pumpAndSettle();

    // Everything has audio: there is nothing left to offer.
    expect(find.textContaining('to go'), findsNothing);
    expect(await _offered(tester), isFalse);
    expect(find.text('No audio'), findsNothing);
  });

  testWidgets('a request the server refuses is explained', (tester) async {
    final app = await _openOkComputer(tester);
    // Its source of audio is taken away after the page has loaded.
    app.server.fetchAvailable = false;

    await _askForAudio(tester);
    await tester.pumpAndSettle();

    expect(
      find.text(
        'No source of audio is set up on the server; an administrator can turn one on in Administration.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('to go'), findsNothing);
  });

  testWidgets('leaving the album stops asking how the fetch is going', (
    tester,
  ) async {
    final app = await _openOkComputer(tester);
    await _askForAudio(tester);
    await _nextLook(tester);
    final whileOpen = _looks(app);
    await _nextLook(tester);
    expect(_looks(app), greaterThan(whileOpen));

    await tester.tap(find.byTooltip('Back'));
    await _redraw(tester);
    final afterLeaving = _looks(app);
    await tester.pump(fetchPollInterval * 3);

    expect(_looks(app), afterLeaving);

    // Coming back picks it up where the server has got to.
    app.server.fetchSucceeds(airbagTrackId);
    await tester.tap(find.text('OK Computer'));
    await _redraw(tester);
    expect(find.text('10 to go'), findsOneWidget);
    expect(trackStatus('OPUS  4:44'), findsOneWidget);
  });

  testWidgets('offline, getting audio is not offered', (tester) async {
    await _openOkComputer(tester);
    expect(await _offered(tester), isTrue);

    // The app finds out that the server cannot be reached.
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)))
        .read(onlineProvider.notifier)
        .set(online: false);
    await tester.pumpAndSettle();

    expect(find.textContaining('Offline.'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(await _offered(tester), isFalse);
  });

  testWidgets('on a phone, the fetch fits beside the title', (tester) async {
    final app = await _openOkComputer(tester, size: phone);
    expect(tester.takeException(), isNull);

    await _askForAudio(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('11 to go'), findsOneWidget);

    app.server.fetchFails(airbagTrackId, 'Nothing on YouTube Music matches.');
    await _nextLook(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Nothing on YouTube Music matches.'), findsOneWidget);
  });
}
