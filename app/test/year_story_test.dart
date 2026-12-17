import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/features/listening/listening_page.dart';
import 'package:modulo/features/year/year_arrival.dart';
import 'package:modulo/features/year/year_pieces.dart';
import 'package:modulo/features/year/year_story.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/collection_page.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/year_data.dart';

/// The morning of the first day after the made-up year, which runs from 1
/// December 2026 to 30 November 2027: the day it is ready. By a clock that
/// is on UTC, so that times of day read the same wherever the tests run.
final _readyDay = DateTime.utc(2027, 12, 1, 9);
final _midDecember = DateTime.utc(2027, 12, 10, 19);
final _newYearsDay = DateTime.utc(2028, 1, 1, 0, 30);
final _february = DateTime.utc(2028, 2, 1, 8);

/// A server with the made-up year to look back at.
FakeServer _withYear({bool seen = false}) {
  final server = FakeServer()..streamingAvailable = true;
  giveYear(server, seen: seen);
  return server;
}

Future<TestApp> _home(
  WidgetTester tester,
  FakeServer server, {
  Size size = desktop,
  DateTime? now,
  bool motion = false,
}) => pumpApp(
  tester,
  size,
  server: server,
  start: Destination.home,
  now: now ?? _readyDay,
  motion: motion,
);

Finder _inStory(Finder what) =>
    find.descendant(of: find.byType(YearStory), matching: what);

/// Words on the card on screen.
Finder _told(String words) => _inStory(find.text(words));

/// The ticks along the top of the story, one to a card.
Finder get _ticks => _inStory(
  find.byWidgetPredicate(
    (widget) => switch (widget.key) {
      ValueKey<String>(:final value) => value.startsWith('year-tick-'),
      _ => false,
    },
  ),
);

/// What is said of the new artist most played, part of it heavier.
Finder get _stuckLine => _inStory(
  find.textContaining(
    '318 plays since, enough to make your top five.',
    findRichText: true,
  ),
);

