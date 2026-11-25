// What the app says of an upgrade: by a track's mark, in the account menu
// and on the Upgrades page. Kept in one place so that each stage is called
// the same everywhere.

import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/server/models.dart';

/// How what is said of an upgrade is coloured.
enum UpgradeTone {
  /// Moving along: searching, downloading, checking.
  moving,

  /// Waiting on something: its turn, whoever shares it, peers.
  waiting,

  /// Better audio arrived.
  done,

  /// No better audio this time.
  failed,

  /// Stopped by someone.
  quiet,
}

/// What a row or the list says of an upgrade, and how it is coloured.
typedef UpgradeWords = ({String text, UpgradeTone tone});

/// How long a row goes on marking that an upgrade got better audio. After
/// that the row is as any other, its audio's format saying what it got.
const endedShownOnRows = Duration(hours: 1);

/// "1st", "2nd", "3rd", "4th", "11th", "12th", "21st".
String ordinal(int number) {
  final lastTwo = number % 100;
  final suffix = lastTwo >= 11 && lastTwo <= 13
      ? 'th'
      : switch (number % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$number$suffix';
}

/// A place in line, from how many are before it: "next", "3rd in line".
String placeInLine(int ahead) =>
    ahead <= 0 ? 'next' : '${ordinal(ahead + 1)} in line';

/// How much has arrived: "42%". Never 100% before it is all there.
String percent(double fraction) =>
    '${(fraction * 100).floor().clamp(0, fraction >= 1 ? 100 : 99)}%';

/// "1.2 MB/s".
String speed(int bytesPerSecond) => '${formatBytes(bytesPerSecond)}/s';

/// "Copy 2 of 3 · " while a later copy is tried; nothing for the first.
String _attempt(UpgradeStage stage) {
  final attempt = stage.attempt ?? 1;
  if (attempt <= 1) return '';
  return switch (stage.attempts) {
    final attempts? => 'Copy $attempt of $attempts · ',
    null => 'Copy $attempt · ',
  };
}

/// Where an upgrade that waits or is under way has got to, in a few words.
UpgradeWords stageWords(UpgradeStage stage) {
  final again = _attempt(stage);
  final source = stage.copy?.sourceName ?? 'the source';
  final transfer = stage.transfer;
  return switch (stage.step) {
    UpgradeStep.waiting => (
      text: 'Waiting to search · ${placeInLine(stage.ahead ?? 0)}',
      tone: UpgradeTone.waiting,
    ),
    UpgradeStep.searching => (
      text: 'Searching for a better copy…',
      tone: UpgradeTone.moving,
    ),
    UpgradeStep.found => (
      text: switch (stage.ahead ?? 0) {
        0 => 'Better copy found · downloads next',
        final ahead => 'Better copy found · ${ordinal(ahead + 1)} to download',
      },
      tone: UpgradeTone.waiting,
    ),
    UpgradeStep.checking => (
      text: '${again}Checking and putting it in place…',
      tone: UpgradeTone.moving,
    ),
    UpgradeStep.fetching => switch (transfer?.state) {
      null || TransferState.starting => (
        text: '${again}Asking $source…',
        tone: UpgradeTone.moving,
      ),
      TransferState.queued when transfer!.remote => (
        text: switch (transfer.place) {
          final place? => "${again}In the sharer's queue · #$place",
          null => "${again}In the sharer's queue",
        },
        tone: UpgradeTone.waiting,
      ),
      TransferState.queued => (
        text: '${again}Waiting for a free download slot',
        tone: UpgradeTone.waiting,
      ),
      TransferState.metadata => (
        text: '${again}Finding out what the torrent holds…',
        tone: UpgradeTone.waiting,
      ),
      TransferState.stalled => (
        text: switch (transfer!.fraction) {
          final fraction? when fraction > 0 =>
            '${again}Stalled at ${percent(fraction)} · nobody sharing it is reachable',
          _ => '${again}Stalled · nobody sharing it is reachable',
        },
        tone: UpgradeTone.waiting,
      ),
      TransferState.downloading => (
        text: [
          '${again}Downloading',
          if (transfer!.fraction case final fraction?) percent(fraction),
          if (transfer.bytesPerSecond case final rate?) speed(rate),
        ].join(' · '),
        tone: UpgradeTone.moving,
      ),
    },
  };
}

/// What a row or the list of upgrades says of a track's upgrade, or `null`
/// for nothing to say. [audio] is the track's best audio now, as
/// [describeQuality] puts it. An upgrade that ended is spoken of only until
/// [endedFor] after it ended, if that is given, and a stopped one only if
/// [quietToo].
UpgradeWords? upgradeWords(
  UpgradeStatus status, {
  required DateTime now,
  String? audio,
  Duration? endedFor,
  bool quietToo = false,
}) {
  final state = status.state;
  if (state == null) return null;
  if (status.isBusy) {
    return switch (status.stage) {
      final stage? => stageWords(stage),
      null => (text: 'Upgrading', tone: UpgradeTone.moving),
    };
  }
  final ended = status.finishedAt;
  if (endedFor != null && (ended == null || now.difference(ended) > endedFor)) {
    return null;
  }
  return switch (state) {
    UpgradeState.done => (
      text: audio == null ? 'Upgraded' : 'Upgraded to $audio',
      tone: UpgradeTone.done,
    ),
    UpgradeState.failed => (
      text: 'Not upgraded: ${status.error ?? 'nothing better was found.'}',
      tone: UpgradeTone.failed,
    ),
    UpgradeState.stopped when quietToo => (
      text: 'Stopped',
      tone: UpgradeTone.quiet,
    ),
    _ => null,
  };
}

/// How the account menu sums up an upgrade under way, in a word or
/// two: "42%", "in a queue (#12)", "searching".
String briefly(UpgradeStage? stage) {
  if (stage == null) return 'upgrading';
  final transfer = stage.transfer;
  return switch (stage.step) {
    UpgradeStep.waiting => 'waiting',
    UpgradeStep.searching => 'searching',
    UpgradeStep.found => 'ready to download',
    UpgradeStep.checking => 'checking',
    UpgradeStep.fetching => switch (transfer?.state) {
      null || TransferState.starting => 'starting',
      TransferState.queued when transfer!.remote => switch (transfer.place) {
        final place? => 'in a queue (#$place)',
        null => 'in a queue',
      },
      TransferState.queued => 'waiting for a slot',
      TransferState.metadata => 'finding the torrent',
      TransferState.stalled => 'stalled',
      TransferState.downloading => switch (transfer!.fraction) {
        final fraction? => percent(fraction),
        null => 'downloading',
      },
    },
  };
}

/// What a row on the Upgrades page says of an upgrade beside its mark,
/// where there is room: "Searching", "3rd in line", "MP3 → FLAC". `null`
/// while its download arrives, said instead by how far along and how fast
/// ([UpgradeProgress]). [audio] is the
/// track's best audio now.
String? upgradeBrief(UpgradeStatus status, {String? audio}) {
  if (status.isBusy) {
    final stage = status.stage;
    if (stage == null) return 'Upgrading';
    final transfer = stage.transfer;
    return switch (stage.step) {
      UpgradeStep.waiting => _capitalised(placeInLine(stage.ahead ?? 0)),
      UpgradeStep.searching => 'Searching',
      UpgradeStep.found => switch (stage.ahead ?? 0) {
        0 => 'Downloads next',
        final ahead => '${ordinal(ahead + 1)} to download',
      },
      UpgradeStep.checking => 'Checking',
      UpgradeStep.fetching => switch (transfer?.state) {
        null || TransferState.starting => 'Starting',
        TransferState.queued when transfer!.remote => switch (transfer.place) {
          final place? => 'In a queue · #$place',
          null => 'In a queue',
        },
        TransferState.queued => 'Waiting for a slot',
        TransferState.metadata => 'Reading the torrent',
        TransferState.stalled => switch (transfer!.fraction) {
          final fraction? when fraction > 0 =>
            'Stalled at ${percent(fraction)}',
          _ => 'Stalled',
        },
        TransferState.downloading =>
          transfer!.fraction == null ? 'Downloading' : null,
      },
    };
  }
  return switch (status.state) {
    UpgradeState.done => audioChange(status.replaced, audio) ?? 'Upgraded',
    UpgradeState.failed => 'Not upgraded',
    UpgradeState.stopped => 'Stopped',
    _ => null,
  };
}

/// What an upgrade changed, in brief: "MP3 → FLAC", or `null` where the
/// format did not change or either is not known. [before] and [after] are
/// as [describeQuality] puts them.
String? audioChange(String? before, String? after) {
  String format(String quality) => quality.split(' · ').first;
  if (before != null && after != null && format(before) != format(after)) {
    return '${format(before)} → ${format(after)}';
  }
  return null;
}

String _capitalised(String words) =>
    words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);

