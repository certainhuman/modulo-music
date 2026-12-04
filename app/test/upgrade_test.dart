// Asking the server for better audio, following how it goes, choosing
// among what it found, and stopping it.

import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrade_mark.dart';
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
  matching: find.byType(UpgradesRing),
);

/// What marks it once they have ended, until they are looked at: a tick
/// where any got better audio.
final _ended = find.descendant(
  of: find.byType(AccountButton),
  matching: find.byIcon(Icons.check),
);

/// The mark in a track's row for how its upgrade stands, by what it says.
Finder _marked(String title, String words) =>
    find.descendant(of: _row(title), matching: find.byTooltip(words));

/// What the account button says to a screen reader.
String _accountSays(WidgetTester tester) =>
    tester.getSemantics(find.byTooltip('Account').first).label;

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

/// Why YouTube Music had nothing for a track, as the server says.
const _noMatch = 'Nothing on YouTube Music matches this track.';

/// OK Computer's third track, which has no audio.
const _alienTrackId = '01a1e33e-2c28-7561-8f7f-b91848eeedc8';
const _alien = 'Subterranean Homesick Alien';

/// Opens OK Computer, whose tracks but one have no audio. Its rows' marks
/// move, so it is waited for a while rather than till all is still.
Future<void> _openOkComputer(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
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
    // The row marks it in place of where its audio is, saying where it is
    // in line when pointed at, and the account button, which leads to the
    // upgrades, counts it. Nothing is laid over the page to say so, and the
    // line under the title is the artist's still.
    expect(_marked('Night Drive', 'Waiting to search · next'), findsOneWidget);
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.textContaining('Waiting'),
      ),
      findsNothing,
    );
    expect(_counts(1), findsOneWidget);
    expect(find.textContaining('Upgrading'), findsNothing);

    // The row's menu now leads to how it is going: the page of upgrades,
    // with this one unfolded, and a way to change one's mind.
    await _pick(tester, entry: 'See how the upgrade is going');
    expect(find.byType(UpgradesPage), findsOneWidget);
    // Not the audio the track has: only what is on its way.
    expect(_onPage(find.textContaining('ALAC')), findsNothing);
    // Wide, the row says it in a word beside its mark.
    expect(_onPage(find.byTooltip('Waiting to search · next')), findsOneWidget);
    expect(_onPage(find.text('Next')), findsOneWidget);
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

    // The row marks that it was upgraded, and under it, to what.
    expect(
      _onPage(find.byTooltip('Upgraded to ALAC · 16-bit, 44.1 kHz')),
      findsOneWidget,
    );
    expect(_says('ALAC'), findsNothing);
    // Folded away once it worked; one tap shows them.
    expect(find.text('03 Night Drive (hires)'), findsNothing);
    await tester.tap(find.text('Copies · 2'));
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
        'no better than now',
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

    // The track plays as it did, so its row is as it was.
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byType(UpgradeMark),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byTooltip('On your server · ALAC'),
      ),
      findsOneWidget,
    );

    await _pick(tester, entry: 'See how the upgrade went');
    expect(find.text('Today'), findsOneWidget);
    expect(_onPage(find.text('Not upgraded')), findsOneWidget);
    expect(
      _onPage(find.byTooltip(RegExp('^Not upgraded: Soulseek'))),
      findsOneWidget,
    );
    // Why is said once: by the copy given up on.
    expect(
      _says(
        'Soulseek · FLAC · 24-bit: The download from someone took too long '
        'and was stopped.',
      ),
      findsOneWidget,
    );
    expect(_says('Soulseek: The download'), findsNothing);
    // With nothing better, what else was found is there to choose from.
    expect(find.byTooltip('Use this one'), findsOneWidget);

    // And it can be looked for again from here.
    await tester.tap(find.text('Search again'));
    await tester.pump();
    await tester.pump();
    expect(server.upgrades[nightDriveTrackId]?['state'], 'queued');
    expect(_onPage(find.text('Next')), findsOneWidget);
    expect(find.text('Today'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('a download under way says how far it has got, and stops', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    final app = await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);

    // Marked in place of where its audio is, a glass that fills; on a
    // desktop, with how fast it comes in place of its format, and no bar.
    expect(
      _marked('Night Drive', 'Downloading · 42% · 1.2 MB/s'),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _row('Night Drive'), matching: find.text('1.2 MB/s')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byType(LinearProgressIndicator),
      ),
      findsNothing,
    );

    await _pick(tester, entry: 'See how the upgrade is going');
    // The row says how far along it is, once, beside its mark; unfolded,
    // the audio it has and the copy on its way, in one line.
    expect(_onPage(find.text('42% · 1.2 MB/s')), findsOneWidget);
    expect(_onPage(find.byType(LinearProgressIndicator)), findsNothing);
    expect(_says('FLAC · 24-bit, 96 kHz · 42 MB · Soulseek'), findsOneWidget);
    expect(_says('Downloading'), findsNothing);
    expect(_says('Gives up at'), findsNothing);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pump();
    await tester.pump();

    expect(app.server.upgradeStops, [nightDriveTrackId]);
    expect(_onPage(find.text('Stopped')), findsOneWidget);
    expect(find.text('Search again'), findsOneWidget);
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

    // Round the account button: how many, and a piece of the ring for
    // each, as full as its download. No line over the tabs.
    final semantics = tester.ensureSemantics();
    expect(_counts(2), findsOneWidget);
    expect(
      tester.widget<UpgradesRing>(_mark).parts,
      unorderedEquals([0.42, 0.0]),
    );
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
    // On a phone, each is marked, and says no more than that folded.
    expect(
      _onPage(find.byTooltip('Downloading · 42% · 1.2 MB/s')),
      findsOneWidget,
    );
    expect(
      _onPage(find.byTooltip('Waiting to search · 3rd in line')),
      findsOneWidget,
    );
    expect(_onPage(find.textContaining('Downloading')), findsNothing);
    expect(_onPage(find.textContaining('in line')), findsNothing);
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
    // Unfolded, it says in words where it has got to.
    expect(_says('Downloading · 42% · 1.2 MB/s'), findsOneWidget);
    expect(_says('42 MB · Soulseek'), findsOneWidget);

    // Another unfolded folds the first: one is followed at a time.
    await tester.ensureVisible(_upgradeOf('Paranoid Android'));
    await tester.pumpAndSettle();
    await tester.tap(_upgradeOf('Paranoid Android'));
    await tester.pumpAndSettle();
    expect(_says('42 MB · Soulseek'), findsNothing);
    expect(_says('Waiting to search · 3rd in line'), findsOneWidget);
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
    expect(row().tooltip, 'Downloading · 42% · 1.2 MB/s');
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

  testWidgets('when upgrades end, the account button says so until they '
      'are looked at', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();
    expect(_counts(1), findsOneWidget);

    server.upgradeEnds(nightDriveTrackId);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    // Nothing is laid over the page: the account button has a tick.
    expect(find.byType(SnackBar), findsNothing);
    expect(_mark, findsNothing);
    expect(_ended, findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
      _accountSays(tester),
      contains('Night Drive upgraded to ALAC · 16-bit, 44.1 kHz'),
    );
    semantics.dispose();

    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    expect(find.text('1 upgraded'), findsOneWidget);
    await tester.tap(find.text('Upgrades'));
    await tester.pumpAndSettle();
    expect(find.byType(UpgradesPage), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(
      _onPage(find.byTooltip('Upgraded to ALAC · 16-bit, 44.1 kHz')),
      findsOneWidget,
    );

    // Looked at, they are no longer marked.
    expect(_ended, findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(_ended, findsNothing);
  });

  testWidgets('those that ended before today are folded away', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    server.upgradeEnds(nightDriveTrackId);
    // Three days before the day the test's clock says it is.
    server.upgrades[nightDriveTrackId]!['finished_at'] =
        tester.binding.clock
            .now()
            .subtract(const Duration(days: 3))
            .millisecondsSinceEpoch ~/
        1000;
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();
    await _openUpgrades(tester);

    expect(find.text('Today'), findsNothing);
    expect(find.text('Earlier this week · 1'), findsOneWidget);
    expect(_onPage(find.text('Night Drive')), findsNothing);

    await tester.tap(find.text('Earlier this week · 1'));
    await tester.pumpAndSettle();
    expect(_upgradeOf('Night Drive'), findsOneWidget);
    // Wide, the row says what changed beside its mark.
    expect(_onPage(find.text('MP3 → ALAC')), findsOneWidget);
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
      _marked('Night Drive', 'Downloading · 42% · 1.2 MB/s'),
      findsOneWidget,
    );

    // The songs were loaded while the track had ALAC; it has FLAC now.
    server.upgradeEnds(nightDriveTrackId, audio: _flacRendition);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    final semantics = tester.ensureSemantics();
    expect(
      _accountSays(tester),
      contains('Night Drive upgraded to FLAC · 24-bit, 96 kHz'),
    );
    semantics.dispose();
    expect(
      _marked('Night Drive', 'Upgraded to FLAC · 24-bit, 96 kHz'),
      findsOneWidget,
    );
    expect(find.byTooltip(RegExp('^Upgraded to ALAC')), findsNothing);
  });

  testWidgets('an album open when an upgrade of its track ends looks again', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await _openFixtures(tester);
    // While it downloads, how fast in place of its format.
    expect(
      find.descendant(of: _row('Night Drive'), matching: find.text('1.2 MB/s')),
      findsOneWidget,
    );

    server.upgradeEnds(nightDriveTrackId, audio: _flacRendition);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    await tester.pump();

    expect(
      _marked('Night Drive', 'Upgraded to FLAC · 24-bit, 96 kHz'),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _row('Night Drive'), matching: find.text('FLAC')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('several that ended are counted together', (tester) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    _downloading(server, paranoidAndroidTrackId, 0.1);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();

    // One ends while the other goes on: the ring still counts what is
    // under way.
    server.upgradeEnds(nightDriveTrackId);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(_counts(1), findsOneWidget);
    expect(_ended, findsNothing);

    server.upgradeEnds(paranoidAndroidTrackId, error: 'Nothing was found.');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(_ended, findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(_accountSays(tester), contains('1 upgraded, 1 unchanged'));
    semantics.dispose();
  });

  testWidgets('when none got better audio, the account button has a cross', (
    tester,
  ) async {
    final server = FakeServer();
    _downloading(server, nightDriveTrackId, 0.42);
    await pumpApp(tester, desktop, server: server);
    await tester.pumpAndSettle();

    server.upgradeEnds(nightDriveTrackId, error: 'Nothing was found.');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(_ended, findsNothing);
    expect(
      find.descendant(
        of: find.byType(AccountButton),
        matching: find.byIcon(Icons.close),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Account').first);
    await tester.pumpAndSettle();
    expect(find.text('1 not upgraded'), findsOneWidget);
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
    expect(
      find.descendant(
        of: find.byType(AccountButton),
        matching: find.byType(Icon),
      ),
      findsNothing,
    );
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
    expect(find.textContaining('None this week'), findsOneWidget);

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
    // The album still marks where each of its tracks has got to.
    expect(_marked('Night Drive', 'Waiting to search · next'), findsOneWidget);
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

  testWidgets('a track without audio shows its upgrade under way, not why '
      'audio could not be fetched before', (tester) async {
    final server = FakeServer()
      ..fetchFails(airbagTrackId, _noMatch, at: 1700000000)
      ..upgradeDownloads(airbagTrackId, 0, place: 3);
    await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);

    expect(_marked('Airbag', "In the sharer's queue · #3"), findsOneWidget);
    expect(find.text(_noMatch), findsNothing);

    server.upgradeDownloads(airbagTrackId, 0.55);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(_marked('Airbag', 'Downloading · 55% · 1.2 MB/s'), findsOneWidget);
    expect(
      find.descendant(of: _row('Airbag'), matching: find.text('1.2 MB/s')),
      findsOneWidget,
    );
    expect(find.text(_noMatch), findsNothing);
  });

  testWidgets('a track without audio says why its latest try failed', (
    tester,
  ) async {
    const upgradeFailed =
        'Soulseek: The download from someone took too long and was stopped.';
    const fetchFailed =
        'YouTube Music: yt-dlp said: unable to download video data: '
        'HTTP Error 403: Forbidden';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final server = FakeServer()
      // Fetched before its upgrade, which failed too.
      ..fetchFails(airbagTrackId, _noMatch, at: 1700000000)
      ..upgradeDownloads(airbagTrackId, 0.2)
      ..upgradeEnds(airbagTrackId, error: upgradeFailed)
      // Fetched again after its upgrade failed.
      ..upgradeDownloads(karmaPoliceTrackId, 0.2)
      ..upgradeEnds(karmaPoliceTrackId, error: upgradeFailed)
      ..fetchFails(karmaPoliceTrackId, fetchFailed, at: now + 60)
      // Stopped after a fetch failed: no failure of its own.
      ..fetchFails(_alienTrackId, _noMatch, at: 1700000000)
      ..upgradeDownloads(_alienTrackId, 0.2)
      ..upgradeEnds(_alienTrackId, error: 'Stopped.')
      ..upgrades[_alienTrackId]!['state'] = 'stopped';
    await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);

    Finder says(String title, String words) =>
        find.descendant(of: _row(title), matching: find.text(words));
    expect(says('Airbag', upgradeFailed), findsOneWidget);
    expect(says('Airbag', _noMatch), findsNothing);
    await scrollTo(tester, _row('Karma Police'));
    expect(says('Karma Police', fetchFailed), findsOneWidget);
    expect(says('Karma Police', upgradeFailed), findsNothing);
    await scrollTo(tester, _row(_alien), up: true);
    expect(says(_alien, _noMatch), findsOneWidget);
    // Ended ones leave the row's mark as it was.
    expect(find.byType(UpgradeMark), findsNothing);
  });

  testWidgets('a song without audio in a list shows its upgrade under way', (
    tester,
  ) async {
    final server = FakeServer()..upgradeDownloads(airbagTrackId, 0, place: 3);
    await pumpApp(tester, desktop, server: server);
    await tester.tap(
      find.descendant(
        of: find.byType(ChoiceChip),
        matching: find.text('Songs'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(_marked('Airbag', "In the sharer's queue · #3"), findsOneWidget);
  });

  testWidgets('an older server, not saying when a fetch failed, has the '
      "upgrade's failure taken as later", (tester) async {
    const upgradeFailed = 'Nothing was found for this track.';
    final server = FakeServer()
      ..fetchFails(airbagTrackId, _noMatch)
      ..upgradeDownloads(airbagTrackId, 0.2)
      ..upgradeEnds(airbagTrackId, error: upgradeFailed);
    await pumpApp(tester, desktop, server: server);
    await _openOkComputer(tester);

    expect(find.text(upgradeFailed), findsOneWidget);
    expect(find.text(_noMatch), findsNothing);
  });

  testWidgets('a whole album is upgraded from its menu', (tester) async {
    final app = await pumpApp(tester, desktop);
    await _openFixtures(tester);

    await tester.tap(find.byTooltip('Album options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find better audio'));
    // A desktop's menu does what was chosen once it has closed, a frame on.
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(app.server.upgrades[nightDriveTrackId]?['state'], 'queued');
    // Each track waiting for better audio is marked, saying where it is in
    // line, and the account button counts them: no note is needed.
    expect(_marked('Night Drive', 'Waiting to search · next'), findsOneWidget);
    expect(_counts(1), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // Once the server is done, it stops asking.
    app.server.upgrades.clear();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(UpgradeMark), findsNothing);
    expect(_mark, findsNothing);
  });
}
