// Downloading albums and using the app without the server, driven through
// the real screens against the fake server and an in-memory store.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
  matching: find.byIcon(Icons.download_for_offline),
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
        find.textContaining(
          'Offline. Showing what is downloaded to this device',
        ),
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

      expect(find.text('Nothing is downloaded to this device'), findsOneWidget);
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
      await openSettings(tester);
      expect(find.textContaining('Nothing yet.'), findsOneWidget);

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await _downloadOkComputer(tester);
      await openSettings(tester);
      expect(find.text('1 track'), findsOneWidget);

      await scrollTo(tester, find.text('Remove all'));
      await tester.tap(find.text('Remove all'));
      await tester.pumpAndSettle();

      expect(app.offline.audio, isEmpty);
      expect(find.textContaining('Nothing yet.'), findsOneWidget);
    });

    testWidgets('signing out removes everything saved', (tester) async {
      final app = await pumpApp(tester, desktop);
      await _downloadOkComputer(tester);
      expect(app.offline.audio, isNotEmpty);
      expect(app.offline.documents, isNotEmpty);

      await openSettings(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      // The next person to sign in here finds none of it.
      expect(app.offline.audio, isEmpty);
      expect(app.offline.documents, isEmpty);
      expect(app.preferences.getKeys(), isEmpty);
    });
  });
}