/// How far along an upgrade is, for ordering what to show first: further
/// along comes first.
int howFarAlong(UpgradeStatus status) => switch (status.stage?.step) {
  UpgradeStep.checking => 5,
  UpgradeStep.fetching =>
    status.stage!.transfer?.state == TransferState.downloading ? 4 : 3,
  UpgradeStep.searching => 2,
  UpgradeStep.found => 1,
  _ => 0,
};

/// What the account button says, read aloud, of upgrades that ended
/// since the person last looked: one by name, several counted.
String endedNote(List<UpgradeItem> ended) {
  if (ended.length == 1) {
    final item = ended.single;
    final title = item.listed.track.title;
    final audio = item.audio;
    return switch (item.status.state) {
      UpgradeState.done when audio != null => '$title upgraded to $audio',
      UpgradeState.done => '$title upgraded',
      _ => "$title wasn't upgraded",
    };
  }
  final done = ended
      .where((item) => item.status.state == UpgradeState.done)
      .length;
  final not = ended.length - done;
  return switch ((done, not)) {
    (_, 0) => '$done songs upgraded',
    (0, _) => '$not songs not upgraded',
    _ => '$done upgraded, $not not',
  };
}

/// The same, in a word or two beside "Upgrades" in the account menu:
/// "2 upgraded", "1 not upgraded", "2 upgraded, 1 not".
String endedBrief(List<UpgradeItem> ended) {
  final done = ended
      .where((item) => item.status.state == UpgradeState.done)
      .length;
  final not = ended.length - done;
  return switch ((done, not)) {
    (_, 0) => '$done upgraded',
    (0, _) => '$not not upgraded',
    _ => '$done upgraded, $not not',
  };
}
