// Being offline in all its kinds, and getting over it: a proxy answering
// for a server that is down, a network that lets nothing through, a server
// that is only slow, and what downloads and the banner do meanwhile.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/offline_banner.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/flaky_server.dart';

Finder get _offline => find.textContaining('Offline.');

final _signIn = find.widgetWithText(FilledButton, 'Sign in');

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)));

int _healthChecks(FakeServer server) =>
    server.requests.where((url) => url.path == '/health').length;

Future<void> _open(WidgetTester tester, String album) async {
  await tester.tap(find.text(album).first);
  await tester.pumpAndSettle();
}

Future<void> _downloadOkComputer(WidgetTester tester) async {
  await _open(tester, 'OK Computer');
  await tester.tap(find.byTooltip('Download album'));
  await tester.pumpAndSettle();
}

/// Ends a run of the app, as closing it does, and lets the requests it left
/// waiting on a silent or slow server give up.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.pump(const Duration(minutes: 2));
}

/// Runs the app once with the server there to download "OK Computer", and
/// returns what it saved, for the next run to start with.
Future<TestApp> _downloadedBefore(
  WidgetTester tester, {
  LibraryView? libraryView = LibraryView.albums,
}) async {
  final first = await pumpApp(tester, desktop, libraryView: libraryView);
  await _downloadOkComputer(tester);
  await _close(tester);
  return first;
}

/// Puts what [from] saved into [to], as if it were the same device.
Future<void> _copySaved(TestApp from, TestApp to) async {
  to.offline.documents.addAll(from.offline.documents);
  for (final entry in from.offline.audio.entries) {
    await to.offline.saveAudio(
      entry.key,
      Stream.value(entry.value),
      extension: 'flac',
    );
  }
}

