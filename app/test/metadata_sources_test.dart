// Administrators setting up where the server asks for metadata, pictures
// and lyrics, as at mirrors of their own.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/admin/metadata_section.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _tile(String name) => find.widgetWithText(ListTile, name);

Finder _switchOf(String name) =>
    find.descendant(of: _tile(name), matching: find.byType(Switch));

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: pageList);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('administrators see every service and where it answers', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('LRCLIB'));

    expect(find.text('Where metadata comes from'), findsOneWidget);
    expect(
      find.text('Albums, songs and artists · musicbrainz.org'),
      findsOneWidget,
    );
    expect(find.text('Album covers · coverartarchive.org'), findsOneWidget);
    // Wikimedia has no address to show.
    expect(find.text('Artist photos'), findsOneWidget);
    // MusicBrainz is the catalog, and cannot be turned off.
    expect(_switchOf('MusicBrainz'), findsNothing);
    expect(_switchOf('LRCLIB'), findsOneWidget);
  });

  testWidgets('a service is switched off', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('LRCLIB'));

    await tester.tap(_switchOf('LRCLIB'));
    await tester.pumpAndSettle();

    expect(app.server.metadataServices.last.enabled, isFalse);
    expect(tester.widget<Switch>(_switchOf('LRCLIB')).value, isFalse);
  });

  testWidgets('MusicBrainz is pointed at a mirror, and checked there', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await openAdministration(tester);
    await _scrollTo(tester, _tile('MusicBrainz'));
    await tester.tap(find.text('MusicBrainz'));
    await tester.pumpAndSettle();

    // What is asked while nothing is set shows in the empty fields.
    expect(find.text('https://musicbrainz.org'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Address (optional)'),
      'http://mb.lan:5000',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Requests a second (optional)'),
      '20',
    );
    await tester.tap(find.widgetWithText(TextButton, 'Check'));
    await tester.pumpAndSettle();
    expect(find.text('MusicBrainz answered.'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    expect(app.server.metadataChanges, [
      'url=http://mb.lan:5000',
      'per_second=20',
      'url=http://mb.lan:5000',
      'per_second=20',
    ]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.text('Albums, songs and artists · mb.lan:5000'),
      findsOneWidget,
    );
  });

  testWidgets('a server from before it says to update it', (tester) async {
    final server = FakeServer()..beforeMetadataServices = true;
    await pumpApp(tester, desktop, server: server);
    await openAdministration(tester);
    await _scrollTo(tester, find.text('Where metadata comes from'));

    expect(
      find.text('This server is older than the app. Update it to see this.'),
      findsOneWidget,
    );
  });

  test('addresses are told apart as briefly as can be', () {
    expect(placeOf('https://musicbrainz.org'), 'musicbrainz.org');
    expect(placeOf('https://coverartarchive.org/'), 'coverartarchive.org');
    expect(placeOf('http://mb.lan:5000/'), 'mb.lan:5000');
    expect(placeOf('http://nas:8080/lrclib/'), 'nas:8080/lrclib');
    expect(placeOf('not an address'), 'not an address');
  });
}
