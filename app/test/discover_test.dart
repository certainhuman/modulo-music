// Suggestions of albums to try.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, dynamic> _suggestions() => {
  'sections': [
    {
      'kind': 'your_artists',
      'title': 'More from artists you play',
      'albums': [
        {
          'catalog_id': fixturesAlbumId,
          'musicbrainz_id': null,
          'title': 'Fixtures',
          'artist': 'The Placeholders',
          'year': '2024',
          'playable': true,
        },
      ],
    },
    {
      'kind': 'similar_artists',
      'title': 'Artists like Radiohead',
      'albums': [
        {
          'catalog_id': null,
          'musicbrainz_id': pabloHoneyMusicbrainzId,
          'title': 'Pablo Honey',
          'artist': 'Radiohead',
          'year': '1993',
          'playable': false,
        },
      ],
    },
  ],
};

Future<void> _openDiscover(WidgetTester tester) async {
  await tester.tap(inRail('Discover'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('with nothing played yet, says how suggestions come', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await _openDiscover(tester);

    expect(find.textContaining('Nothing to suggest yet'), findsOneWidget);
  });

  testWidgets('suggests albums in sections, and opens those in the library', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server);
    await _openDiscover(tester);

    expect(find.text('More from artists you play'), findsOneWidget);
    expect(find.text('Artists like Radiohead'), findsOneWidget);
    expect(find.text('Radiohead · 1993'), findsOneWidget);

    await tester.tap(find.text('Fixtures'));
    await tester.pumpAndSettle();

    // In the library, on the album's page.
    expect(find.text('Night Drive'), findsOneWidget);
    expect(find.byTooltip('Back to albums'), findsOneWidget);
  });

  testWidgets('an album not in the library can be added from there', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server);
    await _openDiscover(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(server.imports, [pabloHoneyMusicbrainzId]);
    expect(find.widgetWithText(TextButton, 'Open'), findsOneWidget);
  });

  testWidgets('without the server, shows what it last suggested', (
    tester,
  ) async {
    final online = FakeServer()..recommendations = _suggestions();
    final first = await pumpApp(tester, desktop, server: online);
    await _openDiscover(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await pumpApp(
      tester,
      desktop,
      server: FakeServer()..unreachable = true,
      prepare: (app) async =>
          app.offline.documents.addAll(first.offline.documents),
    );
    await _openDiscover(tester);

    expect(find.text('Artists like Radiohead'), findsOneWidget);
    // Adding needs the server.
    expect(find.widgetWithText(FilledButton, 'Add'), findsNothing);
  });

  testWidgets('is one of the places on a phone too', (tester) async {
    await pumpApp(tester, phone);

    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Discover'),
      ),
      findsOneWidget,
    );
  });
}
