import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/features/listening/listening_page.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/collection_page.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/listening_data.dart';

/// The evening of a Sunday: the four weeks end on it, having begun on
/// Monday 19 July.
final _now = DateTime(2027, 8, 15, 21, 30);

/// A server with four weeks and six months listened in.
FakeServer _listened({bool estimated = false}) {
  final server = FakeServer()..streamingAvailable = true;
  addHeardAlbums(server);
  giveFourWeeks(server, _now, estimated: estimated);
  giveSixMonths(server, _now);
  return server;
}

Finder _onPage(Finder what) =>
    find.descendant(of: find.byType(ListeningPage), matching: what);

/// The bars of the page: each says when it was and how long was listened.
Finder get _bars => _onPage(
  find.byWidgetPredicate(
    (widget) => widget is Tooltip && (widget.message ?? '').contains(' · '),
  ),
);

/// The bar that names itself [words] when pointed at.
Finder _bar(String words) => _onPage(
  find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == words,
  ),
);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Listening stats'));
  await tester.pumpAndSettle();
}

/// What was asked of the server for the page, in order, without where the
/// server is.
List<String> _asked(FakeServer server) => [
  for (final asked in server.listeningAsked) '${asked.path}?${asked.query}',
];

/// What a row naming [title] is pressed by, if anything.
InkWell _pressed(WidgetTester tester, String title) => tester.widget<InkWell>(
  find.ancestor(of: _onPage(find.text(title)), matching: find.byType(InkWell)),
);

/// A place among the most played, beside what has it. It is set to the
/// right; how often something was played, which may be the same figure, is
/// not.
Finder _place(int place) => _onPage(
  find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        widget.data == '$place' &&
        widget.textAlign == TextAlign.end,
  ),
);

/// The names listed under the chips, in order.
List<String?> _ranked(WidgetTester tester, int count) => [
  for (var place = 1; place <= count; place++)
    tester
        .widget<Text>(
          find
              .descendant(
                of: find
                    .ancestor(of: _place(place), matching: find.byType(Row))
                    .first,
                matching: find.byType(Text),
              )
              .at(1),
        )
        .data,
];

