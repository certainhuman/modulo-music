// What shows while there is nothing to show yet, or nothing at all: gray
// placeholders shaped like what is coming, and empty pages that offer the
// way to fill them. And Settings in its cards, and the sign-in card.

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/features/settings/settings_page.dart';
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
    testWidgets('on a phone are in cards, one after another', (tester) async {
      await pumpApp(tester, phone);
      await openSettings(tester);

      expect(find.byKey(SettingsPage.sectionsKey), findsNothing);
      // Each further down than the one before.
      var above = double.negativeInfinity;
      for (final title in [
        'Playback',
        'Visualizer',
        'This device',
        'Account',
        'Server',
      ]) {
        await showSettingsSection(tester, title);
        final heading = find.byWidgetPredicate(
          (widget) => widget is SettingsGroup && widget.title == title,
        );
        final at =
            tester.getTopLeft(heading).dy +
            tester.state<ScrollableState>(pageList).position.pixels;
        expect(at, greaterThan(above));
        above = at;
      }
    });

    testWidgets('on a computer are listed, one shown beside, the one shown '
        'last again next time', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester);

      final list = find.byKey(SettingsPage.sectionsKey);
      final labels = tester
          .widgetList<Text>(
            find.descendant(of: list, matching: find.byType(Text)),
          )
          .map((text) => text.data);
      expect(labels, [
        'Settings',
        'Playback',
        'Visualizer',
        'This device',
        'Account',
        'Server',
        'Keyboard',
      ]);
      // Playback at first.
      expect(find.text('Even out volume'), findsOneWidget);
      expect(find.text('Sign out'), findsNothing);

      await showSettingsSection(tester, 'Account');
      expect(find.text('Sign out'), findsOneWidget);
      expect(find.text('Even out volume'), findsNothing);
      expect(app.preferences.getString('settings_section'), 'account');

      // Away and back: where it was.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await openSettings(tester);
      expect(find.text('Sign out'), findsOneWidget);
    });

    testWidgets('on a computer choose the volume beside its name', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await openSettings(tester);
      // On the row with its name and switch.
      expect(
        tester.getCenter(find.widgetWithText(ChoiceChip, 'Louder')).dy,
        moreOrLessEquals(
          tester.getCenter(find.widgetWithText(ListTile, 'Even out volume')).dy,
          epsilon: 2,
        ),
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
      await openSettings(tester, section: 'Keyboard');
      expect(find.text('Play or pause'), findsOneWidget);
      expect(find.text('Space'), findsOneWidget);
      // Only where the window can cover the whole screen.
      expect(find.text('F11'), findsNothing);
    });

    testWidgets('with the key for the whole screen where the window can '
        'cover it', (tester) async {
      await pumpApp(tester, desktop, window: windowThatCanCoverTheScreen);
      await openSettings(tester, section: 'Keyboard');
      await scrollTo(tester, find.text('The whole screen'));
      expect(find.text('F11'), findsOneWidget);
    });

    testWidgets('on Linux as well, where the system keeps the title bar', (
      tester,
    ) async {
      await pumpApp(tester, desktop, overrides: asOnLinux);
      await openSettings(tester, section: 'Keyboard');
      await scrollTo(tester, find.text('The whole screen'));
      expect(find.text('F11'), findsOneWidget);
    });

    testWidgets('leave them out on a phone', (tester) async {
      await pumpApp(tester, phone);
      await openSettings(tester);
      expect(find.text('Even out volume'), findsOneWidget);
      expect(find.text('Play or pause', skipOffstage: false), findsNothing);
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
