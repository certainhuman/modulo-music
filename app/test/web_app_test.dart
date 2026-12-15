// The app as it runs in a web browser: loaded from the server, signed in by
// a cookie the server sets, and with nothing saved on the device. Run here
// with the web app's overrides, against the fake server acting as browser.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/browser_name.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _signIn(WidgetTester tester) async {
  await tester.enterText(field('Username'), 'admin');
  await tester.enterText(field('Password'), FakeServer.adminPassword);
  await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  await tester.pumpAndSettle();
}

void main() {
  group('signing in', () {
    testWidgets('asks for nothing but the account: the server is the page', (
      tester,
    ) async {
      await pumpApp(tester, desktop, token: null, browser: true);

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(field('Server address'), findsNothing);
      expect(find.text('Connect'), findsNothing);
      expect(find.byType(Sidebar), findsNothing);
    });

    testWidgets('has the server keep the token in a cookie, not the app', (
      tester,
    ) async {
      // A browser not used before, which has nothing else to remember.
      final app = await pumpApp(
        tester,
        desktop,
        token: null,
        browser: true,
        libraryView: null,
      );

      await _signIn(tester);

      expect(find.text('OK Computer'), findsOneWidget);
      expect(app.server.sessions, contains(app.server.browserCookie));
      expect(app.tokens.tokens, isEmpty);
      // Only who signed in is kept, which is no secret.
      expect(app.preferences.getKeys(), {'user:$defaultServer'});
      final remembered = app.preferences.getString('user:$defaultServer')!;
      expect(remembered, isNot(contains(app.server.browserCookie!)));
      expect(app.server.deviceNames, ['test device']);
    });

    testWidgets('is kept from one visit to the next by the cookie alone', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, browser: true);

      expect(find.text('OK Computer'), findsOneWidget);
      expect(app.tokens.tokens, isEmpty);
    });

    testWidgets('a cookie the server no longer accepts means signing in', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        browser: true,
        prepare: (app) async => app.server.sessions.clear(),
      );

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(find.byType(Sidebar), findsNothing);
    });

    testWidgets('setting up a new server signs the browser in', (tester) async {
      final app = await pumpApp(
        tester,
        desktop,
        server: FakeServer.fresh(),
        token: null,
        browser: true,
      );

      await tester.enterText(field('Username'), 'sam');
      await tester.enterText(field('Password'), 'a good password');
      await tester.enterText(field('Confirm password'), 'a good password');
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.byType(Sidebar), findsOneWidget);
      expect(app.server.accounts['sam']?.isAdmin, isTrue);
      expect(app.server.browserCookie, isNotNull);
      expect(app.tokens.tokens, isEmpty);
    });

    testWidgets('signing out has the browser forget its cookie', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, browser: true);
      await openSettings(tester, section: 'Account');

      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(app.server.browserCookie, isNull);
      expect(app.server.sessions, isEmpty);
    });

    testWidgets('the browser stays signed in until the server is told', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, browser: true);
      await openSettings(tester, section: 'Account');
      final cookie = app.server.browserCookie;

      app.server.unreachable = true;
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing);
      expect(find.textContaining("Couldn't sign out."), findsOneWidget);
      expect(app.server.sessions, contains(cookie));

      app.server.unreachable = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(app.server.browserCookie, isNull);
      expect(app.server.sessions, isEmpty);
    });
  });

  test(
    'a request from before signing out cannot sign the next sign-in out',
    () async {
      final server = FakeServer();
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          httpClientProvider.overrideWithValue(server.client),
          offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
          deviceNameProvider.overrideWithValue('test device'),
          fixedServerUrlProvider.overrideWithValue(defaultServer),
          cookieSessionProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);
      container.listen(serverApiProvider, (_, _) {});
      final session = container.read(sessionProvider.notifier);
      expect(await container.read(sessionProvider.future), isNull);

      await session.signIn(
        username: 'admin',
        password: FakeServer.adminPassword,
      );
      final before = container.read(serverApiProvider);
      await session.signOut();
      await session.signIn(
        username: 'admin',
        password: FakeServer.adminPassword,
      );
      expect(container.read(serverApiProvider), isNot(same(before)));

      // The earlier request comes back turned away...
      final cookie = server.browserCookie;
      server.browserCookie = 'stale';
      await expectLater(before.me(), throwsA(isA<SignedOutException>()));
      server.browserCookie = cookie;
      await pumpEventQueue();

      // ...and the sign-in since then stands.
      expect(container.read(sessionProvider).value?.user.username, 'admin');
      expect(server.sessions, contains(cookie));
    },
  );

  group('nothing offers to save music on the device', () {
    testWidgets('not an album', (tester) async {
      await pumpApp(tester, desktop, browser: true);
      expect(find.text('Downloaded'), findsNothing);

      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Download album'), findsNothing);
      expect(find.byTooltip('More'), findsWidgets);
    });

    testWidgets('not Settings, which has no core to tell of either', (
      tester,
    ) async {
      await pumpApp(tester, desktop, browser: true);
      await openSettings(tester);
      expect(find.text('Playback'), findsWidgets);

      // The device is named, but nothing on it is downloaded.
      await showSettingsSection(tester, 'This device');
      expect(find.text('Device name'), findsOneWidget);
      expect(find.text('Downloads'), findsNothing);
      expect(find.text('Download limit'), findsNothing);
      await showSettingsSection(tester, 'Server');
      expect(find.text('Core version'), findsNothing);
    });
  });

  group('the browser is named', () {
    test('by what it is and the system it runs on', () {
      const windowsChrome =
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36';
      const windowsEdge = '$windowsChrome Edg/142.0.0.0';
      const linuxFirefox =
          'Mozilla/5.0 (X11; Linux x86_64; rv:145.0) Gecko/20100101 '
          'Firefox/145.0';
      const androidChrome =
          'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36';
      const iphoneSafari =
          'Mozilla/5.0 (iPhone; CPU iPhone OS 19_1 like Mac OS X) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.1 '
          'Mobile/15E148 Safari/604.1';
      const macSafari =
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.1 '
          'Safari/605.1.15';

      expect(browserName(windowsChrome), 'Chrome on Windows');
      expect(browserName(windowsEdge), 'Edge on Windows');
      expect(browserName(linuxFirefox), 'Firefox on Linux');
      expect(browserName(androidChrome), 'Chrome on Android');
      expect(browserName(iphoneSafari), 'Safari on iOS');
      expect(browserName(macSafari), 'Safari on macOS');
      expect(browserName('curl/8.0'), 'A web browser');
    });
  });

  group('the web player', () {
    test('plays the volume on the same curve as mpv', () {
      expect(MediaKitEngine.amplitudeFor(level: 1, decibels: 0), 1);
      expect(MediaKitEngine.amplitudeFor(level: 0, decibels: 6), 0);
      // Halfway along the slider is an eighth of the amplitude.
      expect(MediaKitEngine.amplitudeFor(level: 0.5, decibels: 0), 0.125);
    });

    test('can make the audio louder, as leveling asks', () {
      expect(
        MediaKitEngine.amplitudeFor(level: 1, decibels: 12),
        closeTo(3.981, 0.001),
      );
      expect(
        MediaKitEngine.amplitudeFor(level: 1, decibels: -6),
        closeTo(0.501, 0.001),
      );
    });
  });
}
