// Drives the real app widgets against a fake server (recorded responses) and
// a fake audio engine, at desktop and phone sizes.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/track_row.dart';

import 'package:modulo/shell/sidebar.dart';

import 'package:modulo/shell/seek_bar.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// The stream address of "Paranoid Android" on the default server.
const _paranoidAndroidStream =
    'http://127.0.0.1:4650/api/v1/catalog/tracks/'
    '01a1e33e-1a88-7148-9dac-88ec77e87e56/stream';

Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
}

Future<void> _playParanoidAndroid(WidgetTester tester) async {
  await _openOkComputer(tester);
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a wide window gets the desktop shell', (tester) async {
    await pumpApp(tester, desktop);

    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('Previous'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider)),
      findsOneWidget,
    );
  });

  testWidgets('a narrow window gets the mobile shell', (tester) async {
    await pumpApp(tester, phone);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);
    expect(find.byTooltip('Previous'), findsNothing);
    expect(
      find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider)),
      findsNothing,
    );
  });

  testWidgets('the library lists the albums on the server', (tester) async {
    await pumpApp(tester, desktop);

    expect(find.text('Fixtures'), findsOneWidget);
    expect(find.text('The Placeholders'), findsOneWidget);
    expect(find.text('OK Computer'), findsOneWidget);
    expect(find.text('Radiohead'), findsOneWidget);
    expect(find.text('Nothing playing'), findsOneWidget);
  });

  testWidgets('on a phone, a track leaves its format to its mark, and opens '
      'its menu when held, with no button for it', (tester) async {
    await pumpApp(tester, phone);
    await _openOkComputer(tester);

    expect(find.text('FLAC'), findsNothing);
    expect(find.byTooltip('On your server · FLAC'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(TrackRow),
        matching: find.byTooltip('More'),
      ),
      findsNothing,
    );
    expect(
      tester.getSemantics(find.text('Paranoid Android')),
      isSemantics(hasLongPressAction: true),
    );

    await tester.longPress(find.text('Paranoid Android'));
    await tester.pumpAndSettle();
    expect(find.text('Go to artist'), findsOneWidget);
  });

  testWidgets('an album shows its tracks and which have audio', (tester) async {
    await pumpApp(tester, desktop);

    await _openOkComputer(tester);

    expect(inHeader('Radiohead · 1997'), findsOneWidget);
    expect(find.text('Airbag'), findsOneWidget);
    expect(trackStatus('FLAC  6:24'), findsOneWidget);
    expect(trackStatus('No audio  4:44'), findsOneWidget);

    ListTile tile(String title) => tester.widget(
      find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
    );
    expect(tile('Paranoid Android').enabled, isTrue);
    expect(tile('Airbag').enabled, isFalse);

    // The last track is below the fold until the list is scrolled.
    await tester.scrollUntilVisible(
      find.text('The Tourist'),
      200,
      scrollable: pageList,
    );
    expect(find.text('The Tourist'), findsOneWidget);
  });

  testWidgets('back returns from an album to the album list', (tester) async {
    await pumpApp(tester, desktop);
    await _openOkComputer(tester);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Fixtures'), findsOneWidget);
    expect(find.text('Airbag'), findsNothing);
  });

  testWidgets('tapping a track plays it and shows it in the player', (
    tester,
  ) async {
    final app = await pumpApp(
      tester,
      desktop,
      server: FakeServer()..pinEverything = true,
    );

    await _playParanoidAndroid(tester);

    expect(app.engine.queue.map((url) => url.toString()), [
      _paranoidAndroidStream,
    ]);
    // The audio is fetched as whoever is signed in.
    expect(app.engine.headers, {
      'Authorization': 'Bearer ${FakeServer.adminToken}',
    });
    expect(find.text('Nothing playing'), findsNothing);
    // Once in the track list, once in the player.
    expect(find.text('Paranoid Android'), findsNWidgets(2));
    // On its row, and on its album in the sidebar.
    expect(find.byType(PlayingMark), findsNWidgets(2));
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('the player pauses, resumes and seeks', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);

    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play'), findsOneWidget);

    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(app.engine.calls, ['pause', 'play']);

    // The track is 6:24 long; tapping the middle of the bar seeks there.
    await tester.tap(
      find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider)),
    );
    await tester.pumpAndSettle();
    final seek = app.engine.calls.last;
    expect(seek, startsWith('seek '));
    final milliseconds = int.parse(seek.split(' ').last);
    expect(milliseconds, closeTo(192000, 4000));
  });

  testWidgets('the player shows the position the engine reports', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);

    app.engine.reportPosition(const Duration(minutes: 1, seconds: 5));
    await tester.pumpAndSettle();

    expect(find.text('1:05'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: find.text('6:24'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a playback failure is shown in the player', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);

    app.engine.reportError('stream unavailable');
    await tester.pumpAndSettle();

    expect(find.text('Could not play: stream unavailable'), findsOneWidget);
  });

  testWidgets('on a phone the mini player opens the full controls', (
    tester,
  ) async {
    final app = await pumpApp(tester, phone);
    await _playParanoidAndroid(tester);
    expect(find.byTooltip('Previous'), findsNothing);

    // The title appears in the track list and in the mini player below it.
    await tester.tap(find.text('Paranoid Android').last);
    await tester.pumpAndSettle();

    expect(find.text('Radiohead · OK Computer'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider)),
      findsOneWidget,
    );
    expect(find.byTooltip('Previous'), findsOneWidget);

    // Every control sits in the lower half of the screen, within reach of
    // the thumb of the hand holding the phone.
    final controls = [
      find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider)),
      find.byTooltip('Previous'),
      find.byTooltip('Pause').last,
      find.byTooltip('Next').last,
    ];
    for (final control in controls) {
      expect(tester.getTopLeft(control).dy, greaterThan(phone.height / 2));
    }

    await tester.tap(find.byTooltip('Pause').last);
    await tester.pumpAndSettle();
    expect(app.engine.calls, ['pause']);
  });

  testWidgets('the open album survives a resize across the breakpoint', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await _playParanoidAndroid(tester);

    resize(tester, phone);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Airbag'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });
}
