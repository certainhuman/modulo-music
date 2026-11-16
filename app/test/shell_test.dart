// Drives the real app widgets against a fake server (recorded responses) and
// a fake audio engine, at desktop and phone sizes.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _desktop = Size(1280, 800);
const _phone = Size(400, 800);

/// The stream address of "Paranoid Android" on the default server.
const _paranoidAndroidStream =
    'http://127.0.0.1:4650/api/v1/catalog/tracks/'
    '01a1e33e-1a88-7148-9dac-88ec77e87e56/stream';

void _resize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

class _App {
  final server = FakeServer();
  final engine = FakeEngine();
  late final SharedPreferences preferences;
}

Future<_App> _pumpApp(WidgetTester tester, Size size) async {
  _resize(tester, size);
  addTearDown(tester.view.reset);

  final app = _App();
  SharedPreferences.setMockInitialValues({});
  app.preferences = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        // The real provider calls into the native library, which is not
        // loaded in widget tests.
        coreVersionProvider.overrideWithValue('9.9.9-test'),
        sharedPreferencesProvider.overrideWithValue(app.preferences),
        httpClientProvider.overrideWithValue(app.server.client),
        playbackEngineProvider.overrideWithValue(app.engine),
      ],
      child: const ModuloApp(),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

Future<void> _playParanoidAndroid(WidgetTester tester) async {
  await _openOkComputer(tester);
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

Finder _inRail(String label) => find.descendant(
  of: find.byType(NavigationRail),
  matching: find.text(label),
);

void main() {
  testWidgets('a wide window gets the desktop shell', (tester) async {
    await _pumpApp(tester, _desktop);

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('Previous'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets('a narrow window gets the mobile shell', (tester) async {
    await _pumpApp(tester, _phone);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byTooltip('Previous'), findsNothing);
    expect(find.byType(Slider), findsNothing);
  });

  testWidgets('the library lists the albums on the server', (tester) async {
    await _pumpApp(tester, _desktop);

    expect(find.text('Fixtures'), findsOneWidget);
    expect(find.text('The Placeholders'), findsOneWidget);
    expect(find.text('OK Computer'), findsOneWidget);
    expect(find.text('Radiohead · 1997'), findsOneWidget);
    expect(find.text('Nothing playing'), findsOneWidget);
  });

  testWidgets('an album shows its tracks and which have audio', (tester) async {
    await _pumpApp(tester, _desktop);

    await _openOkComputer(tester);

    expect(find.text('Radiohead · 1997 · Album'), findsOneWidget);
    expect(find.text('Airbag'), findsOneWidget);
    expect(find.text('FLAC  6:24'), findsOneWidget);
    expect(find.text('No audio  4:44'), findsOneWidget);

    ListTile tile(String title) => tester.widget(
      find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
    );
    expect(tile('Paranoid Android').enabled, isTrue);
    expect(tile('Airbag').enabled, isFalse);

    // The last track is below the fold until the list is scrolled.
    await tester.scrollUntilVisible(find.text('The Tourist'), 200);
    expect(find.text('The Tourist'), findsOneWidget);
  });

  testWidgets('back returns from an album to the album list', (tester) async {
    await _pumpApp(tester, _desktop);
    await _openOkComputer(tester);

    await tester.tap(find.byTooltip('Back to albums'));
    await tester.pumpAndSettle();

    expect(find.text('Fixtures'), findsOneWidget);
    expect(find.text('Airbag'), findsNothing);
  });

  testWidgets('tapping a track plays it and shows it in the player', (
    tester,
  ) async {
    final app = await _pumpApp(tester, _desktop);

    await _playParanoidAndroid(tester);

    expect(app.engine.queue.map((url) => url.toString()), [
      _paranoidAndroidStream,
    ]);
    expect(find.text('Nothing playing'), findsNothing);
    // Once in the track list, once in the player.
    expect(find.text('Paranoid Android'), findsNWidgets(2));
    expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('the player pauses, resumes and seeks', (tester) async {
    final app = await _pumpApp(tester, _desktop);
    await _playParanoidAndroid(tester);

    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play'), findsOneWidget);

    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(app.engine.calls, ['pause', 'play']);

    // The track is 6:24 long; tapping the middle of the bar seeks there.
    await tester.tap(find.byType(Slider));
    await tester.pumpAndSettle();
    final seek = app.engine.calls.last;
    expect(seek, startsWith('seek '));
    final milliseconds = int.parse(seek.split(' ').last);
    expect(milliseconds, closeTo(192000, 4000));
  });

  testWidgets('the player shows the position the engine reports', (
    tester,
  ) async {
    final app = await _pumpApp(tester, _desktop);
    await _playParanoidAndroid(tester);

    app.engine.reportPosition(const Duration(minutes: 1, seconds: 5));
    await tester.pumpAndSettle();

    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('6:24'), findsOneWidget);
  });

  testWidgets('a playback failure is shown in the player', (tester) async {
    final app = await _pumpApp(tester, _desktop);
    await _playParanoidAndroid(tester);

    app.engine.reportError('stream unavailable');
    await tester.pumpAndSettle();

    expect(find.text('Could not play: stream unavailable'), findsOneWidget);
  });

  testWidgets('an unreachable server is explained and can be retried', (
    tester,
  ) async {
    _resize(tester, _desktop);
    addTearDown(tester.view.reset);
    final app = _App()..server.unreachable = true;
    SharedPreferences.setMockInitialValues({});
    app.preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          coreVersionProvider.overrideWithValue('9.9.9-test'),
          sharedPreferencesProvider.overrideWithValue(app.preferences),
          httpClientProvider.overrideWithValue(app.server.client),
          playbackEngineProvider.overrideWithValue(app.engine),
        ],
        child: const ModuloApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Could not reach the server at http://127.0.0.1:4650.'),
      findsOneWidget,
    );

    app.server.unreachable = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('OK Computer'), findsOneWidget);
  });

  testWidgets('settings show the connection and remember a new address', (
    tester,
  ) async {
    final app = await _pumpApp(tester, _desktop);
    await tester.tap(_inRail('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Server version 0.1.0'), findsOneWidget);
    expect(find.text('9.9.9-test'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'not an address');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter an address such as http://192.168.1.10:4650'),
      findsOneWidget,
    );
    expect(app.preferences.getString('server_url'), isNull);

    await tester.enterText(find.byType(TextField), 'http://nas.test:9000');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(app.preferences.getString('server_url'), 'http://nas.test:9000');
    expect(app.server.requests.last.toString(), 'http://nas.test:9000/health');
    expect(find.text('Connected'), findsOneWidget);
  });

  testWidgets('on a phone the mini player opens the full controls', (
    tester,
  ) async {
    final app = await _pumpApp(tester, _phone);
    await _playParanoidAndroid(tester);
    expect(find.byTooltip('Previous'), findsNothing);

    // The title appears in the track list and in the mini player below it.
    await tester.tap(find.text('Paranoid Android').last);
    await tester.pumpAndSettle();

    expect(find.text('Radiohead · OK Computer'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(find.byTooltip('Previous'), findsOneWidget);

    // Every control sits in the lower half of the screen, within reach of
    // the thumb of the hand holding the phone.
    final controls = [
      find.byType(Slider),
      find.byTooltip('Previous'),
      find.byTooltip('Pause').last,
      find.byTooltip('Next').last,
    ];
    for (final control in controls) {
      expect(tester.getTopLeft(control).dy, greaterThan(_phone.height / 2));
    }

    await tester.tap(find.byTooltip('Pause').last);
    await tester.pumpAndSettle();
    expect(app.engine.calls, ['pause']);
  });

  testWidgets('the open album survives a resize across the breakpoint', (
    tester,
  ) async {
    await _pumpApp(tester, _desktop);
    await _playParanoidAndroid(tester);

    _resize(tester, _phone);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Airbag'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });
}
