// What moves with the music (the seek bar and its time, the lyrics, the
// visualizer) keeps to the sound as it is heard: here, where the engine
// says exactly where its sound is, and on a device controlled, where it
// says it was when.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

/// Where what is drawn has it now.
Duration _drawn(WidgetTester tester) {
  final container = _container(tester);
  return container
      .read(playbackClockProvider)
      .positionAt(container.read(steadyClockProvider)());
}

void main() {
  testWidgets('here, what is drawn keeps to the sound heard, not to what '
      'the engine says as it plays, and a jump counts at once', (tester) async {
    final app = await pumpApp(tester, desktop);
    final engine = app.engine..soundClock = () => tester.binding.clock.now();
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    // As the player shows it.
    final shown = _container(tester)
        .listen(playbackPositionProvider, (_, _) {});
    addTearDown(shown.close);

    // The engine says where it is, as libmpv does, a while after.
    for (var step = 0; step < 30; step++) {
      await tester.pump(const Duration(milliseconds: 70));
      final heard = (await engine.sounding())!;
      engine.reportPosition(heard - const Duration(milliseconds: 60));
    }
    var heard = (await engine.sounding())!;
    expect(
      (_drawn(tester) - heard).inMicroseconds.abs(),
      lessThan(1000),
      reason: 'drawn as heard',
    );
    final bar = _container(tester).read(playbackPositionProvider).value!;
    expect(heard - bar, lessThanOrEqualTo(const Duration(milliseconds: 50)));
    expect(heard - bar, greaterThanOrEqualTo(Duration.zero));

    // Sought: drawn there at once.
    await engine.seek(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 1));
    heard = (await engine.sounding())!;
    expect((_drawn(tester) - heard).inMicroseconds.abs(), lessThan(1000));
    expect(
      _container(tester).read(playbackPositionProvider).value,
      const Duration(minutes: 2),
    );
  });

  testWidgets('an engine that cannot say where its sound is, as in a web '
      'browser, is drawn by what it says as it plays, as ever', (tester) async {
    final app = await pumpApp(tester, desktop);
    await tester.tap(find.text('OK Computer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    app.engine.reportPosition(const Duration(seconds: 42));
    await tester.pump();
    expect(
      _container(tester).read(playbackPositionProvider).value,
      const Duration(seconds: 42),
    );
    expect(_drawn(tester), const Duration(seconds: 42));
  });

  testWidgets("a device controlled is drawn where it is heard there, by its "
      'own word, as the clocks come to be known better', (tester) async {
    final server = FakeServer()
      ..devices.clock = (() => tester.binding.clock.now())
      // Its word on its time 40 ms old by the time it is read, as the
      // round trips after it find.
      ..devices.welcomeTakes = const Duration(milliseconds: 40);
    final began = tester.binding.clock.now();
    server.devices.setDevice(
      'pc',
      name: 'studio-pc',
      state: {
        ...fakePlayerState(positionMs: 30000),
        'position_at_us': began.microsecondsSinceEpoch,
      },
    );
    await pumpApp(tester, desktop, server: server);
    final container = _container(tester);
    await container
        .read(deviceMovesProvider)
        .control(container.read(devicesProvider).devices['pc']!);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    final there =
        const Duration(seconds: 30) +
        tester.binding.clock.now().difference(began);
    expect((_drawn(tester) - there).inMicroseconds.abs(), lessThan(1000));
  });
}
