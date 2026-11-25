// What the server tells administrators: of its accounts, and of itself.

import 'package:modulo/server/models.dart';

List<T> _each<T>(Object? json, T Function(Json) read) => [
  for (final item in json as List<dynamic>? ?? const []) read(item as Json),
];

DateTime? _time(Object? unixSeconds) => unixSeconds is int
    ? DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000)
    : null;

/// An account as administrators see it.
class ManagedAccount {
  const ManagedAccount({
    required this.user,
    this.disabled = false,
    this.devices,
    this.createdAt,
    this.lastSeenAt,
  });

  // A server from before Administration gives only the user.
  factory ManagedAccount.fromJson(Json json) => ManagedAccount(
    user: User.fromJson(json),
    disabled: json['disabled'] as bool? ?? false,
    devices: json['devices'] as int?,
    createdAt: _time(json['created_at']),
    lastSeenAt: _time(json['last_seen_at']),
  );

  final User user;

  /// Whether it has been turned off: signed out, and kept as it was.
  final bool disabled;

  /// How many devices are signed in to it.
  final int? devices;
  final DateTime? createdAt;

  /// When one of those devices was last heard from.
  final DateTime? lastSeenAt;
}

/// A file the last scan of the music folder could not read.
class UnreadableFile {
  const UnreadableFile({required this.path, required this.error});

  factory UnreadableFile.fromJson(Json json) => UnreadableFile(
    path: json['path'] as String,
    error: json['error'] as String,
  );

  final String path;
  final String error;
}

/// How the last scan of the music folder that finished went.
class ScanReport {
  const ScanReport({
    required this.finishedAt,
    required this.files,
    required this.added,
    required this.removed,
    required this.failed,
    required this.failures,
  });

  factory ScanReport.fromJson(Json json) => ScanReport(
    finishedAt: _time(json['finished_at']),
    files: json['files'] as int,
    added: json['added'] as int,
    removed: json['removed'] as int,
    failed: json['failed'] as int,
    failures: _each(json['failures'], UnreadableFile.fromJson),
  );

  final DateTime? finishedAt;
  final int files;
  final int added;
  final int removed;

  /// How many files could not be read. [failures] has the first of them.
  final int failed;
  final List<UnreadableFile> failures;
}

/// Where scanning the music folder has got to.
class ScanState {
  const ScanState({required this.running, this.last, this.error});

  factory ScanState.fromJson(Json json) => ScanState(
    running: json['running'] as bool,
    last: switch (json['last_scan']) {
      final Json report => ScanReport.fromJson(report),
      _ => null,
    },
    error: json['last_error'] as String?,
  );

  final bool running;
  final ScanReport? last;

  /// Why the last scan stopped early, if it did.
  final String? error;
}

/// How far measuring the library's audio has got, in one respect.
class Measuring {
  const Measuring({
    required this.measured,
    required this.waiting,
    required this.failed,
  });

  factory Measuring.fromJson(Json json) => Measuring(
    measured: json['measured'] as int,
    waiting: json['waiting'] as int,
    failed: json['failed'] as int,
  );

  final int measured;
  final int waiting;
  final int failed;

  int get total => measured + waiting + failed;

  /// How many there is nothing more to do for.
  int get done => measured + failed;
}

/// How many requests are in one of the fetcher's queues.
class QueueCounts {
  const QueueCounts({required this.waiting, required this.running});

  factory QueueCounts.fromJson(Json json) => QueueCounts(
    waiting: json['waiting'] as int,
    running: json['running'] as int,
  );

  final int waiting;
  final int running;

  @override
  bool operator ==(Object other) =>
      other is QueueCounts &&
      other.waiting == waiting &&
      other.running == running;

  @override
  int get hashCode => Object.hash(waiting, running);
}

enum DirectState { untried, answering, unreachable, refusing, resting }

/// How asking YouTube Music directly is going.
class DirectStatus {
  const DirectStatus({required this.state, this.restingFor});

  factory DirectStatus.fromJson(Json json) => DirectStatus(
    state: DirectState.values.asNameMap()[json['state']] ?? DirectState.untried,
    restingFor: switch (json['resting_seconds']) {
      final int seconds => Duration(seconds: seconds),
      _ => null,
    },
  );

  final DirectState state;

  /// While resting, for how much longer.
  final Duration? restingFor;

  bool get resting => state == DirectState.resting;
}