void main() {
  testWidgets('is reached from the account menu, beside the upgrades', (
    tester,
  ) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();

    final listening = find.text('Listening stats');
    expect(listening, findsOneWidget);
    expect(
      tester.getTopLeft(listening).dy,
      greaterThan(tester.getTopLeft(find.text('Upgrades')).dy),
    );
    expect(
      tester.getTopLeft(listening).dy,
      lessThan(tester.getTopLeft(find.text('Shared links')).dy),
    );

    await tester.tap(listening);
    await tester.pumpAndSettle();
    expect(find.byType(ListeningPage), findsOneWidget);
    expect(_onPage(find.text('Listening stats')), findsOneWidget);

    // A page over the one it was opened from, as the upgrades are.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(ListeningPage), findsNothing);
    expect(find.text('OK Computer'), findsOneWidget);
  });

  testWidgets('is not offered by a server that does not say what was '
      'listened to', (tester) async {
    final server = _listened()..listeningAvailable = false;
    await pumpApp(tester, desktop, server: server, now: _now);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();

    expect(find.text('Upgrades'), findsOneWidget);
    expect(find.text('Listening stats'), findsNothing);
    expect(server.listeningAsked, isEmpty);
  });

  testWidgets('is not offered while the server cannot be reached', (
    tester,
  ) async {
    final server = _listened()..unreachable = true;
    await pumpApp(tester, desktop, server: server, now: _now);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Listening stats'), findsNothing);
  });

  testWidgets('shows four weeks: how much, a bar a day, today opened, and '
      'the most played beside them', (tester) async {
    final server = _listened();
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);

    expect(find.text('48 h · 412 songs · 58 artists'), findsOneWidget);
    expect(
      tester
          .widget<SegmentedButton<Object?>>(
            find.byWidgetPredicate((widget) => widget is SegmentedButton),
          )
          .selected
          .single
          .toString(),
      contains('fourWeeks'),
    );
    expect(_bars, findsNWidgets(28));
    // A letter under each day, and its date under each Monday.
    expect(_onPage(find.text('M')), findsNWidgets(4));
    expect(_onPage(find.text('W')), findsNWidgets(4));
    for (final monday in ['19 Jul', '26 Jul', '2 Aug', '9 Aug']) {
      expect(_onPage(find.text(monday)), findsOneWidget);
    }
    expect(
      tester.getTopLeft(find.text('26 Jul')).dx,
      moreOrLessEquals(
        tester.getTopLeft(_bar('Monday 26 July · 0 min')).dx,
        epsilon: 0.5,
      ),
    );

    // Today's is the one opened: as its bar says until its albums come,
    // and then with them.
    expect(find.text('Sunday 15 August'), findsOneWidget);
    expect(find.text('2 h 8 min · 32 songs'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Sunday 15 August, 2 h 8 min')),
      isSemantics(isButton: true, isSelected: true, hasTapAction: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Friday 13 August, 3 h 6 min')),
      isSemantics(isButton: true, isSelected: false, hasTapAction: true),
    );
    final offset = _now.timeZoneOffset.inMinutes;
    expect(_asked(server), [
      '/api/v1/me/listening?window=4w&utc_offset_min=$offset',
      '/api/v1/me/listening/days/2027-08-15?days=1&utc_offset_min=$offset',
    ]);

    // The songs first, eight of them, most played first, beside the days.
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Songs'))
          .selected,
      isTrue,
    );
    expect(_ranked(tester, 8), [
      'Alison',
      'When the Sun Hits',
      'Cherry-coloured Funk',
      'Roygbiv',
      'Teardrop',
      'Weird Fishes / Arpeggi',
      'Iceblink Luck',
      'Archangel',
    ]);
    expect(_place(9), findsNothing);
    expect(_onPage(find.text('Souvlaki Space Station')), findsNothing);
    expect(
      tester.getTopLeft(chip('Songs')).dx,
      greaterThan(tester.getTopRight(_bar('Sunday 15 August · 2 h 8 min')).dx),
    );
    expect(
      tester.getTopLeft(chip('Songs')).dy,
      lessThan(tester.getTopLeft(find.text('Sunday 15 August')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens the day whose bar is chosen, under the bars', (
    tester,
  ) async {
    final server = _listened();
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);

    await tester.tap(_bar('Friday 13 August · 3 h 6 min'));
    await tester.pumpAndSettle();

    expect(find.text('Sunday 15 August'), findsNothing);
    final day = find.text('Friday 13 August');
    expect(day, findsOneWidget);
    expect(find.text('3 h 6 min · 44 songs'), findsOneWidget);
    expect(
      tester.getTopLeft(day).dy,
      greaterThan(
        tester.getBottomLeft(_bar('Friday 13 August · 3 h 6 min')).dy,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Friday 13 August, 3 h 6 min')),
      isSemantics(isButton: true, isSelected: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Sunday 15 August, 2 h 8 min')),
      isSemantics(isButton: true, isSelected: false),
    );
    expect(
      _asked(server).last,
      '/api/v1/me/listening/days/2027-08-13?days=1'
      '&utc_offset_min=${_now.timeZoneOffset.inMinutes}',
    );

    // Its albums, each with how often it was played that day.
    final card = find.ancestor(
      of: day,
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.borderRadius != null,
      ),
    );
    List<String?> inCard() => tester
        .widgetList<Text>(
          find.descendant(of: card.first, matching: find.byType(Text)),
        )
        .map((text) => text.data)
        .toList();
    expect(inCard(), [
      'Friday 13 August',
      '3 h 6 min · 44 songs',
      'Souvlaki',
      'Slowdive',
      '24',
      'Heaven or Las Vegas',
      'Cocteau Twins',
      '11',
      'Music Has the Right to Children',
      'Boards of Canada',
      '6',
      'In Rainbows',
      'Radiohead',
      '3',
    ]);

    // A day nothing was played on says so.
    await tester.tap(_bar('Monday 26 July · 0 min'));
    await tester.pumpAndSettle();
    expect(find.text('Monday 26 July'), findsOneWidget);
    expect(find.text('Nothing played'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('names a bar when it is pointed at', (tester) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await _open(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(tester.getCenter(_bar('Friday 13 August · 3 h 6 min')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('Friday 13 August · 3 h 6 min'), findsOneWidget);

    await mouse.moveTo(tester.getCenter(find.text('Alison')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('lists the artists and the albums in the same place, by a '
      'chip', (tester) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await _open(tester);

    await tester.tap(chip('Artists'));
    await tester.pumpAndSettle();
    expect(_ranked(tester, 5), [
      'Slowdive',
      'Cocteau Twins',
      'Boards of Canada',
      'Radiohead',
      'Massive Attack',
    ]);
    expect(_onPage(find.text('131')), findsOneWidget);
    expect(_onPage(find.text('Alison')), findsNothing);

    await tester.tap(chip('Albums'));
    await tester.pumpAndSettle();
    expect(_ranked(tester, 6), [
      'Souvlaki',
      'Heaven or Las Vegas',
      'Music Has the Right to Children',
      'In Rainbows',
      'Untrue',
      'Mezzanine',
    ]);
    expect(_onPage(find.text('88')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('plays a song the catalog has, and only names one it has not', (
    tester,
  ) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await _open(tester);

    expect(_pressed(tester, 'Teardrop').onTap, isNull);
    expect(_pressed(tester, 'Roygbiv').onTap, isNotNull);

    await tester.tap(find.text('Roygbiv'));
    await tester.pumpAndSettle();
    final bar = find.byType(NowPlayingBar);
    expect(
      find.descendant(of: bar, matching: find.text('Roygbiv')),
      findsOneWidget,
    );
    // The rest of them after it, without the one that cannot be played.
    await tester.tap(find.byTooltip('Next'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: bar, matching: find.text('Weird Fishes / Arpeggi')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens an artist or an album the catalog has, and only names '
      'one it has not', (tester) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await _open(tester);

    await tester.tap(chip('Albums'));
    await tester.pumpAndSettle();
    expect(_pressed(tester, 'Mezzanine').onTap, isNull);
    await tester.tap(_onPage(find.text('Untrue')));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(find.text('Archangel'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(chip('Artists'));
    await tester.pumpAndSettle();
    expect(_pressed(tester, 'Massive Attack').onTap, isNull);
    await tester.tap(_onPage(find.text('Radiohead')));
    await tester.pumpAndSettle();
    expect(find.byType(ListeningPage), findsNothing);
    expect(
      find.descendant(
        of: find.byType(CollectionHeader),
        matching: find.text('Artist'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('shows six months as a bar a week, and opens the week chosen', (
    tester,
  ) async {
    final server = _listened();
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);
    await tester.tap(_bar('Friday 13 August · 3 h 6 min'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('6 months'));
    await tester.pumpAndSettle();
    expect(find.text('305 h · 1,840 songs · 236 artists'), findsOneWidget);
    expect(_bars, findsNWidgets(26));
    // No letters under weeks; the months they begin in instead.
    expect(_onPage(find.text('M')), findsNothing);
    expect(_onPage(find.text('Aug')), findsOneWidget);
    expect(_onPage(find.text('Mar')), findsOneWidget);
    // This week is the one opened.
    expect(find.text('9 to 15 August'), findsOneWidget);
    expect(find.text('13 h 5 min · 212 songs'), findsOneWidget);
    expect(_onPage(find.text('74')), findsOneWidget);
    final offset = _now.timeZoneOffset.inMinutes;
    expect(
      _asked(server),
      containsAllInOrder([
        '/api/v1/me/listening?window=6m&utc_offset_min=$offset',
        '/api/v1/me/listening/days/2027-08-09?days=7&utc_offset_min=$offset',
      ]),
    );

    await tester.tap(_bar('2 to 8 August · 13 h'));
    await tester.pumpAndSettle();
    expect(find.text('9 to 15 August'), findsNothing);
    expect(find.text('2 to 8 August'), findsOneWidget);
    expect(find.text('13 h · 208 songs'), findsOneWidget);
    expect(
      _asked(server).last,
      '/api/v1/me/listening/days/2027-08-02?days=7&utc_offset_min=$offset',
    );
    // A week across two months.
    expect(_bar('26 July to 1 August · 9 h'), findsOneWidget);

    // Back to the weeks, today is opened again, whatever was before.
    await tester.tap(find.text('4 weeks'));
    await tester.pumpAndSettle();
    expect(_bars, findsNWidgets(28));
    expect(find.text('Sunday 15 August'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says so where nothing was played', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);

    expect(find.text('Nothing played in the last 4 weeks.'), findsOneWidget);
    expect(_bars, findsNothing);
    expect(chip('Songs'), findsNothing);
    expect(find.text('Recently played'), findsNothing);
    // The other window can still be looked at.
    await tester.tap(find.text('6 months'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing played in the last 6 months.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says "about" of time the server marks as partly guessed', (
    tester,
  ) async {
    await pumpApp(
      tester,
      desktop,
      server: _listened(estimated: true),
      now: _now,
    );
    await _open(tester);

    expect(find.text('about 48 h · 412 songs · 58 artists'), findsOneWidget);
    await tester.tap(_bar('Friday 13 August · 3 h 6 min'));
    await tester.pumpAndSettle();
    expect(find.text('about 3 h 6 min · 44 songs'), findsOneWidget);
    // Six months of it were not guessed.
    await tester.tap(find.text('6 months'));
    await tester.pumpAndSettle();
    expect(find.text('305 h · 1,840 songs · 236 artists'), findsOneWidget);
  });

  testWidgets('lists what played last, with how long ago, and plays from '
      'it', (tester) async {
    final server = _listened();
    for (final (id, minutes) in [
      (weirdFishesTrackId, 0),
      ('$souvlakiAlbumId-song-2', 4),
      ('$boardsAlbumId-song-2', 64),
      ('$heavenAlbumId-song-1', 26 * 60),
      ('$untrueAlbumId-song-2', 6 * 24 * 60),
    ]) {
      final at = _now.subtract(Duration(minutes: minutes));
      addPlays(server, id, 1, first: at, last: at);
    }
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);
    await scrollTo(tester, find.text('Near Dark'));

    expect(find.text('Recently played'), findsOneWidget);
    String ago(String title) => tester
        .widget<Text>(
          find
              .descendant(
                of: find
                    .ancestor(
                      of: find.text(title).last,
                      matching: find.byType(Row),
                    )
                    .first,
                matching: find.byType(Text),
              )
              .last,
        )
        .data!;
    expect(ago('Weird Fishes / Arpeggi'), 'now');
    expect(ago('Machine Gun'), '4 min');
    expect(ago('Olson'), '1 h');
    expect(ago('Cherry-coloured Funk'), 'yesterday');
    expect(ago('Near Dark'), '9 Aug');
    // Two abreast on a wide window, read across.
    expect(
      tester.getTopLeft(find.text('Machine Gun')).dy,
      tester.getTopLeft(find.text('Weird Fishes / Arpeggi').last).dy,
    );
    expect(
      tester.getTopLeft(find.text('Machine Gun')).dx,
      greaterThan(
        tester.getTopLeft(find.text('Weird Fishes / Arpeggi').last).dx,
      ),
    );

    await tester.tap(find.text('Olson'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.text('Olson'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('leads to importing history, where the server can', (
    tester,
  ) async {
    await pumpApp(tester, desktop, server: _listened(), now: _now);
    await _open(tester);
    final way = find.text('Import listening history');
    await scrollTo(tester, way);

    await tester.tap(way);
    await tester.pumpAndSettle();
    expect(find.byType(ImportsPage), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(ListeningPage), findsOneWidget);
  });

  testWidgets('has no way to import history where the server cannot', (
    tester,
  ) async {
    final server = _listened()..importsAvailable = false;
    await pumpApp(tester, desktop, server: server, now: _now);
    await _open(tester);

    expect(find.text('48 h · 412 songs · 58 artists'), findsOneWidget);
    expect(
      find.text('Import listening history', skipOffstage: false),
      findsNothing,
    );
  });

  group('on a phone', () {
    testWidgets('has it all under one another: the days, the day opened, '
        'then five of the most played', (tester) async {
      await pumpApp(tester, phone, server: _listened(), now: _now);
      await _open(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('48 h · 412 songs · 58 artists'), findsOneWidget);
      expect(_bars, findsNWidgets(28));
      // The switch has the page's width, under its name.
      final title = _onPage(find.text('Listening stats'));
      final weeks = find.text('4 weeks');
      expect(
        tester.getTopLeft(weeks).dy,
        greaterThan(tester.getBottomLeft(title).dy),
      );

      await tester.tap(_bar('Friday 13 August · 3 h 6 min'));
      await tester.pumpAndSettle();
      final day = find.text('Friday 13 August');
      expect(day, findsOneWidget);
      expect(find.text('3 h 6 min · 44 songs'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await scrollTo(tester, chip('Songs'));
      expect(
        tester.getTopLeft(chip('Songs')).dy,
        greaterThan(tester.getTopLeft(find.text('In Rainbows')).dy),
      );
      await scrollTo(tester, find.text('Teardrop'));
      expect(_ranked(tester, 5), [
        'Alison',
        'When the Sun Hits',
        'Cherry-coloured Funk',
        'Roygbiv',
        'Teardrop',
      ]);
      expect(_place(6), findsNothing);
      expect(
        _onPage(find.text('Weird Fishes / Arpeggi', skipOffstage: false)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('lists what played last one under another, and leads to '
        'importing history', (tester) async {
      final server = _listened();
      for (final (id, minutes) in [
        (weirdFishesTrackId, 0),
        ('$souvlakiAlbumId-song-2', 4),
      ]) {
        final at = _now.subtract(Duration(minutes: minutes));
        addPlays(server, id, 1, first: at, last: at);
      }
      await pumpApp(tester, phone, server: server, now: _now);
      await _open(tester);
      final way = find.text('Import listening history');
      await scrollTo(tester, way);

      expect(find.text('Recently played'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Machine Gun')).dy,
        greaterThan(
          tester.getTopLeft(find.text('Weird Fishes / Arpeggi').last).dy,
        ),
      );
      expect(tester.takeException(), isNull);

      await tester.tap(way);
      await tester.pumpAndSettle();
      expect(find.byType(ImportsPage), findsOneWidget);
    });

    testWidgets('shows six months, and where nothing was played', (
      tester,
    ) async {
      final server = _listened()..listeningWindows.remove('4w');
      await pumpApp(tester, phone, server: server, now: _now);
      await _open(tester);

      expect(find.text('Nothing played in the last 4 weeks.'), findsOneWidget);
      await tester.tap(find.text('6 months'));
      await tester.pumpAndSettle();
      expect(_bars, findsNWidgets(26));
      expect(find.text('9 to 15 August'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
