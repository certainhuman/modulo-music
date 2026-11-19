// Refreshing an album: the server reads it again from wherever it came
// from, and the app shows what changed.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/shell/adaptive_shell.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
);

Future<void> _refreshFixtures(WidgetTester tester) async {
  await tester.tap(find.text('Fixtures'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Album options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Refresh'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an album is refreshed from its menu, and says what it gained', (
    tester,
  ) async {
    final server = FakeServer()..refreshAdded = 7;
    await pumpApp(tester, desktop, server: server);
    final versions = _container(tester).read(artVersionsProvider);
    expect(versions[const ArtSource.album(fixturesAlbumId)], isNull);

    await _refreshFixtures(tester);

    expect(server.refreshes, [fixturesAlbumId]);
    expect(find.text('Refreshed "Fixtures": 7 songs added.'), findsOneWidget);
    // Its cover is asked for again.
    expect(
      _container(tester)
          .read(artVersionsProvider)[const ArtSource.album(fixturesAlbumId)],
      1,
    );
  });

  testWidgets('what could not be read again is said', (tester) async {
    final server = FakeServer()
      ..refreshProblems = [
        {
          'source': 'link',
          'message': 'The page of its album could not be found.',
        },
      ];
    await pumpApp(tester, desktop, server: server);

    await _refreshFixtures(tester);

    expect(
      find.text(
        'Refreshed "Fixtures". Its page: The page of its album could not be '
        'found.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the library\'s album menu refreshes too', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server);

    await tester.tap(find.text('Fixtures'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();

    expect(server.refreshes, [fixturesAlbumId]);
    expect(find.text('Refreshed "Fixtures".'), findsOneWidget);
  });
}