void main() {
  group('a proxy answering for a server that is down', () {
    testWidgets('opens the app on the remembered sign-in, offline (A)', (
      tester,
    ) async {
      final first = await _downloadedBefore(tester);

      final server = FlakyServer()..gateway = true;
      await pumpApp(
        tester,
        desktop,
        server: server,
        prepare: (app) => _copySaved(first, app),
      );

      expect(find.byType(AdaptiveShell), findsOneWidget);
      expect(_signIn, findsNothing);
      expect(
        find.textContaining('Offline. Showing your downloads.'),
        findsOneWidget,
      );
      expect(find.text('OK Computer'), findsOneWidget);
      expect(find.textContaining('failed without saying why'), findsNothing);

      // And back once the server behind the proxy is.
      server.gateway = false;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(_offline, findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
    });

    testWidgets('in use, shows saved copies rather than errors (B)', (
      tester,
    ) async {
      final server = FlakyServer();
      await pumpApp(tester, desktop, server: server);
      await _downloadOkComputer(tester);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      server.gateway = true;
      // Never opened, so there is nothing saved of it to show.
      await _open(tester, 'Fixtures');
      final container = _containerOf(tester);
      expect(container.read(onlineProvider), isFalse);
      expect(_offline, findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      // Asked for again, the downloaded album comes from what is saved.
      container.invalidate(albumProvider(okComputerAlbumId));
      await _open(tester, 'OK Computer');
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(find.byTooltip('Remove download'), findsOneWidget);
      expect(find.textContaining('failed without saying why'), findsNothing);
    });

    testWidgets('pauses a download, which finishes once it is back (G)', (
      tester,
    ) async {
      final server = FlakyServer();
      final app = await pumpApp(tester, desktop, server: server);
      await _open(tester, 'OK Computer');

      server.gateway = true;
      await tester.tap(find.byTooltip('Download album'));
      await tester.pumpAndSettle();
      final container = _containerOf(tester);
      var downloads = container.read(downloadsProvider);
      expect(downloads.failed, isEmpty);
      expect(downloads.paused, isTrue);
      expect(container.read(onlineProvider), isFalse);
      expect(
        find.textContaining('the rest when the server is back'),
        findsOneWidget,
      );

      server.gateway = false;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      downloads = container.read(downloadsProvider);
      expect(downloads.failed, isEmpty);
      expect(app.offline.audio.keys, [paranoidAndroidTrackId]);
      expect(find.byTooltip('Remove download'), findsOneWidget);
    });
  });

  group('a network that lets nothing through', () {
    testWidgets('shows what is saved at once, and goes offline (C)', (
      tester,
    ) async {
      final first = await _downloadedBefore(tester);

      final server = FlakyServer()..hung = true;
      await pumpApp(
        tester,
        desktop,
        server: server,
        prepare: (app) => _copySaved(first, app),
      );

      // Straight in, on what was saved, without waiting for the server: it
      // is not yet known to be offline.
      expect(find.byType(AdaptiveShell), findsOneWidget);
      expect(_offline, findsNothing);
      expect(find.text('OK Computer'), findsOneWidget);
      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Paranoid Android'), findsOneWidget);

      // Ten seconds for a request, four more for the health check.
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(_offline, findsOneWidget);
      // What is shown stays.
      expect(find.text('Paranoid Android'), findsOneWidget);

      // Offline, a page saved before opens at once.
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      _containerOf(tester).invalidate(albumProvider(okComputerAlbumId));
      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Paranoid Android'), findsOneWidget);
      await _close(tester);
    });
  });

  testWidgets('one slow answer from a server that is up does not make the '
      'app offline (J)', (tester) async {
    final server = FakeServer()..statusDelay = const Duration(seconds: 30);
    await pumpApp(tester, desktop, server: server);
    final container = _containerOf(tester);
    final seen = <bool>[];
    container.listen(onlineProvider, (_, online) => seen.add(online));

    await openAdministration(tester);
    for (var second = 0; second < 60; second++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(seen, isEmpty);
    expect(container.read(onlineProvider), isTrue);
    // The server's health check decided it.
    expect(_healthChecks(server), greaterThan(0));
    await _close(tester);
  });

  testWidgets('a request that took too long, with the server really gone, '
      'makes the app offline', (tester) async {
    final server = FlakyServer();
    await pumpApp(tester, desktop, server: server);
    server.hung = true;

    await tester.tap(find.text('Fixtures'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    // Its health check has a few seconds more.
    expect(_offline, findsNothing);
    await tester.pump(Online.quickCheck);
    await tester.pump();
    expect(_offline, findsOneWidget);
    await _close(tester);
  });

  testWidgets('offline, the songs of a downloaded album are listed though '
      'Songs was never opened (D)', (tester) async {
    final first = await _downloadedBefore(tester);
    expect(first.offline.documents.keys, contains('me-songs'));

    final server = FakeServer()..unreachable = true;
    await pumpApp(
      tester,
      desktop,
      server: server,
      libraryView: LibraryView.songs,
      prepare: (app) => _copySaved(first, app),
    );

    expect(_offline, findsOneWidget);
    expect(find.text('No downloads'), findsNothing);
    expect(find.text('Paranoid Android'), findsOneWidget);
  });

  group('the banner', () {
    testWidgets('says a try found the server no better, for a moment', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      await pumpApp(tester, desktop, server: server);

      await tester.tap(find.widgetWithText(TextButton, 'Try again'));
      await tester.pump();
      expect(find.widgetWithText(TextButton, 'Still offline'), findsOneWidget);

      await tester.pump(OfflineBanner.stillOfflineFor);
      await tester.pump();
      expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);
    });

    testWidgets('a try does not put off the next look the app makes', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      await pumpApp(tester, desktop, server: server);
      final before = _healthChecks(server);

      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.widgetWithText(TextButton, 'Try again'));
      await tester.pump();
      expect(_healthChecks(server) - before, 1);

      // Still 2 seconds after going offline, not 2 after the try.
      await tester.pump(const Duration(seconds: 1));
      expect(_healthChecks(server) - before, 2);
      await tester.pump(OfflineBanner.stillOfflineFor);
    });

    testWidgets('in a web browser, says music needs the server', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      await pumpApp(tester, desktop, server: server, browser: true);

      expect(find.text('Offline. Music needs the server.'), findsOneWidget);
      expect(find.textContaining('Showing your downloads'), findsNothing);
    });
  });

  testWidgets('a change of network looks for the server at once', (
    tester,
  ) async {
    final server = FakeServer()..unreachable = true;
    final app = await pumpApp(tester, desktop, server: server);
    // Watched only while offline.
    expect(app.network.listeners, 1);
    // Past the first looks, to where they are a minute apart.
    await tester.pump(const Duration(seconds: 50));
    final before = _healthChecks(server);

    server.unreachable = false;
    app.network.change();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(_healthChecks(server), before + 1);
    expect(_offline, findsNothing);
    expect(app.network.listeners, 0);
  });

  group('a remembered sign-in', () {
    testWidgets('the server no longer accepts ends, and the sign-in page '
        'says so', (tester) async {
      final server = FakeServer()..sessions.clear();
      final app = await pumpApp(tester, desktop, server: server);

      expect(_signIn, findsOneWidget);
      expect(
        find.text('You have been signed out. Sign in again to continue.'),
        findsOneWidget,
      );
      expect(app.tokens.tokens, isEmpty);

      // Not once signed in again.
      await tester.enterText(field('Username'), 'admin');
      await tester.enterText(field('Password'), FakeServer.adminPassword);
      await tester.tap(_signIn);
      await tester.pumpAndSettle();
      expect(find.byType(AdaptiveShell), findsOneWidget);
    });

    testWidgets('signing out says nothing of being signed out', (tester) async {
      await pumpApp(tester, desktop);
      await openSettings(tester, section: 'Account');
      await scrollTo(tester, find.widgetWithText(OutlinedButton, 'Sign out'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Sign out'));
      await tester.pumpAndSettle();
      // Signing out of a device with downloads asks what to do with them.
      final confirm = find.widgetWithText(FilledButton, 'Sign out');
      if (confirm.evaluate().isNotEmpty) {
        await tester.tap(confirm);
        await tester.pumpAndSettle();
      }

      expect(_signIn, findsOneWidget);
      expect(find.textContaining('You have been signed out'), findsNothing);
    });
  });

  group('downloads', () {
    testWidgets('that failed for a reason that passes are tried again', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      app.server.audioFailure = 503;
      await _downloadOkComputer(tester);
      expect(find.byTooltip('Finish download'), findsOneWidget);

      app.server.audioFailure = null;
      await tester.pump(Downloads.retryWaits.first);
      await tester.pumpAndSettle();

      expect(app.offline.audio.keys, [paranoidAndroidTrackId]);
      expect(find.byTooltip('Remove download'), findsOneWidget);
    });

    testWidgets('that failed for a reason that passes are tried again when '
        'the server is back', (tester) async {
      final app = await pumpApp(tester, desktop);
      app.server.audioFailure = 500;
      await _downloadOkComputer(tester);
      final container = _containerOf(tester);
      expect(container.read(downloadsProvider).failed, isNotEmpty);

      app.server
        ..audioFailure = null
        ..unreachable = true;
      container.read(onlineProvider.notifier).set(online: false);
      await tester.pump();
      app.server.unreachable = false;
      await tester.pump(ConnectionMonitor.waits.first);
      await tester.pumpAndSettle();

      expect(container.read(onlineProvider), isTrue);
      expect(app.offline.audio.keys, [paranoidAndroidTrackId]);
    });

    testWidgets('that the server refuses for good stay failed', (tester) async {
      final app = await pumpApp(tester, desktop);
      app.server.audioFailure = 403;
      await _downloadOkComputer(tester);

      app.server.audioFailure = null;
      await tester.pump(const Duration(hours: 2));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(find.byTooltip('Finish download'), findsOneWidget);
    });

    group('removed offline', () {
      Future<TestApp> restartOffline(WidgetTester tester) async {
        final first = await _downloadedBefore(tester);
        final server = FakeServer()..unreachable = true;
        return pumpApp(
          tester,
          desktop,
          server: server,
          prepare: (app) => _copySaved(first, app),
        );
      }

      testWidgets('can be undone in place for a moment', (tester) async {
        final app = await restartOffline(tester);
        await _open(tester, 'OK Computer');

        await tester.tap(find.byTooltip('Remove download'));
        await tester.pumpAndSettle();
        expect(find.text('Undo'), findsOneWidget);
        expect(app.offline.audio, isNotEmpty);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Remove download'), findsOneWidget);
        await tester.pump(Downloads.undoFor);
        await tester.pumpAndSettle();
        expect(app.offline.audio, isNotEmpty);

        // Not undone, it goes once the moment is over.
        await tester.tap(find.byTooltip('Remove download'));
        await tester.pumpAndSettle();
        await tester.pump(Downloads.undoFor);
        await tester.pumpAndSettle();
        expect(app.offline.audio, isEmpty);
        expect(find.text('Undo'), findsNothing);
      });

      testWidgets('all of them, from settings, likewise', (tester) async {
        final app = await restartOffline(tester);
        await openSettings(tester, section: 'This device');
        expect(
          find.text('1 track, 2.0 KB. Kept 30 days after you sign out.'),
          findsOneWidget,
        );

        await scrollTo(tester, find.text('Remove all'));
        await tester.tap(find.text('Remove all'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextButton, 'Undo'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Undo'));
        await tester.pumpAndSettle();
        await tester.pump(Downloads.undoFor);
        expect(app.offline.audio, isNotEmpty);

        await tester.tap(find.text('Remove all'));
        await tester.pumpAndSettle();
        await tester.pump(Downloads.undoFor);
        await tester.pumpAndSettle();
        expect(app.offline.audio, isEmpty);
        expect(find.textContaining('None yet.'), findsOneWidget);
      });
    });

    testWidgets('waiting while offline say so in settings', (tester) async {
      final server = FlakyServer();
      await pumpApp(tester, desktop, server: server);
      await _open(tester, 'OK Computer');
      server.gateway = true;
      await tester.tap(find.byTooltip('Download album'));
      await tester.pumpAndSettle();

      await openSettings(tester, section: 'This device');
      expect(find.textContaining('1 paused while offline.'), findsOneWidget);
    });
  });

  group('an answer that is not the server\'s', () {
    ServerApi apiAnswering(
      http.Response answer,
      List<ServerUnreachableException> reported,
    ) => ServerApi(
      baseUrl: Uri.parse('http://server.test'),
      client: MockClient((_) async => answer),
      onUnreachable: reported.add,
    );

    test(
      'a proxy\'s page in place of a failure counts as unreachable',
      () async {
        final reported = <ServerUnreachableException>[];
        final api = apiAnswering(
          http.Response(
            '<html>Origin is unreachable</html>',
            523,
            headers: {'content-type': 'text/html'},
          ),
          reported,
        );

        await expectLater(
          api.albums(),
          throwsA(isA<ServerUnreachableException>()),
        );
        expect(reported.single.timedOut, isFalse);
      },
    );

    test('a page where JSON was asked for, as a network\'s sign-in page, '
        'counts as unreachable', () async {
      final reported = <ServerUnreachableException>[];
      final api = apiAnswering(
        http.Response(
          '<html>Sign in to the café Wi-Fi</html>',
          200,
          headers: {'content-type': 'text/html'},
        ),
        reported,
      );

      await expectLater(
        api.albums(),
        throwsA(isA<ServerUnreachableException>()),
      );
      expect(reported, hasLength(1));
    });

    test('the server\'s own failure does not', () async {
      final reported = <ServerUnreachableException>[];
      final api = apiAnswering(
        http.Response(
          '{"error": {"code": "internal", "message": "the database is busy"}}',
          500,
          headers: {'content-type': 'application/json'},
        ),
        reported,
      );

      await expectLater(
        api.albums(),
        throwsA(
          isA<ServerException>()
              .having(
                (error) => error.message,
                'message',
                'The database is busy.',
              )
              .having(
                (error) => error is ServerUnreachableException,
                'unreachable',
                isFalse,
              ),
        ),
      );
      expect(reported, isEmpty);
    });

    test('a picture in place of which a proxy answers', () async {
      final reported = <ServerUnreachableException>[];
      final api = apiAnswering(
        http.Response(
          '<html>Bad gateway</html>',
          502,
          headers: {'content-type': 'text/html'},
        ),
        reported,
      );

      await expectLater(
        api.picture(Uri.parse('http://server.test/art')),
        throwsA(isA<ServerUnreachableException>()),
      );
      expect(reported, hasLength(1));
    });

    test('why audio is not sent, asked of a proxy, is reported too', () async {
      final reported = <ServerUnreachableException>[];
      final api = apiAnswering(
        http.Response(
          '<html>Bad gateway</html>',
          502,
          headers: {'content-type': 'text/html'},
        ),
        reported,
      );

      expect(await api.whyNotSent(Uri.parse('http://server.test/a')), isNull);
      expect(reported, hasLength(1));
    });
  });
}
