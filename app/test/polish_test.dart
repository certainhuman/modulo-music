// What shows while there is nothing to show yet, or nothing at all: gray
// placeholders shaped like what is coming, and empty pages that offer the
// way to fill them. And Settings in its cards, and the sign-in card.

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/skeleton.dart';
import 'package:modulo/widgets/wordmark.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/window_runner.dart';

/// The text field the cursor is in, if any.
TextField? _focusedField(WidgetTester tester) {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused?.findAncestorWidgetOfExactType<TextField>();
}

void main() {
  group('while it loads', () {
    testWidgets('an album shows gray rows, then its tracks', (tester) async {
      final server = FakeServer()..holdAlbums = Completer<void>();
      await pumpApp(tester, desktop, server: server);

      await tester.tap(find.text('OK Computer'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(Skeleton), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('Loading'), findsWidgets);

      server.holdAlbums!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(Skeleton), findsNothing);
      expect(find.text('Paranoid Android'), findsOneWidget);
    });
  });

  group('with nothing to show', () {
    testWidgets('an empty Home offers to find music', (tester) async {
      final server = FakeServer()..librariesOf['admin'] = [];
      await pumpApp(tester, desktop, server: server, start: Destination.home);
      expect(find.text('Nothing here yet'), findsOneWidget);

      await tester.tap(find.text('Find music'));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.search);
      expect(
        _focusedField(tester)?.decoration?.hintText,
        'What do you want to listen to?',
      );
    });

    testWidgets('an empty library offers it too', (tester) async {
      final server = FakeServer()..librariesOf['admin'] = [];
      await pumpApp(tester, phone, server: server);
      expect(find.text('Your library is empty'), findsOneWidget);

      await tester.tap(find.text('Find music'));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.search);
    });

    testWidgets('a filter that matches nothing can be cleared from there', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await filterLibrary(tester, 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('Nothing matches "zzz"'), findsOneWidget);

      await tester.tap(find.text('Clear the filter'));
      await tester.pumpAndSettle();
      expect(find.text('OK Computer'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller?.text,
        isEmpty,
      );
    });

    testWidgets('Search offline says so, and leads to the library', (
      tester,
    ) async {
      final server = FakeServer();
      await pumpApp(tester, phone, server: server, start: Destination.search);
      server.unreachable = true;
      await tester.enterText(find.byType(TextField), 'radiohead');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      // The search fails, the app finds the server gone, and says so.
      expect(find.text('Search needs the server'), findsOneWidget);
      expect(find.text('Search'), findsWidgets);

      await tester.tap(find.text('Open your library'));
      await tester.pumpAndSettle();
      expect(currentSection(tester), Destination.library);
    });
  });

  group('Settings', () {
    testWidgets('are in cards, and volume is chosen with chips', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await openSettings(tester);

      final groups = [
        for (final group in tester.widgetList<SettingsGroup>(
          find.byType(SettingsGroup),
        ))
          group.title,
      ];
      expect(
        groups,
        containsAllInOrder(['Account', 'Server', 'Playback', 'On this device']),
      );

      // Above the player bar, which covers the end of the page.
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Louder'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Louder'));
      await tester.pumpAndSettle();
      final louder = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, 'Louder'),
      );
      expect(louder.selected, isTrue);
      // Dark on the light chip, so it can be read.
      Color? labelColor(String label) => tester
          .renderObject<RenderParagraph>(find.text(label))
          .text
          .style
          ?.color;
      expect(labelColor('Louder'), Palette.panel);
      expect(labelColor('Quieter'), Palette.text);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Standard'))
            .selected,
        isFalse,
      );
    });

    testWidgets('list the keyboard shortcuts on a computer only', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await openSettings(tester);
      await scrollTo(tester, find.text('Keyboard shortcuts'));
      expect(find.text('Play or pause'), findsOneWidget);
      expect(find.text('Space'), findsOneWidget);
      // Only where the window can cover the whole screen.
      expect(find.text('F11'), findsNothing);
    });

    testWidgets('with the key for the whole screen where the window can '
        'cover it', (tester) async {
      await pumpApp(tester, desktop, window: windowThatCanCoverTheScreen);
      await openSettings(tester);
      await scrollTo(tester, find.text('In the player: the whole screen'));
      expect(find.text('F11'), findsOneWidget);
    });

    testWidgets('on Linux as well, where the system keeps the title bar', (
      tester,
    ) async {
      await pumpApp(tester, desktop, overrides: asOnLinux);
      await openSettings(tester);
      await scrollTo(tester, find.text('In the player: the whole screen'));
      expect(find.text('F11'), findsOneWidget);
    });

    testWidgets('leave them out on a phone', (tester) async {
      await pumpApp(tester, phone);
      await openSettings(tester);
      expect(find.text('Even out volume'), findsOneWidget);
      expect(find.text('Keyboard shortcuts'), findsNothing);
    });
  });

  testWidgets('signing in is a card with the name on it', (tester) async {
    await pumpApp(tester, desktop, token: null);
    expect(find.byType(Wordmark), findsOneWidget);
    expect(find.bySemanticsLabel('Modulo'), findsOneWidget);
    expect(find.text('Your music, from your own server.'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });
}
