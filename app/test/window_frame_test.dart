// The window's own title bar, as on Windows. Over the desktop shell there
// is no strip: the panels reach the top of the window, the window's buttons
// are round, in the top row of the panel furthest right (or of the full
// player), and the account is at the top of the sidebar. What is empty at
// the top moves the window, by asking the runner to. Over signing in and a
// phone's shell, a strip along the top holds the buttons. The buttons ask
// the runner to minimize, maximize and close the window, and follow what
// it says back. Where the runner can, the window is made to cover the whole
// screen, and then has no buttons, and nothing moves it.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';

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
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final calls = _answerFor(tester);
        expect(await WindowChrome.takeOver(), isNull);
        expect(await WindowChrome.ask(), isNull);
        expect(calls, isEmpty);
      },
    );

    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets(
      'on Linux the system keeps it, and the runner is asked how the window '
      'is, and whether it can cover the whole screen',
      variant: linux,
      (tester) async {
        final calls = _answerFor(
          tester,
          state: {'maximized': false, 'active': true, 'fullscreen': false},
        );
        expect(await WindowChrome.takeOver(), isNull);
        final state = await WindowChrome.ask();
        expect(calls, ['state']);
        expect(state?.canFullscreen, isTrue);
        expect(state?.fullscreen, isFalse);
      },
    );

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
