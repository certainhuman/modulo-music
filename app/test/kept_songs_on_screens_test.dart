// Songs kept ahead of playing count as on the device wherever a screen
// decides what can be played without the server, as downloads do.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/playable_now.dart';
import 'package:modulo/playback/playback_controller.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

void main() {
  testWidgets('offline, a song kept to play next is not grayed, and its '
      'album is listed, though nothing of it is downloaded', (tester) async {
    final server = FakeServer();
    final album = server.addLongAlbum(title: 'Tapes', count: 8);
    await pumpApp(tester, desktop, server: server, keepUpcomingSongs: true);
    final container = _container(tester);
    final detail = await container.read(libraryRepositoryProvider).album(album);
    await container
        .read(playbackProvider.notifier)
        .playAlbum(detail, startTrackId: '$album-song-1');
    await tester.pumpAndSettle();
    expect(container.read(downloadsProvider).saved, isEmpty);

    server.unreachable = true;
    container.read(onlineProvider.notifier).set(online: false);
    await tester.pumpAndSettle();

    final playable = container.read(playableNowProvider);
    expect(playable.server, isFalse);
    // The one playing and the five after it are kept; the rest are not.
    expect(playable.track('$album-song-2'), isTrue);
    expect(playable.track('$album-song-6'), isTrue);
    expect(playable.track('$album-song-7'), isFalse);
    expect(playable.album(album), isTrue);
    // The library lists only what is on the device offline: it is.
    expect(find.text('Tapes'), findsWidgets);
    expect(find.text('No downloads'), findsNothing);
  });
}
