// What is playing has the menu a track has, for going on with it: from a
// right click or the "…" on the desktop's player bar and in the full
// player, and held on a phone's mini player and full player.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

/// A row of an open desktop menu, by its own label.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) ||
    SubmenuButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

Finder _inBar(Finder what) =>
    find.descendant(of: find.byType(NowPlayingBar), matching: what);

Finder _inPlayer(Finder what) =>
    find.descendant(of: find.byType(FullPlayer), matching: what);

/// What a phone's menu sheet shows, by its words.
Finder _inSheet(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

Future<void> _playParanoidAndroid(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

/// A mouse that comes to rest before it clicks, as a person's does. Each
/// press has a pointer of its own, as a real mouse's does, so what one
/// press left in a gesture arena cannot meet the next.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  static Future<_Mouse> plugIn(WidgetTester tester) async {
    final gesture = await tester.createGesture(
      pointer: 7,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  final WidgetTester _tester;
  final TestGesture _gesture;
  var _presses = 100;

  Future<void> moveTo(Offset at) async {
    await _gesture.moveTo(at);
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
  }

  Future<void> _press(Finder target, int buttons) async {
    final at = _tester.getCenter(target);
    await moveTo(at);
    final pointer = ++_presses;
    await _tester.sendEventToBinding(
      PointerDownEvent(
        pointer: pointer,
        device: 1,
        kind: PointerDeviceKind.mouse,
        buttons: buttons,
        position: at,
      ),
    );
    await _tester.sendEventToBinding(
      PointerUpEvent(
        pointer: pointer,
        device: 1,
        kind: PointerDeviceKind.mouse,
        position: at,
      ),
    );
    await _tester.pumpAndSettle();
  }

  Future<void> click(Finder target) => _press(target, kPrimaryMouseButton);

  Future<void> rightClick(Finder target) =>
      _press(target, kSecondaryMouseButton);
}

/// What a menu for what is playing offers, and does not.
void _expectPlayingMenu(WidgetTester tester) {
  for (final label in [
    'Start radio',
    'Add to playlist',
    'Go to artist',
    'Share link',
    'Find better audio',
  ]) {
    expect(_item(label), findsOneWidget, reason: label);
  }
  // It is in the queue already.
  expect(_item('Play next'), findsNothing);
  expect(_item('Add to queue'), findsNothing);
}

void main() {
  group('on a desktop', () {
    testWidgets("the player bar's title has what is playing's menu, and its "
        '… too', (tester) async {
      await pumpApp(tester, desktop);
      await _playParanoidAndroid(tester);
      final mouse = await _Mouse.plugIn(tester);

      // From its cover as from its names.
      await mouse.rightClick(_inBar(find.byTooltip('Open the player')));
      _expectPlayingMenu(tester);
      expect(find.byType(FullPlayer), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await mouse.rightClick(_inBar(find.text('Paranoid Android')));
      _expectPlayingMenu(tester);
      expect(_item('Go to album'), findsOneWidget);
      await mouse.click(_item('Go to artist'));
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);

      await mouse.click(_inBar(find.byTooltip('More')));
      _expectPlayingMenu(tester);
    });

    testWidgets('in the full player, the names and its … have the menu, and '
        'the player goes out of the way of a page it opens', (tester) async {
      await pumpApp(tester, desktop);
      await _playParanoidAndroid(tester);
      await tester.tap(_inBar(find.byTooltip('Open the player')));
      await tester.pumpAndSettle();
      final mouse = await _Mouse.plugIn(tester);

      await mouse.click(_inPlayer(find.byTooltip('More')));
      _expectPlayingMenu(tester);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await mouse.rightClick(_inPlayer(find.text('Paranoid Android')).first);
      _expectPlayingMenu(tester);
      await mouse.click(_item('Go to artist'));
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });

    testWidgets("the radio of what is playing starts and stops from its "
        'menu', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _playParanoidAndroid(tester);
      final mouse = await _Mouse.plugIn(tester);

      await mouse.rightClick(_inBar(find.text('Paranoid Android')));
      expect(_item('Stop radio'), findsNothing);
      await mouse.click(_item('Start radio'));
      expect(app.server.radioRequests.single['seed'], {
        'kind': 'track',
        'id': paranoidAndroidTrackId,
      });
      expect(_playback(tester).radio, isNotNull);
      // Still what was playing.
      expect(_playback(tester).current?.track.title, 'Paranoid Android');

      await mouse.rightClick(_inBar(find.text('Paranoid Android')));
      await mouse.click(_item('Stop radio'));
      expect(_playback(tester).radio, isNull);
    });
  });

  group('on a phone', () {
    testWidgets('the mini player, held, brings up what is playing\'s menu', (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _playParanoidAndroid(tester);

      await tester.longPress(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      // Saying what it is of.
      expect(_inSheet('Paranoid Android'), findsOneWidget);
      expect(_inSheet('Add to playlist'), findsOneWidget);
      expect(_inSheet('Play next'), findsNothing);
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets("the full player's names, held, bring it up too", (
      tester,
    ) async {
      await pumpApp(tester, phone);
      await _playParanoidAndroid(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);

      await tester.longPress(_inPlayer(find.text('Paranoid Android')).first);
      await tester.pumpAndSettle();
      expect(_inSheet('Start radio'), findsOneWidget);
      expect(_inSheet('Add to queue'), findsNothing);

      // Going to its artist leaves the player.
      await tester.tap(_inSheet('Go to artist'));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
    });
  });
}
