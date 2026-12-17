// Every main screen fits a small phone, 360 by 640, and a window, with
// text at the size it is and 1.3 times larger: nothing runs over its edge.
// A row or column that overflows reports an error, which fails the test.
// The player fits a phone on its side too, and the narrowest phone.
//
// Text is set in the app's own typeface here, rather than the test font,
// whose every letter is a square as wide as it is high, so that what is
// measured is what people see.

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/features/home/shortcuts.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/page_title.dart';
import 'package:modulo/shell/player_morph.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/art_image.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _smallPhone = Size(360, 640);

/// Phones on their side: some as wide as a window, and all of them short.
const _onItsSide = [Size(914, 411), Size(844, 390), Size(780, 360)];

/// What a phone on its side keeps clear of: the status bar along its top,
/// its camera at one side and the gesture bar along its foot.
const _sideInsets = FakeViewPadding(left: 36, top: 28, bottom: 24);

void _keepClearOf(WidgetTester tester, FakeViewPadding insets) {
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
}

void _textAt(WidgetTester tester, double scale) {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Finder _inPlayer(Finder matching) =>
    find.descendant(of: find.byType(FullPlayer), matching: matching);

/// Another device, with a name as long as they come, playing a song with
/// a title as long.
FakeServer _withAnotherDevice() => FakeServer()
  ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId])
  ..devices.setDevice(
    'pc',
    name: "Somebody's Samsung Galaxy S24 Ultra",
    state: fakePlayerState(
      queue: [
        fakeQueueEntry(
          'remote-1',
          'A Song With a Title That Goes On for Quite a While',
          artist: 'The Artist & Their Many Friends',
        ),
        fakeQueueEntry('remote-2', 'The Tourist'),
      ],
      volume: 0.5,
    ),
  );

/// Has the app control the other device, as when it is chosen.
Future<void> _control(WidgetTester tester) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ModuloApp)),
  );
  final device = container.read(devicesProvider).devices['pc']!;
  await container.read(deviceMovesProvider).control(device);
  await tester.pumpAndSettle();
}

/// Chooses the chip saying [label], scrolled to first where the chips are
/// on one line that does not show them all.
Future<void> _choose(WidgetTester tester, String label) async {
  await tester.ensureVisible(chip(label));
  await tester.pumpAndSettle();
  await tapChip(tester, label);
  await tester.pumpAndSettle();
}

/// Plays "Paranoid Android" here, from favorites.
Future<void> _playHere(WidgetTester tester) async {
  await _choose(tester, 'Playlists');
  await tester.tap(find.text('Favorite songs'));
  await tester.pumpAndSettle();
  // On its side, the page's header can take the screen's height.
  await scrollTo(tester, find.text('Paranoid Android'));
  await tester.tap(find.text('Paranoid Android'));
  await tester.pumpAndSettle();
}

/// Phones on their side whose pages are checked: the narrowest, in the
/// phone's shell, and one just wide enough for the desktop's.
const _pagesOnItsSide = [Size(780, 360), Size(844, 390)];

/// The tabs, along the foot of a phone.
Finder get _tabs => find.byType(NavigationBar);

/// The mini player's card.
Finder get _miniPlayer => find.byKey(miniPlayerCard);

/// The account button, wherever the shell has it.
Finder get _account => find.byTooltip('Account');

/// Opens the full player from the mini player or the player bar.
Future<void> _openPlayer(WidgetTester tester) async {
  showFullPlayer(tester.element(find.byType(NowPlayingBar))).ignore();
  await tester.pumpAndSettle();
  expect(find.byType(FullPlayer), findsOneWidget);
}

