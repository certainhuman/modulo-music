// What the system's media buttons do once the queue has played to its end:
// Pause leaves it there, and Play starts it again from its first song.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/system/system_media_session.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

void main() {
  testWidgets('Pause on a queue that has played to its end leaves it there, '
      'and Play starts it again from its first song', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 3);
    final system = FakeSystemMediaSession();
    final app = await pumpApp(
      tester,
      phone,
      server: server,
      overrides: [systemMediaSessionProvider.overrideWithValue(system)],
    );

    // The album's last two songs, heard to the end.
    final detail = await _container(tester)
        .read(libraryRepositoryProvider)
        .album(album);
    await _container(tester)
        .read(playbackProvider.notifier)
        .playAlbum(detail, startTrackId: '$album-song-2');
    await tester.pumpAndSettle();
    app.engine.finishTrack();
    await tester.pumpAndSettle();
    app.engine
      ..reportDuration(const Duration(minutes: 3))
      ..reportPosition(const Duration(minutes: 2, seconds: 59))
      ..finishQueue();
    await tester.pumpAndSettle();
    expect(_playback(tester).current?.track.title, 'Song 003');
    expect(_playback(tester).playing, isFalse);
    expect(system.published.last?.playing, isFalse);

    // Pause, as a headset or a car sends it, leaves it as it is.
    final before = app.engine.calls.length;
    system.send(const Pause());
    await tester.pumpAndSettle();
    expect(app.engine.calls.skip(before), ['pause']);
    expect(_playback(tester).current?.track.title, 'Song 003');
    expect(_playback(tester).playing, isFalse);
    expect(system.published.last?.title, 'Song 003');
    expect(system.published.last?.playing, isFalse);
    expect(find.text('Song 003'), findsWidgets);

    // Play starts it again, from the first song of the queue.
    system.send(const Play());
    await tester.pumpAndSettle();
    expect(_playback(tester).index, 0);
    expect(_playback(tester).current?.track.title, 'Song 001');
    expect(_playback(tester).playing, isTrue);
    expect(system.published.last?.title, 'Song 001');
    expect(system.published.last?.playing, isTrue);
    expect(system.published.last?.position, Duration.zero);
    expect(find.text('Song 001'), findsWidgets);
  });
}
