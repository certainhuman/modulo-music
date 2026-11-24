// Asking the server for better audio, following how it goes, choosing
// among what it found, and stopping it.

import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/shell/account_button.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Finder _onPage(Finder matching) =>
    find.descendant(of: find.byType(UpgradesPage), matching: matching);

/// A line of an unfolded upgrade that says [words], among whatever else it
/// says: what is known of a step is said in one line.
Finder _says(String words) =>
    _onPage(find.textContaining(words, findRichText: true));

/// A track's row on the Upgrades page, by its title: what is pressed to
/// unfold it.
Finder _upgradeOf(String title) =>
    _onPage(find.textContaining(title, findRichText: true)).first;

/// What marks the account button while upgrades wait or are under way.
final _mark = find.descendant(
  of: find.byType(AccountButton),
  matching: find.byType(CircularProgressIndicator),
);

/// How many of them it counts.
Finder _counts(int count) => find.descendant(
  of: find.byType(AccountButton),
  matching: find.text('$count'),
);

/// Opens the page of upgrades from the account menu.
Future<void> _openUpgrades(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Upgrades'));
  await tester.pumpAndSettle();
}

Future<void> _openFixtures(WidgetTester tester) async {
  await tester.tap(find.text('Fixtures'));
  await tester.pumpAndSettle();
}