/// Each way of filling the cover's place, and the cover again.
Future<void> _showEach(WidgetTester tester) async {
  for (final pill in ['Lyrics', 'Up next']) {
    await tester.tap(_inPlayer(find.text(pill)).last);
    await tester.pumpAndSettle();
  }
  await tester.tap(_inPlayer(find.byType(DevicesButton)));
  await tester.pumpAndSettle();
  expect(_inPlayer(find.byType(DevicesList)), findsOneWidget);
  await tester.tap(_inPlayer(find.byType(DevicesButton)));
  await tester.pumpAndSettle();
  expect(_inPlayer(find.byType(DevicesList)), findsNothing);
}

/// Scrolls the page down to its end and back, so all of it is laid out.
Future<void> _scrollThrough(WidgetTester tester) async {
  final list = pageList;
  if (list.evaluate().isEmpty) return;
  for (var i = 0; i < 6; i++) {
    await tester.drag(list, const Offset(0, -500), warnIfMissed: false);
    await tester.pumpAndSettle();
  }
  await tester.drag(list, const Offset(0, 3000), warnIfMissed: false);
  await tester.pumpAndSettle();
}

Future<void> _tapSection(WidgetTester tester, String label) async {
  await tester.tap(inNavigation(label));
  await tester.pumpAndSettle();
}

