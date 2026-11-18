// Home: where the app opens, with rows of covers to start from.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, dynamic> _album({
  required String title,
  required String artist,
  String? catalogId,
  String? musicbrainzId,
  String? released,
}) => {
  'catalog_id': catalogId,
  'musicbrainz_id': musicbrainzId,
  'title': title,
  'artist': artist,
  'year': released?.substring(0, 4),
  'released': ?released,
  'playable': catalogId != null,
};

Map<String, dynamic> _suggestions() => {
  'sections': [
    {
      'kind': 'jump_back_in',
      'title': 'Jump back in',
      'albums': [
        _album(
          title: 'OK Computer',
          artist: 'Radiohead',
          catalogId: okComputerAlbumId,
        ),
      ],
    },
    {
      'kind': 'new_releases',
      'title': 'New from artists you follow',
      'albums': [
        _album(
          title: 'Pablo Honey',
          artist: 'Radiohead',
          musicbrainzId: pabloHoneyMusicbrainzId,
          released: '2026-11-10',
        ),
      ],
    },
    {
      'kind': 'artists_to_try',
      'title': 'Artists you might like',
      'albums': <Object>[],
      'artists': [
        {
          'musicbrainz_id': radioheadMusicbrainzId,
          'name': 'Radiohead',
          'catalog_id': null,
        },
      ],
    },
  ],
};

/// The titles of the rows on Home, top to bottom.
List<String> _rows(WidgetTester tester) => [
  for (final element
      in find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.header == true &&
                widget.child is Text,
          )
          .evaluate())
    ((element.widget as Semantics).child! as Text).data!,
];

/// Scrolls Home until [finder] is on screen.
Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: pageList);
  await tester.pumpAndSettle();
}

Finder _cover(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(CoverTile));

void main() {
  testWidgets('the app opens on Home', (tester) async {
    await pumpApp(tester, desktop, start: Destination.home);

    expect(currentSection(tester).index, Destination.home.index);
    expect(find.text('Recently added'), findsOneWidget);
  });

  testWidgets('shortcuts, then rows: new, added lately, and to try', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    // What was played lately is among the shortcuts at the top.
    expect(
      find.descendant(
        of: find.byType(ShortcutGrid),
        matching: find.text('OK Computer'),
      ),
      findsOneWidget,
    );
    // Then what is new, then what was added.
    expect(_rows(tester).take(2), [
      'New from artists you follow',
      'Recently added',
    ]);
    await _scrollTo(tester, find.text('Artists you might like'));
    expect(_rows(tester).last, 'Artists you might like');
    expect(find.text('Radiohead · 2026-11-10'), findsOneWidget);
    final radiohead = tester.widget<CoverTile>(
      find.byWidgetPredicate(
        (widget) => widget is CoverTile && widget.title == 'Radiohead',
      ),
    );
    expect(radiohead.circle, isTrue);
  });

  testWidgets('recently added is the library, most lately added first', (
    tester,
  ) async {
    await pumpApp(tester, desktop, start: Destination.home);

    final fixtures = tester.getTopLeft(_cover('Fixtures'));
    final okComputer = tester.getTopLeft(_cover('OK Computer'));
    expect(fixtures.dy, okComputer.dy);
    expect(fixtures.dx, lessThan(okComputer.dx));
  });

  testWidgets('an album opens in Home, as the library has it or as it is', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    await tester.tap(_cover('OK Computer').first);
    await tester.pumpAndSettle();
    expect(find.text('Paranoid Android'), findsOneWidget);
    expect(server.previews, isEmpty);
    expect(currentSection(tester).index, Destination.home.index);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await _scrollTo(tester, _cover('Pablo Honey'));
    await tester.tap(_cover('Pablo Honey'));
    await tester.pumpAndSettle();
    expect(server.previews, [pabloHoneyMusicbrainzId]);
    expect(find.text('Creep'), findsOneWidget);
  });

  testWidgets('an artist to try opens their page', (tester) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, desktop, server: server, start: Destination.home);
    await _scrollTo(tester, find.text('Artists you might like'));

    await tester.tap(find.text('Radiohead').last);
    await tester.pumpAndSettle();

    expect(server.artistPages, [radioheadMusicbrainzId]);
    expect(find.text('Group · GB · Since 1991'), findsOneWidget);
  });

  testWidgets('with nothing yet, says how it fills up', (tester) async {
    final server = FakeServer()..librariesOf['admin'] = [];
    await pumpApp(tester, desktop, server: server, start: Destination.home);

    expect(find.text('Nothing here yet'), findsOneWidget);
  });

  testWidgets('without the server, shows what it last suggested', (
    tester,
  ) async {
    final online = FakeServer()..recommendations = _suggestions();
    final first = await pumpApp(
      tester,
      desktop,
      server: online,
      start: Destination.home,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await pumpApp(
      tester,
      desktop,
      server: FakeServer()..unreachable = true,
      start: Destination.home,
      prepare: (app) async =>
          app.offline.documents.addAll(first.offline.documents),
    );

    expect(find.textContaining('Offline.'), findsOneWidget);
    expect(find.byType(ShortcutGrid), findsOneWidget);
    expect(find.text('New from artists you follow'), findsOneWidget);
    expect(find.text('Recently added'), findsOneWidget);
  });

  testWidgets('on a phone, it is first in the bottom bar, and fits', (
    tester,
  ) async {
    final server = FakeServer()..recommendations = _suggestions();
    await pumpApp(tester, phone, server: server, start: Destination.home);

    expect(tester.takeException(), isNull);
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 0);
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Home'),
      ),
      findsOneWidget,
    );
  });
}
