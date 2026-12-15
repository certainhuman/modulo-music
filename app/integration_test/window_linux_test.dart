// The window on the real Linux runner. The app draws its own title bar:
// the runner takes the system's away, and GTK draws the window's edges,
// with a shadow round it and rounded corners where the desktop composites
// windows. The runner says how the window is, and asked to, maximizes it
// and brings it back, and has it cover the whole screen and brings it
// back. What the runner does is read back from the view Flutter draws in:
// its size, beside the screen's. Started with MODULO_TITLE_BAR=system, the
// system keeps its title bar, and the runner only says how the window is
// and has it cover the whole screen.
//
// Moving the window by dragging what is empty at the top, the window's
// menu on a right click, resizing it from its edges and F11 itself need a
// real pointer and keyboard; F11 is pressed in the widget tests.
//
// From app/, on Linux, in a desktop session (it is the window manager, or
// the Wayland compositor, that grants the whole screen):
//
//   flutter test integration_test/window_linux_test.dart -d linux
//   MODULO_TITLE_BAR=system flutter test integration_test/window_linux_test.dart -d linux

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Frames as the app itself draws them, whenever the window asks: the
  // desktop waits for one in the window's new size before it goes on.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final systemTitleBar = Platform.environment['MODULO_TITLE_BAR'] == 'system';

  testWidgets(
    systemTitleBar
        ? 'the system keeps the title bar, and the window covers the whole '
              'screen when asked, and comes back'
        : 'the app draws the title bar, and the window maximizes and covers '
              'the whole screen when asked, and comes back',
    skip: !Platform.isLinux,
    (tester) async {
      final chrome = await WindowChrome.takeOver();
      final state = chrome ?? await WindowChrome.ask();
      if (systemTitleBar) {
        expect(chrome, isNull);
      } else {
        expect(chrome, isNotNull, reason: 'the runner takes the title bar');
      }
      expect(state, isNotNull, reason: 'the runner listens');
      expect(state!.canFullscreen, isTrue);
      expect(state.fullscreen, isFalse);
      expect(state.maximized, isFalse);
      final radius = state.cornerRadius;
      debugPrint('the corners are $radius round');
      if (systemTitleBar) expect(radius, 0);
      if (!systemTitleBar) {
        // The desktop's own buttons, as GTK has them, and its icon theme's
        // pictures of their glyphs.
        final buttons = chrome!.buttons;
        debugPrint(
          'the buttons are ${buttons.start} at the start and ${buttons.end} '
          'at the end, with pictures of ${buttons.glyphs.keys}',
        );
        expect([...buttons.start, ...buttons.end], isNotEmpty);
        expect(
          buttons.glyphs.keys,
          everyElement(isIn(['minimize', 'maximize', 'restore', 'close'])),
        );
        expect(buttons.glyphs.values, everyElement(isNotEmpty));
      }

      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            coreVersionProvider.overrideWithValue('not loaded'),
            windowChromeProvider.overrideWithValue(chrome),
            windowAtStartProvider.overrideWithValue(state),
          ],
          child: const ModuloApp(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      if (systemTitleBar) {
        // The system's title bar is the only one.
        expect(find.byType(WindowTitleBar), findsNothing);
        expect(find.byType(CaptionButtons), findsNothing);
      } else {
        // Over signing in, a strip along the top holds the buttons.
        expect(find.byType(WindowTitleBar), findsOneWidget);
        expect(find.byType(CaptionButtons), findsWidgets);
      }

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      // Listening from here on for what the runner says.
      WindowState said() => container.read(windowStateProvider);
      expect(said().fullscreen, isFalse);
      Clip clipped() => tester
          .widget<ClipRRect>(
            find
                .descendant(
                  of: find.byType(WindowFrame),
                  matching: find.byType(ClipRRect),
                )
                .first,
          )
          .clipBehavior;
      if (!systemTitleBar) {
        expect(clipped(), radius > 0 ? Clip.antiAlias : Clip.none);
      }

      final view = tester.view;
      Size size() => view.physicalSize;
      // Whichever screen it is on: the desktop decides, and with more than
      // one, the view is not always told which.
      final screens = [
        for (final display in tester.binding.platformDispatcher.displays)
          display.size,
      ];
      // A screen's size, give or take a few pixels: XWayland in WSLg says
      // its screen is 1872 wide where the window covering it is 1876.
      bool coversAScreen() => screens.any(
        (screen) =>
            (screen.width - size().width).abs() < 8 &&
            (screen.height - size().height).abs() < 8,
      );
      // Within a screen, give or take as much.
      bool withinAScreen() => screens.any(
        (screen) =>
            size().width < screen.width + 8 &&
            size().height < screen.height + 8,
      );
      final placed = size();
      debugPrint('the window is $placed, on a desktop of $screens');
      expect(coversAScreen(), isFalse);

      Future<void> until(String what, bool Function() so) async {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!so()) {
          if (DateTime.now().isAfter(deadline)) {
            fail('Not $what: the window is ${size()}, of $screens');
          }
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      // A moment between one asking and the next, as between a person's
      // presses: asked a fifth of a second apart, WSLg's compositor was
      // seen to lose the second way back.
      Future<void> aMoment() => tester.pump(const Duration(seconds: 1));

      if (!systemTitleBar) {
        // Asked to move the window, or for its menu, with no button held
        // or pressed, the runner leaves it where it is, and answers.
        await WindowChrome.startDrag();
        await WindowChrome.showSystemMenu();
        await aMoment();
        expect(size(), placed);

        for (final round in ['once', 'again']) {
          await WindowChrome.toggleMaximize();
          // On Wayland GTK first gives it the screen's size and the shadow
          // it had round it, then takes the shadow away.
          await until(
            'maximized, $round',
            () =>
                said().maximized &&
                size().width > placed.width &&
                size().height > placed.height &&
                withinAScreen(),
          );
          // Its corners meet the screen's, square.
          expect(said().cornerRadius, 0, reason: round);
          await tester.pump();
          expect(clipped(), Clip.none, reason: round);
          debugPrint('maximized, ${size()}, $round');
          await saveScreenshot(tester, 'l02-maximized');
          await aMoment();

          await WindowChrome.toggleMaximize();
          await until('restored, $round', () => size() == placed);
          await until('said to be restored, $round', () => !said().maximized);
          expect(said().cornerRadius, radius, reason: round);
          await aMoment();
        }
      }

      for (final round in ['once', 'again', 'a third time']) {
        await WindowChrome.setFullscreen(true);
        await until('covering a screen, $round', coversAScreen);
        expect(said().fullscreen, isTrue, reason: round);
        expect(said().cornerRadius, 0, reason: round);
        await tester.pump();
        if (!systemTitleBar) expect(clipped(), Clip.none, reason: round);
        debugPrint('covers ${size()}, $round');
        await saveScreenshot(tester, 'l01-whole-screen');
        await aMoment();

        await WindowChrome.setFullscreen(false);
        await until('back where it was, $round', () => size() == placed);
        await until('said to be back, $round', () => !said().fullscreen);
        expect(said().cornerRadius, radius, reason: round);
        await aMoment();
      }
    },
  );
}
