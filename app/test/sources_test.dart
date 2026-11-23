// Administrators setting up where the server fetches audio from.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _tile(String name) => find.widgetWithText(ListTile, name);

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: pageList);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('administrators see every source and whether it can be used', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('Soulseek'));

    expect(find.text('Where audio comes from'), findsOneWidget);
    expect(_tile('YouTube Music'), findsOneWidget);
    expect(
      find.text('Finds better audio. Not usable: API key is not set.'),
      findsOneWidget,
    );
  });

  testWidgets('others do not see them at all', (tester) async {
    final server = FakeServer()..addAccount('sam', 'sam-password');
    final token = server.startSession('sam');
    await pumpApp(tester, desktop, server: server, token: token);
    await openSettings(tester);

    expect(find.text('Where audio comes from'), findsNothing);
    expect(
      server.requests.where((url) => url.path.contains('/admin/')),
      isEmpty,
    );
  });

  testWidgets('a source is switched on and off', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('YouTube Music'));

    await tester.tap(
      find.descendant(
        of: _tile('YouTube Music'),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();

    expect(app.server.sources.first.enabled, isFalse);
    final toggle = tester.widget<Switch>(
      find.descendant(
        of: _tile('YouTube Music'),
        matching: find.byType(Switch),
      ),
    );
    expect(toggle.value, isFalse);
  });

  testWidgets('sources are put in order by dragging', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('Soulseek'));

    final handle = find.descendant(
      of: _tile('Soulseek'),
      matching: find.byIcon(Icons.drag_handle),
    );
    await tester.drag(handle, const Offset(0, -300));
    await tester.pumpAndSettle();

    expect(
      [for (final source in app.server.sources) source.key],
      ['soulseek', 'youtube'],
    );
  });

  testWidgets('settings are saved, and secrets are never shown', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    app.server.sources.last.values['api_key'] = 'the old key';
    await openAdministration(tester);
    await _scrollTo(tester, _tile('Soulseek'));
    await tester.tap(find.text('Soulseek'));
    await tester.pumpAndSettle();

    expect(find.text('the old key'), findsNothing);
    expect(find.text('Set. Type a new one to replace it.'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Address'),
      'http://slskd.local:5030',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    // The untouched secret was not sent, so it stays as it was.
    expect(app.server.sourceChanges, [
      'url=http://slskd.local:5030',
      'queue_at_once=null',
    ]);
    expect(app.server.sources.last.values['api_key'], 'the old key');
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('a setting with a few values is chosen, and unchosen', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('Soulseek'));
    await tester.tap(find.text('Soulseek'));
    await tester.pumpAndSettle();

    expect(find.text('Downloads queued at once (optional)'), findsOneWidget);
    expect(find.text('1 if left empty.'), findsOneWidget);
    final choices = find.byType(SegmentedButton<String>);
    expect(tester.widget<SegmentedButton<String>>(choices).selected, isEmpty);

    await tester.tap(find.descendant(of: choices, matching: find.text('2')));
    await tester.pumpAndSettle();
    expect(tester.widget<SegmentedButton<String>>(choices).selected, {'2'});
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(app.server.sourceChanges, contains('queue_at_once=2'));
    expect(app.server.sources.last.values['queue_at_once'], '2');

    // Opened again, it shows what was saved; the chosen one again goes back
    // to the server's default.
    await tester.tap(find.text('Soulseek'));
    await tester.pumpAndSettle();
    expect(tester.widget<SegmentedButton<String>>(choices).selected, {'2'});
    await tester.tap(find.descendant(of: choices, matching: find.text('2')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(
      app.server.sources.last.values.containsKey('queue_at_once'),
      isFalse,
    );
  });

  testWidgets('a source can be tried, and says how it went', (tester) async {
    await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('YouTube Music'));
    await tester.tap(find.text('YouTube Music'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'Check'));
    await tester.pumpAndSettle();

    expect(find.text('YouTube Music answered.'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
  });
}
