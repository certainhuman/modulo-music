// Downloading albums and using the app without the server, driven through
// the real screens against the fake server and an in-memory store.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/offline/download_limit.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/shell/account_button.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// The one playable track of "OK Computer" in the recorded responses.
const _paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';

Future<void> _open(WidgetTester tester, String album) async {
  await tester.tap(find.text(album));
  await tester.pumpAndSettle();
}

Future<void> _downloadOkComputer(WidgetTester tester) async {
  await _open(tester, 'OK Computer');
  await tester.tap(find.byTooltip('Download album'));
  await tester.pumpAndSettle();
}

/// The marks on tracks downloaded to this device.
final _downloadedTracks = mark(Availability.downloaded);

/// The marks on album covers downloaded to this device.
final _downloadedCovers = find.descendant(
  of: find.byType(CoverTile),
  matching: find.byIcon(Icons.download_done),
);

ListTile _tile(WidgetTester tester, String title) => tester.widget(
  find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
);

void main() {
  testWidgets('an album can be downloaded and then says so', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _open(tester, 'OK Computer');
    expect(find.byTooltip('Download album'), findsOneWidget);
    expect(_downloadedTracks, findsNothing);

    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();

    expect(app.offline.audio.keys, [_paranoidAndroid]);
    expect(find.byTooltip('Remove download'), findsOneWidget);
    // Marked on its one track with audio.
    expect(_downloadedTracks, findsOneWidget);
    // And on the album in the list.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(_downloadedCovers, findsOneWidget);
  });

  testWidgets('a downloaded track plays from the device', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _downloadOkComputer(tester);

    await tester.tap(find.text('Paranoid Android'));
    await tester.pumpAndSettle();

    expect(app.engine.queue.single.scheme, 'file');
  });

  testWidgets('a download can be removed again', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _downloadOkComputer(tester);

    await tester.tap(find.byTooltip('Remove download'));
    await tester.pumpAndSettle();

    expect(app.offline.audio, isEmpty);
    expect(find.byTooltip('Download album'), findsOneWidget);
    expect(_downloadedTracks, findsNothing);
  });

  testWidgets('a download the server refuses can be finished later', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    app.server.audioFailure = 500;
    await _downloadOkComputer(tester);

    expect(app.offline.audio, isEmpty);
    expect(find.byTooltip('Finish download'), findsOneWidget);

    app.server.audioFailure = null;
    await tester.tap(find.byTooltip('Finish download'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Remove download'), findsOneWidget);
  });

  testWidgets('an album the server has no audio for cannot be downloaded', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    // Its one track has audio, so it can.
    await _open(tester, 'Fixtures');
    expect(find.byTooltip('Download album'), findsOneWidget);
  });

  group('without the server', () {
    /// Runs the app once online to download "OK Computer", then again over
    /// the same saved data with the server unreachable.
    Future<TestApp> restartOffline(WidgetTester tester) async {
      final first = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);
      // A fresh start of the app, as after the device was restarted.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      final server = FakeServer()..unreachable = true;
      return pumpApp(
        tester,
        desktop,
        server: server,
        prepare: (app) async {
          app.offline.documents.addAll(first.offline.documents);
          for (final entry in first.offline.audio.entries) {
            await app.offline.saveAudio(
              entry.key,
              Stream.value(entry.value),
              extension: 'flac',
            );
          }
        },
      );
    }

    testWidgets('the app opens and lists only what is saved', (tester) async {
      await restartOffline(tester);

      expect(
        find.textContaining('Offline. Showing your downloads.'),
        findsOneWidget,
      );
      expect(find.text('OK Computer'), findsOneWidget);
      // In the library, but nothing of it is on this device.
      expect(find.text('Fixtures'), findsNothing);
    });

    testWidgets('a saved album opens and its saved tracks play', (
      tester,
    ) async {
      final app = await restartOffline(tester);

      await _open(tester, 'OK Computer');

      expect(_tile(tester, 'Paranoid Android').enabled, isTrue);
      // The server has no audio for this one in any case.
      expect(_tile(tester, 'Airbag').enabled, isFalse);
      // Removing a download needs no server.
      expect(find.byTooltip('Remove download'), findsOneWidget);

      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();

      expect(app.engine.queue.single.scheme, 'file');
      expect(find.byTooltip('Pause'), findsOneWidget);
      // Nothing was asked of the server for the audio.
      expect(app.server.audioRequests, isEmpty);
    });

    testWidgets('coming back online shows the whole library again', (
      tester,
    ) async {
      final app = await restartOffline(tester);

      app.server.unreachable = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Offline.'), findsNothing);
      expect(find.text('Fixtures'), findsOneWidget);
      expect(find.text('OK Computer'), findsOneWidget);
    });

    testWidgets('with nothing saved, the library says so', (tester) async {
      final server = FakeServer()..unreachable = true;
      await pumpApp(tester, desktop, server: server);

      expect(find.text('No downloads'), findsOneWidget);
      // One way to retry, in the banner, not a second one below it.
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('on a desktop the banner keeps clear of the account button', (
      tester,
    ) async {
      final server = FakeServer()..unreachable = true;
      await pumpApp(tester, desktop, server: server);

      final retry = find.widgetWithText(TextButton, 'Try again');
      final account = find.byType(AccountButton);
      expect(account, findsOneWidget);
      final retryBox = tester.getRect(retry);
      final accountBox = tester.getRect(account);
      expect(
        retryBox.overlaps(accountBox),
        isFalse,
        reason: '"Try again" at $retryBox, the account button at $accountBox',
      );
      // What a pointer at the middle of "Try again" reaches is the button.
      final hits = tester.hitTestOnBinding(retryBox.center);
      expect(
        hits.path.any((entry) => entry.target == tester.renderObject(retry)),
        isTrue,
      );
    });
  });

  group('settings', () {
    testWidgets('show how much is saved and can remove it all', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openSettings(tester, section: 'This device');
      expect(find.textContaining('None yet.'), findsOneWidget);

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await _downloadOkComputer(tester);
      await openSettings(tester, section: 'This device');
      expect(
        find.text('1 track, 2.0 KB. Kept 30 days after you sign out.'),
        findsOneWidget,
      );

      await scrollTo(tester, find.text('Remove all'));
      await tester.tap(find.text('Remove all'));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(find.textContaining('None yet.'), findsOneWidget);
    });

    testWidgets('limit what downloads take up, and say why the rest wait', (
      tester,
    ) async {
      final app = await pumpApp(
        tester,
        desktop,
        overrides: [
          // Whatever limit is chosen, one track fills it.
          downloadLimitBytesProvider.overrideWith(
            (ref) => ref.watch(downloadLimitProvider) == null ? null : 2000,
          ),
        ],
      );
      await openSettings(tester, section: 'This device');
      // The download limit's, before the songs kept ahead's.
      final off = find.widgetWithText(ChoiceChip, 'Off').first;
      await scrollTo(tester, off);
      expect(tester.widget<ChoiceChip>(off).selected, isTrue);

      await tester.tap(find.widgetWithText(ChoiceChip, '2 GB').first);
      await tester.pumpAndSettle();
      expect(app.preferences.getInt('download_limit_gb'), 2);

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await _downloadOkComputer(tester);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await _open(tester, 'Fixtures');
      await tester.tap(find.byTooltip('Download album'));
      await tester.pumpAndSettle();
      expect(app.offline.audio.keys, [_paranoidAndroid]);
      expect(
        find.text('Saved 0 of 1, the download limit is reached'),
        findsOneWidget,
      );

      await openSettings(tester, section: 'This device');
      // The limit, full.
      expect(
        tester
            .widget<FractionallySizedBox>(
              find.descendant(
                of: find.widgetWithText(ListTile, 'Downloads'),
                matching: find.byType(FractionallySizedBox),
              ),
            )
            .widthFactor,
        1,
      );
      expect(
        find.text(
          '1 track, 2.0 KB of 2 GB, 1 more waiting for space. Kept 30 days '
          'after you sign out.',
        ),
        findsOneWidget,
      );

      // No limit: the rest comes.
      await scrollTo(tester, off);
      await tester.tap(off);
      await tester.pumpAndSettle();
      expect(app.offline.audio, hasLength(2));
      expect(app.preferences.getInt('download_limit_gb'), isNull);
      expect(
        find.text('2 tracks, 3.9 KB. Kept 30 days after you sign out.'),
        findsOneWidget,
      );
    });

    testWidgets('download favorites, once asked to', (tester) async {
      final server = FakeServer()..favorites.add(_paranoidAndroid);
      final app = await pumpApp(tester, desktop, server: server);
      await openSettings(tester, section: 'This device');
      final setting = find.widgetWithText(SwitchListTile, 'Download favorites');
      await scrollTo(tester, setting);
      expect(tester.widget<SwitchListTile>(setting).value, isFalse);
      expect(app.offline.audio, isEmpty);

      await tester.tap(setting);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(setting).value, isTrue);
      expect(app.offline.audio.keys, [_paranoidAndroid]);

      // And let them go again.
      await tester.tap(setting);
      await tester.pumpAndSettle();
      expect(app.offline.audio, isEmpty);
    });

    testWidgets('a favorite no longer one goes from the device a day later', (
      tester,
    ) async {
      final server = FakeServer()..favorites.add(_paranoidAndroid);
      final app = await pumpApp(tester, desktop, server: server);
      await openSettings(tester, section: 'This device');
      final setting = find.widgetWithText(SwitchListTile, 'Download favorites');
      await scrollTo(tester, setting);
      await tester.tap(setting);
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await _open(tester, 'OK Computer');

      await tester.tap(find.byTooltip('Remove from favorites'));
      await tester.pumpAndSettle();

      // Still here for now, should the heart come back.
      expect(app.offline.audio.keys, [_paranoidAndroid]);
      expect(_downloadedTracks, findsOneWidget);

      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(_downloadedTracks, findsNothing);
    });

    group('on a phone', () {
      late StreamController<bool> network;

      /// Starts the app as on a phone, on mobile data, where downloads can
      /// be asked to wait for Wi-Fi.
      Future<TestApp> pumpPhone(WidgetTester tester) {
        network = StreamController<bool>()..add(false);
        addTearDown(network.close);
        return pumpApp(
          tester,
          phone,
          overrides: [
            wifiOnlyAvailableProvider.overrideWithValue(true),
            onWiFiProvider.overrideWith((ref) => network.stream),
          ],
        );
      }

      final setting = find.widgetWithText(
        SwitchListTile,
        'Download only on Wi-Fi',
      );

      testWidgets('downloads wait for Wi-Fi, and say so', (tester) async {
        final app = await pumpPhone(tester);

        await _downloadOkComputer(tester);

        expect(app.offline.audio, isEmpty);
        expect(find.text('Saved 0 of 1, the rest on Wi-Fi'), findsOneWidget);
        expect(find.byIcon(Icons.wifi_off), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        await openSettings(tester, section: 'This device');
        expect(
          find.text(
            'Nothing yet, 1 waiting for Wi-Fi. Kept 30 days after you sign '
            'out.',
          ),
          findsOneWidget,
        );
        await scrollTo(tester, setting);
        expect(tester.widget<SwitchListTile>(setting).value, isTrue);

        // On Wi-Fi again.
        network.add(true);
        await tester.pumpAndSettle();

        expect(app.offline.audio.keys, [_paranoidAndroid]);
        expect(
          find.text('1 track, 2.0 KB. Kept 30 days after you sign out.'),
          findsOneWidget,
        );
      });

      testWidgets('downloads go on mobile data with the setting off', (
        tester,
      ) async {
        final app = await pumpPhone(tester);
        await _downloadOkComputer(tester);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        await openSettings(tester, section: 'This device');
        await scrollTo(tester, setting);

        await tester.tap(setting);
        await tester.pumpAndSettle();

        expect(tester.widget<SwitchListTile>(setting).value, isFalse);
        expect(app.offline.audio.keys, [_paranoidAndroid]);
      });
    });

    testWidgets('a computer is not asked to wait for Wi-Fi', (tester) async {
      await pumpApp(tester, desktop);
      await openSettings(tester, section: 'This device');
      await scrollTo(tester, find.text('Download favorites'));

      expect(find.text('Download only on Wi-Fi'), findsNothing);
    });
  });

  group('signing out', () {
    Future<void> signOutFromSettings(WidgetTester tester) async {
      await openSettings(tester, section: 'Account');
      await tester.tap(find.widgetWithText(OutlinedButton, 'Sign out'));
      await tester.pumpAndSettle();
    }

    Finder dialogButton(String label) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      ),
    );

    testWidgets('sends what waits first', (tester) async {
      final server = FakeServer();
      final app = await pumpApp(tester, desktop, server: server);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      // A play the server could not take just now, to be tried again in a
      // few seconds.
      server.playsFailure = 503;
      await container
          .read(outboxProvider.notifier)
          .add(
            PlayReport(
              trackId: _paranoidAndroid,
              playedAt: DateTime.utc(2026, 11, 25),
              listened: const Duration(minutes: 2),
            ),
          );
      await tester.pump();
      expect(server.plays, isEmpty);
      server.playsFailure = null;

      await signOutFromSettings(tester);

      // Sent while still signed in, before the next try was due.
      expect(server.plays, [containsPair('track_id', _paranoidAndroid)]);
      expect(find.text('Sign in'), findsWidgets);
      expect(app.offline.documents[Outbox.document]?['items'], isEmpty);
    });

    testWidgets('says the downloads stay, and keeps them', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);

      await signOutFromSettings(tester);
      expect(
        find.text(
          'Your downloaded track stays on this device for 30 days, unless '
          'someone else signs in here.',
        ),
        findsOneWidget,
      );
      await tester.tap(dialogButton('Sign out'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(
        find.textContaining(
          "admin's downloaded track stays on this device until ",
        ),
        findsOneWidget,
      );
      expect(app.offline.audio.keys, [_paranoidAndroid]);
      // Only what the download needs is left of what was saved.
      expect(app.offline.documents.keys, isNot(contains('me-albums')));
      expect(app.tokens.tokens, isEmpty);
    });

    testWidgets('and signing in again finds them', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);
      await signOutFromSettings(tester);
      await tester.tap(dialogButton('Sign out'));
      await tester.pumpAndSettle();

      await tester.enterText(field('Username'), 'admin');
      await tester.enterText(field('Password'), FakeServer.adminPassword);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
      await _open(tester, 'OK Computer');

      expect(find.byTooltip('Remove download'), findsOneWidget);
      expect(_downloadedTracks, findsOneWidget);
      expect(app.server.audioRequests, [_paranoidAndroid]);
    });

    testWidgets('can be put off', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);

      await signOutFromSettings(tester);
      await tester.tap(dialogButton('Cancel'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(app.tokens.tokens, isNotEmpty);
    });

    testWidgets('can remove the downloads as well', (tester) async {
      // A device not used before, which has nothing else to remember.
      final app = await pumpApp(tester, desktop, libraryView: null);
      await _downloadOkComputer(tester);

      await signOutFromSettings(tester);
      await tester.tap(find.text('Remove downloads now'));
      await tester.pump();
      await tester.tap(dialogButton('Sign out'));
      await tester.pumpAndSettle();

      // The next person to sign in here finds none of it.
      expect(app.offline.audio, isEmpty);
      expect(app.offline.documents, isEmpty);
      // Only which part of Settings this device showed last.
      expect(app.preferences.getKeys(), {'settings_section'});
      expect(find.textContaining("admin's downloaded"), findsNothing);
    });

    testWidgets('leaves the sign-in page a way to remove the downloads', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);
      await signOutFromSettings(tester);
      await tester.tap(dialogButton('Sign out'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove downloads now'));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(find.textContaining("admin's downloaded"), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('from the account menu asks too', (tester) async {
      await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);

      await tester.tap(find.byTooltip('Account').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out').last);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Remove downloads now'), findsOneWidget);
    });
  });
}