/// Lets a card that gave way by itself finish arriving.
Future<void> _arrive(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

/// Opens the story from Home's row.
Future<void> _openFromRow(WidgetTester tester) async {
  await tester.tap(find.byType(YearReady));
  await tester.pumpAndSettle();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// Goes on [cards] cards with the arrow key.
Future<void> _goOn(WidgetTester tester, [int cards = 1]) async {
  for (var card = 0; card < cards; card++) {
    await _key(tester, LogicalKeyboardKey.arrowRight);
  }
}

Future<void> _openListening(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Listening stats'));
  await tester.pumpAndSettle();
}

/// What was asked of the server about years, without where the server is.
List<String> _asked(FakeServer server) => [
  for (final (method, url) in server.yearsAsked)
    '$method ${url.path}?${url.query}',
];

/// What every card of the made-up year says, in order.
const _cards = [
  [
    'YOUR YEAR IN MUSIC',
    '2027',
    // The months it runs over, on a line of their own.
    'December 2026 to November 2027,\neverything you played.',
    'Start',
  ],
  [
    'YOU LISTENED FOR',
    '612',
    'hours',
    'Twenty-five and a half days of music.',
    '318 days',
    "of the year's 365",
    '64 in a row',
    '3 May to 5 July',
    'A day with music',
    'Your longest run',
  ],
  [
    'YOUR MOST PLAYED SONG',
    'Weird Fishes / Arpeggi',
    'Radiohead',
    '147 plays',
    'in the year',
    // In the year's first month, and so said without a year.
    '9 December',
    'first heard',
    'September',
    'most: 31 plays',
  ],
  [
    'YOUR TOP FIVE SONGS',
    'Weird Fishes / Arpeggi',
    'Radiohead · 147 plays',
    'Roygbiv',
    'Boards of Canada',
    '121',
    'Cherry-coloured Funk',
    'Archangel',
    'Alison',
    '98',
    '583 plays between them, 6% of your year.',
  ],
  [
    'YOUR TOP ARTIST',
    'Radiohead',
    '1,012 plays · 71 hours',
    'THEN',
    'Boards of Canada',
    '640',
    'Cocteau Twins',
    'Burial',
    'Slowdive',
    '318',
  ],
  [
    'YOUR TOP ALBUM',
    'In Rainbows',
    'Radiohead · 486 plays',
    'Start to finish 31 times.',
    'THEN',
    'Music Has the Right to Children',
    '2 · 402',
    'Souvlaki',
    '5 · 304',
  ],
  [
    'MONTH BY MONTH',
    'The album of each month',
    '38 h',
    '63 h',
    // The album known by name alone, on the tile that stands for it.
    'Discovery',
    'July was the fullest: 63 hours.',
  ],
  [
    'WHEN YOU LISTENED',
    '10 pm',
    'your busiest hour',
    'Sundays most of all.',
    '125 hours of the 612.',
    'Mon',
    'Sun',
  ],
  [
    'YOUR BIGGEST DAY',
    'Saturday 17 July',
    '9',
    '42',
    '148 songs, from 9:10 in the morning until 1:25 at night.',
    'Cherry-coloured Funk',
    'the first song, 9:10',
    'Olson',
    'the last, 1:25',
    'MOSTLY',
    'Heaven or Las Vegas',
    'Cocteau Twins · 69 plays',
  ],
  [
    'NEW TO YOU IN 2027',
    '87',
    'artists',
    '640',
    'songs',
    'THE ONE THAT STUCK',
    'Slowdive',
    'First heard 2 July',
    'ALSO NEW',
    'Talk Talk',
    'Joni Mitchell',
  ],
  [
    'HOW YOU LISTENED',
    'Mostly whole albums, mostly on your phone.',
    'Albums',
    '54%',
    'Favorite songs',
    '11%',
    'Phone',
    '58%',
    'Computer',
    'Web',
    '14 hours with other people',
    'in listen parties',
  ],
  [
    'TAKE IT WITH YOU',
    'Your 2027',
    'The 50 songs you played most, in the order they arrived. 3 h 28 min.',
    'Save as a playlist',
    'Play it',
    'Kept under Listening stats › Years',
  ],
];

void _expectCard(int card) {
  for (final words in _cards[card]) {
    expect(_told(words), findsWidgets, reason: 'card ${card + 1}: $words');
  }
}

void main() {
  group('on Home', () {
    testWidgets('on its 1 December the year just over is a row at the top, '
        'ready today, until it is opened', (tester) async {
      final server = _withYear();
      await _home(tester, server);

      final row = find.byType(YearReady);
      expect(
        find.descendant(of: row, matching: find.text('READY TODAY')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('Your 2027')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.text('A look back at your year'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Open Your 2027'), findsOneWidget);
      // Over the shortcuts, which do not have it too.
      expect(
        tester.getBottomLeft(row).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(ShortcutGrid)).dy),
      );
      expect(find.text('Your 2027'), findsOneWidget);
      // Asked for by this device's clock.
      expect(_asked(server), [
        'GET /api/v1/me/years?utc_offset_min=0',
        'GET /api/v1/me/years/2027?utc_offset_min=0',
      ]);
    });

    testWidgets('it says it is ready only on that day', (tester) async {
      await _home(tester, _withYear(), now: DateTime.utc(2027, 12, 2, 9));

      expect(find.byType(YearReady), findsOneWidget);
      expect(find.text('READY TODAY'), findsNothing);
      expect(find.text('Your 2027'), findsOneWidget);
    });

    testWidgets('the day before, on 30 November, it is not yet the year just '
        'over', (tester) async {
      final server = _withYear();
      await _home(tester, server, now: DateTime.utc(2027, 11, 30, 23, 30));

      expect(find.byType(YearReady), findsNothing);
      expect(find.text('Your 2027'), findsNothing);
      expect(find.byType(YearMark), findsNothing);
      // Nothing of it is asked for: the year just over is still 2026.
      expect(_asked(server), ['GET /api/v1/me/years?utc_offset_min=0']);
    });

    for (final (time, now) in [
      ('in January', _newYearsDay),
      ('in February', _february),
      ('the next November', DateTime.utc(2028, 11, 30, 20)),
    ]) {
      testWidgets('not opened, it is still there $time', (tester) async {
        await _home(tester, _withYear(), now: now, size: phone);

        expect(find.byType(YearReady), findsOneWidget);
        expect(find.text('Your 2027'), findsOneWidget);
        expect(find.text('READY TODAY'), findsNothing);
      });
    }

    testWidgets('a year later it has given way to the next', (tester) async {
      await _home(tester, _withYear(), now: DateTime.utc(2028, 12, 1, 9));

      // The year just over is 2028 now, and the server has none.
      expect(find.byType(YearReady), findsNothing);
      expect(find.text('Your 2027'), findsNothing);
    });

    for (final (name, size, now) in [
      ('a wide window', desktop, _midDecember),
      ('a phone', phone, _midDecember),
      ('a phone on its last night', phone, DateTime.utc(2027, 12, 31, 23, 30)),
    ]) {
      testWidgets('once opened it is the first shortcut, through December, '
          'in $name', (tester) async {
        await _home(tester, _withYear(seen: true), now: now, size: size);

        expect(find.byType(YearReady), findsNothing);
        final grid = find.byType(ShortcutGrid);
        expect(
          find.descendant(of: grid, matching: find.text('Your 2027')),
          findsOneWidget,
        );
        // The first of them: at the grid's corner, the year over its covers.
        final mark = find.descendant(of: grid, matching: find.byType(YearMark));
        expect(
          tester.getTopLeft(mark),
          tester.getTopLeft(grid) + const Offset(16, 8),
        );
        expect(
          find.descendant(of: mark, matching: find.text('2027')),
          findsOneWidget,
        );
      });
    }

    for (final (time, now) in [
      ('January', _newYearsDay),
      ('February', _february),
    ]) {
      testWidgets('opened, it is gone from Home from $time, and kept under '
          'Years', (tester) async {
        await _home(tester, _withYear(seen: true), now: now);

        // Neither the row nor the shortcut.
        expect(find.byType(YearReady), findsNothing);
        expect(find.text('Your 2027'), findsNothing);
        expect(find.byType(YearMark), findsNothing);

        await _openListening(tester);
        expect(
          find.descendant(
            of: find.byType(ListeningPage),
            matching: find.text('Your 2027'),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('only the year just over ever shows there', (tester) async {
      // A year brought in from elsewhere, long over.
      final server = FakeServer();
      giveThinYear(server, year: 2025);
      await _home(tester, server);

      expect(find.byType(YearReady), findsNothing);
      expect(find.text('Your 2025'), findsNothing);
    });

    testWidgets('the row opens the story, and the year is then seen', (
      tester,
    ) async {
      final server = _withYear();
      await _home(tester, server);
      await _openFromRow(tester);

      expect(find.byType(YearStory), findsOneWidget);
      _expectCard(0);
      expect(server.yearsSeen, {2027});
      expect(
        _asked(server),
        contains('PUT /api/v1/me/years/2027/seen?utc_offset_min=0'),
      );

      // Closed, Home has it among the shortcuts instead.
      await tester.tap(find.byTooltip('Close the look back'));
      await tester.pumpAndSettle();
      expect(find.byType(YearStory), findsNothing);
      expect(find.byType(YearReady), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ShortcutGrid),
          matching: find.text('Your 2027'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the row\'s button opens it too', (tester) async {
      await _home(tester, _withYear(), size: phone);
      await tester.tap(find.byTooltip('Open Your 2027'));
      await tester.pumpAndSettle();

      expect(find.byType(YearStory), findsOneWidget);
    });

    testWidgets('the shortcut opens the story', (tester) async {
      await _home(
        tester,
        _withYear(seen: true),
        now: _midDecember,
        size: phone,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(ShortcutGrid),
          matching: find.text('Your 2027'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(YearStory), findsOneWidget);
      _expectCard(0);
    });

    testWidgets('an older server leaves Home as it was', (tester) async {
      final server = _withYear()..yearsAvailable = false;
      await _home(tester, server);

      expect(find.byType(YearReady), findsNothing);
      expect(find.text('Your 2027'), findsNothing);
      expect(server.yearsAsked, isEmpty);

      await _openListening(tester);
      expect(find.text('Years'), findsNothing);
      expect(find.byType(YearMark), findsNothing);
      expect(server.yearsAsked, isEmpty);
    });
  });

  group('on the Listening stats page', () {
    testWidgets('every year has a tile under Years, newest first', (
      tester,
    ) async {
      final server = _withYear(seen: true);
      giveThinYear(server, seen: true);
      await _home(tester, server, now: _february);
      await _openListening(tester);

      final page = find.byType(ListeningPage);
      Finder onPage(String words) =>
          find.descendant(of: page, matching: find.text(words));
      expect(onPage('Years'), findsOneWidget);
      expect(onPage('Your 2027'), findsOneWidget);
      expect(onPage('612 hours · 50 songs'), findsOneWidget);
      expect(onPage('Your 2026'), findsOneWidget);
      // A guess says so; with no playlist to make, no songs are counted.
      expect(onPage('about 40 hours'), findsOneWidget);
      expect(
        tester.getTopLeft(onPage('Your 2027')).dx,
        lessThan(tester.getTopLeft(onPage('Your 2026')).dx),
      );
      // Each with the year over its covers.
      expect(
        find.descendant(of: page, matching: find.byType(YearMark)),
        findsNWidgets(2),
      );
    });

    testWidgets('there is no Years until there is a year', (tester) async {
      await _home(tester, FakeServer());
      await _openListening(tester);

      expect(find.text('Years'), findsNothing);
    });

    testWidgets('a year brought in since shows when the page is next opened', (
      tester,
    ) async {
      final server = FakeServer();
      await _home(tester, server, now: _february);
      await _openListening(tester);
      expect(find.text('Years'), findsNothing);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      giveThinYear(server);
      await _openListening(tester);

      expect(find.text('Your 2026'), findsOneWidget);
    });

    testWidgets('a tile opens its year', (tester) async {
      final server = _withYear(seen: true);
      giveThinYear(server);
      await _home(tester, server, now: _february, size: phone);
      await _openListening(tester);
      await tester.scrollUntilVisible(
        find.text('Your 2026'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Your 2026'));
      await tester.pumpAndSettle();

      expect(find.byType(YearStory), findsOneWidget);
      expect(_told('2026'), findsOneWidget);
      // Opened is seen, whichever year it is.
      expect(server.yearsSeen, {2027, 2026});
    });
  });

  group('the story', () {
    testWidgets('tells every card of the year on a phone', (tester) async {
      await _home(tester, _withYear(), size: phone);
      await _openFromRow(tester);

      expect(_ticks, findsNWidgets(12));
      expect(_told('Tap for the next, hold to stop'), findsOneWidget);
      for (var card = 0; card < _cards.length; card++) {
        _expectCard(card);
        if (card == 9) expect(_stuckLine, findsOneWidget);
        // The right two thirds go on.
        await tester.tapAt(const Offset(300, 200));
        await tester.pumpAndSettle();
      }
      // The last stays.
      _expectCard(11);
    });

    testWidgets('tells every card of the year in a wide window', (
      tester,
    ) async {
      await _home(tester, _withYear());
      await _openFromRow(tester);

      expect(_ticks, findsNWidgets(12));
      // No hint of fingers where there are keys.
      expect(_told('Tap for the next, hold to stop'), findsNothing);
      expect(
        _inStory(find.textContaining('← → or click to move')),
        findsOneWidget,
      );
      for (var card = 0; card < _cards.length; card++) {
        _expectCard(card);
        if (card == 9) expect(_stuckLine, findsOneWidget);
        await _goOn(tester);
      }
      _expectCard(11);
    });

    for (final (name, size) in [
      ('a phone', phone),
      ('a wide window', desktop),
    ]) {
      testWidgets('months are in the year\'s order, December first, in '
          '$name', (tester) async {
        await _home(tester, _withYear(), size: size);
        await _openFromRow(tester);
        // What is written, in the order it is laid out.
        List<String?> written(Finder within) => [
          for (final text in tester.widgetList<Text>(
            find.descendant(of: within, matching: find.byType(Text)),
          ))
            text.data,
        ];

        // The song played most: a bar a month, under its first letter.
        await _goOn(tester, 2);
        expect(_told('YOUR MOST PLAYED SONG'), findsOneWidget);
        final bars = _inStory(find.byType(YearBars));
        expect(written(bars), 'DJFMAMJJASON'.split(''));
        // September's is the tenth, and the one lit.
        final lit = [
          for (final bar in tester.widgetList<Container>(
            find.descendant(of: bars, matching: find.byType(Container)),
          ))
            (bar.decoration! as BoxDecoration).color == Colors.white,
        ];
        expect(lit, hasLength(12));
        expect(lit.indexOf(true), 9);
        expect(lit.lastIndexOf(true), 9);

        // The album of each month: December's first, November's last.
        await _goOn(tester, 4);
        expect(_told('MONTH BY MONTH'), findsOneWidget);
        const short = [
          'Dec', 'Jan', 'Feb', 'Mar', 'Apr', 'May', //
          'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
        ];
        const long = [
          'December', 'January', 'February', 'March', 'April', 'May', //
          'June', 'July', 'August', 'September', 'October', 'November',
        ];
        final names = size == phone ? short : long;
        expect(
          written(find.byType(YearStory)).where(names.contains).toList(),
          names,
        );
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.label ==
                    'December, Souvlaki, Slowdive, 56 hours',
          ),
          findsOneWidget,
        );
        final december = tester.getTopLeft(_told(names.first));
        final january = tester.getTopLeft(_told(names[1]));
        final november = tester.getTopLeft(_told(names.last));
        expect(january.dy, december.dy);
        expect(january.dx, greaterThan(december.dx));
        expect(november.dy, greaterThan(december.dy));
        expect(november.dx, greaterThan(december.dx));
        expect(_told('July was the fullest: 63 hours.'), findsOneWidget);

        // The new artist: from the month they were first heard to the
        // year's last, which is November.
        await _goOn(tester, 3);
        expect(_told('THE ONE THAT STUCK'), findsOneWidget);
        expect(written(_inStory(find.byType(YearBars))).where(short.contains), [
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
        ]);
      });
    }

    for (final size in const [
      Size(320, 568),
      Size(800, 360),
      Size(900, 1200),
      Size(2560, 1300),
    ]) {
      testWidgets('fits a window ${size.width.round()} by '
          '${size.height.round()}', (tester) async {
        await _home(tester, _withYear(), size: size);
        await _openFromRow(tester);
        for (var card = 0; card < _cards.length; card++) {
          _expectCard(card);
          await _goOn(tester);
        }
      });
    }

    testWidgets('a year with little to tell has only the cards it can fill', (
      tester,
    ) async {
      final server = FakeServer();
      giveThinYear(server, year: 2027);
      await _home(tester, server);
      await _openFromRow(tester);

      // The opening, how long, and whom: a tick each.
      expect(_ticks, findsNWidgets(3));
      expect(_told('2027'), findsOneWidget);

      await _goOn(tester);
      // A guess says "about".
      expect(_told('YOU LISTENED FOR ABOUT'), findsOneWidget);
      expect(_told('40'), findsOneWidget);
      expect(_told('A day and a half of music.'), findsOneWidget);
      expect(_told('21 days'), findsOneWidget);
      // No run of days, and nothing said of one.
      expect(_told('Your longest run'), findsNothing);

      await _goOn(tester);
      expect(_told('YOUR TOP ARTIST'), findsOneWidget);
      // On the tile that stands for their picture, and beside it.
      expect(_told('Portishead'), findsWidgets);
      expect(_told('118 plays · about 12 hours'), findsOneWidget);
      expect(_told('Daft Punk'), findsOneWidget);

      // And that is the last of it.
      expect(find.byTooltip('Next'), findsNothing);
      await _goOn(tester);
      expect(_told('YOUR TOP ARTIST'), findsOneWidget);
      for (final absent in [
        'YOUR MOST PLAYED SONG',
        'YOUR TOP FIVE SONGS',
        'YOUR TOP ALBUM',
        'MONTH BY MONTH',
        'WHEN YOU LISTENED',
        'YOUR BIGGEST DAY',
        'HOW YOU LISTENED',
        'TAKE IT WITH YOU',
      ]) {
        expect(_told(absent), findsNothing);
      }
    });

    testWidgets('a tap on the left third of a phone goes back', (tester) async {
      await _home(tester, _withYear(), size: phone);
      await _openFromRow(tester);

      // Nowhere to go back to from the first.
      await tester.tapAt(const Offset(60, 200));
      await tester.pumpAndSettle();
      _expectCard(0);

      await tester.tap(_told('Start'));
      await tester.pumpAndSettle();
      _expectCard(1);
      await tester.tapAt(const Offset(300, 200));
      await tester.pumpAndSettle();
      _expectCard(2);

      await tester.tapAt(const Offset(60, 200));
      await tester.pumpAndSettle();
      _expectCard(1);
      // Just inside the right two thirds.
      await tester.tapAt(const Offset(140, 200));
      await tester.pumpAndSettle();
      _expectCard(2);
    });

    testWidgets('left alone, each card gives way after eight seconds', (
      tester,
    ) async {
      await _home(tester, _withYear(), size: phone, motion: true);
      await tester.tap(find.byType(YearReady));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      _expectCard(0);
      await tester.pump(const Duration(seconds: 6));
      _expectCard(0);
      await tester.pump(const Duration(seconds: 2));
      await _arrive(tester);
      _expectCard(1);
      expect(_told('Start'), findsNothing);

      await tester.pump(const Duration(seconds: 7));
      _expectCard(1);
      expect(_told('YOUR MOST PLAYED SONG'), findsNothing);
      await tester.pump(const Duration(seconds: 1, milliseconds: 500));
      await _arrive(tester);
      _expectCard(2);
    });

    testWidgets('a finger held on it stops it, and lifting goes on', (
      tester,
    ) async {
      await _home(tester, _withYear(), size: phone, motion: true);
      await tester.tap(find.byType(YearReady));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));

      // Held on the right, where a tap would go on.
      final finger = await tester.startGesture(const Offset(300, 200));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 30));
      _expectCard(0);

      // Let go: the same card, with the rest of its time.
      await finger.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      _expectCard(0);
      await tester.pump(const Duration(seconds: 3));
      await _arrive(tester);
      _expectCard(1);
      expect(_told('Start'), findsNothing);
    });

    testWidgets('with as little as can be to move, no card gives way by '
        'itself', (tester) async {
      await _home(tester, _withYear(), size: phone);
      await _openFromRow(tester);

      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      _expectCard(0);

      // A finger held and lifted leaves it where it is, too.
      final finger = await tester.startGesture(const Offset(300, 200));
      await tester.pump(const Duration(seconds: 2));
      await finger.up();
      await tester.pumpAndSettle();
      _expectCard(0);
    });

    testWidgets('the arrow keys, clicks and the buttons at the sides move '
        'through it', (tester) async {
      await _home(tester, _withYear());
      await _openFromRow(tester);

      // Nothing before the first.
      expect(find.byTooltip('Previous'), findsNothing);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      _expectCard(0);

      await _key(tester, LogicalKeyboardKey.arrowRight);
      _expectCard(1);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      _expectCard(2);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      _expectCard(1);

      await tester.tap(find.byTooltip('Next'));
      await tester.pumpAndSettle();
      _expectCard(2);
      await tester.tap(find.byTooltip('Previous'));
      await tester.pumpAndSettle();
      _expectCard(1);

      // A click on the right goes on; one on the left third goes back.
      await tester.tapAt(const Offset(900, 760));
      await tester.pumpAndSettle();
      _expectCard(2);
      await tester.tapAt(const Offset(300, 760));
      await tester.pumpAndSettle();
      _expectCard(1);
    });

    testWidgets('Space stops it and sets it going again', (tester) async {
      final app = await _home(tester, _withYear(), motion: true);
      await tester.tap(find.byType(YearReady));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));
      final calls = [...app.engine.calls];

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_inStory(find.textContaining('Space goes on')), findsOneWidget);
      await tester.pump(const Duration(seconds: 30));
      _expectCard(0);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_inStory(find.textContaining('Space stops')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      _expectCard(0);
      await tester.pump(const Duration(seconds: 2));
      await _arrive(tester);
      _expectCard(1);
      // It is the story's key here, not the player's.
      expect(app.engine.calls, calls);
    });

    testWidgets('Esc leaves it, and so does going back', (tester) async {
      await _home(tester, _withYear());
      await _openFromRow(tester);
      await _goOn(tester, 3);
      await _key(tester, LogicalKeyboardKey.escape);
      expect(find.byType(YearStory), findsNothing);

      // Opened again, from the shortcut it has become, it starts over.
      await tester.tap(
        find.descendant(
          of: find.byType(ShortcutGrid),
          matching: find.text('Your 2027'),
        ),
      );
      await tester.pumpAndSettle();
      _expectCard(0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(YearStory), findsNothing);
    });

    testWidgets('it leaves what is playing alone', (tester) async {
      final server = _withYear();
      final app = await pumpApp(
        tester,
        desktop,
        server: server,
        now: _readyDay,
      );
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      final calls = [...app.engine.calls];
      final queue = [...app.engine.queue];

      await _openFromRow(tester);
      await _goOn(tester, 4);
      await _key(tester, LogicalKeyboardKey.space);
      await _key(tester, LogicalKeyboardKey.space);
      await _key(tester, LogicalKeyboardKey.escape);

      expect(app.engine.calls, calls);
      expect(app.engine.queue, queue);
    });

    testWidgets('Save as a playlist makes it, says so, and opens it', (
      tester,
    ) async {
      final server = _withYear();
      await _home(tester, server);
      await _openFromRow(tester);
      await _goOn(tester, 11);

      await tester.tap(_told('Save as a playlist'));
      await tester.pumpAndSettle();

      expect(
        _asked(server),
        contains('POST /api/v1/me/years/2027/playlist?utc_offset_min=0'),
      );
      expect(server.playlists.single.name, 'Your 2027');
      expect(server.playlists.single.trackIds, server.yearSongs[2027]);
      expect(_told('Saved'), findsOneWidget);
      expect(_told('Save as a playlist'), findsNothing);
      expect(_told('Play it'), findsOneWidget);

      await tester.tap(_told('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(YearStory), findsNothing);
      expect(
        find.descendant(
          of: find.byType(CollectionPage),
          matching: find.text('Your 2027'),
        ),
        findsWidgets,
      );
    });

    testWidgets('a year whose playlist was made says so at once', (
      tester,
    ) async {
      final server = _withYear();
      server.yearPlaylists[2027] = server.addPlaylist(
        'Your 2027',
        server.yearSongs[2027]!,
      );
      await _home(tester, server, size: phone);
      await _openFromRow(tester);
      await _goOn(tester, 11);

      expect(_told('Saved'), findsOneWidget);
      expect(_told('Open'), findsOneWidget);
      expect(_told('Save as a playlist'), findsNothing);
    });

    testWidgets('Play it makes the playlist if need be, and plays it', (
      tester,
    ) async {
      final server = _withYear();
      final app = await _home(tester, server, size: phone);
      await _openFromRow(tester);
      await _goOn(tester, 11);

      await tester.tap(_told('Play it'));
      await tester.pumpAndSettle();

      expect(server.playlists.single.name, 'Your 2027');
      expect(app.engine.queue, hasLength(5));
      // Made, so kept: the story stays, and says so.
      expect(find.byType(YearStory), findsOneWidget);
      expect(_told('Saved'), findsOneWidget);

      // Pressed again, it plays the same one.
      await tester.tap(_told('Play it'));
      await tester.pumpAndSettle();
      expect(server.playlists, hasLength(1));
    });

    testWidgets('keeps the semantics tree whole in a wide window', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _home(tester, _withYear());
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      Future<void> pointAt(Finder what) async {
        await mouse.moveTo(tester.getCenter(what));
        // Long enough for what is said of it to come up.
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      }

      await pointAt(find.byTooltip('Open Your 2027'));
      await _openFromRow(tester);
      // Which card of how many, and the way to the next.
      expect(
        tester.getSemantics(_ticks.first),
        isSemantics(label: 'Card', value: '1 of 12', increasedValue: '2 of 12'),
      );
      await pointAt(find.byTooltip('Close the look back'));
      await pointAt(find.byTooltip('Next'));
      await pointAt(_told('Start'));
      for (var card = 1; card < _cards.length; card++) {
        await _goOn(tester);
        await pointAt(find.byTooltip('Previous'));
        await pointAt(_inStory(find.text(_cards[card].first)));
      }
      expect(
        tester.getSemantics(_ticks.first),
        isSemantics(
          label: 'Card',
          value: '12 of 12',
          decreasedValue: '11 of 12',
        ),
      );
      await pointAt(_told('Play it'));
      await pointAt(_told('Save as a playlist'));
      await tester.tap(_told('Save as a playlist'));
      await tester.pumpAndSettle();
      await pointAt(_told('Open'));
      await pointAt(find.byTooltip('Close the look back'));
      await tester.tap(find.byTooltip('Close the look back'));
      await tester.pumpAndSettle();
      // Home again, the year now among the shortcuts.
      await pointAt(
        find
            .descendant(
              of: find.byType(ShortcutGrid),
              matching: find.text('Your 2027'),
            )
            .first,
      );
      semantics.dispose();
    });

    testWidgets('keeps the semantics tree whole on a phone', (tester) async {
      final semantics = tester.ensureSemantics();
      final server = _withYear(seen: true);
      giveThinYear(server);
      await _home(tester, server, size: phone, now: _midDecember);
      await tester.tap(
        find.descendant(
          of: find.byType(ShortcutGrid),
          matching: find.text('Your 2027'),
        ),
      );
      await tester.pumpAndSettle();
      for (var card = 0; card < _cards.length; card++) {
        _expectCard(card);
        await tester.tapAt(const Offset(300, 200));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Close the look back'));
      await tester.pumpAndSettle();

      // And the thin one, from its tile.
      await _openListening(tester);
      await tester.scrollUntilVisible(
        find.text('Your 2026'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Your 2026'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(_ticks.first),
        isSemantics(label: 'Card', value: '1 of 3', increasedValue: '2 of 3'),
      );
      await tester.tapAt(const Offset(300, 200));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(300, 200));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  });
}
