// Looking at albums that are not in the library, without adding them: from
// a search and from Discover, playing them where the server can stream, and
// adding them from there.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// "Creep", the second track of "Pablo Honey", by its recording.
const _creep = '70595637-9310-45f2-a266-58f8de4874a7';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

/// Searches for albums and opens "Pablo Honey", which is not in the library.
Future<TestApp> _lookAtPabloHoney(
  WidgetTester tester, {
  bool streaming = false,
}) async {
  final server = FakeServer()..streamingAvailable = streaming;
  final app = await pumpApp(tester, desktop, server: server);
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tester.tap(chip('Albums'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), 'radiohead');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Pablo Honey'));
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('from a search', () {
    testWidgets('an album not in the library can be looked at as it is', (
      tester,
    ) async {
      final app = await _lookAtPabloHoney(tester);

      expect(app.server.previews, [pabloHoneyMusicbrainzId]);
      expect(inHeader('Radiohead · 1993'), findsOneWidget);
      expect(find.text('You'), findsOneWidget);
      expect(find.text('Creep'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Add to library'), findsOne);
      // Nothing was added.
      expect(app.server.imports, isEmpty);

      // Back to the results, as they were.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Pablo Honey'), findsOneWidget);
      expect(find.text('OK Computer'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'radiohead',
      );
    });

    testWidgets('its tracks stream, the album from the one tapped', (
      tester,
    ) async {
      final app = await _lookAtPabloHoney(tester, streaming: true);
      expect(trackShowing(Availability.streams, '3:57'), findsOneWidget);

      await tester.tap(find.text('Creep'));
      await tester.pumpAndSettle();

      final queue = app.engine.queue.map((url) => url.path).toList();
      expect(queue, hasLength(12));
      expect(queue[1], '/api/v1/listen/$_creep/stream');
      expect(_playback(tester).index, 1);
      // Added as a song on its own as it starts, and shown as playing.
      expect(app.server.listens, [_creep]);
      expect(_playback(tester).current!.isUpcoming, isFalse);
      expect(_playback(tester).current!.albumTitle, 'Pablo Honey');
      expect(tester.widget<ListTile>(_row('Creep')).selected, isTrue);
      // The album was not added.
      expect(app.server.imports, isEmpty);
    });

    testWidgets('a track the server cannot stream says why, and nothing '
        'changes', (tester) async {
      final app = await _lookAtPabloHoney(tester, streaming: true);
      app.server.unstreamable[_creep] =
          'Nothing on YouTube Music matches this track.';

      await tester.tap(find.text('Creep'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not play "Creep". '
          'Nothing on YouTube Music matches this track.',
        ),
        findsOneWidget,
      );
      expect(app.engine.queue, isEmpty);
      expect(app.server.listens, isEmpty);
    });

    testWidgets('without streaming its tracks cannot play, but it can be '
        'added, and becomes the library\'s', (tester) async {
      final app = await _lookAtPabloHoney(tester);
      expect(trackStatus('No audio  3:57'), findsOneWidget);
      expect(tester.widget<ListTile>(_row('Creep')).enabled, isFalse);
      expect(find.byTooltip('Album options'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Add to library'));
      await tester.pumpAndSettle();
      expect(app.server.imports, [pabloHoneyMusicbrainzId]);

      // The library's page for it, in its place.
      expect(find.text('Add to library'), findsNothing);
      expect(find.byTooltip('Album options'), findsOneWidget);
      expect(inHeader('Radiohead · 1993'), findsOneWidget);
      expect(trackStatus('No audio  3:57'), findsOneWidget);
      // And going back leads to the results it was opened from.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(_row('Pablo Honey'), findsOneWidget);
    });

    testWidgets('an album that cannot be looked up says why', (tester) async {
      final server = FakeServer();
      final app = await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'karma police');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(chip('Songs'));
      await tester.pumpAndSettle();
      // Without streaming, a song is reached through its album, here one
      // MusicBrainz is busy with.
      server.musicBrainzBusy = true;

      await tester.tap(
        find.text('Pierce the Veil · on The Jaws of Life · 4:28'),
      );
      await tester.pumpAndSettle();

      expect(app.server.previews, hasLength(1));
      expect(find.textContaining('MusicBrainz is busy'), findsOneWidget);
      server.musicBrainzBusy = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(app.server.previews, hasLength(2));
    });
  });

  group('from Home', () {
    Map<String, dynamic> suggestions() => {
      'sections': [
        {
          'kind': 'similar_artists',
          'title': 'Artists like Radiohead',
          'albums': [
            {
              'catalog_id': null,
              'musicbrainz_id': pabloHoneyMusicbrainzId,
              'title': 'Pablo Honey',
              'artist': 'Radiohead',
              'year': '1993',
              'playable': false,
            },
          ],
        },
      ],
    };

    testWidgets('a suggestion not in the library is looked at there', (
      tester,
    ) async {
      final server = FakeServer()..recommendations = suggestions();
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Pablo Honey'));
      await tester.pumpAndSettle();

      expect(server.previews, [pabloHoneyMusicbrainzId]);
      expect(find.text('Creep'), findsOneWidget);
      // Still in Discover, and other sections are as they were.
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      expect(find.text('Find music to add'), findsOneWidget);
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Creep'), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Artists like Radiohead'), findsOneWidget);
      expect(server.imports, isEmpty);
    });

    testWidgets('offline, a preview stays but nothing on it can be done', (
      tester,
    ) async {
      final server = FakeServer()
        ..recommendations = suggestions()
        ..streamingAvailable = true;
      await pumpApp(tester, desktop, server: server);
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pablo Honey'));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(_row('Creep')).enabled, isTrue);

      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      expect(find.text('Creep'), findsOneWidget);
      expect(tester.widget<ListTile>(_row('Creep')).enabled, isFalse);
      expect(find.text('Add to library'), findsNothing);
    });
  });
}