/// The part of how the server is that changes from moment to moment.
class ServerStatus {
  const ServerStatus({
    required this.serverVersion,
    required this.coreVersion,
    required this.uptime,
    required this.albums,
    required this.tracks,
    required this.tracksWithAudio,
    required this.loudness,
    required this.levels,
    required this.fill,
    required this.upgrade,
    required this.youtubeEnabled,
    this.scan,
    this.streams,
    this.searches,
  });

  factory ServerStatus.fromJson(Json json) {
    final library = json['library'] as Json;
    final loudness = json['loudness'] as Json;
    final queues = json['queues'] as Json;
    final youtube = json['youtube_music'] as Json;
    DirectStatus? direct(String key) => switch (youtube[key]) {
      final Json status => DirectStatus.fromJson(status),
      _ => null,
    };
    return ServerStatus(
      serverVersion: json['server_version'] as String,
      coreVersion: json['core_version'] as String,
      uptime: Duration(seconds: json['uptime_seconds'] as int),
      albums: library['albums'] as int,
      tracks: library['tracks'] as int,
      tracksWithAudio: library['tracks_with_audio'] as int,
      loudness: Measuring.fromJson(loudness),
      levels: Measuring.fromJson(loudness['levels'] as Json),
      fill: QueueCounts.fromJson(queues['fill'] as Json),
      upgrade: QueueCounts.fromJson(queues['upgrade'] as Json),
      youtubeEnabled: youtube['enabled'] as bool,
      streams: direct('streams'),
      searches: direct('searches'),
      scan: switch (json['scan']) {
        final Json scan => ScanState.fromJson(scan),
        _ => null,
      },
    );
  }

  final String serverVersion;
  final String coreVersion;
  final Duration uptime;
  final int albums;
  final int tracks;
  final int tracksWithAudio;
  final Measuring loudness;
  final Measuring levels;

  /// Fetching audio for what has none.
  final QueueCounts fill;

  /// Looking for better audio.
  final QueueCounts upgrade;

  /// Whether YouTube Music is turned on as a source of audio.
  final bool youtubeEnabled;

  /// YouTube Music asked directly to fetch and stream, and for searches:
  /// `null` where it is not.
  final DirectStatus? streams;
  final DirectStatus? searches;

  /// `null` without a music folder.
  final ScanState? scan;
}

enum ToolState { ready, notSet, notFound, failed }

/// A program the server runs.
class ServerTool {
  const ServerTool({required this.state, this.version});

  factory ServerTool.fromJson(Json json) => ServerTool(
    state: switch (json['state']) {
      'ready' => ToolState.ready,
      'not_set' => ToolState.notSet,
      'not_found' => ToolState.notFound,
      _ => ToolState.failed,
    },
    version: json['version'] as String?,
  );

  final ToolState state;
  final String? version;
}

class ServerTools {
  const ServerTools({required this.ytdlp, required this.ffmpeg});

  factory ServerTools.fromJson(Json json) => ServerTools(
    ytdlp: ServerTool.fromJson(json['ytdlp'] as Json),
    ffmpeg: ServerTool.fromJson(json['ffmpeg'] as Json),
  );

  final ServerTool ytdlp;
  final ServerTool ffmpeg;
}

/// A disk the server keeps things on.
class ServerDisk {
  const ServerDisk({
    required this.holdsData,
    required this.holdsMusic,
    required this.free,
    required this.total,
    required this.low,
  });

  factory ServerDisk.fromJson(Json json) => ServerDisk(
    holdsData: json['holds'] == 'data',
    holdsMusic: json['holds'] == 'music',
    free: json['free_bytes'] as int,
    total: json['total_bytes'] as int,
    low: json['low'] as bool,
  );

  /// The disks of [disks], each once. The server asks by folder, so where
  /// the data and the music share a disk it gives it twice: as big both
  /// times and as full, give or take what was written between the asking.
  static List<ServerDisk> eachOnce(List<ServerDisk> disks) {
    if (disks case [final first, final second]
        when first.total == second.total &&
            (first.free - second.free).abs() < _writtenBetween) {
      return [
        ServerDisk(
          holdsData: true,
          holdsMusic: true,
          free: first.free,
          total: first.total,
          low: first.low || second.low,
        ),
      ];
    }
    return disks;
  }

  static const _writtenBetween = 16 * 1024 * 1024;

  final bool holdsData;
  final bool holdsMusic;
  final int free;
  final int total;
  final bool low;

  /// What to call it, going by what is on it.
  String get name => holdsData && holdsMusic
      ? 'The disk with the data and music'
      : holdsMusic
      ? "The music folder's disk"
      : "The server's data disk";
}

