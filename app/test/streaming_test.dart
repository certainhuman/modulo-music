// Playing music at once: songs from a search, and tracks the server has no
// audio for, streamed through a server that can, against a fake one.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// MusicBrainz recordings in `search_tracks.json` and on "OK Computer".
const _karmaPolice = '9e2ad5bc-c6f9-40d2-a36f-3122ee2072a3';
const _karmaPoliceCover = '06b3d902-e913-4ba5-bc65-d1f77c43ed3e';
const _fitterHappier = '5838f978-0822-4e28-874f-e1511324ec3a';
const _fitterHappierTrackId = '01a1e33e-2c29-73f1-82f4-2b4a964c87dc';

const _radiohead = 'Radiohead · on OK Computer · 4:22';
const _cover = 'Pierce the Veil · on The Jaws of Life · 4:28';

/// The row showing [text].
Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile));

/// The title of the song in the row showing [text], to tap it by: its
/// artist and album are links of their own.
Finder _song(String text) =>
    find.descendant(of: _row(text), matching: find.text('Karma Police'));

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ModuloApp)));

PlaybackState _playback(WidgetTester tester) =>
    _container(tester).read(playbackProvider);

/// What the audio engine was given, as paths on the server.
List<String> _queued(TestApp app) => [
  for (final url in app.engine.queue) url.path,
];

