// Asking the server for better audio, and choosing among what it found.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Future<void> _openFixtures(WidgetTester tester) async {
  await tester.tap(_row('Fixtures').first);
  await tester.pumpAndSettle();
}

/// Opens Night Drive's menu and picks "Find better audio".
Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(
    find.descendant(of: _row('Night Drive'), matching: find.byTooltip('More')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Find better audio').last);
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
    expect(find.text('Waiting its turn to be looked for.'), findsOneWidget);
    // Followed while the server is at it; the sheet closes cleanly.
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
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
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
    // Each track waiting for better audio says so.
    expect(find.textContaining('Upgrading'), findsWidgets);

    // Once the server is done, it stops asking.
    app.server.upgrades.clear();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Upgrading'), findsNothing);
  });
}
