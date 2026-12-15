// Passwords: changing one, being slowed down after wrong ones, and being
// warned before sending one unencrypted.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/address_safety.dart';

import 'package:modulo/shell/sidebar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _openPasswordDialog(WidgetTester tester) async {
  await openSettings(tester, section: 'Account');
  await tester.tap(find.text('Change password'));
  await tester.pumpAndSettle();
}

Future<void> _changePassword(
  WidgetTester tester, {
  required String current,
  required String replacement,
  String? repeated,
}) async {
  await tester.enterText(field('Current password'), current);
  await tester.enterText(field('New password'), replacement);
  await tester.enterText(
    field('Confirm new password'),
    repeated ?? replacement,
  );
  await tester.tap(find.widgetWithText(FilledButton, 'Change'));
  await tester.pumpAndSettle();
}

void main() {
  group('changing the password', () {
    testWidgets('signs every other device out and says so', (tester) async {
      final server = FakeServer();
      final elsewhere = server.startSession('admin');
      await pumpApp(tester, desktop, server: server);
      await _openPasswordDialog(tester);

      await _changePassword(
        tester,
        current: FakeServer.adminPassword,
        replacement: 'a brand new password',
      );

      expect(server.accounts['admin']!.password, 'a brand new password');
      expect(server.sessions, isNot(contains(elsewhere)));
      // This device stays signed in.
      expect(server.sessions, contains(FakeServer.adminToken));
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        find.text('Password changed. Your other devices are signed out.'),
        findsOneWidget,
      );
    });

    testWidgets('a wrong current password is explained', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _openPasswordDialog(tester);

      await _changePassword(
        tester,
        current: 'not my password',
        replacement: 'a brand new password',
      );

      expect(find.text('Current password is incorrect.'), findsOneWidget);
      expect(app.server.accounts['admin']!.password, FakeServer.adminPassword);
      // Still signed in: a wrong password is not a lost session.
      expect(find.byType(Sidebar), findsOneWidget);
    });

    testWidgets('the new password has to be typed the same twice', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _openPasswordDialog(tester);

      await _changePassword(
        tester,
        current: FakeServer.adminPassword,
        replacement: 'a brand new password',
        repeated: 'a brand new pasword',
      );

      expect(find.text("Passwords don't match."), findsOneWidget);
      expect(
        app.server.requests.where((url) => url.path == '/api/v1/auth/password'),
        isEmpty,
      );
    });

    testWidgets('too many attempts are explained', (tester) async {
      final server = FakeServer()..tooManyAttempts = 30;
      await pumpApp(tester, desktop, server: server);
      await _openPasswordDialog(tester);

      await _changePassword(
        tester,
        current: 'guess number six',
        replacement: 'a brand new password',
      );

      expect(
        find.text('Too many attempts; try again in 30 seconds.'),
        findsOneWidget,
      );
    });

    testWidgets('needs the server', (tester) async {
      await pumpApp(tester, desktop, server: FakeServer()..unreachable = true);
      await openSettings(tester, section: 'Account');

      final tile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'Change password'),
      );
      expect(tile.enabled, isFalse);
    });
  });

  testWidgets('signing in after too many wrong passwords says to wait', (
    tester,
  ) async {
    final server = FakeServer()..tooManyAttempts = 64;
    await pumpApp(tester, desktop, server: server, token: null);

    await tester.enterText(field('Username'), 'admin');
    await tester.enterText(field('Password'), FakeServer.adminPassword);
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(
      find.text('Too many attempts; try again in 64 seconds.'),
      findsOneWidget,
    );
  });

  group('unencrypted addresses', () {
    test('are fine nearby and not across the internet', () {
      bool clear(String url) => sendsInTheClear(Uri.parse(url));

      for (final nearby in [
        'http://127.0.0.1:4650',
        'http://localhost:4650',
        'http://192.168.1.10:4650',
        'http://10.0.2.2:4650',
        'http://172.20.0.5',
        'http://100.101.102.103:4650',
        'http://nas:4650',
        'http://music.local:4650',
        'http://pc.home.arpa',
        'http://box.tail1234.ts.net',
        'http://[fd12::1]:4650',
        'http://[::1]:4650',
        'https://music.example.com',
      ]) {
        expect(clear(nearby), isFalse, reason: nearby);
      }
      for (final far in [
        'http://music.example.com',
        'http://203.0.113.9:4650',
        'http://172.32.0.1',
        'http://[2001:db8::1]:4650',
      ]) {
        expect(clear(far), isTrue, reason: far);
      }
    });

    testWidgets('are warned about before signing in', (tester) async {
      await pumpApp(
        tester,
        desktop,
        token: null,
        prepare: (app) => app.preferences.setString(
          'server_url',
          'http://music.example.com:4650',
        ),
      );
      expect(find.textContaining("isn't encrypted"), findsOneWidget);

      await tester.enterText(
        field('Server address'),
        'http://192.168.1.10:4650',
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Connect'));
      await tester.pumpAndSettle();
      expect(find.textContaining("isn't encrypted"), findsNothing);
    });
  });
}