/// How much room what the server keeps takes, in bytes.
class ServerStorage {
  const ServerStorage({
    required this.database,
    required this.fetched,
    required this.pictures,
    required this.streaming,
    required this.disks,
    this.cachedAudio,
    this.music,
  });

  factory ServerStorage.fromJson(Json json) => ServerStorage(
    database: json['database_bytes'] as int,
    fetched: json['fetched_bytes'] as int,
    pictures: json['pictures_bytes'] as int,
    streaming: json['streaming_bytes'] as int,
    cachedAudio: json['cached_audio_bytes'] as int?,
    music: json['music_bytes'] as int?,
    disks: ServerDisk.eachOnce(_each(json['disks'], ServerDisk.fromJson)),
  );

  final int database;
  final int fetched;
  final int pictures;
  final int streaming;

  /// Of [fetched], the audio of songs nobody saved: what the room for
  /// streamed audio holds. `null` from a server older than that.
  final int? cachedAudio;

  /// `null` without a music folder.
  final int? music;
  final List<ServerDisk> disks;
}

/// How much room what the server caches may take, and for how long (see
/// docs/persistence.md).
class ServerLimits {
  const ServerLimits({
    required this.streamKeepHours,
    required this.popularKeepDays,
    required this.streamBudgetGb,
    required this.pictureBudgetGb,
  });

  factory ServerLimits.fromJson(Json json) => ServerLimits(
    streamKeepHours: json['stream_keep_hours'] as int,
    popularKeepDays: json['popular_keep_days'] as int,
    streamBudgetGb: json['stream_budget_gb'] as int,
    pictureBudgetGb: json['picture_budget_gb'] as int,
  );

  /// Hours the audio of a song streamed and not saved is kept after it
  /// last played.
  final int streamKeepHours;

  /// Days it is kept instead for a song played often.
  final int popularKeepDays;

  /// Gigabytes such audio may take.
  final int streamBudgetGb;

  /// Gigabytes pictures nothing saved needs may take.
  final int pictureBudgetGb;

  Json toJson() => {
    'stream_keep_hours': streamKeepHours,
    'popular_keep_days': popularKeepDays,
    'stream_budget_gb': streamBudgetGb,
    'picture_budget_gb': pictureBudgetGb,
  };

  ServerLimits copyWith({
    int? streamKeepHours,
    int? popularKeepDays,
    int? streamBudgetGb,
    int? pictureBudgetGb,
  }) => ServerLimits(
    streamKeepHours: streamKeepHours ?? this.streamKeepHours,
    popularKeepDays: popularKeepDays ?? this.popularKeepDays,
    streamBudgetGb: streamBudgetGb ?? this.streamBudgetGb,
    pictureBudgetGb: pictureBudgetGb ?? this.pictureBudgetGb,
  );
}

/// A fetch or upgrade that failed and has not worked since.
class FetchFailure {
  const FetchFailure({
    required this.isUpgrade,
    required this.title,
    required this.error,
    this.artist,
    this.failedAt,
  });

  factory FetchFailure.fromJson(Json json) => FetchFailure(
    isUpgrade: json['kind'] == 'upgrade',
    title: json['title'] as String,
    artist: json['artist'] as String?,
    error: json['error'] as String,
    failedAt: _time(json['failed_at']),
  );

  final bool isUpgrade;

  /// The song's, whatever asked for it: it can be one someone streamed or
  /// favourited, though the server never says who.
  final String title;

  /// `null` for a song that credits nobody.
  final String? artist;

  /// Why, with any of a source's secrets taken out by the server.
  final String error;
  final DateTime? failedAt;
}

/// Where the contact the server sends was set.
enum ContactFrom { administration, environment }

/// Who the services the server asks for metadata, pictures and lyrics are
/// told to contact about it, in the User-Agent of every request.
class ServerContact {
  const ServerContact({
    required this.userAgent,
    this.value,
    this.environment,
    this.inUse,
    this.from,
  });

  factory ServerContact.fromJson(Json json) => ServerContact(
    value: json['value'] as String?,
    environment: json['environment'] as String?,
    inUse: json['in_use'] as String?,
    from: switch (json['from']) {
      'administration' => ContactFrom.administration,
      'environment' => ContactFrom.environment,
      _ => null,
    },
    userAgent: json['user_agent'] as String,
  );

  /// What has been set in Administration, if anything.
  final String? value;

  /// What MODULO_CONTACT says on the server, if it is set.
  final String? environment;

  /// What is sent: [value] when it is set, and [environment] otherwise.
  final String? inUse;
  final ContactFrom? from;

  /// The whole User-Agent sent.
  final String userAgent;
}
