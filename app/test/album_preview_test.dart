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
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/widgets/collection_page.dart';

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
  await tapChip(tester, 'Albums');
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
      expect(find.byTooltip('Add to your library'), findsOne);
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

    testWidgets('a track that could not be added as it started says so where '
        'its lyrics would be, and is added on trying again', (tester) async {
      final app = await _lookAtPabloHoney(tester, streaming: true);
      app.server.listenBusy = true;
      await tester.tap(find.text('Creep'));
      await tester.pumpAndSettle();
      expect(_playback(tester).current!.isUpcoming, isTrue);

      ProviderScope.containerOf(tester.element(find.byType(ModuloApp)))
          .read(rightPanelsProvider.notifier)
          .show(RightPanel.lyrics);
      await tester.pumpAndSettle();
      expect(find.text("Couldn't add this song"), findsOneWidget);

      app.server.listenBusy = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(_playback(tester).current!.isUpcoming, isFalse);
      expect(find.text("Couldn't add this song"), findsNothing);
    });

    testWidgets('its row plays it from the start, or shuffled, without '
        'adding it', (tester) async {
      final app = await _lookAtPabloHoney(tester, streaming: true);
      Finder inHeader(Finder finder) =>
          find.descendant(of: find.byType(CollectionHeader), matching: finder);

      await tester.tap(find.byTooltip('Play Pablo Honey'));
      await tester.pumpAndSettle();
      expect(app.engine.queue, hasLength(12));
      expect(_playback(tester).index, 0);
      expect(_playback(tester).current!.albumTitle, 'Pablo Honey');
      expect(find.byTooltip('Pause Pablo Honey'), findsOneWidget);

      await tester.tap(inHeader(find.byTooltip('Shuffle')));
      await tester.pumpAndSettle();
      expect(app.engine.queue, hasLength(12));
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
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('Play Pablo Honey'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );

      await tester.tap(find.byTooltip('Add to your library'));
      await tester.pumpAndSettle();
      expect(app.server.imports, [pabloHoneyMusicbrainzId]);

      // The library's page for it, in its place.
      expect(find.byTooltip('Add to your library'), findsNothing);
      expect(find.byTooltip('Remove from your library'), findsOneWidget);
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
      await tapChip(tester, 'Songs');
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
      // Other sections are as they were; Home, chosen again, is its own
      // page.
      await tester.tap(inNavigation('Search'));
      await tester.pumpAndSettle();
      expect(find.text('Find music to add'), findsOneWidget);
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Creep'), findsNothing);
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
