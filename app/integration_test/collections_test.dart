// Favourites and playlists against a real Modulo server.
//
// It needs a running test server (see `support/sign_in.dart`) whose first
// album has at least two playable tracks, and it is skipped unless the
// server's address is given:
//
//   flutter test integration_test/collections_test.dart -d windows \
//     --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650
//
// It makes a favourite and a playlist for the test account and removes both
// again, so it leaves the server as it found it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

/// Long enough for a menu or dialog to finish growing into place. Until it
/// has, what is in it is on screen but cannot be pressed.
const _settle = Duration(milliseconds: 500);

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Finder _inRow(String title, Finder what) =>
    find.descendant(of: _row(title), matching: what);

/// The titles of the rows on screen, top to bottom.
List<String?> _titles(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    (tile.title! as Text).data,
];

/// Switches the library to one of its lists, or opens the favourites,
/// which are first among the playlists.
Future<void> _show(WidgetTester tester, String view) async {
  // Back to the lists from whatever is open on top of them.
  while (shown(find.byTooltip('Back'))) {
    await tester.tap(find.byTooltip('Back'));
    await tester.pump(_settle);
  }
  await tester.tap(
    find.descendant(
      of: find.byWidgetPredicate((widget) => widget is SegmentedButton),
      matching: find.text(view == 'Favourites' ? 'Playlists' : view),
    ),
  );
  await tester.pump();
  if (view == 'Favourites') {
    await waitFor(
      tester,
      'the favourites among the playlists',
      () => shown(find.text('Favourite songs')),
    );
    await tester.tap(find.text('Favourite songs'));
    await tester.pump();
  }
}

/// Opens the menu at the end of the row showing [title] and picks [item].
Future<void> _chooseFromMenu(
  WidgetTester tester,
  String title,
  String item,
) async {
  await tester.tap(_inRow(title, find.byTooltip('More')).first);
  await waitFor(tester, 'the menu', () => shown(find.text(item)));
  await tester.pump(_settle);
  await tester.tap(find.text(item));
  await waitFor(tester, 'the menu to close', () => !shown(find.text(item)));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'keeps favourites and a playlist on the server and plays from them',
    skip: _server.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            coreVersionProvider.overrideWithValue('not loaded'),
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      PlaybackState playback() => container.read(playbackProvider);
      Duration position() =>
          container.read(playbackPositionProvider).value ?? Duration.zero;

      // Open the first album and note its first two tracks.
      await openFirstAlbum(tester);
      await waitFor(
        tester,
        'the track list',
        () => find.byType(ListTile).evaluate().length >= 2,
      );
      final [first!, second!, ...] = _titles(tester);

      // Favourite the first from its row.
      await tester.tap(_inRow(first, find.byTooltip('Add to favourites')));
      await waitFor(
        tester,
        'the heart to fill',
        () => shown(_inRow(first, find.byTooltip('Remove from favourites'))),
      );

      // Put the second, then the first, into a playlist made on the spot.
      final name = 'Test mix ${DateTime.now().millisecondsSinceEpoch}';
      await _chooseFromMenu(tester, second, 'Add to playlist');
      await waitFor(
        tester,
        'the sheet',
        () => shown(find.text('New playlist')),
      );
      await tester.tap(find.text('New playlist'));
      await waitFor(
        tester,
        'the name dialog',
        () => shown(find.widgetWithText(TextField, 'Name')),
      );
      await tester.enterText(find.widgetWithText(TextField, 'Name'), name);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await waitFor(
        tester,
        'the second track to be added',
        () => shown(find.text('Added "$second" to "$name".')),
      );
      await _chooseFromMenu(tester, first, 'Add to playlist');
      await waitFor(tester, 'the sheet', () => shown(find.text(name)));
      await tester.tap(find.text(name));
      await waitFor(
        tester,
        'the first track to be added',
        () => shown(find.text('Added "$first" to "$name".')),
      );
      await saveScreenshot(tester, 'collections-1-album');

      // The favourite is in the list of them.
      await tester.tap(find.byTooltip('Back'));
      await waitFor(tester, 'the library', () => shown(find.text('Playlists')));
      await _show(tester, 'Favourites');
      await waitFor(tester, 'the favourite', () => shown(_row(first)));
      expect(_titles(tester), [first]);
      await saveScreenshot(tester, 'collections-2-favourites');

      // The playlist holds both, in the order they were added.
      await _show(tester, 'Playlists');
      await waitFor(tester, 'the playlist', () => shown(_row(name)));
      expect(_inRow(name, find.text('2 tracks')), findsOneWidget);
      await tester.tap(_row(name));
      await waitFor(
        tester,
        'the playlist to open',
        () =>
            shown(find.byTooltip('Back')) &&
            find.byType(ListTile).evaluate().length == 2,
      );
      expect(_titles(tester), [second, first]);

      // Drag the last above the first.
      await tester.drag(
        find.byTooltip('Drag to move').last,
        const Offset(0, -400),
      );
      await waitFor(
        tester,
        'the new order',
        () => _titles(tester).firstOrNull == first,
      );
      // Let the server's answer replace what was dragged.
      await tester.pump(const Duration(seconds: 1));
      expect(_titles(tester), [first, second]);
      await saveScreenshot(tester, 'collections-3-playlist');

      // Play the playlist from its first track.
      await tester.tap(_row(first));
      await waitFor(
        tester,
        'playback to start and advance',
        () => playback().playing && position() > const Duration(seconds: 1),
      );
      expect(playback().queue.map((item) => item.track.title), [first, second]);
      expect(playback().current!.track.title, first);
      // The player shows it as the favourite it is.
      expect(
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byTooltip('Remove from favourites'),
        ),
        findsOneWidget,
      );
      await saveScreenshot(tester, 'collections-4-playing');
      await tester.tap(find.byTooltip('Pause'));
      await waitFor(tester, 'playback to pause', () => !playback().playing);

      // Tidy up: empty and delete the playlist, and drop the favourite.
      await _chooseFromMenu(tester, second, 'Remove from this playlist');
      await waitFor(
        tester,
        'the track to leave the playlist',
        () => find.byType(ListTile).evaluate().length == 1,
      );
      await tester.tap(find.byTooltip('Playlist options'));
      await waitFor(tester, 'the options', () => shown(find.text('Delete')));
      await tester.pump(_settle);
      await tester.tap(find.text('Delete'));
      await waitFor(
        tester,
        'the question',
        () => shown(find.text('Delete "$name"?')),
      );
      await tester.pump(_settle);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await waitFor(
        tester,
        'the playlist to be gone',
        () => shown(find.text('New playlist')) && !shown(find.text(name)),
      );

      await _show(tester, 'Favourites');
      await waitFor(tester, 'the favourite', () => shown(_row(first)));
      await tester.tap(_inRow(first, find.byTooltip('Remove from favourites')));
      await waitFor(
        tester,
        'the favourites to be empty',
        () => shown(find.text('No favourites yet')),
      );
    },
  );
}
