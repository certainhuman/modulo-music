// The window's own title bar, as on Windows and Linux. Over the desktop
// shell there is no strip: the panels reach the top of the window, the
// window's buttons are round, in the top row of the panel furthest right
// (or of the full player), and the account is at the top of the sidebar.
// What is empty at the top moves the window, by asking the runner to. Over
// signing in and a phone's shell, a strip along the top holds the buttons.
// The buttons ask the runner to minimize, maximize and close the window,
// and follow what it says back. Where the runner can, the window is made
// to cover the whole screen, and then has no buttons, and nothing moves it.
// Where the runner rounds the window's corners, the app is clipped to them.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/wordmark.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';
import 'support/window_runner.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

Finder _button(String tooltip) => find.descendant(
  of: find.byType(CaptionButtons),
  matching: find.byTooltip(tooltip),
);

/// What the app asked the runner, by method.
List<String> _answerFor(WidgetTester tester, {Object? state}) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    WindowChrome.channel,
    (call) async {
      calls.add(call.method);
      return call.method == 'enable' || call.method == 'state' ? state : null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      WindowChrome.channel,
      null,
    ),
  );
  return calls;
}

/// Says to the app, as the runner does, how the window now is.
Future<void> _windowIs(
  WidgetTester tester, {
  required bool maximized,
  bool active = true,
}) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    WindowChrome.channel.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('changed', {'maximized': maximized, 'active': active}),
    ),
    (_) {},
  );
  await tester.pump();
}

/// Plays "Paranoid Android", from its album's page.
Future<void> _playOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

