// Asking the server for better audio, following how it goes, choosing
// among what it found, and stopping it.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrades_line.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Future<void> _openFixtures(WidgetTester tester) async {
  await tester.tap(find.text('Fixtures'));
  await tester.pumpAndSettle();
}

/// Opens Night Drive's menu and picks [entry] in it.
Future<void> _openSheet(
  WidgetTester tester, {
  String entry = 'Find better audio',
}) async {
  await tester.tap(
    find.descendant(of: _row('Night Drive'), matching: find.byTooltip('More')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _offer(
  String id, {
  required String codec,
  required bool lossless,
  bool better = true,
}) => {
  'source': 'soulseek',
  'source_name': 'Soulseek',
  'id': id,
  'title': '03 Night Drive ($id)',
  'duration_ms': 1000,
  'quality': {
    'codec': codec,
    'lossless': lossless,
    'bitrate_kbps': lossless ? null : 320,
    'sample_rate_hz': lossless ? 96000 : null,
    'bit_depth': lossless ? 24 : null,
  },
  'size_bytes': 42000000,
  'detail': 'someone, a free slot',
  'better': better,
};

/// The audio an upgrade puts in place of a track's own.
const _flacRendition = <String, dynamic>{
  'id': 'upgraded',
  'provider': 'soulseek',
  'codec': 'flac',
  'lossless': true,
  'bitrate_kbps': null,
  'sample_rate_hz': 96000,
  'bit_depth': 24,
  'channels': 2,
  'duration_ms': 1000,
  'size_bytes': 42000000,
};

/// Has the server downloading [trackId]'s better copy, [fraction] of it
/// there.
void _downloading(FakeServer server, String trackId, double fraction) {
  server
    ..upgradeFinds(trackId, [
      _offer('hires', codec: 'flac', lossless: true),
      _offer('mp3', codec: 'mp3', lossless: false, better: false),
    ])
    ..upgradeDownloads(trackId, fraction);
}

void main() {
  testWidgets('better audio is asked for from a track\'s menu', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openFixtures(tester);
    await _openSheet(tester);

    expect(find.text('Now: ALAC · 16-bit, 44.1 kHz'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Find better audio'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgrades[nightDriveTrackId]?['state'], 'queued');
    // Its place in line, and a way to change one's mind.
    expect(find.text('Waiting to search · next'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
    await _closeSheet(tester);

    // The row says so in place of the artist, and the line by the player
    // follows it.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Waiting to search · next'),
      ),
      findsOneWidget,
    );
    expect(find.text('Upgrading Night Drive · waiting'), findsOneWidget);
    // Held, the row's menu now leads to how it is going.
    await tester.tap(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byTooltip('More'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('See how the upgrade is going'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  });

  testWidgets('what was found is listed, and another can be chosen', (
    tester,
  ) async {
    final app = await pumpApp(tester, desktop);
    app.server.upgradeFinds(nightDriveTrackId, [
      _offer('hires', codec: 'flac', lossless: true),
      _offer('mp3', codec: 'mp3', lossless: false, better: false),
    ]);
    app.server.upgrades[nightDriveTrackId]!['state'] = 'done';
    await _openFixtures(tester);
    await _openSheet(tester);

    expect(find.text('Searched · 2 copies found'), findsOneWidget);
    expect(find.text('Upgraded'), findsOneWidget);
    // Folded away once it worked; one tap shows them.
    expect(find.text('03 Night Drive (hires)'), findsNothing);
    await tester.tap(find.text('Copies found (2)'));
    await tester.pumpAndSettle();

    expect(find.text('03 Night Drive (hires)'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(
      find.text(
        'Soulseek · FLAC · 24-bit, 96 kHz · 42 MB · someone, a free slot',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'MP3 · 320 kbps · 42 MB · someone, a free slot · '
        'not better than now',
      ),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, 'Use this one'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgradeChoices, ['$nightDriveTrackId: mp3']);
    await _closeSheet(tester);
  });

  testWidgets('a failed upgrade says why, and what was tried', (tester) async {
    final server = FakeServer();
    server.upgradeFinds(nightDriveTrackId, [
      _offer('hires', codec: 'flac', lossless: true),
      _offer('mp3', codec: 'mp3', lossless: false, better: false),
    ]);
    server.upgrades[nightDriveTrackId]!['tried'] = [
      {
        'source': 'soulseek',
        'source_name': 'Soulseek',
        'title': '03 Night Drive (hires)',
        'quality': {'codec': 'flac', 'lossless': true, 'bit_depth': 24},
        'reason': 'The download from someone took too long and was stopped.',
      },
    ];
    server.upgradeEnds(
      nightDriveTrackId,
      error:
          'Soulseek: The download from someone took too long and was stopped.',
    );
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);

    // The row says so for a while after.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.textContaining('Not upgraded: Soulseek'),
      ),
      findsOneWidget,
    );

    await _openSheet(tester);
    expect(find.text('No copy turned out better'), findsOneWidget);
    expect(find.text('Copies given up on'), findsOneWidget);
    expect(find.textContaining('took too long and was stopped.'), findsWidgets);
    // With nothing better, what else was found is there to choose from.
    expect(find.widgetWithText(TextButton, 'Use this one'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Look again'), findsOneWidget);
    await _closeSheet(tester);
  });

  testWidgets('a download under way says how far it has got, and stops', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    final app = await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);

    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Downloading · 42% · 1.2 MB/s'),
      ),
      findsOneWidget,
    );

    await _openSheet(tester, entry: 'See how the upgrade is going');
    expect(find.text('Searched · 2 copies found'), findsOneWidget);
    expect(find.text('FLAC · 24-bit, 96 kHz · 42 MB'), findsOneWidget);
    expect(find.text('From Soulseek: someone, a free slot'), findsOneWidget);
    expect(find.text('Copy 1 of up to 2'), findsOneWidget);
    expect(find.textContaining('Gives up at'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgradeStops, [nightDriveTrackId]);
    expect(find.text('Stopped while downloading'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Look again'), findsOneWidget);
    await _closeSheet(tester);
  });

  testWidgets('on a phone, a line by the thumb follows upgrades and opens '
      'them', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    server.upgrades[paranoidAndroidTrackId] = {
      'state': 'queued',
      'error': null,
      'offers': <Object>[],
      'stage': {'step': 'waiting', 'ahead': 2},
    };
    await pumpApp(tester, phone, server: server);
    await tester.pumpAndSettle();

    // The one furthest along speaks for both.
    final line = find.text('Upgrading 2 · Night Drive 42%');
    expect(line, findsOneWidget);
    final tappable = find.ancestor(of: line, matching: find.byType(InkWell));
    expect(tester.getSize(tappable.first).height, greaterThanOrEqualTo(48));

    await tester.tap(line);
    await tester.pumpAndSettle();

    expect(find.text('Under way'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
    expect(find.text('Downloading · 42% · 1.2 MB/s'), findsOneWidget);
    expect(find.text('Waiting to search · 3rd in line'), findsOneWidget);

    await tester.tap(find.text('Night Drive').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
  });

  testWidgets('a phone on its side has no room for the line', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, const Size(800, 400), server: server);
    await tester.pumpAndSettle();

    expect(find.byType(UpgradesLine), findsOneWidget);
    expect(find.textContaining('Upgrading'), findsNothing);
  });

  testWidgets('when upgrades end, one note says so', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();
    expect(find.text('Upgrading Night Drive · 42%'), findsOneWidget);

    server.upgradeEnds(nightDriveTrackId);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(
      find.text('Night Drive upgraded to ALAC · 16-bit, 44.1 kHz'),
      findsOneWidget,
    );
    expect(find.text('Upgrading Night Drive · 42%'), findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.text('Ended this week'), findsOneWidget);
    expect(find.text('Upgraded to ALAC · 16-bit, 44.1 kHz'), findsOneWidget);
  });

  testWidgets('a row says what audio an upgrade got, though its list was '
      'loaded before the upgrade ended', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.tap(
      find.descendant(
        of: find.byType(ChoiceChip),
        matching: find.text('Songs'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Downloading · 42% · 1.2 MB/s'),
      ),
      findsOneWidget,
    );

    // The songs were loaded while the track had ALAC; it has FLAC now.
    server.upgradeEnds(nightDriveTrackId, audio: _flacRendition);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(
      find.text('Night Drive upgraded to FLAC · 24-bit, 96 kHz'),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Upgraded to FLAC · 24-bit, 96 kHz'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Upgraded to ALAC'), findsNothing);
  });

  testWidgets('an album open when an upgrade of its track ends looks again', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    expect(
      find.descendant(of: _row('Night Drive'), matching: find.text('ALAC')),
      findsOneWidget,
    );

    server.upgradeEnds(nightDriveTrackId, audio: _flacRendition);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    await tester.pump();

    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Upgraded to FLAC · 24-bit, 96 kHz'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _row('Night Drive'), matching: find.text('FLAC')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('several ending together are counted in one note', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    _downloading(server, paranoidAndroidTrackId, 0.1);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();

    // One ends while the other goes on: nothing is said yet.
    server.upgradeEnds(nightDriveTrackId);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);

    server.upgradeEnds(paranoidAndroidTrackId, error: 'Nothing was found.');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('1 upgraded, 1 not'), findsOneWidget);
  });

  testWidgets('an upgrade someone stopped ends without a note', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();

    server.upgrades[nightDriveTrackId]!
      ..['state'] = 'stopped'
      ..['stage'] = null;
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
    expect(find.textContaining('Upgrading'), findsNothing);
  });

  testWidgets('the account menu lists upgrades, even when there are none', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upgrades'));
    await tester.pumpAndSettle();

    expect(find.textContaining('None in the last week'), findsOneWidget);
  });

  testWidgets('a server without the list of upgrades still upgrades', (
    tester,
  ) async {
    final server = FakeServer()..upgradesListBroken = true;
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    expect(server.upgradesListed, greaterThan(0));
    await _openSheet(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Find better audio'));
    await tester.pump();
    await tester.pump();

    expect(server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(find.textContaining('Upgrading'), findsNothing);
    await _closeSheet(tester);
  });

  testWidgets('without anywhere to look, the sheet says who can fix that', (
    tester,
  ) async {
    final server = FakeServer()..upgradesAvailable = false;
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    await _openSheet(tester);

    expect(find.textContaining('An administrator can turn on'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Find better audio'),
      findsNothing,
    );
  });

  testWidgets('a whole album is upgraded from its menu', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openFixtures(tester);

    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find better audio for the album'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(find.textContaining('Looking for better audio'), findsOneWidget);
    // Each track waiting for better audio says where it is in line.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Waiting to search · next'),
      ),
      findsOneWidget,
    );

    // Once the server is done, it stops asking.
    app.server.upgrades.clear();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting to search'), findsNothing);
    expect(find.textContaining('Upgrading'), findsNothing);
  });
}