/// Opens Night Drive's menu and picks [entry] in it.
Future<void> _pick(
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
  testWidgets('better audio is asked for from a track\'s menu, there and '
      'then', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openFixtures(tester);
    await _pick(tester);

    // Nothing opens to ask it from: it is asked.
    expect(app.server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    // The row says where it is in line in place of the artist, and the
    // account button, which leads to the upgrades, counts it. Nothing is
    // laid over the page to say so.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Waiting to search · next'),
      ),
      findsOneWidget,
    );
    expect(_counts(1), findsOneWidget);
    expect(find.textContaining('Upgrading'), findsNothing);

    // The row's menu now leads to how it is going: the page of upgrades,
    // with this one unfolded, and a way to change one's mind.
    await _pick(tester, entry: 'See how the upgrade is going');
    expect(find.byType(UpgradesPage), findsOneWidget);
    expect(_onPage(find.text('Now: ALAC · 16-bit, 44.1 kHz')), findsOneWidget);
    expect(_onPage(find.text('Waiting to search · next')), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
  });

  testWidgets('what was found is listed, and another can be chosen', (
    tester,
  ) async {
    final server = FakeServer();
    server.upgradeFinds(nightDriveTrackId, [
      _offer('hires', codec: 'flac', lossless: true),
      _offer('mp3', codec: 'mp3', lossless: false, better: false),
    ]);
    server.upgrades[nightDriveTrackId]!['state'] = 'done';
    final app = await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    await _pick(tester, entry: 'See how the upgrade went');

    expect(_says('Searched · 2 copies found'), findsOneWidget);
    // The row says that it was upgraded, and under it, to what.
    expect(_says('Upgraded to ALAC · 16-bit, 44.1 kHz'), findsOneWidget);
    expect(_says('Now ALAC · 16-bit, 44.1 kHz'), findsOneWidget);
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

    // In a word on its button, and in full when pointed at.
    expect(find.widgetWithText(OutlinedButton, 'Use'), findsOneWidget);
    await tester.tap(find.byTooltip('Use this one'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgradeChoices, ['$nightDriveTrackId: mp3']);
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

    await _pick(tester, entry: 'See how the upgrade went');
    expect(find.text('Ended this week'), findsOneWidget);
    expect(_says('No copy turned out better'), findsOneWidget);
    // Why is said once: by the copy given up on.
    expect(
      _says(
        'Soulseek · FLAC · 24-bit: The download from someone took too long '
        'and was stopped.',
      ),
      findsOneWidget,
    );
    expect(_says('No copy turned out better · '), findsNothing);
    // With nothing better, what else was found is there to choose from.
    expect(find.byTooltip('Use this one'), findsOneWidget);

    // And it can be looked for again from here.
    await tester.tap(find.text('Look again'));
    await tester.pump();
    await tester.pump();
    expect(server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(_onPage(find.text('Waiting')), findsOneWidget);
    await tester.pumpAndSettle();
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

    await _pick(tester, entry: 'See how the upgrade is going');
    expect(find.text('Under way'), findsOneWidget);
    expect(_says('Searched · 2 copies found'), findsOneWidget);
    // The copy on its way, in one line: what it is, who has it, which try
    // it is and when it is given up on. The row over it says how far
    // along it is, once.
    expect(
      _says(
        'FLAC · 24-bit, 96 kHz · 42 MB · Soulseek: someone, a free slot · '
        'Copy 1 of up to 2 · ',
      ),
      findsOneWidget,
    );
    expect(_says('Gives up at'), findsOneWidget);
    expect(_says('Downloading · 42% · 1.2 MB/s'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    // What is still to come is not listed.
    expect(_says('Check and put in place'), findsNothing);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgradeStops, [nightDriveTrackId]);
    expect(_says('Stopped while downloading'), findsOneWidget);
    expect(find.text('Look again'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('the account button counts upgrades under way, and its menu '
      'leads to them', (tester) async {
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

    // Round the account button: how many, and how far along the one
    // furthest along is. No line over the tabs.
    final semantics = tester.ensureSemantics();
    expect(_counts(2), findsOneWidget);
    expect(tester.widget<CircularProgressIndicator>(_mark).value, 0.42);
    expect(find.textContaining('Upgrading'), findsNothing);
    // Said in full to those who cannot see it: the one furthest along
    // speaks for both.
    expect(
      tester.getSemantics(find.byTooltip('Account').first).label,
      contains('Upgrading 2 · Night Drive 42%'),
    );
    semantics.dispose();

    // Its menu's way to them says the same in a word or two.
    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    expect(find.text('2 · 42%'), findsOneWidget);
    await tester.tap(find.text('Upgrades'));
    await tester.pumpAndSettle();

    // A page of its own, as Settings is, with a way back.
    expect(find.byType(UpgradesPage), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.text('Under way'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
    expect(find.text('Downloading · 42% · 1.2 MB/s'), findsOneWidget);
    expect(find.text('Waiting to search · 3rd in line'), findsOneWidget);
    // Folded, each says how it stands in a line and no more.
    expect(find.text('Stop'), findsNothing);

    // One unfolds where it is, as high as a thumb needs.
    expect(
      tester
          .getSize(
            find
                .ancestor(
                  of: _upgradeOf('Night Drive'),
                  matching: find.byType(InkWell),
                )
                .first,
          )
          .height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(_upgradeOf('Night Drive'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
    expect(_says('Searched · 2 copies found'), findsOneWidget);

    // Another unfolded folds the first: one is followed at a time.
    await tester.ensureVisible(_upgradeOf('Paranoid Android'));
    await tester.pumpAndSettle();
    await tester.tap(_upgradeOf('Paranoid Android'));
    await tester.pumpAndSettle();
    expect(_says('Searched · 2 copies found'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);

    // And pressed again, it folds.
    await tester.tap(_upgradeOf('Paranoid Android'));
    await tester.pumpAndSettle();
    expect(find.text('Stop'), findsNothing);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(UpgradesPage), findsNothing);
    expect(_counts(2), findsOneWidget);
  });

  testWidgets('a row on the page says whether it is unfolded', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();
    await _openUpgrades(tester);

    final handle = tester.ensureSemantics();
    SemanticsNode row() => tester.getSemantics(
      find
          .ancestor(
            of: _upgradeOf('Night Drive'),
            matching: find.byType(MergeSemantics),
          )
          .first,
    );
    expect(row().label, contains('Night Drive'));
    expect(row().label, contains('Downloading · 42% · 1.2 MB/s'));
    expect(row().flagsCollection.isExpanded, Tristate.isFalse);

    await tester.tap(_upgradeOf('Night Drive'));
    await tester.pumpAndSettle();
    expect(row().flagsCollection.isExpanded, Tristate.isTrue);
    handle.dispose();
  });

  testWidgets('a row unfolds where things move, too', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, phone, server: server, motion: true);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Account').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Upgrades'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(_upgradeOf('Night Drive'));
    // Part of the way open, and then all of it.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(OutlinedButton, 'Stop'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(_upgradeOf('Night Drive'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Stop'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the mark takes no room, whatever the screen', (tester) async {
    final server = FakeServer();
    await pumpApp(tester, const Size(800, 400), server: server);
    await tester.pumpAndSettle();
    final button = find.byType(AccountButton).first;
    final before = tester.getRect(button);
    final tabs = tester.getTopLeft(find.byType(NavigationBar));
    expect(_mark, findsNothing);

    _downloading(server, nightDriveTrackId, 0.42);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(_counts(1), findsOneWidget);
    expect(tester.getRect(button), before);
    expect(tester.getTopLeft(find.byType(NavigationBar)), tabs);
    expect(find.byType(UpgradesNotes), findsOneWidget);
  });

  testWidgets('when upgrades end, one note says so', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();
    expect(_counts(1), findsOneWidget);

    server.upgradeEnds(nightDriveTrackId);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(
      find.text('Night Drive upgraded to ALAC · 16-bit, 44.1 kHz'),
      findsOneWidget,
    );
    expect(_mark, findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.byType(UpgradesPage), findsOneWidget);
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
    expect(_mark, findsNothing);
  });

  testWidgets('the account menu leads to upgrades, even when there are none', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upgrades'));
    await tester.pumpAndSettle();

    expect(find.byType(UpgradesPage), findsOneWidget);
    expect(find.textContaining('None in the last week'), findsOneWidget);

    // Back to where it was opened from.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(UpgradesPage), findsNothing);
    expect(find.text('Your library'), findsOneWidget);
  });

  testWidgets('a server without the list of upgrades still upgrades', (
    tester,
  ) async {
    final server = FakeServer()..upgradesListBroken = true;
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    expect(server.upgradesListed, greaterThan(0));
    await _pick(tester);

    expect(server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(_mark, findsNothing);
    // The album still says where each of its tracks has got to.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Waiting to search · next'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('without anywhere to look, asking says who can fix that', (
    tester,
  ) async {
    final server = FakeServer()..upgradesAvailable = false;
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    await _pick(tester);

    expect(server.upgrades, isEmpty);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('An administrator can turn on'),
      ),
      findsOneWidget,
    );

    // As does the page of upgrades.
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upgrades'));
    await tester.pumpAndSettle();
    expect(
      _onPage(find.textContaining('An administrator can turn on')),
      findsOneWidget,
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
    // Each track waiting for better audio says where it is in line, and
    // the account button counts them: no note is needed to say so.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.text('Waiting to search · next'),
      ),
      findsOneWidget,
    );
    expect(_counts(1), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // Once the server is done, it stops asking.
    app.server.upgrades.clear();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting to search'), findsNothing);
    expect(_mark, findsNothing);
  });
}
