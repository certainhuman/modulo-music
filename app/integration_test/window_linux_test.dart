// The window on the real Linux runner. The system keeps its title bar, so
// the app draws none; the runner says how the window is, and asked to, has
// it cover the whole screen and brings it back. What the runner does is
// read back from the view Flutter draws in: its size, beside the screen's.
// F11 itself, which asks for it from the full player, is pressed in the
// widget tests.
//
// From app/, on Linux, in a desktop session (it is the window manager, or
// the Wayland compositor, that grants the whole screen):
//
//   flutter test integration_test/window_linux_test.dart -d linux

import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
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

  testWidgets(
    'the window covers the whole screen when asked, and comes back',
    skip: !Platform.isLinux,
    (tester) async {
      expect(await WindowChrome.takeOver(), isNull);
      final state = await WindowChrome.ask();
      expect(state, isNotNull, reason: 'the runner listens');
      expect(state!.canFullscreen, isTrue);
      expect(state.fullscreen, isFalse);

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
            windowAtStartProvider.overrideWithValue(state),
          ],
          child: const ModuloApp(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      // The system's title bar is the only one.
      expect(find.byType(WindowTitleBar), findsNothing);
      expect(find.byType(CaptionButtons), findsNothing);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      // Listening from here on for what the runner says.
      bool saidToCover() => container.read(windowStateProvider).fullscreen;
      expect(saidToCover(), isFalse);

      final view = tester.view;
      Size size() => view.physicalSize;
      // Whichever screen it is on: the desktop decides, and with more than
      // one, the view is not always told which.
      final screens = [
        for (final display in tester.binding.platformDispatcher.displays)
          display.size,
      ];
      final placed = size();
      debugPrint('the window is $placed, on a desktop of $screens');
      expect(screens, isNot(contains(placed)));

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

      for (final round in ['once', 'again', 'a third time']) {
        await WindowChrome.setFullscreen(true);
        await until(
          'covering a screen, $round',
          () => screens.contains(size()),
        );
        expect(saidToCover(), isTrue, reason: round);
        debugPrint('covers ${size()}, $round');
        await saveScreenshot(tester, 'l01-whole-screen');
        await aMoment();

        await WindowChrome.setFullscreen(false);
        await until('back where it was, $round', () => size() == placed);
        await until('said to be back, $round', () => !saidToCover());
        await aMoment();
      }
    },
  );
}
