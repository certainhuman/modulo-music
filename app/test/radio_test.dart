// "Start radio" from a song, an album, an artist and a playlist; what the
// player and the queue say while it plays; and the setting that keeps music
// going once the queue is done.

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// What plays, even with the full player over the shell.
PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

/// The menu button of the row showing [title].
Finder _rowMenu(String title) => find
    .descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(TrackRow)),
      matching: find.byTooltip('More'),
    )
    .first;

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String entry) async {
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a song\'s menu starts radio from it', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openOkComputer(tester);

    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'track',
      'id': paranoidAndroidTrackId,
    });
    final playback = _playback(tester);
    expect(playback.radio?.title, 'Paranoid Android');
    expect(playback.current?.track.title, 'Paranoid Android');
    expect(playback.upNext.map((item) => item.track.title), ['Night Drive']);
  });

  testWidgets('an album\'s menu starts radio from it', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openOkComputer(tester);

    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'album',
      'id': okComputerAlbumId,
    });
    expect(_playback(tester).radio?.title, 'OK Computer');
  });

  testWidgets('a playlist\'s menu starts radio from it', (tester) async {
    final server = FakeServer();
    final playlist = server.addPlaylist('Late', [nightDriveTrackId]).id;
    final app = await pumpApp(tester, desktop, server: server);
    await tester.tap(chip('Playlists'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Late'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Playlist options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(app.server.radioRequests.single['seed'], {
      'kind': 'playlist',
      'id': playlist,
    });
  });

  testWidgets('offline, there is no radio to start', (tester) async {
    await pumpApp(tester, desktop);
    await _openOkComputer(tester);
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
        .read(onlineProvider.notifier)
        .set(online: false);
    await tester.pumpAndSettle();

    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    final entry = tester.widget<PopupMenuItem<VoidCallback>>(
      find.ancestor(
        of: find.text('Start radio'),
        matching: find.byType(PopupMenuItem<VoidCallback>),
      ),
    );
    expect(entry.enabled, isFalse);
  });

  testWidgets('radio that finds nothing says so', (tester) async {
    final server = FakeServer()..radioBroken = true;
    await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);
    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    expect(find.textContaining('ListenBrainz'), findsOneWidget);
    expect(_playback(tester).radio, isNull);
  });

  testWidgets('the player says it plays radio, and the queue can stop it', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await _openOkComputer(tester);
    await tester.tap(_rowMenu('Paranoid Android'));
    await tester.pumpAndSettle();
    await _choose(tester, 'Start radio');

    await tester.tap(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.byTooltip('Open the player'),
      ),
    );
    await tester.pumpAndSettle();
    final player = find.byType(FullPlayer);
    expect(
      find.descendant(of: player, matching: find.text('PLAYING FROM RADIO')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: player,
        matching: find.text('Radio · based on Paranoid Android'),
      ),
      findsOneWidget,
    );

    // Pointing at the player's new menu keeps the accessibility tree whole.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      tester.getCenter(
        find.descendant(of: player, matching: find.byTooltip('More')),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await mouse.moveTo(const Offset(5, 400));
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(of: player, matching: find.text('Stop')));
    await tester.pumpAndSettle();
    expect(_playback(tester).radio, isNull);
    expect(
      find.descendant(of: player, matching: find.text('PLAYING FROM ALBUM')),
      findsOneWidget,
    );
  });

  testWidgets('autoplay is a setting, on until turned off', (tester) async {
    final app = await pumpApp(tester, desktop);
    await openSettings(tester);
    final setting = find.widgetWithText(
      SwitchListTile,
      'Keep playing similar music',
    );
    await scrollTo(tester, setting);
    expect(tester.widget<SwitchListTile>(setting).value, isTrue);

    await tester.tap(setting);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    expect(app.preferences.getBool('autoplay'), isFalse);
    expect(
      ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
          .read(autoplayProvider),
      isFalse,
    );
  });
}
