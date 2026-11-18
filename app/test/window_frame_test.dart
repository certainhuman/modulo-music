// The window's own title bar, as on Windows: over every page, the player
// and signing in too, with buttons that ask the runner to minimize,
// maximize and close the window, and that follow what it says back.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';

import 'support/app_harness.dart';

Finder _inTitleBar(Finder finder) =>
    find.descendant(of: find.byType(WindowTitleBar), matching: finder);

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

void main() {
  testWidgets('without it, the system draws the title bar', (tester) async {
    await pumpApp(tester, desktop);
    expect(find.byType(WindowTitleBar), findsNothing);
  });

  testWidgets('it is along the top, with the page right under it', (
    tester,
  ) async {
    await pumpApp(tester, desktop, window: const WindowState());
    expect(tester.getRect(find.byType(WindowTitleBar)).top, 0);
    expect(tester.getRect(find.byType(Sidebar)).top, WindowTitleBar.height);
  });

  testWidgets('its buttons minimize, maximize and close the window', (
    tester,
  ) async {
    final calls = _answerFor(tester);
    await pumpApp(tester, desktop, window: const WindowState());

    await tester.tap(_inTitleBar(find.byTooltip('Minimize')));
    await tester.tap(_inTitleBar(find.byTooltip('Maximize')));
    await tester.tap(_inTitleBar(find.byTooltip('Close')));
    await tester.pumpAndSettle();
    expect(calls, ['minimize', 'toggleMaximize', 'close']);
  });

  testWidgets('maximized, it offers to restore the window', (tester) async {
    _answerFor(tester);
    await pumpApp(tester, desktop, window: const WindowState());

    await _windowIs(tester, maximized: true);
    expect(_inTitleBar(find.byTooltip('Restore')), findsOneWidget);
    expect(_inTitleBar(find.byTooltip('Maximize')), findsNothing);

    await _windowIs(tester, maximized: false);
    expect(_inTitleBar(find.byTooltip('Maximize')), findsOneWidget);
  });

  testWidgets('it stays over the player', (tester) async {
    await pumpApp(tester, desktop, window: const WindowState());
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(WindowTitleBar), findsOneWidget);
    expect(find.byTooltip('Close the player'), findsOneWidget);
  });

  testWidgets('it is over signing in too', (tester) async {
    await pumpApp(tester, phone, window: const WindowState(), token: null);
    expect(find.byType(WindowTitleBar), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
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
