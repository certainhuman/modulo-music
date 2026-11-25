// The keys that work anywhere: Space, Ctrl+F, Alt+←, and Ctrl+← and Ctrl+→;
// and that they leave text fields and buttons alone. (Ctrl+K, which
// searches the library, is in library_search_test.dart.)

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Future<void> _playParanoidAndroid(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

/// Plays Paranoid Android from favourites, with Night Drive after it.
Future<TestApp> _playFavourites(WidgetTester tester) async {
  final server = FakeServer()
    ..favourites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
  final app = await pumpApp(tester, desktop, server: server);
  await tester.tap(chip('Playlists'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favourite songs'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  return app;
}

/// Presses [key] with Ctrl, or [alt] with Alt.
Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool alt = false,
}) async {
  final modifier = alt
      ? LogicalKeyboardKey.altLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

/// Whether the cursor is in the text field [field].
bool _typingIn(WidgetTester tester, Finder field) {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused != null &&
      find
          .descendant(of: field, matching: find.byWidget(focused.widget))
          .evaluate()
          .isNotEmpty;
}

void main() {
  testWidgets('Space pauses and plays again', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);
    app.engine.calls.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(app.engine.calls, ['pause']);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(app.engine.calls, ['pause', 'play']);
  });

  testWidgets('Space does nothing with nothing to play', (tester) async {
    final app = await pumpApp(tester, desktop);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(app.engine.calls, isEmpty);
  });

  testWidgets('Ctrl+F goes to Search, ready to type', (tester) async {
    await pumpApp(tester, desktop);
    expect(currentSection(tester), Destination.library);

    await _press(tester, LogicalKeyboardKey.keyF);
    expect(currentSection(tester), Destination.search);
    final searchField = find.widgetWithText(
      TextField,
      'What do you want to listen to?',
    );
    expect(_typingIn(tester, searchField), isTrue);
  });

  testWidgets('Ctrl+F goes there from over the player too', (tester) async {
    await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FullPlayer), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.keyF);
    expect(find.byType(FullPlayer), findsNothing);
    expect(currentSection(tester), Destination.search);
  });

  testWidgets('keys typed in a text field stay there', (tester) async {
    final app = await _playFavourites(tester);
    await _press(tester, LogicalKeyboardKey.keyF);
    app.engine.calls.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowLeft, alt: true);
    await tester.pumpAndSettle();

    expect(app.engine.calls, isEmpty);
    expect(currentSection(tester), Destination.search);
  });

  testWidgets('Space presses the button that has the focus', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);
    app.engine.calls.clear();

    // The page's Back button, reached as the keyboard would.
    final back = find.byTooltip('Back');
    Focus.of(tester.element(find.byIcon(Icons.arrow_back).first))
        .requestFocus();
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(app.engine.calls, isNot(contains('pause')));
    expect(find.text('Airbag'), findsNothing); // gone back from the album
  });

  testWidgets('Ctrl+→ and Ctrl+← change the track', (tester) async {
    final app = await _playFavourites(tester);
    app.engine.calls.clear();

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(app.engine.calls, contains('next'));
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(app.engine.calls, contains('previous'));
  });

  testWidgets('Alt+← goes back a page, and closes the player', (tester) async {
    await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();

    await _press(tester, LogicalKeyboardKey.arrowLeft, alt: true);
    expect(find.byType(FullPlayer), findsNothing);
    expect(find.text('Airbag'), findsOneWidget); // still on the album

    await _press(tester, LogicalKeyboardKey.arrowLeft, alt: true);
    expect(find.text('Airbag'), findsNothing);
    expect(find.text('Fixtures'), findsOneWidget);
  });
}