Future<void> _search(WidgetTester tester, String words) async {
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// Starts the app with a favorite or two, so every list has something.
Future<TestApp> _start(
  WidgetTester tester,
  Size size, {
  Destination start = Destination.library,
}) => pumpApp(
  tester,
  size,
  start: start,
  server: FakeServer()
    ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
);

void main() {
  setUpAll(() async {
    await (FontLoader(
      fontFamily,
    )..addFont(rootBundle.load('assets/fonts/Figtree-Variable.ttf'))).load();
  });

  for (final size in [_smallPhone, desktop]) {
    for (final scale in [1.0, 1.3]) {
      // A window at its usual text size is what every other test sees.
      if (size == desktop && scale == 1.0) continue;
      final at = '${size.width.round()}×${size.height.round()}, text ×$scale';

      group('at $at', () {
        setUp(() {
          TestWidgetsFlutterBinding
                  .instance
                  .platformDispatcher
                  .textScaleFactorTestValue =
              scale;
        });
        tearDown(
          TestWidgetsFlutterBinding
              .instance
              .platformDispatcher
              .clearTextScaleFactorTestValue,
        );

        testWidgets('Home fits', (tester) async {
          await _start(tester, size, start: Destination.home);
          await _scrollThrough(tester);
        });

        testWidgets('a long username leaves the account role visible', (
          tester,
        ) async {
          const name = 'a-very-long-account-name-for-testing';
          final server = FakeServer.fresh()
            ..addAccount(name, 'test password', isAdmin: true);
          await pumpApp(
            tester,
            size,
            server: server,
            token: server.startSession(name),
            start: Destination.home,
          );
          await tester.tap(_account.first);
          await tester.pumpAndSettle();

          final role = tester.renderObject<RenderParagraph>(
            find.text('Administrator'),
          );
          expect(role.didExceedMaxLines, isFalse);
          expect(
            tester.getRect(find.text(name)).bottom,
            lessThanOrEqualTo(tester.getRect(find.text('Administrator')).top),
          );
        });

        testWidgets('Search fits, empty and with results', (tester) async {
          await _start(tester, size, start: Destination.search);
          await _search(tester, 'radiohead');
          await _scrollThrough(tester);
          for (final kind in ['Albums', 'Songs', 'Artists']) {
            await tapChip(tester, kind);
            await tester.pumpAndSettle();
            await _scrollThrough(tester);
          }
        });

        testWidgets('the library fits, in each of its lists', (tester) async {
          await _start(tester, size);
          for (final view in ['Albums', 'Artists', 'Songs', 'Playlists']) {
            await tapChip(tester, view);
            await tester.pumpAndSettle();
            await _scrollThrough(tester);
          }
        });

        testWidgets('an album, an artist and favorites fit', (tester) async {
          await _start(tester, size);
          await tester.tap(find.text('OK Computer'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);

          await _tapSection(tester, 'Search');
          await tapChip(tester, 'Artists');
          await tester.pumpAndSettle();
          await _search(tester, 'radiohead');
          await tester.tap(find.text('Radiohead').first);
          await tester.pumpAndSettle();
          await _scrollThrough(tester);

          // Twice: once to go there, and again for its own page.
          await _tapSection(tester, 'Library');
          await _tapSection(tester, 'Library');
          await tapChip(tester, 'Playlists');
          await tester.pumpAndSettle();
          await tester.tap(find.text('Favorite songs'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);
        });

        testWidgets("the app's own title bar fits, over the pages", (
          tester,
        ) async {
          await pumpApp(tester, size, window: const WindowState());
          await _scrollThrough(tester);
          await openSettings(tester);
          await _scrollThrough(tester);
        });

        testWidgets('Settings fit', (tester) async {
          await _start(tester, size);
          await openSettings(tester);
          await _scrollThrough(tester);
        });

        testWidgets('Administration fits, with everything wrong at once', (
          tester,
        ) async {
          final server = FakeServer()
            ..addAccount('someone-with-a-rather-long-username', 'long enough');
          (server.status['youtube_music'] as Map<String, dynamic>)['streams'] =
              {'state': 'resting', 'resting_seconds': 600};
          final scan = server.status['scan'] as Map<String, dynamic>;
          scan['last_error'] = 'could not read the music folder /music';
          (scan['last_scan'] as Map<String, dynamic>)['failed'] = 12345;
          server.tools['ytdlp'] = {'state': 'not_found', 'version': null};
          (server.storage['disks'] as List<Map<String, dynamic>>).add({
            'holds': 'music',
            'free_bytes': 1536 * 1024 * 1024,
            'total_bytes': 16000 * 1024 * 1024 * 1024,
            'low': true,
          });
          for (var i = 0; i < 6; i++) {
            server.fetchFailures.add({
              'kind': 'upgrade',
              'title': 'A Song With a Title That Goes On for Quite a While',
              'artist': 'The Artist & Their Many Friends',
              'error': 'Soulseek: nobody shares a lossless copy of it.',
              'failed_at': 1793707200 + i,
            });
          }
          await pumpApp(tester, size, server: server);
          await openAdministration(tester);
          await _scrollThrough(tester);
        });

        testWidgets('the player fits, with its lyrics and what is next', (
          tester,
        ) async {
          await _start(tester, size);
          await tapChip(tester, 'Playlists');
          await tester.pumpAndSettle();
          await tester.tap(find.text('Favorite songs'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Paranoid Android'));
          await tester.pumpAndSettle();
          if (size == desktop) {
            await tester.tap(
              find.descendant(
                of: find.byType(NowPlayingBar),
                matching: find.byTooltip('Open the player'),
              ),
            );
          } else {
            await tester.tap(find.byType(NowPlayingBar));
          }
          await tester.pumpAndSettle();
          if (size == desktop) {
            // The cover and its names already; with what is up next beside
            // them, the devices in its place, and neither again.
            final inPlayer = find.byType(FullPlayer);
            for (final press in ['Up next', 'Devices', 'Devices']) {
              await tester.tap(
                find.descendant(of: inPlayer, matching: find.byTooltip(press)),
              );
              await tester.pumpAndSettle();
            }
            return;
          }
          for (final showing in ['Lyrics', 'Up next']) {
            await tester.tap(orPlayerIcon(showing, find.text(showing).last));
            await tester.pumpAndSettle();
          }
        });

        testWidgets('signing in fits, and setting up', (tester) async {
          await pumpApp(tester, size, token: null);
          await pumpApp(tester, size, server: FakeServer.fresh(), token: null);
          expect(find.text('Create the first account'), findsOneWidget);
        });
      });
    }
  }

  group('on its side', () {
    for (final size in _onItsSide) {
      for (final scale in [1.0, 1.3]) {
        final at = '${size.width.round()}×${size.height.round()}, text ×$scale';

        testWidgets('the player fits at $at, turned while playing here', (
          tester,
        ) async {
          _textAt(tester, scale);
          await pumpApp(tester, size.flipped, server: _withAnotherDevice());
          await _playHere(tester);
          await _openPlayer(tester);
          // Turned on its side with the player open.
          resize(tester, size);
          _keepClearOf(tester, _sideInsets);
          await tester.pumpAndSettle();
          expect(find.byType(FullPlayer), findsOneWidget);

          // The cover at the left; the names and controls at the right.
          final width = size.width;
          expect(
            tester.getCenter(_inPlayer(find.byType(ArtImage)).last).dx,
            lessThan(width / 2),
          );
          expect(
            tester.getCenter(_inPlayer(find.text('Paranoid Android'))).dx,
            greaterThan(width / 2),
          );
          expect(
            tester.getCenter(_inPlayer(find.byTooltip('Pause'))).dx,
            greaterThan(width / 2),
          );
          // What it plays from is over the middle of the cover, not off
          // to one side of it for the way out beside it.
          expect(
            tester.getCenter(_inPlayer(find.textContaining('PLAYING FROM'))).dx,
            closeTo(
              tester.getCenter(_inPlayer(find.byType(ArtImage)).last).dx,
              1,
            ),
          );
          await _showEach(tester);
        });

        testWidgets('the player fits at $at, controlling another device', (
          tester,
        ) async {
          _textAt(tester, scale);
          await pumpApp(tester, size.flipped, server: _withAnotherDevice());
          await _control(tester);
          await _openPlayer(tester);
          resize(tester, size);
          _keepClearOf(tester, _sideInsets);
          await tester.pumpAndSettle();
          expect(
            _inPlayer(
              devicesSaying("Playing on Somebody's Samsung Galaxy S24 Ultra"),
            ),
            findsOneWidget,
          );
          await _showEach(tester);
        });
      }
    }

    for (final size in [_onItsSide.first, _onItsSide.last]) {
      testWidgets('at ${size.width.round()}×${size.height.round()}, what is '
          'pressed is under the right thumb, and as large as a thumb needs', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpApp(tester, size, server: _withAnotherDevice());
        await _control(tester);
        await _openPlayer(tester);

        final devices = _inPlayer(find.byType(DevicesButton));
        for (final (what, target) in [
          ('Devices', devices),
          ('previous', _inPlayer(find.byTooltip('Previous'))),
          ('play', _inPlayer(find.byTooltip('Pause'))),
          ('next', _inPlayer(find.byTooltip('Next'))),
          ('shuffle', _inPlayer(find.byTooltip('Shuffle'))),
          ('repeat', _inPlayer(find.byTooltip('Repeat: off'))),
          ('the seek bar', _inPlayer(find.byType(Slider))),
        ]) {
          expect(target, findsOneWidget, reason: what);
          expect(
            tester.getCenter(target).dx,
            greaterThan(size.width / 2),
            reason: what,
          );
          // As large as what assistive technology, and a finger, is given
          // to press.
          final box = tester.getSemantics(target).rect.size;
          expect(box.height, greaterThanOrEqualTo(48), reason: what);
          expect(box.width, greaterThanOrEqualTo(48), reason: what);
        }
        // Pressed, it shows the devices, as assistive technology is told,
        // and says where the music is.
        expect(
          _inPlayer(
            devicesSaying("Playing on Somebody's Samsung Galaxy S24 Ultra"),
          ),
          findsOneWidget,
        );
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await tester.tap(devices);
        await tester.pumpAndSettle();
        expect(_inPlayer(find.byType(DevicesList)), findsOneWidget);
        semantics.dispose();
      });
    }

    testWidgets("a window as tall as a desktop's keeps its own player", (
      tester,
    ) async {
      await pumpApp(tester, desktop, server: _withAnotherDevice());
      await _control(tester);
      await _openPlayer(tester);
      // One line of controls, with what closes it at its end.
      expect(_inPlayer(find.byTooltip('Collapse the player')), findsOneWidget);
      expect(
        _inPlayer(find.widgetWithText(OutlinedButton, 'Lyrics')),
        findsNothing,
      );

      // Short, it lies on its side as a phone's does, however wide.
      resize(tester, const Size(1280, 480));
      await tester.pumpAndSettle();
      expect(_inPlayer(find.byTooltip('Collapse the player')), findsNothing);
      expect(_inPlayer(find.text('Lyrics')), findsOneWidget);
    });

    testWidgets('moving: grows out of the mini player, and goes back into '
        'it', (tester) async {
      const size = Size(780, 360);
      await pumpApp(tester, size.flipped, server: _withAnotherDevice());
      await _playHere(tester);
      // As for everyone who has not asked for less motion. With music
      // playing and things moving nothing settles: frame by frame from
      // here.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      resize(tester, size);
      Future<void> run(Duration time) async {
        const frame = Duration(milliseconds: 16);
        for (var passed = Duration.zero; passed < time; passed += frame) {
          await tester.pump(frame);
        }
      }

      await run(const Duration(seconds: 1));
      double risen() =>
          tester.widget<PlayerMorph>(find.byType(PlayerMorph)).progress.value;

      await tester.tap(find.byType(NowPlayingBar));
      await tester.pump();
      await run(const Duration(milliseconds: 100));
      expect(risen(), inExclusiveRange(0, 1));
      await run(const Duration(seconds: 1));
      expect(risen(), 1);
      expect(
        tester.getCenter(_inPlayer(find.byType(ArtImage)).last).dx,
        lessThan(size.width / 2),
      );
      expect(
        tester.getCenter(_inPlayer(find.text('Paranoid Android')).last).dx,
        greaterThan(size.width / 2),
      );

      await tester.tap(find.byTooltip('Close the player'));
      await tester.pump();
      await run(const Duration(milliseconds: 150));
      expect(risen(), inExclusiveRange(0, 1));
      await run(const Duration(seconds: 1));
      expect(find.byType(FullPlayer), findsNothing);
    });

    testWidgets('with as little motion as can be, it is simply there', (
      tester,
    ) async {
      await pumpApp(tester, const Size(780, 360), server: _withAnotherDevice());
      await _control(tester);
      await tester.tap(find.byType(NowPlayingBar));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(find.byType(PlayerMorph), findsNothing);
    });
  });

  group('pages on its side', () {
    for (final size in _pagesOnItsSide) {
      for (final scale in [1.0, 1.3]) {
        final at = '${size.width.round()}×${size.height.round()}, text ×$scale';

        /// Starts the app on its side, clear of a phone's edges, and plays
        /// something, so that the mini player, or the player bar, takes its
        /// share of the height too.
        Future<void> start(WidgetTester tester) async {
          _textAt(tester, scale);
          _keepClearOf(tester, _sideInsets);
          await pumpApp(
            tester,
            size,
            server: FakeServer()
              ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
          );
          await _playHere(tester);
          expect(find.byType(NowPlayingBar), findsOneWidget);
        }

        testWidgets('Home fits at $at', (tester) async {
          await start(tester);
          await _tapSection(tester, 'Home');
          await _scrollThrough(tester);
        });

        testWidgets('Search fits at $at, empty and with results', (
          tester,
        ) async {
          await start(tester);
          await _tapSection(tester, 'Search');
          await _scrollThrough(tester);
          await _search(tester, 'radiohead');
          await _scrollThrough(tester);
          for (final kind in ['Albums', 'Songs', 'Artists', 'Playlists']) {
            await _choose(tester, kind);
            await _scrollThrough(tester);
          }
        });

        testWidgets('the library fits at $at, in each of its lists', (
          tester,
        ) async {
          await start(tester);
          await _tapSection(tester, 'Library');
          for (final view in ['Albums', 'Artists', 'Songs', 'Playlists']) {
            await _choose(tester, view);
            await _scrollThrough(tester);
          }
          // Albums as a list, too.
          await _choose(tester, 'Albums');
          await tester.tap(find.byTooltip('Show as a list'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);
        });

        testWidgets('an album, an artist and favorites fit at $at', (
          tester,
        ) async {
          await start(tester);
          // Favorites, from playing.
          await _scrollThrough(tester);

          await _tapSection(tester, 'Library');
          await _choose(tester, 'Albums');
          await scrollTo(tester, find.text('OK Computer'));
          await tester.tap(find.text('OK Computer'));
          await tester.pumpAndSettle();
          await _scrollThrough(tester);

          await _tapSection(tester, 'Search');
          await _search(tester, 'radiohead');
          await _choose(tester, 'Artists');
          await tester.tap(find.text('Radiohead').first);
          await tester.pumpAndSettle();
          await _scrollThrough(tester);
        });

        testWidgets('Settings and Administration fit at $at', (tester) async {
          await start(tester);
          await openSettings(tester);
          await _scrollThrough(tester);
          await openAdministration(tester);
          await _scrollThrough(tester);
        });
      }
    }

    testWidgets('on a phone, the tabs and the mini player share one line at '
        'the foot, and the page keeps the height', (tester) async {
      const size = Size(780, 360);
      final semantics = tester.ensureSemantics();
      _keepClearOf(tester, _sideInsets);
      await pumpApp(
        tester,
        size,
        server: FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      await _playHere(tester);
      await _tapSection(tester, 'Library');
      await _choose(tester, 'Songs');

      // One line: the tabs at the left, the mini player beside them, both
      // above the gesture bar.
      final tabs = tester.getRect(_tabs);
      final card = tester.getRect(_miniPlayer);
      expect((tabs.center.dy - card.center.dy).abs(), lessThan(4));
      expect(tabs.right, lessThanOrEqualTo(card.left));
      expect(card.bottom, lessThanOrEqualTo(size.height - 24));
      // Its play button under the right thumb.
      expect(
        tester
            .getCenter(
              find.descendant(
                of: _miniPlayer,
                matching: find.byTooltip('Pause'),
              ),
            )
            .dx,
        greaterThan(size.width * 0.8),
      );
      // The account button at the start of the line, clear of the camera,
      // where the title is not.
      final account = tester.getRect(_account);
      expect(account.left, greaterThanOrEqualTo(36));
      expect(account.center.dy, closeTo(tabs.center.dy, 4));
      expect(find.text('Your library'), findsNothing);

      // The tabs are named, for those who cannot see them.
      for (final name in ['Home', 'Search', 'Library']) {
        expect(
          tester.getSemantics(inNavigation(name)).label,
          contains(name),
          reason: name,
        );
      }

      // The chips, the filter's button and the rest on one line; the list
      // has the rest, with room for three songs and more.
      final filter = tester.getRect(find.byTooltip('Filter'));
      expect(
        (tester.getRect(chip('Songs')).center.dy - filter.center.dy).abs(),
        lessThan(4),
      );
      expect(
        (tester.getRect(find.byTooltip('Sort')).center.dy - filter.center.dy)
            .abs(),
        lessThan(4),
      );
      expect(filter.top, greaterThanOrEqualTo(28));
      expect(tester.getRect(pageList).height, greaterThan(3 * 56));

      // What the line and the header hold is as large as a thumb needs.
      for (final (what, target) in [
        ('account', _account),
        for (final name in ['Home', 'Search', 'Library'])
          (name, inNavigation(name)),
        (
          'heart',
          find.descendant(
            of: _miniPlayer,
            matching: find.byTooltip('Remove from favorites'),
          ),
        ),
        (
          'play',
          find.descendant(of: _miniPlayer, matching: find.byTooltip('Pause')),
        ),
        (
          'Songs',
          find.ancestor(of: chip('Songs'), matching: find.byType(ChoiceChip)),
        ),
        ('filter', find.byTooltip('Filter')),
        ('order', find.byTooltip('Sort')),
      ]) {
        final box = tester.getSemantics(target).rect.size;
        expect(box.height, greaterThanOrEqualTo(48), reason: what);
        expect(box.width, greaterThanOrEqualTo(48), reason: what);
      }
      semantics.dispose();
    });

    testWidgets('swiped to a list whose chip is out of view, the chips '
        'scroll to it', (tester) async {
      // A narrow phone, with text twice as large.
      _textAt(tester, 2);
      await pumpApp(
        tester,
        const Size(640, 360),
        server: FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      Rect line() => tester.getRect(
        find.ancestor(
          of: chip('Albums'),
          matching: find.byType(SingleChildScrollView),
        ),
      );
      expect(
        tester.getRect(chip('Collections')).right,
        greaterThan(line().right),
      );
      for (var i = 0; i < 4; i++) {
        await tester.drag(find.byType(PageView), const Offset(-500, 0));
        await tester.pumpAndSettle();
      }
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Collections'))
            .selected,
        isTrue,
      );
      final shown = tester.getRect(chip('Collections'));
      expect(shown.left, greaterThanOrEqualTo(line().left));
      expect(shown.right, lessThanOrEqualTo(line().right));
    });

    testWidgets('Search puts its field and chips on one line', (tester) async {
      await pumpApp(tester, const Size(780, 360), start: Destination.search);
      final field = tester.getRect(find.byType(TextField));
      expect(
        (tester.getRect(chip('Albums')).center.dy - field.center.dy).abs(),
        lessThan(4),
      );
      expect(field.width, greaterThanOrEqualTo(240));
      expect(
        find.descendant(
          of: find.byType(PageTitle),
          matching: find.text('Search'),
        ),
        findsNothing,
      );
    });

    testWidgets('the account menu opens from the foot, all of it on screen', (
      tester,
    ) async {
      const size = Size(780, 360);
      _keepClearOf(tester, _sideInsets);
      await pumpApp(tester, size);
      await tester.tap(_account);
      await tester.pumpAndSettle();
      // With everything a server can offer an administrator in it, its
      // rows are a little shorter, so the last is still above the gesture
      // bar.
      expect(find.byTooltip('Administrator'), findsOneWidget);
      for (final item in [
        'Devices',
        'Upgrades',
        'Listening stats',
        'Settings',
        'Sign out',
      ]) {
        final rect = tester.getRect(find.text(item).last);
        expect(rect.top, greaterThanOrEqualTo(0), reason: item);
        expect(
          rect.bottom,
          lessThanOrEqualTo(size.height - _sideInsets.bottom),
          reason: item,
        );
      }
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
    });

    testWidgets('with nothing playing here, the card for what another device '
        "plays takes the mini player's place in the line", (tester) async {
      await pumpApp(tester, const Size(780, 360), server: _withAnotherDevice());
      final card = find.byType(PlayingElsewhereCard);
      final tabs = tester.getRect(_tabs);
      final shown = tester.getRect(
        find.descendant(of: card, matching: find.byType(InkWell)).first,
      );
      expect(shown.left, greaterThanOrEqualTo(tabs.right));
      expect((shown.center.dy - tabs.center.dy).abs(), lessThan(8));
    });

    testWidgets('turned upright and back, a page keeps what was typed, and '
        'the title and the names of the tabs come back', (tester) async {
      await pumpApp(
        tester,
        const Size(780, 360),
        server: FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      await _choose(tester, 'Songs');
      await filterLibrary(tester, 'night');
      // The songs are asked for once typing pauses.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Night Drive'), findsOneWidget);
      expect(find.text('Airbag'), findsNothing);

      resize(tester, const Size(360, 780));
      await tester.pumpAndSettle();
      expect(find.text('Your library'), findsOneWidget);
      expect(
        find.descendant(of: _tabs, matching: find.text('Library')),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextField, 'night'), findsOneWidget);
      expect(find.text('Night Drive'), findsOneWidget);
      expect(find.text('Airbag'), findsNothing);

      resize(tester, const Size(780, 360));
      await tester.pumpAndSettle();
      expect(find.text('Your library'), findsNothing);
      expect(find.widgetWithText(TextField, 'night'), findsOneWidget);
      expect(find.text('Airbag'), findsNothing);
    });

    testWidgets('a window on its side as wide as a desktop puts each page in '
        'one line too, clear of the account button over its corner', (
      tester,
    ) async {
      // Favorites too, so that Home has a shortcut in each column.
      await pumpApp(
        tester,
        const Size(1280, 480),
        server: FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      expect(_tabs, findsNothing);
      expect(find.text('Your library'), findsNothing);
      final account = tester.getRect(_account);
      for (final button in ['Sort', 'Show as a list']) {
        expect(
          tester.getRect(find.byTooltip(button)).overlaps(account),
          isFalse,
          reason: button,
        );
      }
      await _tapSection(tester, 'Search');
      expect(tester.getRect(chip('Playlists')).overlaps(account), isFalse);
      // Home has no line of its own at the top: its first row keeps clear,
      // on a phone as wide as the desktop's shell too.
      resize(tester, const Size(914, 411));
      await _tapSection(tester, 'Home');
      final corner = tester.getRect(_account);
      final tiles = find.descendant(
        of: find.byType(ShortcutGrid),
        matching: find.byType(InkWell),
      );
      expect(tiles, findsWidgets);
      for (final tile in tiles.evaluate()) {
        final box = tile.renderObject! as RenderBox;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        expect(rect.overlaps(corner), isFalse);
      }
    });

    testWidgets("the desktop's shell keeps clear of a phone's edges", (
      tester,
    ) async {
      const size = Size(914, 411);
      _keepClearOf(tester, _sideInsets);
      await pumpApp(
        tester,
        size,
        server: FakeServer()
          ..favorites.addAll([paranoidAndroidTrackId, nightDriveTrackId]),
      );
      await _playHere(tester);
      final home = tester.getRect(inNavigation('Home'));
      expect(home.left, greaterThanOrEqualTo(36));
      expect(home.top, greaterThanOrEqualTo(28));
      final bar = tester.getRect(find.byType(NowPlayingBar));
      expect(bar.left, greaterThanOrEqualTo(36));
      expect(bar.bottom, lessThanOrEqualTo(size.height - 24));
    });
  });

  testWidgets("the narrowest phone's player fits, its buttons as large as a "
      'thumb needs', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, const Size(320, 640), server: _withAnotherDevice());
    await _playHere(tester);
    await tester.tap(find.byType(NowPlayingBar));
    await tester.pumpAndSettle();
    for (final tooltip in [
      'Shuffle',
      'Previous',
      'Pause',
      'Next',
      'Repeat: off',
    ]) {
      final button = tester.getSemantics(_inPlayer(find.byTooltip(tooltip)));
      expect(button.rect.width, greaterThanOrEqualTo(48), reason: tooltip);
      expect(
        tester.getRect(_inPlayer(find.byTooltip(tooltip))).right,
        lessThanOrEqualTo(320),
        reason: tooltip,
      );
    }
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('the mini player fits 360 wide with text twice as large', (
    tester,
  ) async {
    _textAt(tester, 2);
    await pumpApp(tester, _smallPhone, server: _withAnotherDevice());
    await _control(tester);
    expect(
      find.descendant(
        of: find.byType(NowPlayingBar),
        matching: devicesSaying(
          "Playing on Somebody's Samsung Galaxy S24 Ultra",
        ),
      ),
      findsOneWidget,
    );
    // Higher, for the larger text, and no higher than that.
    final card = tester.getSize(find.byKey(miniPlayerCard));
    expect(card.height, greaterThan(56));
    expect(card.height, lessThan(100));
  });
}
