import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/shelf.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/listening_data.dart';

/// The day the app takes it to be: the middle of one, wherever the tests
/// run, as days are the listener's own.
final _now = DateTime(2026, 12, 10, 12);

/// A server whose "In Rainbows" and "OK Computer" were played from 14
/// November to yesterday: Radiohead 652 times in all.
FakeServer _played() {
  final server = FakeServer()..streamingAvailable = true;
  addHeardAlbums(server);
  final first = DateTime(2026, 11, 14, 20);
  final last = DateTime(2026, 12, 9, 22);
  playInRainbows(server, first: first, last: last);
  playOkComputer(
    server,
    first: first.add(const Duration(days: 2)),
    last: last.subtract(const Duration(days: 2)),
  );
  server.playCounts.addAll({
    paranoidAndroidTrackId: 90,
    karmaPoliceTrackId: 80,
    reckonerTrackId: 70,
  });
  return server;
}

/// One never played at all.
FakeServer _unplayed() {
  final server = FakeServer()..streamingAvailable = true;
  addHeardAlbums(server);
  return server;
}

/// What was asked of the server about how often things were played.
List<String> _heardAsked(FakeServer server) => [
  for (final asked in server.requests)
    if (asked.pathSegments.lastOrNull == 'heard') asked.path,
];

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(TrackRow));

Finder _inRow(String title, Finder what) =>
    find.descendant(of: _row(title), matching: what);

/// [words] somewhere in what is written under [where], linked or not.
FinderBase<TextRangeContext> _says(Finder where, String words) =>
    find.textRange.ofSubstring(words, descendentOf: where);

Future<void> _openInRainbows(WidgetTester tester) async {
  await tester.tap(find.text('In Rainbows'));
  await tester.pumpAndSettle();
}