Future<TestApp> _searchForSongs(
  WidgetTester tester, {
  bool streaming = true,
}) async {
  final server = FakeServer()..streamingAvailable = streaming;
  final app = await pumpApp(tester, desktop, server: server);
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  await tester.tap(chip('Songs'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), 'karma police');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('from a search', () {
    testWidgets('tapping a song plays it, and the rest of its album follows', (
      tester,
    ) async {
      final app = await _searchForSongs(tester);

      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();

      expect(app.server.listens, [_karmaPolice]);
      // It was already in the library, so it plays as that track.
      expect(
        _queued(app).first,
        '/api/v1/catalog/tracks/$karmaPoliceTrackId/stream',
      );
      expect(app.server.upNextRequests, [_karmaPolice]);
      expect(app.engine.calls, contains('append 6'));
      // The rest stream by recording, as they come.
      expect(_queued(app), hasLength(7));
      expect(_queued(app)[1], '/api/v1/listen/$_fitterHappier/stream');
      // Songs that come from a source as they are played are never fetched
      // ahead of being played.
      expect(
        app.engine.stored.where((url) => url.path.contains('/listen/')),
        isEmpty,
      );
      expect(tester.widget<ListTile>(_row(_radiohead)).selected, isTrue);
      // Nothing else was added, and the search stays where it was.
      expect(app.server.imports, isEmpty);
      expect(find.text(_cover), findsOneWidget);
    });

    testWidgets('a song not in the library is added as a song of its own', (
      tester,
    ) async {
      final app = await _searchForSongs(tester);

      await tester.tap(_song(_cover));
      await tester.pumpAndSettle();

      expect(app.server.listens, [_karmaPoliceCover]);
      expect(_queued(app), [
        '/api/v1/catalog/tracks/listened-$_karmaPoliceCover/stream',
      ]);
      final current = _playback(tester).current!;
      expect(current.track.artist, 'Pierce the Veil');
      expect(current.isUpcoming, isFalse);
      // Nothing is known to come after it.
      expect(
        app.engine.calls.where((call) => call.startsWith('append')),
        isEmpty,
      );
      expect(app.server.imports, isEmpty);
    });

    testWidgets('the songs that follow become real tracks as each starts', (
      tester,
    ) async {
      final app = await _searchForSongs(tester);
      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();

      final waiting = _playback(tester).queue[1];
      expect(waiting.isUpcoming, isTrue);
      expect(waiting.track.title, 'Fitter Happier');
      expect(waiting.albumTitle, 'OK Computer');

      await app.engine.next();
      await tester.pumpAndSettle();

      expect(app.server.listens, [_karmaPolice, _fitterHappier]);
      final current = _playback(tester).current!;
      expect(current.isUpcoming, isFalse);
      expect(current.track.id, _fitterHappierTrackId);
      expect(current.albumTitle, 'OK Computer');
      // Only that one: the rest wait until they start.
      expect(_playback(tester).queue[2].isUpcoming, isTrue);

      // As a real track it can be made a favourite.
      await tester.tap(find.byTooltip('Add to favourites').last);
      await tester.pumpAndSettle();
      expect(app.server.favourites, [_fitterHappierTrackId]);
    });

    testWidgets('a song found can be a favourite before it is played', (
      tester,
    ) async {
      final app = await _searchForSongs(tester);
      final heart = find.descendant(
        of: _row(_radiohead),
        matching: find.byTooltip('Add to favourites'),
      );

      await tester.tap(heart);
      await tester.pumpAndSettle();

      // Added as a song on its own, as playing it would, then hearted.
      expect(app.server.listens, [_karmaPolice]);
      expect(app.server.favourites, hasLength(1));
      expect(
        find.descendant(
          of: _row(_radiohead),
          matching: find.byTooltip('Remove from favourites'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('when what follows cannot be found, the song plays alone', (
      tester,
    ) async {
      final app = await _searchForSongs(tester);
      app.server.upNextBroken = true;

      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();

      expect(_playback(tester).queue, hasLength(1));
      expect(_playback(tester).playing, isTrue);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a song nothing can be found for says why, and what plays '
        'carries on', (tester) async {
      final app = await _searchForSongs(tester);
      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();
      final playing = _queued(app);
      app.server.unstreamable[_karmaPoliceCover] =
          'Nothing on YouTube Music matches this track.';

      await tester.tap(_song(_cover));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not play "Karma Police". '
          'Nothing on YouTube Music matches this track.',
        ),
        findsOneWidget,
      );
      expect(_queued(app), playing);
      expect(_playback(tester).current!.track.artist, 'Radiohead');
      expect(_playback(tester).error, isNull);
      // It was asked about, and nothing was added for it.
      expect(app.server.readyChecks, [_karmaPolice, _karmaPoliceCover]);
      expect(app.server.listens, [_karmaPolice]);
    });

    testWidgets('a song that cannot be started says why', (tester) async {
      final app = await _searchForSongs(tester);
      app.server.musicBrainzBusy = true;

      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();

      expect(app.engine.queue, isEmpty);
      expect(
        find.text(
          'Could not play "Karma Police". '
          'MusicBrainz is busy or rate-limiting requests.',
        ),
        findsOneWidget,
      );
      // It can be tapped again.
      app.server.musicBrainzBusy = false;
      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();
      expect(_queued(app), hasLength(7));
    });

    testWidgets('without streaming, a song is reached through its album', (
      tester,
    ) async {
      final app = await _searchForSongs(tester, streaming: false);

      await tester.tap(_song(_radiohead));
      await tester.pumpAndSettle();

      expect(app.server.listens, isEmpty);
      expect(app.engine.queue, isEmpty);
      expect(inHeader('Radiohead · 1997'), findsOneWidget);
    });
  });

  group('in the library', () {
    Future<TestApp> openOkComputer(WidgetTester tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final app = await pumpApp(tester, desktop, server: server);
      await tester.tap(find.text('OK Computer'));
      await tester.pumpAndSettle();
      return app;
    }

    testWidgets('tracks without audio stream, and say so', (tester) async {
      final app = await openOkComputer(tester);

      expect(trackShowing(Availability.streams, '4:44'), findsOneWidget);
      expect(trackStatus('No audio  4:44'), findsNothing);
      expect(tester.widget<ListTile>(_row('Airbag')).enabled, isTrue);

      await tester.tap(find.text('Airbag'));
      await tester.pumpAndSettle();

      // The whole album is queued, the server streaming what it has not got.
      expect(_queued(app), hasLength(12));
      expect(
        _queued(app).first,
        '/api/v1/catalog/tracks/$airbagTrackId/stream',
      );
      expect(_playback(tester).current!.track.title, 'Airbag');
    });

    testWidgets('a track failing to open early is not shown as a failure', (
      tester,
    ) async {
      final app = await openOkComputer(tester);
      await tester.tap(find.text('Airbag'));
      await tester.pumpAndSettle();

      // The engine opens the next track ahead of time, and that can fail
      // while the server is still finding it.
      app.engine.reportError('Failed to open ${app.engine.queue[1]}.');
      await tester.pumpAndSettle();

      expect(_playback(tester).error, isNull);
      expect(find.textContaining('Could not play'), findsNothing);

      // What is playing failing is shown, without the address.
      app.engine.reportError('Failed to open ${app.engine.queue[0]}.');
      await tester.pumpAndSettle();
      expect(
        find.text('Could not play: The server could not send it.'),
        findsOne,
      );
    });

    testWidgets('a track the server cannot stream says why, until another '
        'plays', (tester) async {
      final app = await openOkComputer(tester);
      app.server.unstreamable[airbagTrackId] =
          'Nothing on YouTube Music matches this track.';
      await tester.tap(find.text('Airbag'));
      await tester.pumpAndSettle();

      // The engine only says it could not open the address.
      app.engine.reportError('Failed to open ${app.engine.queue[0]}.');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not play: Nothing on YouTube Music matches this track.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('http'), findsNothing);

      // The engine moves on to the next, which plays.
      await app.engine.next();
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not play'), findsOneWidget);
      app.engine.reportPosition(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not play'), findsNothing);
      expect(_playback(tester).current!.track.title, 'Paranoid Android');
    });

    testWidgets('offline, they cannot be played', (tester) async {
      await openOkComputer(tester);

      _container(tester).read(onlineProvider.notifier).set(online: false);
      await tester.pumpAndSettle();

      expect(trackStatus('No audio  4:44'), findsOneWidget);
      expect(tester.widget<ListTile>(_row('Airbag')).enabled, isFalse);
    });

    testWidgets('favourites without audio stream too', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      server.favourites.add(airbagTrackId);
      final app = await pumpApp(tester, desktop, server: server);
      await tester.tap(
        find.descendant(
          of: find.byType(ChoiceChip),
          matching: find.text('Playlists'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Favourite songs'));
      await tester.pumpAndSettle();

      expect(mark(Availability.streams), findsOneWidget);
      expect(tester.widget<ListTile>(_row('Airbag')).enabled, isTrue);
      await tester.tap(find.text('Airbag'));
      await tester.pumpAndSettle();
      expect(_queued(app), ['/api/v1/catalog/tracks/$airbagTrackId/stream']);
    });
  });
}
