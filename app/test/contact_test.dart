// Administrators setting who the services the server asks for metadata,
// pictures and lyrics are told to contact about it.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/contact_card.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder get _card => find.byType(ContactCard, skipOffstage: false);

Finder get _field => find.widgetWithText(TextField, 'Web or email address');

/// Opens Administration and the contact's dialog.
Future<void> _openContact(WidgetTester tester) async {
  await openAdministration(tester);
  await scrollTo(tester, find.text('Contact'));
  await tester.tap(find.descendant(of: _card, matching: find.byType(ListTile)));
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pumpAndSettle();
}

/// What the card says, on the line under its title.
String _shown(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: _card, matching: find.byType(Text)))
    .map((text) => text.data)
    .join(' | ');

void main() {
  testWidgets('administrators see what is sent and where it is set', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await openAdministration(tester);
    await scrollTo(tester, find.text('Contact'));

    expect(_shown(tester), contains('https://music.example.org/about'));
    expect(_shown(tester), contains('From MODULO_CONTACT on the server'));
    expect(find.text('No contact is set'), findsNothing);
  });

  testWidgets('others are neither shown it nor ask for it', (tester) async {
    final server = FakeServer()..addAccount('sam', 'sam-password');
    final token = server.startSession('sam');
    await pumpApp(tester, desktop, server: server, token: token);
    await openSettings(tester);

    expect(_card, findsNothing);
    expect(
      server.requests.where((url) => url.path == '/api/v1/admin/contact'),
      isEmpty,
    );
  });

  testWidgets('the dialog says what it is sent to, and why', (tester) async {
    await pumpApp(tester, desktop);
    await _openContact(tester);

    expect(find.text(contactAbout), findsOneWidget);
    for (final service in [
      'MusicBrainz',
      'Cover Art Archive',
      'Wikimedia',
      'ListenBrainz',
      'LRCLIB',
    ]) {
      expect(contactAbout, contains(service));
    }
    // What MODULO_CONTACT says is not put in the field: left empty, that is
    // what is sent, as the field says.
    expect(tester.widget<TextField>(_field).controller!.text, isEmpty);
    expect(
      find.text(
        'Leave it empty to send what MODULO_CONTACT says on the server: '
        'https://music.example.org/about',
      ),
      findsOneWidget,
    );
  });

  testWidgets('one set here is saved trimmed, and said to be set here', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openContact(tester);

    await tester.enterText(_field, '  ops@example.org  ');
    await _save(tester);

    expect(app.server.contactChanges, ['ops@example.org']);
    expect(find.byType(AlertDialog), findsNothing);
    expect(_shown(tester), contains('ops@example.org'));
    expect(_shown(tester), contains('Set here'));
  });

  testWidgets('emptied, what MODULO_CONTACT says is sent again', (
    tester,
  ) async {
    final server = FakeServer()..contact = 'ops@example.org';
    await pumpApp(tester, desktop, server: server);
    await _openContact(tester);
    expect(
      tester.widget<TextField>(_field).controller!.text,
      'ops@example.org',
    );

    await tester.enterText(_field, '');
    await _save(tester);

    expect(server.contactChanges, [null]);
    expect(_shown(tester), contains('https://music.example.org/about'));
    expect(_shown(tester), contains('From MODULO_CONTACT on the server'));
  });

  testWidgets('with none at all, it needs attention', (tester) async {
    final server = FakeServer()..contactEnvironment = null;
    await pumpApp(tester, desktop, server: server);
    await openAdministration(tester);

    expect(find.text('Needs attention'), findsOneWidget);
    expect(find.text('No contact is set'), findsOneWidget);
    await scrollTo(tester, find.text('Contact'));
    expect(_shown(tester), contains('Not set'));

    await _openContact(tester);
    expect(find.text('Leave it empty to name nobody.'), findsOneWidget);
    await tester.enterText(_field, 'https://example.org/modulo');
    await _save(tester);
    await scrollTo(tester, find.text('Administration'), up: true);

    expect(find.text('No contact is set'), findsNothing);
  });

  testWidgets('a contact the server refuses says why, and stays open', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _openContact(tester);

    await tester.enterText(_field, 'ops@example.org\u0007');
    await _save(tester);

    expect(
      find.text('The contact cannot hold control characters.'),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(app.server.contactChanges, isEmpty);
  });

  testWidgets('a server from before it says to update it', (tester) async {
    final server = FakeServer()..beforeAdministration = true;
    await pumpApp(tester, desktop, server: server);
    await openAdministration(tester);
    await scrollTo(tester, find.text('Contact'));

    expect(
      find.descendant(
        of: _card,
        matching: find.text(
          'This server is older than the app. Update it to see this.',
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('it is changed with a mouse', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await scrollTo(tester, find.text('Contact'));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    Future<void> click(Finder target) async {
      await mouse.moveTo(tester.getCenter(target));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await mouse.down(tester.getCenter(target));
      await mouse.up();
      await tester.pumpAndSettle();
    }

    await click(find.descendant(of: _card, matching: find.byType(ListTile)));
    await tester.enterText(_field, 'https://example.org/modulo');
    await click(find.widgetWithText(FilledButton, 'Save'));

    expect(app.server.contactChanges, ['https://example.org/modulo']);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
