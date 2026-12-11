// Signing in and out, first-time setup, and managing accounts, driven
// through the real screens against the fake server.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:modulo/shell/sidebar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _fillIn(
  WidgetTester tester, {
  required String username,
  required String password,
  String? passwordAgain,
}) async {
  await tester.enterText(field('Username'), username);
  await tester.enterText(field('Password'), password);
  if (passwordAgain != null) {
    await tester.enterText(field('Confirm password'), passwordAgain);
  }
}

Future<void> _press(WidgetTester tester, String button) async {
  await tester.tap(find.widgetWithText(FilledButton, button));
  await tester.pumpAndSettle();
}

void main() {
  group('signed out', () {
    testWidgets('the app asks to sign in and shows nothing else', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, token: null);

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(field('Server address'), findsOneWidget);
      expect(find.byType(Sidebar), findsNothing);
      expect(find.text('OK Computer'), findsNothing);
      // Nothing was asked of the server beyond whether it is set up.
      expect(
        app.server.requests.map((url) => url.path),
        everyElement('/api/v1/setup'),
      );
    });

    testWidgets('a wrong password is explained and nothing is saved', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, token: null);

      await _fillIn(tester, username: 'admin', password: 'not the password');
      await _press(tester, 'Sign in');

      expect(find.text('The username or password is wrong.'), findsOneWidget);
      expect(find.byType(Sidebar), findsNothing);
      expect(app.tokens.tokens, isEmpty);
    });

    testWidgets('the right password opens the library and is remembered', (
      tester,
    ) async {
      // A device not used before, which has nothing else to remember.
      final app = await pumpApp(
        tester,
        desktop,
        token: null,
        libraryView: null,
      );

      await _fillIn(
        tester,
        username: 'admin',
        password: FakeServer.adminPassword,
      );
      await _press(tester, 'Sign in');

      expect(find.text('OK Computer'), findsOneWidget);
      // The token is saved for next time; the password is not kept anywhere.
      final saved = app.tokens.tokens[defaultServer];
      expect(app.server.sessions, contains(saved));
      expect(saved, isNot(contains(FakeServer.adminPassword)));
      // Preferences only hold who signed in, and so whose the downloads
      // are, which is no secret.
      expect(app.preferences.getKeys(), {
        'user:$defaultServer',
        'offline_owner',
      });
      for (final key in app.preferences.getKeys()) {
        final remembered = app.preferences.getString(key)!;
        expect(remembered, contains('admin'));
        expect(remembered, isNot(contains(saved!)));
        expect(remembered, isNot(contains(FakeServer.adminPassword)));
      }
      expect(app.server.deviceNames, ['test device']);
    });

    testWidgets('missing details are caught before asking the server', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, token: null);
      final before = app.server.requests.length;

      await _press(tester, 'Sign in');
      expect(find.text('Enter a username.'), findsOneWidget);

      await tester.enterText(field('Username'), 'admin');
      await _press(tester, 'Sign in');
      expect(find.text('Enter a password.'), findsOneWidget);

      expect(app.server.requests, hasLength(before));
    });

    testWidgets('a new server offers to create its first account', (
      tester,
    ) async {
      final app = await pumpApp(
        tester,
        desktop,
        server: FakeServer.fresh(),
        token: null,
      );
      expect(find.text('Create the first account'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing);

      await _fillIn(
        tester,
        username: 'sam',
        password: 'a good password',
        passwordAgain: 'a good passwrod',
      );
      await _press(tester, 'Create account');
      expect(find.text("Passwords don't match."), findsOneWidget);
      expect(app.server.accounts, isEmpty);

      await _fillIn(
        tester,
        username: 'sam',
        password: 'short',
        passwordAgain: 'short',
      );
      await _press(tester, 'Create account');
      expect(
        find.text('The password must be at least 8 characters.'),
        findsOneWidget,
      );

      await _fillIn(
        tester,
        username: 'sam',
        password: 'a good password',
        passwordAgain: 'a good password',
      );
      await _press(tester, 'Create account');

      expect(find.byType(Sidebar), findsOneWidget);
      expect(app.server.accounts['sam']?.isAdmin, isTrue);
      expect(app.tokens.tokens[defaultServer], isNotNull);
    });

    testWidgets('the server address can be changed and is remembered', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, token: null);

      await tester.enterText(field('Server address'), 'not an address');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter an address such as http://192.168.1.10:4650'),
        findsOneWidget,
      );
      expect(app.preferences.getString('server_url'), isNull);

      await tester.enterText(field('Server address'), 'http://nas.test:9000');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(app.preferences.getString('server_url'), 'http://nas.test:9000');
      expect(
        app.server.requests.last.toString(),
        'http://nas.test:9000/api/v1/setup',
      );
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('an unreachable server is explained, and asked again by '
        'itself', (tester) async {
      final server = FakeServer.fresh()..unreachable = true;
      await pumpApp(tester, desktop, server: server, token: null);

      const unreachable =
          'Could not reach the server at http://127.0.0.1:4650.';
      expect(find.text(unreachable), findsOneWidget);
      // The form stays, to fill in meanwhile.
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);

      // Asked again after 2 seconds, then 5.
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(unreachable), findsOneWidget);
      server.unreachable = false;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(find.text(unreachable), findsNothing);
      // A server with no accounts yet, as it now says.
      expect(find.text('Create the first account'), findsOneWidget);
    });
  });

  group('a saved sign-in', () {
    testWidgets('opens the app offline when the server cannot be reached', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      final app = await pumpApp(tester, desktop, server: server);

      // Straight into the app, not back to the sign-in page.
      expect(find.byType(Sidebar), findsOneWidget);
      expect(
        find.textContaining('Offline. Showing your downloads.'),
        findsOneWidget,
      );
      // Being offline is no reason to forget who was signed in.
      expect(app.tokens.tokens[defaultServer], FakeServer.adminToken);

      server.unreachable = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Offline.'), findsNothing);
      expect(find.text('OK Computer'), findsOneWidget);
    });

    testWidgets('cannot open offline on a device that never finished one', (
      tester,
    ) async {
      // A token is saved, but who it belongs to was never confirmed.
      final server = FakeServer()..unreachable = true;
      final app = await pumpApp(
        tester,
        desktop,
        server: server,
        rememberUser: false,
      );

      expect(find.byType(Sidebar), findsNothing);
      expect(
        find.text('Could not reach the server at http://127.0.0.1:4650.'),
        findsOneWidget,
      );
      expect(app.tokens.tokens[defaultServer], FakeServer.adminToken);

      server.unreachable = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.text('OK Computer'), findsOneWidget);
    });

    testWidgets('is dropped when the server no longer accepts it', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop, token: 'forgotten-token');

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(app.tokens.tokens, isEmpty);
    });

    testWidgets('ends on the spot if the server revokes it mid-use', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      expect(find.text('OK Computer'), findsOneWidget);

      // The account is signed out from elsewhere, e.g. its password changed.
      app.server.sessions.clear();
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(app.tokens.tokens, isEmpty);
    });
  });

  group('settings', () {
    testWidgets('show the account and the server', (tester) async {
      await pumpApp(tester, desktop);
      await openSettings(tester);

      expect(find.text('Administrator'), findsOneWidget);
      expect(find.text('http://127.0.0.1:4650'), findsOneWidget);
      expect(find.text('Connected · version 0.1.0'), findsOneWidget);
      // At the foot of the page, below what administrators can change.
      await tester.scrollUntilVisible(
        find.text('9.9.9-test'),
        300,
        scrollable: pageList,
      );
      expect(find.text('9.9.9-test'), findsOneWidget);
    });

    testWidgets('signing out stops the music and forgets the sign-in', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await openSettings(tester);

      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(app.engine.calls, ['stop']);
      // Forgotten on this device and on the server.
      expect(app.tokens.tokens, isEmpty);
      expect(app.server.sessions, isEmpty);
    });

    testWidgets('lead an administrator to adding and deleting accounts', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Administration'));
      await tester.pumpAndSettle();
      expect(find.text('Accounts'), findsOneWidget);
      expect(find.text('Administrator · You'), findsOneWidget);

      // A name that is taken is refused, and the dialog says why.
      await scrollTo(tester, find.text('Add account'));
      await tester.tap(find.text('Add account'));
      await tester.pumpAndSettle();
      await _fillIn(tester, username: 'Admin', password: 'long enough');
      await _press(tester, 'Add');
      expect(find.text('That username is already taken.'), findsOneWidget);

      await _fillIn(tester, username: 'sam', password: 'long enough');
      await _press(tester, 'Add');
      expect(find.text('Add account'), findsOneWidget); // the dialog is gone
      expect(find.text('sam'), findsOneWidget);
      expect(app.server.accounts['sam']?.isAdmin, isFalse);

      // Deleting asks first.
      await changeAccount(tester, 'sam', 'Delete');
      expect(find.text('Delete sam?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(app.server.accounts, contains('sam'));

      await changeAccount(tester, 'sam', 'Delete');
      await _press(tester, 'Delete');
      expect(find.text('sam'), findsNothing);
      expect(app.server.accounts, isNot(contains('sam')));

      // Nobody can delete the account they are signed in with.
      await tester.tap(find.byTooltip('Change admin'));
      await tester.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Delete'), findsNothing);
    });

    testWidgets('hide account management from everyone else', (tester) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      final token = server.startSession('sam');
      await pumpApp(tester, desktop, server: server, token: token);
      await openSettings(tester);

      expect(find.text('sam'), findsOneWidget);
      expect(find.text('Signed in'), findsOneWidget);
      expect(find.text('Accounts'), findsNothing);
      expect(find.text('Add account'), findsNothing);
      expect(find.text('Administration'), findsNothing);
      expect(
        server.requests.where((url) => url.path == '/api/v1/users'),
        isEmpty,
      );
    });
  });
}
