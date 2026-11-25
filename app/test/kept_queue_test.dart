// The queue as the app last had it comes back, paused, when it starts
// again, for the account that left it.

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/playback/kept_queue.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';

import 'support/app_harness.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

/// Plays "Paranoid Android", the one track of "OK Computer" with audio,
/// gets 42 seconds into it, pauses, and waits for the queue to be kept.
Future<Json> _playAndKeep(WidgetTester tester, TestApp app) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
  app.engine.reportPosition(const Duration(seconds: 42));
  await _container(tester).read(playbackProvider.notifier).pause();
  await tester.pump(KeptQueue.settle);
  await tester.pumpAndSettle();
  final kept = app.offline.documents[KeptQueue.document];
  expect(kept, isNotNull);
  return kept!;
}

/// Closes the app, so that the next [pumpApp] starts it afresh.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('comes back paused, where it was', (tester) async {
    final first = await pumpApp(tester, desktop);
    final kept = await _playAndKeep(tester, first);
    expect(kept['user_id'], 'user-1');
    expect(kept['server'], '$defaultServer');

    // The app starts again on this device.
    await _close(tester);
    final again = await pumpApp(
      tester,
      desktop,
      prepare: (app) => app.offline.writeDocument(KeptQueue.document, kept),
    );

    final playback = _playback(tester);
    expect(playback.current?.track.title, 'Paranoid Android');
    expect(playback.playing, isFalse);
    expect(again.engine.openedAt, const Duration(seconds: 42));
    // The other devices are told of it, not of an empty queue first.
    final told = again.server.devices.states;
    expect(told, isNotEmpty);
    expect(told.first['queue'], hasLength(1));
    expect(told.first['position_ms'], 42000);
    expect(told.first['playing'], isFalse);
  });

  testWidgets('left by another account does not come back', (tester) async {
    final first = await pumpApp(tester, desktop);
    final kept = {...await _playAndKeep(tester, first), 'user_id': 'user-2'};

    await _close(tester);
    final again = await pumpApp(
      tester,
      desktop,
      prepare: (app) => app.offline.writeDocument(KeptQueue.document, kept),
    );

    expect(_playback(tester).queue, isEmpty);
    expect(again.offline.documents, isNot(contains(KeptQueue.document)));
  });

  testWidgets('goes with whoever signs out', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playAndKeep(tester, app);

    await _container(tester).read(sessionProvider.notifier).signOut();
    await tester.pumpAndSettle();
    await tester.pump(KeptQueue.settle);

    expect(app.offline.documents, isNot(contains(KeptQueue.document)));
  });

  testWidgets('cleared, is not kept', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playAndKeep(tester, app);

    await _container(tester).read(playbackProvider.notifier).stop();
    await tester.pump(KeptQueue.settle);

    expect(app.offline.documents, isNot(contains(KeptQueue.document)));
  });
}
