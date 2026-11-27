// What albums', artists' and playlists' pages show around their tracks: when
// an album came out, more by its artist, the heads of the columns, an
// artist's menu, and drag handles that wait to be pointed at.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

/// How visible [what] is, in the row showing [title].
double _opacityInRow(WidgetTester tester, String title, Finder what) => tester
    .widget<AnimatedOpacity>(
      find
          .ancestor(
            of: find.descendant(
              of: find.ancestor(
                of: find.text(title),
                matching: find.byType(TrackRow),
              ),
              matching: what,
            ),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    )
    .opacity;

void main() {
  group('an album', () {
    testWidgets('says when it came out, under its tracks', (tester) async {
      await pumpApp(tester, desktop);
      await _openOkComputer(tester);

      await scrollTo(tester, find.text('Released 21 May 1997'));
      expect(find.text('Released 21 May 1997'), findsOneWidget);
    });

    testWidgets('offers more by its artist, asked for only once in sight', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _openOkComputer(tester);
      expect(app.server.artistPages, isEmpty);

      await scrollTo(tester, find.text('Released 21 May 1997'));
      await tester.drag(pageList, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(app.server.artistPages, [radioheadMusicbrainzId]);
      await scrollTo(tester, find.text('More by Radiohead'));
      expect(find.text('More by Radiohead'), findsOneWidget);
      // Its other albums, not this one again.
      expect(find.text('In Rainbows'), findsOneWidget);
      expect(find.text('OK Computer'), findsOneWidget);

      await tester.tap(find.text('Show all'));
      await tester.pumpAndSettle();
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });

    testWidgets('heads its columns on a wide screen only', (tester) async {
      await pumpApp(tester, desktop);
      await _openOkComputer(tester);
      expect(find.text('Title'), findsOneWidget);

      resize(tester, phone);
      await tester.pumpAndSettle();
      expect(find.text('Title'), findsNothing);
    });
  });

  testWidgets("an album's play button pauses it while it plays, and plays "
      'on from there', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openOkComputer(tester);
    Finder header(String tooltip) => find.descendant(
      of: find.byType(CollectionHeader),
      matching: find.byTooltip(tooltip),
    );
    await tester.tap(header('Play OK Computer'));
    await tester.pumpAndSettle();
    final opened = app.engine.queue;

    // Playing it, the button pauses it.
    expect(header('Play OK Computer'), findsNothing);
    await tester.tap(header('Pause OK Computer'));
    await tester.pumpAndSettle();
    expect(app.engine.calls.last, 'pause');

    // Paused on it, the button plays on rather than starting it again.
    final calls = app.engine.calls.length;
    await tester.tap(header('Play OK Computer'));
    await tester.pumpAndSettle();
    expect(app.engine.calls.sublist(calls), ['play']);
    expect(app.engine.queue, same(opened));
    expect(header('Pause OK Computer'), findsOneWidget);

    // Another album's button plays that album.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixtures'));
    await tester.pumpAndSettle();
    expect(header('Play Fixtures'), findsOneWidget);
    expect(header('Pause OK Computer'), findsNothing);
  });

  testWidgets("a playlist's play button pauses it only while it plays from "
      'that playlist', (tester) async {
    final server = FakeServer()
      ..addPlaylist('Mix', [paranoidAndroidTrackId, nightDriveTrackId])
      ..addPlaylist('Other', [paranoidAndroidTrackId]);
    final app = await pumpApp(tester, desktop, server: server);
    Finder header(String tooltip) => find.descendant(
      of: find.byType(CollectionHeader),
      matching: find.byTooltip(tooltip),
    );
    Future<void> open(String name) async {
      await tester.tap(chip('Playlists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await open('Mix');
    await tester.tap(header('Play Mix'));
    await tester.pumpAndSettle();
    expect(header('Pause Mix'), findsOneWidget);
    await tester.tap(header('Pause Mix'));
    await tester.pumpAndSettle();
    expect(app.engine.calls.last, 'pause');
    final calls = app.engine.calls.length;
    await tester.tap(header('Play Mix'));
    await tester.pumpAndSettle();
    expect(app.engine.calls.sublist(calls), ['play']);

    // The same song, played from another playlist, is not this one playing.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await open('Other');
    expect(header('Play Other'), findsOneWidget);
    expect(header('Pause Other'), findsNothing);
  });

  testWidgets("an artist's menu queues their popular songs", (tester) async {
    final server = FakeServer()
      ..playCounts[paranoidAndroidTrackId] = 3
      ..playCounts[airbagTrackId] = 2;
    final app = await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);
    await tester.tap(find.byTooltip('Play OK Computer'));
    await tester.pumpAndSettle();
    final queued = app.engine.queue.length;
    await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Artist options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add their popular songs to the queue'));
    await tester.pumpAndSettle();

    // Those with audio: Airbag has none here.
    expect(app.engine.queue.length, queued + 1);
  });

  group('in a playlist one can change', () {
    testWidgets('the drag handles wait to be pointed at on a desktop', (
      tester,
    ) async {
      final server = FakeServer()
        ..addPlaylist('Mix', [airbagTrackId, karmaPoliceTrackId]);
      await pumpApp(tester, desktop, server: server);
      await tester.tap(chip('Playlists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      final handle = find.byTooltip('Drag to reorder');

      expect(_opacityInRow(tester, 'Airbag', handle), 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(
          find.ancestor(
            of: find.text('Airbag'),
            matching: find.byType(TrackRow),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_opacityInRow(tester, 'Airbag', handle), 1);
    });

    testWidgets('and always show on a phone', (tester) async {
      final server = FakeServer()
        ..addPlaylist('Mix', [airbagTrackId, karmaPoliceTrackId]);
      await pumpApp(tester, phone, server: server);
      await tester.tap(chip('Playlists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('Airbag'));

      expect(
        _opacityInRow(tester, 'Airbag', find.byTooltip('Drag to reorder')),
        1,
      );
    });
  });
}
