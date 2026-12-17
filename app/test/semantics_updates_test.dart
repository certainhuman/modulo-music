// What the app tells assistive technology has to hold together on Windows,
// macOS and Linux, where the engine refuses a semantics update that does not
// fit the tree it has, and then every update after it.
//
// Every test in this folder checks for that as it goes (see
// flutter_test_config.dart). These are the tests of the check itself, of the
// Flutter bug that made it necessary, and of the places the app ran into it.

import 'dart:ui' show SemanticsAction;

import 'package:flutter/gestures.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/semantics_contract.dart';

SentNode _node(int id, [List<int> children = const []]) =>
    SentNode(id: id, children: children, description: '');

void main() {
  final binding = SemanticsContractBinding.ensureInitialized();

  group('the model of the engine\'s tree', () {
    late AccessibilityTreeModel tree;

    setUp(() => tree = AccessibilityTreeModel());

    test('accepts a tree sent whole, and changes to it', () {
      tree.apply([
        _node(0, [1, 2]),
        _node(1),
        _node(2, [3]),
        _node(3),
      ]);
      // A new node under an old one, sent child first.
      tree.apply([
        _node(4),
        _node(1, [4]),
      ]);
      // A node on its own, when nothing about its place has changed.
      tree.apply([_node(3)]);

      expect(tree.violations, isEmpty);
    });

    test('refuses a child that is listed but never sent', () {
      tree.apply([
        _node(0, [1]),
      ]);

      expect(tree.violations.single, contains('left pending by the update: 1'));
    });

    test('refuses a node that no parent lists', () {
      tree.apply([_node(0)]);
      tree.apply([_node(7)]);

      expect(
        tree.violations.single,
        contains('node 7 will not be in the tree'),
      );
    });

    test('forgets what was below a node its parent stopped listing', () {
      tree.apply([
        _node(0, [1]),
        _node(1, [2]),
        _node(2),
      ]);
      tree.apply([_node(0)]);
      expect(tree.violations, isEmpty);

      // Node 1 comes back, but what was below it is not sent again.
      tree.apply([
        _node(0, [1]),
        _node(1, [2]),
      ]);

      expect(tree.violations.single, contains('left pending by the update: 2'));
    });

    test('accepts a node moved to another parent if it is sent again', () {
      tree.apply([
        _node(0, [1, 2]),
        _node(1, [3]),
        _node(2),
        _node(3),
      ]);
      tree.apply([
        _node(1),
        _node(2, [3]),
        _node(3),
      ]);

      expect(tree.violations, isEmpty);
    });

    test('refuses a node moved to another parent without being sent', () {
      tree.apply([
        _node(0, [1, 2]),
        _node(1, [3]),
        _node(2),
        _node(3),
      ]);
      tree.apply([
        _node(1),
        _node(2, [3]),
      ]);

      expect(tree.violations.single, contains('left pending by the update: 3'));
    });
  });

  testWidgets('the check sees what the framework sends', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('Hello'))),
    );

    expect(binding.tree.descriptions, contains('Hello'));
    expect(binding.tree.violations, isEmpty);
  });

  // Before Flutter 3.50.3 both of these made the framework send an update
  // the desktop engines refused (flutter/flutter#182444 and #193588), and
  // the app gave each slider an overlay of its own.
  group('a slider keeps the tree whole', () {
    testWidgets('when it is switched on beside other content', (tester) async {
      Widget app({required bool enabled}) => MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              const Text('0:00'),
              Expanded(
                child: Slider(value: 0, onChanged: enabled ? (_) {} : null),
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(app(enabled: false));
      expect(binding.tree.violations, isEmpty);

      await tester.pumpWidget(app(enabled: true));

      expect(binding.tree.violations, isEmpty);
    });

    testWidgets('when the sheet it is in opens', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (context) => Slider(value: 0, onChanged: (_) {}),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      // Frame by frame: it went wrong while the sheet was on its way.
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();

      expect(find.byType(Slider), findsOneWidget);
      expect(binding.tree.violations, isEmpty);
    });
  });

  group('the seek bar keeps the tree whole', () {
    Future<void> play(WidgetTester tester) async {
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
    }

    testWidgets('when the first track starts', (tester) async {
      final app = await pumpApp(tester, desktop);
      // The bar is there from the start, with its slider switched off.
      expect(
        tester
            .widget<Slider>(
              find.descendant(
                of: find.byType(SeekBar),
                matching: find.byType(Slider),
              ),
            )
            .onChanged,
        isNull,
      );

      await play(tester);
      expect(
        tester
            .widget<Slider>(
              find.descendant(
                of: find.byType(SeekBar),
                matching: find.byType(Slider),
              ),
            )
            .onChanged,
        isNotNull,
      );
      app.engine.reportDuration(const Duration(minutes: 3));
      for (var second = 1; second <= 3; second++) {
        app.engine.reportPosition(Duration(seconds: second));
        await tester.pumpAndSettle();
      }
      expect(find.text('0:03'), findsOneWidget);

      expect(binding.tree.violations, isEmpty);
      expect(binding.tree.descriptions, contains('Paranoid Android'));
    });

    testWidgets('when the full player opens on a phone', (tester) async {
      await pumpApp(tester, phone);
      await play(tester);

      // The title is in the track list and in the mini player below it.
      await tester.tap(find.text('Paranoid Android').last);
      // Frame by frame: it went wrong while the player was on its way.
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SeekBar),
          matching: find.byType(Slider),
        ),
        findsOneWidget,
      );

      // And away again.
      await tester.tap(find.byTooltip('Close the player'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SeekBar),
          matching: find.byType(Slider),
        ),
        findsNothing,
      );

      expect(binding.tree.violations, isEmpty);
    });

    testWidgets('when the full player grows out of the mini player, under a '
        'finger and by itself, and goes back into it', (tester) async {
      await pumpApp(tester, phone, motion: true);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      // With music playing and things moving, nothing settles.
      Future<void> frames(int count) async {
        for (var frame = 0; frame < count; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await frames(60);
      final slider = find.descendant(
        of: find.byType(SeekBar),
        matching: find.byType(Slider),
      );

      // Tapped open: every frame of its way up, with all it has moving
      // into place and fading in.
      await tester.tap(find.byType(NowPlayingBar));
      await frames(60);
      expect(slider, findsOneWidget);

      // Dragged part of the way down and back, let go, and closed.
      final finger = await tester.startGesture(
        tester.getCenter(find.text('PLAYING FROM ALBUM')),
      );
      for (var step = 0; step < 12; step++) {
        await finger.moveBy(const Offset(0, 30));
        await frames(1);
      }
      for (var step = 0; step < 6; step++) {
        await finger.moveBy(const Offset(0, -30));
        await frames(1);
      }
      await finger.up();
      await frames(60);
      expect(slider, findsOneWidget);
      await tester.tap(find.byTooltip('Close the player'));
      await frames(60);
      expect(slider, findsNothing);

      // Dragged up out of the mini player, let go low, caught, and let go
      // high.
      final again = await tester.startGesture(
        tester.getCenter(find.byType(NowPlayingBar)),
      );
      for (var step = 0; step < 8; step++) {
        await again.moveBy(const Offset(0, -30));
        await frames(1);
      }
      await again.up();
      await frames(4);
      final caught = await tester.startGesture(const Offset(200, 600));
      for (var step = 0; step < 16; step++) {
        await caught.moveBy(const Offset(0, -30));
        await frames(1);
      }
      await caught.up();
      await frames(60);
      expect(slider, findsOneWidget);

      expect(binding.tree.violations, isEmpty);
    });

    testWidgets('when the window changes between the two layouts', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await play(tester);

      resize(tester, phone);
      await tester.pumpAndSettle();
      resize(tester, desktop);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(SeekBar),
          matching: find.byType(Slider),
        ),
        findsOneWidget,
      );
      expect(binding.tree.violations, isEmpty);
    });

    testWidgets('and still tells assistive technology where the track is', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await play(tester);
      app.engine.reportDuration(const Duration(minutes: 3));
      app.engine.reportPosition(const Duration(seconds: 75));
      await tester.pumpAndSettle();

      // The seek bar's, not the volume's, which is told in percent.
      final slider = find.semantics
          .byPredicate(
            (node) =>
                node.flagsCollection.isSlider &&
                !node.getSemanticsData().value.endsWith('%'),
          )
          .evaluate()
          .single;
      expect(slider.value, '1:15');
      expect(slider.increasedValue, isNot('1:15'));
      expect(
        slider.getSemanticsData().hasAction(SemanticsAction.increase),
        isTrue,
      );
    });
  });

  // Each of these once made the framework send an update the desktop
  // engines refused, after which they refused every update: the terminal
  // filled with "Failed to update ui::AXTree".
  group('pointing at things keeps the tree whole', () {
    Future<TestGesture> mouse(WidgetTester tester) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 400));
      addTearDown(mouse.removePointer);
      return mouse;
    }

    /// Points at each of [found] long enough for its tooltip to show.
    Future<void> pointAt(
      WidgetTester tester,
      TestGesture mouse,
      Finder found,
    ) async {
      for (final element in found.evaluate().toList()) {
        final box = element.renderObject;
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        await mouse.moveTo(box.localToGlobal(box.size.center(Offset.zero)));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(seconds: 1));
      }
    }

    testWidgets("the window's buttons, their tooltips under them", (
      tester,
    ) async {
      await pumpApp(tester, desktop, window: const WindowState());
      final pointer = await mouse(tester);
      Finder buttons(Finder matching) =>
          find.descendant(of: find.byType(CaptionButtons), matching: matching);

      await pointAt(tester, pointer, buttons(find.byTooltip('Minimize')));
      // Shown below the button, hanging over the page, rather than above
      // it, off the top of the window.
      expect(
        tester.getRect(find.text('Minimize')).top,
        greaterThan(tester.getCenter(buttons(find.byTooltip('Minimize'))).dy),
      );
      await pointAt(tester, pointer, buttons(find.byType(Tooltip)));
      expect(binding.tree.violations, isEmpty);
    });

    testWidgets("the strip's buttons, over signing in", (tester) async {
      await pumpApp(tester, desktop, window: const WindowState(), token: null);
      final pointer = await mouse(tester);
      await pointAt(
        tester,
        pointer,
        find.descendant(
          of: find.byType(WindowTitleBar),
          matching: find.byType(Tooltip),
        ),
      );
      expect(
        tester.getRect(find.text('Close')).top,
        greaterThan(WindowTitleBar.height / 2),
      );
      expect(binding.tree.violations, isEmpty);
    });

    testWidgets("a track's heart, shown as its row is pointed at", (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      // Told about while hidden, for a keyboard or screen reader to reach.
      expect(
        find.semantics.byPredicate(
          (node) => node.tooltip == 'Add to favorites',
        ),
        findsWidgets,
      );

      await pointAt(tester, await mouse(tester), find.byType(TrackRow));
      expect(binding.tree.violations, isEmpty);
    });

    testWidgets('everything on the main screens', (tester) async {
      final server = FakeServer()
        ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]);
      await pumpApp(
        tester,
        desktop,
        server: server,
        start: Destination.home,
        window: const WindowState(),
        sidebarFolded: false,
      );
      final pointer = await mouse(tester);
      Finder everything() => find.byWidgetPredicate(
        (widget) =>
            widget is InkWell || widget is MouseRegion || widget is Tooltip,
      );

      await pointAt(tester, pointer, everything());
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await tester.tap(chip('Playlists').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Favorite songs').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await pointAt(tester, pointer, everything());
      expect(binding.tree.violations, isEmpty);
    });
  });
}