/// Drags from [at] with a mouse, as a person moving the window would.
Future<void> _dragFrom(WidgetTester tester, Offset at) async {
  await tester.dragFrom(
    at,
    const Offset(60, 30),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
}

Future<void> _doubleClickAt(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
}

/// A white pixel, as a PNG: a glyph's picture from the desktop.
const _onePixelPng = [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xFF, 0xFF, 0xFF,
  0x7F, 0x00, 0x09, 0xFB, 0x03, 0xFD, 0x05, 0x43, 0x45, 0xCA, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

void main() {
  testWidgets('without it, the system draws the title bar', (tester) async {
    await pumpApp(tester, desktop);
    expect(find.byType(WindowTitleBar), findsNothing);
    expect(find.byType(CaptionButtons), findsNothing);
    // And the account is over the page's corner, as before.
    expect(
      find.descendant(
        of: find.byType(Sidebar),
        matching: find.byTooltip('Account'),
      ),
      findsNothing,
    );
  });

  group('over the desktop shell', () {
    testWidgets('the panels reach the top, with the buttons in the top row', (
      tester,
    ) async {
      await pumpApp(tester, desktop, window: const WindowState());
      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();

      expect(find.byType(WindowTitleBar), findsNothing);
      expect(tester.getRect(find.byType(Sidebar)).top, Space.sm);
      // In line with the way back, at the end of the page's top row.
      final close = tester.getRect(_button('Close'));
      final back = tester.getRect(find.byTooltip('Back'));
      expect(close.center.dy, back.center.dy);
      expect(close.right, desktop.width - SeamlessButtons.inset(player: false));
      expect(close.width, SeamlessButtons.size);
    });

    testWidgets('the account is at the top of the sidebar', (tester) async {
      await pumpApp(
        tester,
        desktop,
        window: const WindowState(),
        sidebarFolded: false,
      );
      expect(find.byTooltip('Account'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(Sidebar),
          matching: find.byTooltip('Account'),
        ),
        findsOneWidget,
      );
      // Folded too, over the way home.
      await tester.tap(find.byTooltip('Collapse library'));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byTooltip('Account')).bottom,
        lessThanOrEqualTo(tester.getRect(find.byTooltip('Home')).top),
      );
    });

    testWidgets('the buttons minimize, maximize and close the window', (
      tester,
    ) async {
      final calls = _answerFor(tester);
      await pumpApp(tester, desktop, window: const WindowState());

      await tester.tap(_button('Minimize'));
      await tester.tap(_button('Maximize'));
      await tester.tap(_button('Close'));
      await tester.pumpAndSettle();
      expect(calls, ['minimize', 'toggleMaximize', 'close']);
    });

    testWidgets('maximized, they offer to restore, and reach the corner', (
      tester,
    ) async {
      final calls = _answerFor(tester);
      await pumpApp(tester, desktop, window: const WindowState());

      await _windowIs(tester, maximized: true);
      expect(_button('Restore'), findsOneWidget);
      expect(_button('Maximize'), findsNothing);
      // The pointer thrown to the corner of the screen closes the window,
      // and to its top edge, over the other two, they are pressed.
      await tester.tapAt(Offset(desktop.width - 1, 0));
      await tester.tapAt(Offset(tester.getCenter(_button('Minimize')).dx, 0));
      await tester.pumpAndSettle();
      expect(calls, ['close', 'minimize']);

      await _windowIs(tester, maximized: false);
      expect(_button('Maximize'), findsOneWidget);
    });

    testWidgets('over the side panel, which is hidden from its start', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        prepare: (app) => app.preferences.setString('right_panel', 'queue'),
        window: const WindowState(),
      );
      final panel = tester.getRect(find.byType(SidePanels));
      final buttons = tester.getRect(find.byType(CaptionButtons));
      expect(panel.contains(buttons.center), isTrue);
      // One cross in the corner, the window's.
      expect(find.byTooltip('Close Up next'), findsNothing);
      final hide = tester.getRect(find.byTooltip('Hide Up next'));
      expect(hide.left, lessThan(panel.left + Space.lg));
      expect(hide.center.dy, buttons.center.dy);
      expect(
        tester
            .getRect(
              find
                  .descendant(
                    of: find.byType(SidePanels),
                    matching: find.text('Up next'),
                  )
                  .first,
            )
            .right,
        lessThan(buttons.left),
      );

      await tester.tap(find.byTooltip('Hide Up next'));
      await tester.pumpAndSettle();
      expect(find.byType(SidePanels), findsNothing);
    });

    testWidgets('over the first of several side panels, each hidden from its '
        'start, and only the first keeping room for them', (tester) async {
      await pumpApp(
        tester,
        desktop,
        prepare: (app) =>
            app.preferences.setStringList('right_panels', ['lyrics', 'queue']),
        window: const WindowState(),
      );
      final buttons = tester.getRect(find.byType(CaptionButtons));
      final lyrics = tester.getRect(find.byTooltip('Hide Lyrics'));
      final upNext = tester.getRect(find.byTooltip('Hide Up next'));
      // The first's heading in line with them; the next's under it, and
      // none of the window's buttons over it.
      expect(lyrics.center.dy, buttons.center.dy);
      expect(upNext.top, greaterThan(buttons.bottom));
      expect(upNext.left, lyrics.left);
      expect(find.byTooltip('Close Lyrics'), findsNothing);
      expect(find.byTooltip('Close Up next'), findsNothing);

      await tester.tap(find.byTooltip('Hide Lyrics'));
      await tester.pumpAndSettle();
      // Up next, first now, moves up under them, its heading in line.
      expect(
        tester.getRect(find.byTooltip('Hide Up next')).center.dy,
        buttons.center.dy,
      );
    });

    testWidgets('over the full player, in its top row, with what it shows '
        'under them', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      await pumpApp(
        tester,
        desktop,
        server: server,
        window: const WindowState(),
      );
      await _playOkComputer(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Open the player'),
        ),
      );
      await tester.pumpAndSettle();

      final minimize = tester.getRect(_button('Minimize'));
      final closePlayer = tester.getRect(find.byTooltip('Close the player'));
      expect(minimize.center.dy, closePlayer.center.dy);
      expect(
        tester.getRect(_button('Close')).right,
        desktop.width - SeamlessButtons.inset(player: true),
      );
      // Its panel, asked for, is under them, heading and all.
      final player = find.byType(FullPlayer);
      await tester.tap(
        find.descendant(of: player, matching: find.byTooltip('Up next')),
      );
      await tester.pumpAndSettle();
      for (final own in ['Up next', 'Clear']) {
        final found = find.descendant(of: player, matching: find.text(own));
        expect(tester.getRect(found).top, greaterThan(minimize.bottom));
      }
    });

    group('what is empty at the top', () {
      testWidgets('moves the window when dragged', (tester) async {
        final calls = _answerFor(tester);
        final server = FakeServer()..streamingAvailable = true;
        await pumpApp(
          tester,
          desktop,
          server: server,
          window: const WindowState(),
          sidebarFolded: false,
          prepare: (app) =>
              app.preferences.setStringList('right_panels', ['queue']),
        );
        await _playOkComputer(tester);

        // The gap above the panels; the app's name; the page's top row,
        // between the way back and the end; and the side panel's heading.
        await _dragFrom(tester, const Offset(640, 2));
        await _dragFrom(tester, tester.getCenter(find.text('modulo')));
        final back = tester.getRect(find.byTooltip('Back'));
        await _dragFrom(tester, back.centerRight + const Offset(200, 0));
        await _dragFrom(
          tester,
          tester.getCenter(
            find
                .descendant(
                  of: find.byType(SidePanels),
                  matching: find.text('Up next'),
                )
                .first,
          ),
        );
        expect(calls, List.filled(4, 'startDrag'));
      });

      testWidgets("the title of a section's page moves it too", (tester) async {
        final calls = _answerFor(tester);
        await pumpApp(tester, desktop, window: const WindowState());
        await _dragFrom(tester, tester.getCenter(find.text('Your library')));
        expect(calls, ['startDrag']);
      });

      testWidgets('maximizes it when double-clicked', (tester) async {
        final calls = _answerFor(tester);
        await pumpApp(tester, desktop, window: const WindowState());
        await _doubleClickAt(tester, const Offset(640, 2));
        expect(calls, ['toggleMaximize']);
      });

      testWidgets("shows the window's menu when right-clicked", (tester) async {
        final calls = _answerFor(tester);
        await pumpApp(tester, desktop, window: const WindowState());
        await tester.tapAt(
          const Offset(640, 2),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(calls, ['showSystemMenu']);
      });

      testWidgets('but not what is on it', (tester) async {
        final calls = _answerFor(tester);
        await pumpApp(tester, desktop, window: const WindowState());
        await tester.tap(find.text('OK Computer').first);
        await tester.pumpAndSettle();
        // Pressed and moved a little, the way back is still a button.
        await tester.drag(
          find.byTooltip('Back'),
          const Offset(4, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byTooltip('Account'),
          const Offset(60, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(calls, isNot(contains('startDrag')));
      });
    });
  });

  group('over the whole screen', () {
    testWidgets('it has no buttons, and nothing moves it; back, it is as it '
        'was', (tester) async {
      final runner = FakeWindowRunner(tester);
      await pumpApp(
        tester,
        desktop,
        window: windowThatCanCoverTheScreen,
        sidebarFolded: false,
      );
      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();
      final page = tester.state(find.byType(Navigator).first);
      final window = _container(tester).read(windowStateProvider.notifier);

      window.setFullscreen(true);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);
      expect(runner.fullscreen, isTrue);
      expect(_container(tester).read(windowStateProvider).fullscreen, isTrue);
      expect(find.byType(CaptionButtons), findsNothing);
      // What is empty at the top is only that.
      await _dragFrom(tester, const Offset(640, 2));
      await _dragFrom(tester, tester.getCenter(find.text('modulo')));
      await _doubleClickAt(tester, const Offset(640, 2));
      await tester.tapAt(
        const Offset(640, 2),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);
      // Asked again, it is not asked of the runner again.
      window.setFullscreen(true);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen']);

      window.setFullscreen(false);
      await tester.pumpAndSettle();
      expect(runner.calls, ['setFullscreen', 'setFullscreen']);
      expect(runner.fullscreen, isFalse);
      expect(_button('Close'), findsOneWidget);
      await _dragFrom(tester, const Offset(640, 2));
      expect(runner.calls.last, 'startDrag');
      // The same app all along, on the page it was on.
      expect(tester.state(find.byType(Navigator).first), same(page));
      expect(find.text('Paranoid Android'), findsOneWidget);
    });

    testWidgets('a runner built before it could is not asked', (tester) async {
      final runner = FakeWindowRunner(tester);
      await pumpApp(tester, desktop, window: const WindowState());
      _container(tester).read(windowStateProvider.notifier).setFullscreen(true);
      await tester.pumpAndSettle();
      expect(runner.calls, isEmpty);
      expect(_container(tester).read(windowStateProvider).fullscreen, isFalse);
      expect(_button('Close'), findsOneWidget);
    });

    testWidgets('what the runner says of it is how the window is', (
      tester,
    ) async {
      await pumpApp(tester, desktop, window: windowThatCanCoverTheScreen);
      Future<void> says(Map<String, bool> state) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          WindowChrome.channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('changed', state),
          ),
          (_) {},
        );
        await tester.pump();
      }

      await says({'maximized': true, 'active': true, 'fullscreen': true});
      expect(find.byType(CaptionButtons), findsNothing);
      // Maximized under it, it comes back so.
      await says({'maximized': true, 'active': true, 'fullscreen': false});
      expect(_button('Restore'), findsOneWidget);
    });
  });

  group("the window's corners", () {
    ClipRRect clip(WidgetTester tester) => tester.widget<ClipRRect>(
      find
          .descendant(
            of: find.byType(WindowFrame),
            matching: find.byType(ClipRRect),
          )
          .first,
    );

    Future<void> says(WidgetTester tester, Map<String, Object> state) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        WindowChrome.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('changed', state),
        ),
        (_) {},
      );
      await tester.pump();
    }

    testWidgets('are square where the runner does not round them', (
      tester,
    ) async {
      await pumpApp(tester, desktop, window: windowThatCanCoverTheScreen);
      expect(clip(tester).clipBehavior, Clip.none);
    });

    testWidgets('clip the app where the runner rounds them, until the '
        'window is maximized, without the app being built again', (
      tester,
    ) async {
      await pumpApp(
        tester,
        desktop,
        window: const WindowState(canFullscreen: true, cornerRadius: 8),
      );
      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();
      expect(clip(tester).clipBehavior, Clip.antiAlias);
      expect(clip(tester).borderRadius, BorderRadius.circular(8));

      await says(tester, {
        'maximized': true,
        'active': true,
        'fullscreen': false,
        'cornerRadius': 0.0,
      });
      expect(clip(tester).clipBehavior, Clip.none);
      // Still on the album's page.
      expect(find.byTooltip('Back'), findsOneWidget);

      await says(tester, {
        'maximized': false,
        'active': true,
        'fullscreen': false,
        'cornerRadius': 8.0,
      });
      expect(clip(tester).clipBehavior, Clip.antiAlias);
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('are square at once over the whole screen', (tester) async {
      FakeWindowRunner(tester);
      await pumpApp(
        tester,
        desktop,
        window: const WindowState(canFullscreen: true, cornerRadius: 8),
      );
      _container(tester).read(windowStateProvider.notifier).setFullscreen(true);
      await tester.pump();
      expect(clip(tester).clipBehavior, Clip.none);
    });
  });

  group('the buttons draw their glyphs', () {
    Finder inButtons(Finder finder) =>
        find.descendant(of: find.byType(CaptionButtons), matching: finder);

    testWidgets(
      "on Linux, which has no font of Windows' glyphs",
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
      (tester) async {
        await pumpApp(tester, desktop, window: const WindowState());
        expect(inButtons(find.byType(Text)), findsNothing);
        expect(inButtons(find.byType(CustomPaint)), findsAtLeastNWidgets(3));
      },
    );

    testWidgets(
      "but on Windows they are the system's own",
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        await pumpApp(tester, desktop, window: const WindowState());
        expect(inButtons(find.byType(Text)), findsNWidgets(3));
      },
    );
  });

  group('on macOS', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    // The system's buttons as macOS 26 spaces them, wider than before.
    const lightsWidth = 62.0;
    const macWindow = WindowState(
      titleBarHeight: 28,
      systemButtonsWidth: lightsWidth,
    );

    /// Where the app asks the runner to put the system's buttons, as it
    /// last asked: the first's left edge and their middle, or nothing for
    /// where the system has them; and every method asked, in turn.
    ({List<String> calls, Map<Object?, Object?>? Function() placed}) macRunner(
      WidgetTester tester,
    ) {
      final calls = <String>[];
      Map<Object?, Object?>? placed;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        WindowChrome.channel,
        (call) async {
          if (call.method == 'placeSystemButtons') {
            placed = call.arguments as Map<Object?, Object?>?;
          } else {
            calls.add(call.method);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          WindowChrome.channel,
          null,
        ),
      );
      return (calls: calls, placed: () => placed);
    }

    /// Where the system's three buttons are, [width] across, put where the
    /// app asked.
    Rect lightsAt(Map<Object?, Object?> placed, {double width = lightsWidth}) =>
        Rect.fromLTWH(
          placed['left']! as double,
          (placed['middle']! as double) - 8,
          width,
          16,
        );

    /// Where the app's name is in the sidebar: its line.
    Rect nameAt(WidgetTester tester) => tester.getRect(
      find.descendant(of: find.byType(Sidebar), matching: find.text('modulo')),
    );

    /// Where the Home section's icon is, below the name.
    Rect homeAt(WidgetTester tester) => tester.getRect(
      find.descendant(
        of: find.byType(Sidebar),
        matching: find.byIcon(Destination.home.icon),
      ),
    );

    /// The app's name starts well clear of [lights], and is centered on its
    /// letters in a box whose middle is theirs (see wordmark_test.dart).
    void nameBeside(WidgetTester tester, Rect lights) {
      expect(nameAt(tester).left - lights.right, StartButtons.nameGap);
      final box = tester.getRect(
        find.descendant(
          of: find.byType(Sidebar),
          matching: find.byType(Wordmark),
        ),
      );
      expect(box.center.dy, lights.center.dy);
    }

    /// Nothing the app has to press is where the system's buttons are.
    void clearOf(WidgetTester tester, Rect lights) {
      for (final pressable in [
        ...find.byType(Tooltip).evaluate(),
        ...find.byType(InkWell).evaluate(),
      ]) {
        final at = tester.getRect(find.byWidget(pressable.widget));
        expect(at.overlaps(lights), isFalse, reason: '$pressable');
      }
    }

    testWidgets(
      "over the desktop shell the panels reach the top, the system's "
      "buttons in the sidebar's top row, in line with the page's, and the "
      "app's name after them",
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, sidebarFolded: false);
        expect(find.byType(MacTitleBar), findsNothing);
        expect(find.byType(CaptionButtons), findsNothing);
        expect(tester.getRect(find.byType(Sidebar)).top, Space.sm);
        final placed = runner.placed()!;
        expect(placed['left'], StartButtons.leftOf(lightsWidth));
        expect(placed['middle'], SeamlessButtons.rowMiddle);
        nameBeside(tester, lightsAt(placed));
        await tester.tap(find.text('OK Computer').first);
        await tester.pumpAndSettle();
        expect(
          tester.getCenter(find.byTooltip('Back')).dy,
          SeamlessButtons.rowMiddle,
        );
        clearOf(tester, lightsAt(placed));
        // The account stays over the page's corner, which no window's
        // button takes.
        expect(
          find.descendant(
            of: find.byType(Sidebar),
            matching: find.byTooltip('Account'),
          ),
          findsNothing,
        );
        expect(find.byTooltip('Account'), findsOneWidget);
      },
    );

    testWidgets(
      "where the runner does not say how wide they are, as macOS 15 has them",
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(
          tester,
          desktop,
          window: const WindowState(titleBarHeight: 28),
          sidebarFolded: false,
        );
        final placed = runner.placed()!;
        expect(placed['left'], StartButtons.leftOf(StartButtons.systems));
        nameBeside(tester, lightsAt(placed, width: StartButtons.systems));
      },
    );

    testWidgets(
      'with larger text the name is as clear of them, and as level',
      variant: mac,
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, sidebarFolded: false);
        nameBeside(tester, lightsAt(runner.placed()!));
        // Within the row, above the sections below it.
        expect(nameAt(tester).bottom, lessThan(homeAt(tester).top));
      },
    );

    testWidgets(
      'folded, the sidebar keeps its top row for them, and they stay put',
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, sidebarFolded: false);
        final unfolded = runner.placed();
        await tester.tap(find.byTooltip('Collapse library'));
        await tester.pumpAndSettle();
        expect(runner.placed(), unfolded);
        final lights = lightsAt(runner.placed()!);
        // Across the folded sidebar, with room to spare at its edges.
        final sidebar = tester.getRect(find.byType(Sidebar));
        expect(lights.left, greaterThan(sidebar.left));
        expect(lights.right, lessThan(sidebar.right));
        clearOf(tester, lights);
      },
    );

    testWidgets(
      "what is empty at the sidebar's top moves the window, a double click "
      "does what the system's setting says, and a right click nothing",
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, sidebarFolded: false);
        const top = Offset(250, SeamlessButtons.rowMiddle);
        await _dragFrom(tester, top);
        expect(runner.calls, ['startDrag']);
        runner.calls.clear();
        await _doubleClickAt(tester, top);
        expect(runner.calls, ['titleBarDoubleClicked']);
        runner.calls.clear();
        await tester.tapAt(
          top,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(runner.calls, isEmpty);
      },
    );

    testWidgets(
      "over the full player, at the start of its top row, its way back "
      'after them',
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        final server = FakeServer()..streamingAvailable = true;
        await pumpApp(tester, desktop, server: server, window: macWindow);
        await _playOkComputer(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(NowPlayingBar),
            matching: find.byTooltip('Open the player'),
          ),
        );
        await tester.pumpAndSettle();
        final placed = runner.placed()!;
        expect(placed['left'], StartButtons.playerLeft);
        expect(placed['middle'], SeamlessButtons.playerMiddle);
        final back = tester.getRect(find.byTooltip('Close the player'));
        expect(back.center.dy, SeamlessButtons.playerMiddle);
        expect(back.left, greaterThan(lightsAt(placed).right));
      },
    );

    testWidgets(
      'in full screen nothing at the top moves the window; back, the page is '
      'as it was',
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow);
        await tester.tap(find.text('OK Computer').first);
        await tester.pumpAndSettle();
        Future<void> says({required bool fullscreen}) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            WindowChrome.channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('changed', {
                'maximized': false,
                'active': true,
                'fullscreen': fullscreen,
                'canFullscreen': false,
                'titleBarHeight': 28.0,
              }),
            ),
            (_) {},
          );
          await tester.pumpAndSettle();
        }

        await says(fullscreen: true);
        await _dragFrom(tester, const Offset(250, SeamlessButtons.rowMiddle));
        expect(runner.calls, isEmpty);
        await says(fullscreen: false);
        expect(find.byTooltip('Back'), findsOneWidget);
      },
    );

    testWidgets(
      'in full screen, where the system hides them, the name is where it is '
      'without them; back, after them again',
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, sidebarFolded: false);
        final lights = lightsAt(runner.placed()!);
        Future<void> says({required bool fullscreen}) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            WindowChrome.channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('changed', {
                'maximized': false,
                'active': true,
                'fullscreen': fullscreen,
                'canFullscreen': false,
                'titleBarHeight': 28.0,
                'systemButtonsWidth': lightsWidth,
              }),
            ),
            (_) {},
          );
          await tester.pumpAndSettle();
        }

        await says(fullscreen: true);
        // In line with the sections below it, as on Windows.
        expect(nameAt(tester).left, homeAt(tester).left);
        // Not asked to move: they are put back where they were.
        expect(runner.placed(), {
          'left': lights.left,
          'middle': SeamlessButtons.rowMiddle,
        });
        await says(fullscreen: false);
        nameBeside(tester, lights);
      },
    );

    testWidgets(
      "over signing in, a strip as tall as the title bar, with the system's "
      'buttons where the system has them',
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow, token: null);
        expect(tester.getRect(find.byType(MacTitleBar)).height, 28);
        expect(runner.placed(), isNull);
        expect(find.byType(CaptionButtons), findsNothing);
        clearOf(tester, const Rect.fromLTWH(0, 0, 78, 28));
        await _dragFrom(tester, const Offset(200, 14));
        expect(runner.calls, ['startDrag']);
      },
    );

    testWidgets(
      'a runner whose title bar is taller has that strip as tall',
      variant: mac,
      (tester) async {
        macRunner(tester);
        await pumpApp(
          tester,
          desktop,
          window: const WindowState(titleBarHeight: 38),
          token: null,
        );
        expect(tester.getRect(find.byType(MacTitleBar)).height, 38);
      },
    );

    testWidgets(
      "the app does not ask for full screen: it is the system's",
      variant: mac,
      (tester) async {
        final runner = macRunner(tester);
        await pumpApp(tester, desktop, window: macWindow);
        _container(tester)
            .read(windowStateProvider.notifier)
            .setFullscreen(true);
        await tester.pumpAndSettle();
        expect(runner.calls, isEmpty);
        expect(
          _container(tester).read(windowStateProvider).fullscreen,
          isFalse,
        );
      },
    );
  });

  group("on Linux, the desktop's buttons", () {
    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    Finder inGroup(int group, Finder finder) => find.descendant(
      of: find.byType(CaptionButtons).at(group),
      matching: finder,
    );

    List<String> tooltipsIn(WidgetTester tester, Finder group) => [
      for (final tooltip in tester.widgetList<Tooltip>(
        find.descendant(of: group, matching: find.byType(Tooltip)),
      ))
        tooltip.message!,
    ];

    testWidgets(
      'are those it has, in its order, at its ends: some at the start, in '
      "the sidebar's top row, folded too",
      variant: linux,
      (tester) async {
        final calls = _answerFor(tester);
        await pumpApp(
          tester,
          desktop,
          sidebarFolded: false,
          window: const WindowState(
            buttons: WindowButtons(
              start: [WindowButton.close],
              end: [WindowButton.maximize, WindowButton.minimize],
            ),
          ),
        );
        expect(find.byType(CaptionButtons), findsNWidgets(2));
        expect(tooltipsIn(tester, find.byType(CaptionButtons).at(0)), [
          'Close',
        ]);
        expect(tooltipsIn(tester, find.byType(CaptionButtons).at(1)), [
          'Maximize',
          'Minimize',
        ]);
        // The close button in the sidebar's top row, in line with the
        // others, before the app's name.
        final close = tester.getRect(inGroup(0, find.byTooltip('Close')));
        final sidebar = tester.getRect(find.byType(Sidebar));
        expect(close.center.dy, SeamlessButtons.rowMiddle);
        expect(close.left, greaterThan(sidebar.left));
        await tester.tap(inGroup(0, find.byTooltip('Close')));
        await tester.pumpAndSettle();
        expect(calls, ['close']);

        await tester.tap(find.byTooltip('Collapse library'));
        await tester.pumpAndSettle();
        final folded = tester.getRect(find.byType(Sidebar));
        expect(
          tester.getRect(inGroup(0, find.byTooltip('Close'))),
          close,
          reason: 'they stay put',
        );
        expect(close.right, lessThan(folded.right));
      },
    );

    testWidgets(
      "three at the start fit across the folded sidebar, and the account "
      "keeps the page's corner",
      variant: linux,
      (tester) async {
        _answerFor(tester);
        await pumpApp(
          tester,
          desktop,
          window: const WindowState(
            buttons: WindowButtons(start: WindowButton.values, end: []),
          ),
        );
        expect(find.byType(CaptionButtons), findsOneWidget);
        final sidebar = tester.getRect(find.byType(Sidebar));
        final buttons = tester.getRect(find.byType(CaptionButtons));
        expect(buttons.left, greaterThan(sidebar.left));
        expect(buttons.right, lessThan(sidebar.right));
        expect(
          find.descendant(
            of: find.byType(Sidebar),
            matching: find.byTooltip('Account'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets("GNOME's, a close button alone", variant: linux, (
      tester,
    ) async {
      _answerFor(tester);
      await pumpApp(
        tester,
        desktop,
        window: const WindowState(
          buttons: WindowButtons(end: [WindowButton.close]),
        ),
      );
      expect(_button('Minimize'), findsNothing);
      expect(_button('Maximize'), findsNothing);
      expect(
        tester.getRect(_button('Close')).right,
        desktop.width - SeamlessButtons.inset(player: false),
      );
    });

    testWidgets('over signing in, at the ends of the strip', variant: linux, (
      tester,
    ) async {
      _answerFor(tester);
      await pumpApp(
        tester,
        desktop,
        token: null,
        window: const WindowState(
          buttons: WindowButtons(
            start: [WindowButton.close],
            end: [WindowButton.minimize, WindowButton.maximize],
          ),
        ),
      );
      expect(tester.getRect(inGroup(0, find.byTooltip('Close'))).left, 0);
      expect(
        tester.getRect(inGroup(1, find.byTooltip('Maximize'))).right,
        desktop.width,
      );
    });

    testWidgets(
      "have the desktop's pictures of their glyphs, in place of the app's",
      variant: linux,
      (tester) async {
        _answerFor(tester);
        final picture = Uint8List.fromList(_onePixelPng);
        await pumpApp(
          tester,
          desktop,
          window: WindowState(
            buttons: WindowButtons(
              glyphs: {
                for (final glyph in ['minimize', 'maximize', 'close'])
                  glyph: picture,
              },
            ),
          ),
        );
        final pictures = find.descendant(
          of: find.byType(CaptionButtons),
          matching: find.byType(Image),
        );
        expect(pictures, findsNWidgets(3));
        for (final image in tester.widgetList<Image>(pictures)) {
          expect(image.width, 16);
        }
        // Maximized, the restore glyph: none given, the app's own.
        await _windowIs(tester, maximized: true);
        expect(pictures, findsNWidgets(2));
      },
    );
  });

  group('what the runner says of the window', () {
    test('from Windows and Linux: it can cover the whole screen', () {
      final state = WindowState.from({
        'maximized': true,
        'active': false,
        'fullscreen': false,
        'cornerRadius': 8.0,
      });
      expect(state.maximized, isTrue);
      expect(state.active, isFalse);
      expect(state.canFullscreen, isTrue);
      expect(state.cornerRadius, 8);
      expect(state.titleBarHeight, 0);
    });

    test(
      "from macOS: full screen is the system's, and the title bar so tall",
      () {
        final state = WindowState.from({
          'maximized': false,
          'active': true,
          'fullscreen': true,
          'canFullscreen': false,
          'titleBarHeight': 28.0,
          'systemButtonsWidth': 62.0,
        });
        expect(state.fullscreen, isTrue);
        expect(state.canFullscreen, isFalse);
        expect(state.titleBarHeight, 28);
        expect(state.systemButtonsWidth, 62);
        expect(state.cornerRadius, 0);
      },
    );

    test("a runner's buttons: its order and ends, and its glyphs", () {
      final picture = Uint8List.fromList(_onePixelPng);
      final buttons = WindowButtons.from({
        'start': ['close', 'spacer'],
        'end': ['minimize', 'maximize'],
        'glyphs': {'close': picture, 'odd': 'not a picture'},
      });
      expect(buttons.start, [WindowButton.close]);
      expect(buttons.end, [WindowButton.minimize, WindowButton.maximize]);
      expect(buttons.glyphs, {'close': picture});
      // Saying nothing of them, the runner has them as on Windows.
      expect(WindowButtons.from(null).end, WindowButton.values);
      expect(WindowButtons.from(null).start, isEmpty);
    });

    test('its buttons stay as they were where it says nothing of them', () {
      const said = WindowButtons(end: [WindowButton.close]);
      final state = WindowState.from({
        'maximized': true,
        'active': true,
        'fullscreen': false,
      }, buttons: said);
      expect(state.buttons, same(said));
      final told = WindowState.from({
        'maximized': true,
        'active': true,
        'fullscreen': false,
        'buttons': {
          'start': <String>[],
          'end': ['close'],
        },
      }, buttons: const WindowButtons());
      expect(told.buttons.end, [WindowButton.close]);
    });

    test('nothing it can read is the window as the system has it', () {
      for (final said in [null, 'maximized', <String, Object>{}]) {
        final state = WindowState.from(said);
        expect(state.canFullscreen, isFalse);
        expect(state.maximized, isFalse);
      }
    });
  });

  group('elsewhere, a strip along the top', () {
    testWidgets('is over signing in', (tester) async {
      final calls = _answerFor(tester);
      await pumpApp(tester, desktop, window: const WindowState(), token: null);
      expect(find.byType(WindowTitleBar), findsOneWidget);
      expect(tester.getRect(find.byType(WindowTitleBar)).top, 0);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      await _dragFrom(tester, const Offset(200, 16));
      expect(calls, ['startDrag']);
    });

    testWidgets("is over a phone's shell, in a narrow window", (tester) async {
      final calls = _answerFor(tester);
      await pumpApp(tester, phone, window: const WindowState());
      expect(find.byType(WindowTitleBar), findsOneWidget);
      await tester.tap(_button('Close'));
      await _dragFrom(tester, const Offset(100, 16));
      expect(calls, ['close', 'startDrag']);
    });
  });

  group('taking the title bar over', () {
    final windows = TargetPlatformVariant.only(TargetPlatform.windows);

    testWidgets('is asked of the runner on Windows', variant: windows, (
      tester,
    ) async {
      final calls = _answerFor(
        tester,
        state: {'maximized': true, 'active': true},
      );
      final state = await WindowChrome.takeOver();
      expect(calls, ['enable']);
      expect(state?.maximized, isTrue);
      // One built before it could cover the whole screen says nothing of
      // that.
      expect(state?.canFullscreen, isFalse);
    });

    testWidgets(
      'a runner that can have it cover the whole screen says so',
      variant: windows,
      (tester) async {
        _answerFor(
          tester,
          state: {'maximized': false, 'active': true, 'fullscreen': false},
        );
        final state = await WindowChrome.takeOver();
        expect(state?.canFullscreen, isTrue);
        expect(state?.fullscreen, isFalse);
      },
    );

    testWidgets(
      'leaves the system its own where the runner cannot',
      variant: windows,
      (tester) async {
        // A runner built before it could: nothing answers on the channel.
        tester.binding.defaultBinaryMessenger.setMockMessageHandler(
          WindowChrome.channel.name,
          (_) async => null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
            WindowChrome.channel.name,
            null,
          ),
        );
        expect(await WindowChrome.takeOver(), isNull);
      },
    );

    testWidgets(
      'is not asked elsewhere',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        final calls = _answerFor(tester);
        expect(await WindowChrome.takeOver(), isNull);
        expect(await WindowChrome.ask(), isNull);
        expect(calls, isEmpty);
      },
    );

    testWidgets(
      'is asked of the runner on macOS, which keeps full screen to itself '
      'and says how tall its title bar is',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final calls = _answerFor(
          tester,
          state: {
            'maximized': false,
            'active': true,
            'fullscreen': false,
            'canFullscreen': false,
            'titleBarHeight': 28.0,
          },
        );
        final state = await WindowChrome.takeOver();
        expect(calls, ['enable']);
        expect(state?.canFullscreen, isFalse);
        expect(state?.titleBarHeight, 28);
        // Nor does it ask after the window any other way.
        expect(await WindowChrome.ask(), isNull);
        expect(calls, ['enable']);
      },
    );

    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets(
      'is asked of the runner on Linux too, which says how round the '
      "window's corners are",
      variant: linux,
      (tester) async {
        final calls = _answerFor(
          tester,
          state: {
            'maximized': false,
            'active': true,
            'fullscreen': false,
            'cornerRadius': 8.0,
          },
        );
        final state = await WindowChrome.takeOver();
        expect(calls, ['enable']);
        expect(state?.canFullscreen, isTrue);
        expect(state?.cornerRadius, 8);
      },
    );

    /// Answers as a Linux runner where the system keeps the title bar:
    /// nothing to [enable], from one asked to keep it, or not knowing it,
    /// from one built before it could take it over.
    List<String> systemKeepsIt(WidgetTester tester, {required bool asked}) {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        WindowChrome.channel,
        (call) async {
          calls.add(call.method);
          if (call.method == 'enable' && !asked) {
            throw MissingPluginException();
          }
          return call.method == 'state'
              ? {'maximized': false, 'active': true, 'fullscreen': false}
              : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          WindowChrome.channel,
          null,
        ),
      );
      return calls;
    }

    for (final asked in [true, false]) {
      testWidgets(
        'on Linux, where the system keeps it '
        '(${asked ? 'asked to' : 'a runner built before it could'}), the '
        'runner is asked how the window is, and whether it can cover the '
        'whole screen',
        variant: linux,
        (tester) async {
          final calls = systemKeepsIt(tester, asked: asked);
          expect(await WindowChrome.takeOver(), isNull);
          final state = await WindowChrome.ask();
          expect(calls, ['enable', 'state']);
          expect(state?.canFullscreen, isTrue);
          expect(state?.fullscreen, isFalse);
          expect(state?.cornerRadius, 0);
        },
      );
    }

    testWidgets(
      'a Linux runner built before it listened is taken for none',
      variant: linux,
      (tester) async {
        tester.binding.defaultBinaryMessenger.setMockMessageHandler(
          WindowChrome.channel.name,
          (_) async => null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
            WindowChrome.channel.name,
            null,
          ),
        );
        expect(await WindowChrome.ask(), isNull);
      },
    );

    testWidgets('on Windows it is asked nothing more', variant: windows, (
      tester,
    ) async {
      final calls = _answerFor(tester);
      expect(await WindowChrome.ask(), isNull);
      expect(calls, isEmpty);
    });
  });
}
