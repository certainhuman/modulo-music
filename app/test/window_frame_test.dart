// The window's own title bar, as on Windows. Over the desktop shell there
// is no strip: the panels reach the top of the window, the window's buttons
// are round, in the top row of the panel furthest right (or of the full
// player), and the account is at the top of the sidebar. What is empty at
// the top moves the window, by asking the runner to. Over signing in and a
// phone's shell, a strip along the top holds the buttons. The buttons ask
// the runner to minimize, maximize and close the window, and follow what
// it says back.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/tokens.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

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
      return call.method == 'enable' ? state : null;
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
      final panel = tester.getRect(find.byType(NowPlayingPanel));
      final buttons = tester.getRect(find.byType(CaptionButtons));
      expect(panel.contains(buttons.center), isTrue);
      // One cross in the corner, the window's.
      expect(find.byTooltip('Close the panel'), findsNothing);
      final hide = tester.getRect(find.byTooltip('Hide the panel'));
      expect(hide.left, lessThan(panel.left + Space.lg));
      expect(hide.center.dy, buttons.center.dy);
      expect(
        tester
            .getRect(
              find
                  .descendant(
                    of: find.byType(NowPlayingPanel),
                    matching: find.text('Up next'),
                  )
                  .first,
            )
            .right,
        lessThan(buttons.left),
      );

      await tester.tap(find.byTooltip('Hide the panel'));
      await tester.pumpAndSettle();
      expect(find.byType(NowPlayingPanel), findsNothing);
    });

    testWidgets("over the full player, in its row, clear of its buttons", (
      tester,
    ) async {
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
      // They are over the heading of its panel, which keeps clear of them.
      for (final own in ['Up next', 'Clear']) {
        final found = find.descendant(
          of: find.byType(FullPlayer),
          matching: find.text(own),
        );
        expect(tester.getCenter(found).dy, minimize.center.dy);
        expect(tester.getRect(found).right, lessThan(minimize.left));
      }
      expect(
        tester.getRect(_button('Close')).right,
        desktop.width - SeamlessButtons.inset(player: true),
      );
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
              app.preferences.setString('right_panel', 'nowPlaying'),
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
            find.descendant(
              of: find.byType(NowPlayingPanel),
              matching: find.text('OK Computer'),
            ),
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
    });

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
        expect(calls, isEmpty);
      },
    );
  });
}