/// Opens the full player from the player bar, where what plays is told of
/// in a wide window.
Future<void> _openPlayer(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(NowPlayingBar).first,
      matching: find.byTooltip('Open the player'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openRadiohead(WidgetTester tester) async {
  await _openInRainbows(tester);
  await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
  await tester.pumpAndSettle();
}

/// Where the heading of the plays ends.
double _headingEnd(WidgetTester tester) =>
    tester.getTopRight(find.text('Plays')).dx;

/// Where the count [count] ends, as it would with the app's own type. The
/// tests' type is wider, and a row's length, [length], is then wider than
/// the room every row keeps for one, which moves what is before it.
double _countEnd(WidgetTester tester, String count, {required String length}) {
  final wider = tester.getSize(find.text(length).first).width - 40;
  return tester.getTopRight(find.text(count)).dx + (wider > 0 ? wider : 0);
}

/// Lets what was opened show, while an upgrade's mark moves and so never
/// lets everything settle.
Future<void> _whileMarksMove(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Moves a mouse over [finder], and lets what that reveals show.
Future<TestGesture> _pointAt(WidgetTester tester, Finder finder) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await mouse.moveTo(tester.getCenter(finder));
  await tester.pump(const Duration(milliseconds: 300));
  return mouse;
}

/// How a page's header is laid out: its height, where its title and its
/// buttons are, and where its line of plays stands and how high it is.
typedef _Layout = ({
  double height,
  Offset title,
  double lineTop,
  double lineHeight,
  Offset actions,
});

_Layout _header(WidgetTester tester, String title) {
  final header = find.byType(CollectionHeader);
  Finder inHeader(Finder what) =>
      find.descendant(of: header, matching: what).first;
  return (
    height: tester.getSize(header).height,
    title: tester.getTopLeft(inHeader(find.text(title))),
    lineTop: tester.getTopLeft(find.byType(HeaderHeardLine)).dy,
    lineHeight: tester.getSize(find.byType(HeaderHeardLine)).height,
    actions: tester.getTopLeft(inHeader(find.byType(Wrap))),
  );
}

/// Opens a page with how often things were played held back by [server],
/// then lets that come: the header of [title], as it was while it was on
/// its way, and as it is once it came.
Future<(_Layout, _Layout)> _whileHeardComes(
  WidgetTester tester,
  FakeServer server,
  String title,
  Future<void> Function() open,
) async {
  final held = server.holdHeard = Completer<void>();
  await open();
  expect(find.textContaining('plays'), findsNothing);
  final before = _header(tester, title);
  held.complete();
  await tester.pumpAndSettle();
  return (before, _header(tester, title));
}

/// How the row of [title] is laid out: how wide its title may be, and
/// where its [length] ends.
typedef _RowLayout = ({double titleRoom, Offset lengthEnd});

_RowLayout _rowLayout(WidgetTester tester, String title, String length) => (
  titleRoom: tester
      .renderObject<RenderParagraph>(_inRow(title, find.text(title)))
      .constraints
      .maxWidth,
  lengthEnd: tester.getTopRight(_inRow(title, find.text(length))),
);

/// The line under an artist's header that names whom the license of their
/// photo asks to be: where it stands and how high it is.
({double top, double height}) _creditLine(WidgetTester tester) {
  final line = find
      .descendant(
        of: find.byType(CollectionHeader),
        matching: find.byType(HeldLine),
      )
      .last;
  return (top: tester.getTopLeft(line).dy, height: tester.getSize(line).height);
}

void main() {
  group('an album', () {
    testWidgets('says how often it was played and when last, and each song '
        'how often in a column of its own', (tester) async {
      await pumpApp(tester, desktop, server: _played(), now: _now);
      await _openInRainbows(tester);

      expect(find.text('318 plays · last played yesterday'), findsOneWidget);
      expect(find.text('Plays'), findsOneWidget);
      expect(_inRow('Weird Fishes / Arpeggi', find.text('92')), findsOneWidget);
      expect(_inRow('15 Step', find.text('29')), findsOneWidget);
      // The counts end where their heading does.
      expect(_countEnd(tester, '92', length: '5:18'), _headingEnd(tester));
      // Still a row as any other when pointed at.
      await _pointAt(tester, find.text('Weird Fishes / Arpeggi'));
      expect(_inRow('Weird Fishes / Arpeggi', find.text('92')), findsOneWidget);
      expect(
        _inRow('Weird Fishes / Arpeggi', find.byTooltip('Add to favorites')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps its counts in line while a song downloads a better '
        'copy, how fast it comes standing where the format does', (
      tester,
    ) async {
      final server = _played()..upgradeDownloads(weirdFishesTrackId, 0.42);
      await pumpApp(tester, desktop, server: server, now: _now);
      await tester.tap(find.text('In Rainbows'));
      await _whileMarksMove(tester);

      final speed = _inRow('Weird Fishes / Arpeggi', find.text('1.2 MB/s'));
      expect(speed, findsOneWidget);
      expect(_countEnd(tester, '92', length: '5:18'), _headingEnd(tester));
      expect(_countEnd(tester, '29', length: '3:58'), _headingEnd(tester));
      expect(
        tester.getTopRight(speed).dx,
        tester.getTopRight(_inRow('15 Step', find.text('FLAC'))).dx,
      );
    });

    testWidgets('leaves a song never played without a count', (tester) async {
      await pumpApp(tester, desktop, server: _played(), now: _now);
      await _openInRainbows(tester);
      await scrollTo(tester, find.text('Videotape'));

      expect(_inRow('Jigsaw Falling into Place', find.text('28')), findsOne);
      // Its length, and nothing else in figures.
      expect(_inRow('Videotape', find.text('4:40')), findsOneWidget);
      expect(_inRow('Videotape', find.text('0')), findsNothing);
      final figures = tester
          .widgetList<Text>(_inRow('Videotape', find.byType(Text)))
          .map((text) => text.data)
          .toList();
      expect(figures, containsAll(['Videotape', '', '4:40']));
    });

    testWidgets('never played says nothing of it, and keeps its column of '
        'counts empty and unheaded', (tester) async {
      final server = _unplayed();
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openInRainbows(tester);

      expect(find.textContaining('plays'), findsNothing);
      expect(find.textContaining('last played'), findsNothing);
      expect(find.text('Weird Fishes / Arpeggi'), findsOneWidget);
      // The column's room, as for one played, so nothing moves if it is:
      // its heading unseen, and nothing in the rows.
      final heading = find.ancestor(
        of: find.text('Plays'),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(heading.first).opacity, 0);
      expect(tester.widget<TrackRow>(_row('Weird Fishes / Arpeggi')).plays, '');
      // Asked all the same: that is how it is known.
      expect(_heardAsked(server), [
        '/api/v1/catalog/albums/$inRainbowsAlbumId/heard',
      ]);
    });

    testWidgets('has the column only from 900 wide', (tester) async {
      // With the sidebar beside it, the page is narrower than that.
      await pumpApp(tester, const Size(940, 800), server: _played(), now: _now);
      await _openInRainbows(tester);

      expect(find.text('318 plays · last played yesterday'), findsOneWidget);
      expect(find.text('Plays'), findsNothing);
      expect(find.text('92'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a phone has its line, and rows as they were', (
      tester,
    ) async {
      await pumpApp(tester, phone, server: _played(), now: _now);
      await _openInRainbows(tester);

      expect(find.text('318 plays · last played yesterday'), findsOneWidget);
      expect(find.text('Plays'), findsNothing);
      expect(find.text('92'), findsNothing);
      expect(find.text('15 Step'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('played once, and today, says so', (tester) async {
      final server = _unplayed();
      addPlays(
        server,
        weirdFishesTrackId,
        1,
        first: _now.subtract(const Duration(hours: 2)),
        last: _now.subtract(const Duration(hours: 2)),
      );
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openInRainbows(tester);

      expect(find.text('1 play · last played today'), findsOneWidget);
      expect(_inRow('Weird Fishes / Arpeggi', find.text('1')), findsOneWidget);
    });

    testWidgets('is as it was with a server that does not say', (tester) async {
      final server = _played()..listeningAvailable = false;
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openInRainbows(tester);

      expect(find.text('Weird Fishes / Arpeggi'), findsOneWidget);
      expect(find.textContaining('plays'), findsNothing);
      // Nor any room for it.
      expect(find.byType(HeaderHeardLine), findsNothing);
      expect(find.text('Plays'), findsNothing);
      expect(find.text('92'), findsNothing);
      expect(
        tester.widget<TrackRow>(_row('Weird Fishes / Arpeggi')).plays,
        isNull,
      );
      expect(_heardAsked(server), isEmpty);

      // Nor of the song, where it plays.
      await tester.tap(find.text('Weird Fishes / Arpeggi'));
      await tester.pumpAndSettle();
      await _openPlayer(tester);
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(find.textContaining('first heard'), findsNothing);
      expect(_heardAsked(server), isEmpty);
    });
  });

  group('a song', () {
    testWidgets('says nothing of how often it was played in the full player '
        'on a desktop, only its names', (tester) async {
      await pumpApp(tester, desktop, server: _played(), now: _now);
      await _openInRainbows(tester);
      await tester.tap(find.text('Weird Fishes / Arpeggi'));
      await tester.pumpAndSettle();
      await _openPlayer(tester);

      final player = find.byType(FullPlayer);
      expect(
        find.descendant(
          of: player,
          matching: find.text('Weird Fishes / Arpeggi'),
        ),
        findsAny,
      );
      expect(_says(player, 'Radiohead'), findsAny);
      expect(
        find.descendant(of: player, matching: find.textContaining('plays ·')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: player,
          matching: find.textContaining('first heard'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('never played says nothing where it plays, which no longer '
        'asks', (tester) async {
      final server = _unplayed();
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openInRainbows(tester);
      await scrollTo(tester, find.text('Videotape'));
      await tester.tap(find.text('Videotape'));
      await tester.pumpAndSettle();
      await _openPlayer(tester);

      expect(
        find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text('Videotape'),
        ),
        findsAny,
      );
      expect(find.textContaining('first heard'), findsNothing);
      expect(find.textContaining('plays ·'), findsNothing);
      expect(
        _heardAsked(server),
        isNot(
          contains('/api/v1/catalog/tracks/$inRainbowsAlbumId-song-10/heard'),
        ),
      );
    });

    testWidgets('on a phone, has its cover and how often it was played over '
        'its menu', (tester) async {
      await pumpApp(tester, phone, server: _played(), now: _now);
      await _openInRainbows(tester);
      await tester.longPress(find.text('Weird Fishes / Arpeggi'));
      await tester.pumpAndSettle();

      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('92 plays · last played yesterday'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(ArtImage)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.text('Play next')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a phone, never played, has only its cover over its menu', (
      tester,
    ) async {
      await pumpApp(tester, phone, server: _unplayed(), now: _now);
      await _openInRainbows(tester);
      await tester.longPress(find.text('Weird Fishes / Arpeggi'));
      await tester.pumpAndSettle();

      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Weird Fishes / Arpeggi'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('plays'), findsNothing);
      expect(find.textContaining('last played'), findsNothing);
      expect(
        find.descendant(of: sheet, matching: find.byType(ArtImage)),
        findsOneWidget,
      );
    });

    testWidgets('on a phone, has its menu as it was with a server that does '
        'not say', (tester) async {
      final server = _played()..listeningAvailable = false;
      await pumpApp(tester, phone, server: server, now: _now);
      await _openInRainbows(tester);
      await tester.longPress(find.text('Weird Fishes / Arpeggi'));
      await tester.pumpAndSettle();

      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Weird Fishes / Arpeggi'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(ArtImage)),
        findsNothing,
      );
      expect(find.textContaining('last played'), findsNothing);
      expect(_heardAsked(server), isEmpty);
    });
  });

  group('the songs, most played first', () {
    Future<TestApp> songs(
      WidgetTester tester,
      Size size,
      FakeServer server, {
      String order = 'plays',
    }) => pumpApp(
      tester,
      size,
      server: server,
      now: _now,
      libraryView: LibraryView.songs,
      prepare: (app) => app.preferences.setString('library_song_order', order),
    );

    testWidgets('say how often each was played, in a column', (tester) async {
      await songs(tester, desktop, _played());

      expect(find.text('Plays'), findsOneWidget);
      expect(_inRow('Weird Fishes / Arpeggi', find.text('92')), findsOneWidget);
      expect(_inRow('Reckoner', find.text('41')), findsOneWidget);
      expect(_inRow('Let Down', find.text('38')), findsOneWidget);
      expect(_countEnd(tester, '92', length: '5:18'), _headingEnd(tester));
      // Most played first.
      expect(
        tester.getTopLeft(find.text('Weird Fishes / Arpeggi')).dy,
        lessThan(tester.getTopLeft(find.text('Reckoner')).dy),
      );
      await _pointAt(tester, find.text('Reckoner'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keep their counts in line while one downloads a better '
        'copy', (tester) async {
      final server = _played()..upgradeDownloads(weirdFishesTrackId, 0.42);
      await songs(tester, desktop, server);
      await _whileMarksMove(tester);

      expect(
        _inRow('Weird Fishes / Arpeggi', find.text('1.2 MB/s')),
        findsOneWidget,
      );
      expect(_countEnd(tester, '92', length: '5:18'), _headingEnd(tester));
      expect(_countEnd(tester, '38', length: '4:59'), _headingEnd(tester));
    });

    testWidgets('say it on their second line on a phone', (tester) async {
      await songs(tester, phone, _played());

      expect(find.text('Plays'), findsNothing);
      expect(
        _says(_row('Weird Fishes / Arpeggi'), 'Radiohead · 92 plays'),
        findsOneWidget,
      );
      expect(_says(_row('Reckoner'), 'Radiohead · 41 plays'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('say nothing of plays in another order', (tester) async {
      await songs(tester, desktop, _played(), order: 'title');

      expect(find.text('Album'), findsOneWidget);
      expect(find.text('Plays'), findsNothing);
      expect(find.text('92'), findsNothing);
      expect(find.textContaining('plays'), findsNothing);
    });

    testWidgets('say nothing of one never played', (tester) async {
      final server = _unplayed();
      addPlays(server, weirdFishesTrackId, 3, first: _now, last: _now);
      await songs(tester, phone, server);

      expect(
        _says(_row('Weird Fishes / Arpeggi'), 'Radiohead · 3 plays'),
        findsOneWidget,
      );
      expect(find.textContaining('0 plays'), findsNothing);
      expect(_says(_row('15 Step'), 'Radiohead · In Rainbows'), findsOneWidget);
    });

    testWidgets('are only ordered so by a server that does not say how '
        'often', (tester) async {
      await songs(tester, desktop, _played()..listeningAvailable = false);

      expect(find.text('Album'), findsOneWidget);
      expect(find.text('Plays'), findsNothing);
      expect(find.text('92'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Weird Fishes / Arpeggi')).dy,
        lessThan(tester.getTopLeft(find.text('Reckoner')).dy),
      );
    });
  });

  group('an artist', () {
    testWidgets('says how often they were played and since when, with the '
        "person's own most played beside what is popular", (tester) async {
      await pumpApp(tester, desktop, server: _played(), now: _now);
      await _openRadiohead(tester);

      expect(find.text('652 plays · since Nov 2026'), findsOneWidget);
      final popular = find.widgetWithText(SectionTitle, 'Popular here');
      final yours = find.widgetWithText(SectionTitle, 'Your most played');
      expect(popular, findsOneWidget);
      expect(yours, findsOneWidget);
      expect(tester.getTopLeft(popular).dy, tester.getTopLeft(yours).dy);
      expect(
        tester.getTopLeft(yours).dx,
        greaterThan(tester.getTopRight(popular).dx - 1),
      );
      expect(chip('Yours'), findsNothing);

      // Five of theirs, most played first, each with how often and the
      // album it is on.
      final mine = tester
          .widgetList<TrackRow>(
            find.byWidgetPredicate(
              (widget) => widget is TrackRow && widget.endIsCount,
            ),
          )
          .toList();
      expect(mine.map((row) => row.title), [
        'Weird Fishes / Arpeggi',
        'Reckoner',
        'Let Down',
        'Nude',
        'All I Need',
      ]);
      expect(mine.map((row) => row.duration), ['92', '41', '38', '33', '31']);
      final weird = find.byWidgetPredicate(
        (widget) =>
            widget is TrackRow &&
            widget.endIsCount &&
            widget.title == 'Weird Fishes / Arpeggi',
      );
      expect(_says(weird, 'In Rainbows'), findsOneWidget);
      // What is popular keeps its lengths, and names its albums too.
      expect(_inRow('Paranoid Android', find.text('6:24')), findsOneWidget);
      expect(_says(_row('Paranoid Android'), 'OK Computer'), findsOneWidget);

      await _pointAt(tester, weird);
      expect(tester.takeException(), isNull);
    });

    testWidgets('plays their most played from the one pressed', (tester) async {
      await pumpApp(tester, desktop, server: _played(), now: _now);
      await _openRadiohead(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is TrackRow &&
              widget.endIsCount &&
              widget.title == 'Reckoner',
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Reckoner'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Next'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.text('Let Down'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('on a phone, has the two lists in one place, by a chip', (
      tester,
    ) async {
      await pumpApp(tester, phone, server: _played(), now: _now);
      await _openRadiohead(tester);

      expect(find.text('652 plays · since Nov 2026'), findsOneWidget);
      expect(find.text('Your most played'), findsNothing);
      expect(find.widgetWithText(SectionTitle, 'Popular here'), findsNothing);
      await scrollTo(tester, chip('Yours'));
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Popular here'))
            .selected,
        isTrue,
      );
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(find.text('Let Down'), findsNothing);

      await tester.tap(chip('Yours'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Yours'))
            .selected,
        isTrue,
      );
      expect(find.text('Paranoid Android'), findsNothing);
      expect(_inRow('Weird Fishes / Arpeggi', find.text('92')), findsOneWidget);
      expect(
        _says(_row('Weird Fishes / Arpeggi'), 'In Rainbows'),
        findsOneWidget,
      );

      await tester.tap(chip('Popular here'));
      await tester.pumpAndSettle();
      expect(find.text('Paranoid Android'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('has no list of the most played until five of their songs '
        'have been', (tester) async {
      final server = _unplayed();
      server.playCounts[paranoidAndroidTrackId] = 9;
      for (final song in [1, 2, 3, 4]) {
        addPlays(
          server,
          '$inRainbowsAlbumId-song-$song',
          2,
          first: DateTime(2026, 3, 2, 9),
          last: DateTime(2026, 3, 2, 10),
        );
      }
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openRadiohead(tester);

      expect(find.text('8 plays · since Mar 2026'), findsOneWidget);
      expect(find.text('Popular here'), findsOneWidget);
      expect(find.text('Your most played'), findsNothing);
      expect(chip('Yours'), findsNothing);
    });

    testWidgets('never played says nothing of it', (tester) async {
      final server = _unplayed()..playCounts[paranoidAndroidTrackId] = 9;
      await pumpApp(tester, phone, server: server, now: _now);
      await _openRadiohead(tester);

      expect(find.text('Radiohead'), findsWidgets);
      expect(find.textContaining('plays'), findsNothing);
      expect(find.text('Yours'), findsNothing);
      await scrollTo(tester, find.text('Popular here'));
      expect(find.text('Popular here'), findsOneWidget);
    });

    testWidgets('is as it was with a server that does not say', (tester) async {
      final server = _played()..listeningAvailable = false;
      await pumpApp(tester, desktop, server: server, now: _now);
      await _openRadiohead(tester);

      expect(find.text('Popular here'), findsOneWidget);
      expect(find.text('Your most played'), findsNothing);
      expect(find.textContaining('plays'), findsNothing);
      expect(find.byType(HeaderHeardLine), findsNothing);
      expect(_heardAsked(server), isEmpty);
    });
  });

  // Where the server says how often things were played, the header's line
  // that says so has its room from the first frame, at the height its words
  // will have: nothing moves when they come. For what was never played the
  // room stays, empty, rather than close up then.
  for (final (where, size, scale) in [
    ('in a window', desktop, 1.0),
    ('on a phone 360 wide with text 1.3 times', const Size(360, 640), 1.3),
  ]) {
    group('a header $where', () {
      setUp(() {
        TestWidgetsFlutterBinding
                .instance
                .platformDispatcher
                .textScaleFactorTestValue =
            scale;
      });
      tearDown(
        TestWidgetsFlutterBinding
            .instance
            .platformDispatcher
            .clearTextScaleFactorTestValue,
      );

      testWidgets("of an album stays put when how often it was played "
          'comes', (tester) async {
        final server = _played();
        await pumpApp(tester, size, server: server, now: _now);
        final (before, after) = await _whileHeardComes(
          tester,
          server,
          'In Rainbows',
          () => _openInRainbows(tester),
        );

        expect(find.text('318 plays · last played yesterday'), findsOneWidget);
        expect(before.lineHeight, greaterThan(0));
        expect(after, before);
        expect(tester.takeException(), isNull);
      });

      testWidgets("of an album keeps its rows' shape when how often each "
          'was played comes', (tester) async {
        final server = _played();
        await pumpApp(tester, size, server: server, now: _now);
        final held = server.holdHeard = Completer<void>();
        await _openInRainbows(tester);
        final before = _rowLayout(tester, '15 Step', '3:58');
        expect(find.text('29'), findsNothing);
        held.complete();
        await tester.pumpAndSettle();

        expect(_rowLayout(tester, '15 Step', '3:58'), before);
        // Counted in a column of their own where there is room for one.
        expect(
          _inRow('15 Step', find.text('29')),
          size == desktop ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets("of an artist keeps the room of their photo's credit "
          'until it comes', (tester) async {
        const credit = 'Photo: Raph_PH, CC BY 4.0, via Wikimedia Commons';
        final server = _played()
          ..pictures['artist:$radioheadMusicbrainzId'] = coverPng
          ..pictureCredits['artist:$radioheadMusicbrainzId'] = credit;
        await pumpApp(tester, size, server: server, now: _now);
        await _openInRainbows(tester);
        final held = server.holdPictures = Completer<void>();
        await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
        await tester.pumpAndSettle();
        expect(find.text(credit), findsNothing);
        final before = (_header(tester, 'Radiohead'), _creditLine(tester));
        held.complete();
        await tester.pumpAndSettle();

        expect(find.text(credit), findsOneWidget);
        expect(before.$2.height, greaterThan(0));
        expect((_header(tester, 'Radiohead'), _creditLine(tester)), before);
        expect(tester.takeException(), isNull);
      });

      testWidgets("of an artist shows their photo's credit whole when it is "
          'cut short and pointed at', (tester) async {
        const credit =
            'Photo: Raph_PH from London, United Kingdom, CC BY 2.0, via '
            'Wikimedia Commons, the free media repository of everyone';
        final server = _played()
          ..pictures['artist:$radioheadMusicbrainzId'] = coverPng
          ..pictureCredits['artist:$radioheadMusicbrainzId'] = credit;
        await pumpApp(tester, size, server: server, now: _now);
        await _openRadiohead(tester);

        expect(find.text(credit), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is Tooltip && widget.message == credit,
          ),
          findsOneWidget,
        );
        await _pointAt(tester, find.text(credit));
        await tester.pump(const Duration(seconds: 1));
        // The line, and over it the whole of it.
        expect(find.text(credit), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      });

      testWidgets('of an album never played keeps the room it had', (
        tester,
      ) async {
        final server = _unplayed();
        await pumpApp(tester, size, server: server, now: _now);
        final (before, after) = await _whileHeardComes(
          tester,
          server,
          'In Rainbows',
          () => _openInRainbows(tester),
        );

        expect(find.textContaining('plays'), findsNothing);
        expect(after, before);
      });

      testWidgets('of an artist stays put when how often they were played '
          'comes', (tester) async {
        final server = _played();
        await pumpApp(tester, size, server: server, now: _now);
        final (before, after) = await _whileHeardComes(
          tester,
          server,
          'Radiohead',
          () => _openRadiohead(tester),
        );

        expect(find.text('652 plays · since Nov 2026'), findsOneWidget);
        expect(before.lineHeight, greaterThan(0));
        expect(after, before);
        expect(tester.takeException(), isNull);
      });
    });
  }
}
