// Losing the server and finding it again.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder get _offline => find.textContaining('Offline.');

int _healthChecks(FakeServer server) =>
    server.requests.where((url) => url.path == '/health').length;

void main() {
  testWidgets('a server lost in use is noticed, and found again', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    expect(_offline, findsNothing);

    app.server.unreachable = true;
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    expect(_offline, findsOneWidget);

    app.server.unreachable = false;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(_offline, findsNothing);
  });

  testWidgets('the server is looked for less and less often', (tester) async {
    final server = FakeServer()..unreachable = true;
    await pumpApp(tester, desktop, server: server);
    expect(_offline, findsOneWidget);
    final before = _healthChecks(server);

    // After 2 seconds, then 5, 10, 30 and 60, and every 60 from then on.
    for (final (wait, looks) in [
      (1, 0),
      (1, 1),
      (4, 1),
      (1, 2),
      (10, 3),
      (30, 4),
      (60, 5),
      (60, 6),
    ]) {
      await tester.pump(Duration(seconds: wait));
      expect(_healthChecks(server) - before, looks, reason: 'after $wait s');
    }
  });

  testWidgets('"Try again" looks at once', (tester) async {
    final server = FakeServer()..unreachable = true;
    await pumpApp(tester, desktop, server: server);
    server.unreachable = false;

    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pumpAndSettle();

    expect(_offline, findsNothing);
    expect(find.text('OK Computer'), findsOneWidget);
  });

  testWidgets('a server that no longer knows this device signs it out', (
    tester,
  ) async {
    final server = FakeServer()..unreachable = true;
    await pumpApp(tester, desktop, server: server);
    // While the app was away, its sign-in was ended, say by a password
    // change on another device.
    server
      ..sessions.clear()
      ..unreachable = false;

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });
}
