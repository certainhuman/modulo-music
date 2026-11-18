// The full player: over its cover blurred on a desktop, where Esc closes
// it; in its cover's colour on a phone, where the cover is swiped to skip
// and the lyrics or what is up next take its place.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _inPlayer(Finder finder) =>
    find.descendant(of: find.byType(FullPlayer), matching: finder);

/// The button on a phone's player that shows [label] in the cover's place.
Finder _pill(String label) => _inPlayer(
  find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      )
      .first,
);

/// Plays Paranoid Android, then Night Drive, from favourites, and opens
/// the player.
Future<TestApp> _playFavourites(WidgetTester tester, Size size) async {
  final server = FakeServer()
    ..favourites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
  final app = await pumpApp(tester, size, server: server);
  await tester.tap(chip('Playlists'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favourite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  if (size == desktop) {
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
  } else {
    await tester.tap(find.byType(NowPlayingBar));
  }
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('on a desktop', () {
    testWidgets('it is over its cover, blurred, and says where it plays from', (
      tester,
    ) async {
      await _playFavourites(tester, desktop);

      expect(_inPlayer(find.byType(ImageFiltered)), findsOneWidget);
      expect(_inPlayer(find.text('PLAYING FROM ALBUM')), findsOneWidget);
      expect(_inPlayer(find.widgetWithText(Tab, 'Up next')), findsOneWidget);
      expect(_inPlayer(find.widgetWithText(Tab, 'Lyrics')), findsOneWidget);
    });

    testWidgets('Esc closes it', (tester) async {
      await _playFavourites(tester, desktop);
      expect(find.byType(FullPlayer), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
    });
  });

  group('on a phone', () {
    testWidgets('the cover is swiped to go on, and back', (tester) async {
      final app = await _playFavourites(tester, phone);
      final cover = find
          .ancestor(
            of: _inPlayer(find.byType(ArtImage)),
            matching: find.byType(GestureDetector),
          )
          .first;

      await tester.fling(cover, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('next'));

      await tester.fling(cover, const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(app.engine.calls, contains('previous'));
    });

    testWidgets('the lyrics take the cover\'s place, and the controls stay', (
      tester,
    ) async {
      await _playFavourites(tester, phone);
      expect(_inPlayer(find.byType(LyricsView)), findsNothing);

      await tester.tap(_pill('Lyrics'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(LyricsView)), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Pause')), findsOneWidget);
      expect(_inPlayer(find.byTooltip('Next')), findsOneWidget);

      // Up next instead, then the cover again.
      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsOneWidget);
      await tester.tap(_pill('Up next'));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byType(QueueView)), findsNothing);
      expect(_inPlayer(find.text('PLAYING FROM ALBUM')), findsOneWidget);
    });
  });
}
