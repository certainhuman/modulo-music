// What the app says of upgrades at each stage, and how it reads what the
// server says of them.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/server/models.dart';

UpgradeStage _fetching(
  Map<String, dynamic>? transfer, {
  int attempt = 1,
  int attempts = 3,
}) => UpgradeStage.fromJson({
  'step': 'fetching',
  'attempt': attempt,
  'attempts': attempts,
  'copy': {
    'source': 'soulseek',
    'source_name': 'Soulseek',
    'title': 'Airbag.flac',
  },
  'transfer': transfer,
})!;

void main() {
  final now = DateTime(2026, 11, 23, 12);

  test('places are said as people say them', () {
    expect([1, 2, 3, 4, 11, 12, 13, 21, 22, 101, 111].map(ordinal), [
      '1st',
      '2nd',
      '3rd',
      '4th',
      '11th',
      '12th',
      '13th',
      '21st',
      '22nd',
      '101st',
      '111th',
    ]);
    expect(placeInLine(0), 'next');
    expect(placeInLine(2), '3rd in line');
  });

  test('a download is never said to be all there before it is', () {
    expect(percent(0.426), '42%');
    expect(percent(0.999), '99%');
    expect(percent(1), '100%');
  });

  test('each stage has its words, and waiting reads as waiting', () {
    UpgradeWords words(Map<String, dynamic> stage) =>
        stageWords(UpgradeStage.fromJson(stage)!);

    expect(words({'step': 'waiting', 'ahead': 0}), (
      text: 'Waiting to search · next',
      tone: UpgradeTone.waiting,
    ));
    expect(words({'step': 'searching'}).text, 'Searching for a better copy…');
    expect(
      words({'step': 'found', 'ahead': 0}).text,
      'Better copy found · downloads next',
    );
    expect(
      words({'step': 'found', 'ahead': 1}).text,
      'Better copy found · 2nd to download',
    );
    expect(
      words({'step': 'checking'}).text,
      'Checking and putting it in place…',
    );

    expect(stageWords(_fetching(null)).text, 'Asking Soulseek…');
    expect(
      stageWords(_fetching({'state': 'starting'})).text,
      'Asking Soulseek…',
    );
    expect(
      stageWords(_fetching({'state': 'queued', 'place': 12, 'remote': true})),
      (text: "In the sharer's queue · #12", tone: UpgradeTone.waiting),
    );
    expect(
      stageWords(_fetching({'state': 'queued', 'remote': true})).text,
      "In the sharer's queue",
    );
    expect(
      stageWords(_fetching({'state': 'queued', 'remote': false})).text,
      'Waiting for a free download slot',
    );
    expect(
      stageWords(_fetching({'state': 'metadata'})).text,
      'Finding out what the torrent holds…',
    );
    expect(
      stageWords(
        _fetching({'state': 'stalled', 'done_bytes': 21, 'total_bytes': 50}),
      ).text,
      'Stalled at 42% · nobody sharing it is reachable',
    );
    expect(
      stageWords(_fetching({'state': 'stalled'})).text,
      'Stalled · nobody sharing it is reachable',
    );
    expect(
      stageWords(
        _fetching({
          'state': 'downloading',
          'done_bytes': 42,
          'total_bytes': 100,
          'bytes_per_second': 1258291,
          'peers': 3,
        }),
      ),
      (text: 'Downloading · 42% · 1.2 MB/s', tone: UpgradeTone.moving),
    );
    expect(
      stageWords(_fetching({'state': 'downloading', 'done_bytes': 5})).text,
      'Downloading',
    );
  });

  test('a later copy says which it is', () {
    expect(
      stageWords(_fetching({'state': 'starting'}, attempt: 2)).text,
      'Copy 2 of 3 · Asking Soulseek…',
    );
  });

  test('a stage or state this app does not know is not shown wrongly', () {
    expect(UpgradeStage.fromJson({'step': 'teleporting'}), isNull);
    expect(UpgradeTransfer.fromJson({'state': 'beaming'}), isNull);
    final status = UpgradeStatus.fromJson({'state': 'paused'});
    expect(status.state, isNull);
    expect(upgradeWords(status, now: now), isNull);
    // An older server says nothing of stages or copies tried.
    final old = UpgradeStatus.fromJson({'state': 'running', 'error': null});
    expect(old.tried, isEmpty);
    expect(old.canStop, isFalse);
    expect(upgradeWords(old, now: now)!.text, 'Upgrading');
  });

  test('rows speak of an ended upgrade only for a while', () {
    final done = UpgradeStatus.fromJson({
      'state': 'done',
      'finished_at':
          now.subtract(const Duration(minutes: 20)).millisecondsSinceEpoch ~/
          1000,
    });
    expect(
      upgradeWords(
        done,
        now: now,
        audio: 'FLAC · 16-bit, 44.1 kHz',
        endedFor: endedShownOnRows,
      ),
      (text: 'Upgraded to FLAC · 16-bit, 44.1 kHz', tone: UpgradeTone.done),
    );
    expect(
      upgradeWords(
        done,
        now: now.add(const Duration(hours: 1)),
        endedFor: endedShownOnRows,
      ),
      isNull,
    );
    // The list of upgrades always does.
    expect(
      upgradeWords(done, now: now.add(const Duration(days: 3)))!.text,
      'Upgraded',
    );

    final failed = UpgradeStatus.fromJson({
      'state': 'failed',
      'error': 'Nothing was found for this track.',
      'finished_at': now.millisecondsSinceEpoch ~/ 1000,
    });
    expect(upgradeWords(failed, now: now, endedFor: endedShownOnRows), (
      text: 'Not upgraded: Nothing was found for this track.',
      tone: UpgradeTone.failed,
    ));

    // Someone who stopped one knows: rows say nothing, the list says so.
    final stopped = UpgradeStatus.fromJson({
      'state': 'stopped',
      'finished_at': now.millisecondsSinceEpoch ~/ 1000,
    });
    expect(upgradeWords(stopped, now: now, endedFor: endedShownOnRows), isNull);
    expect(upgradeWords(stopped, now: now, quietToo: true), (
      text: 'Stopped',
      tone: UpgradeTone.quiet,
    ));
  });

  test('the line by the player says how one is going in a word or two', () {
    expect(briefly(null), 'upgrading');
    expect(briefly(UpgradeStage.fromJson({'step': 'waiting'})), 'waiting');
    expect(
      briefly(_fetching({'state': 'queued', 'place': 4, 'remote': true})),
      'in a queue (#4)',
    );
    expect(
      briefly(
        _fetching({'state': 'downloading', 'done_bytes': 1, 'total_bytes': 4}),
      ),
      '25%',
    );
  });

  test('the furthest along leads', () {
    UpgradeStatus at(Map<String, dynamic> stage) =>
        UpgradeStatus.fromJson({'state': 'running', 'stage': stage});
    final order = [
      at({'step': 'waiting'}),
      at({'step': 'found'}),
      at({'step': 'searching'}),
      at({
        'step': 'fetching',
        'transfer': {'state': 'queued', 'remote': true},
      }),
      at({
        'step': 'fetching',
        'transfer': {'state': 'downloading', 'done_bytes': 1},
      }),
      at({'step': 'checking'}),
    ].map(howFarAlong).toList();
    expect(order, [...order]..sort());
    expect(order.toSet(), hasLength(order.length));
  });

  test('a note names one upgrade, and counts several', () {
    UpgradeItem item(String title, String state, {bool audio = true}) =>
        UpgradeItem.fromJson({
          'id': title,
          'title': title,
          'artist': 'Radiohead',
          'artists': <Object>[],
          'renditions': [
            if (audio)
              {
                'id': 'r',
                'codec': 'flac',
                'lossless': true,
                'bit_depth': 16,
                'sample_rate_hz': 44100,
              },
          ],
          'album': null,
          'upgrade': {'state': state},
        });
    expect(
      endedNote([item('Airbag', 'done')]),
      'Airbag upgraded to FLAC · 16-bit, 44.1 kHz',
    );
    expect(endedNote([item('Airbag', 'failed')]), "Airbag wasn't upgraded");
    expect(
      endedNote([item('Airbag', 'done'), item('Lucky', 'done')]),
      '2 songs upgraded',
    );
    expect(
      endedNote([item('Airbag', 'failed'), item('Lucky', 'failed')]),
      '2 songs not upgraded',
    );
    expect(
      endedNote([item('Airbag', 'done'), item('Lucky', 'failed')]),
      '1 upgraded, 1 not',
    );
  });
}
