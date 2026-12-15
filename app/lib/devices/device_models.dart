import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';

/// A queue entry as devices tell each other of it.
Json queueItemToJson(QueueItem item) => {
  'track': item.track.toJson(),
  'album_title': item.albumTitle,
  'album_id': ?item.albumId,
  'recording': ?item.recording,
  'album_musicbrainz_id': ?item.albumMusicbrainzId,
  if (item.fromRadio) 'from_radio': true,
  'played_from': ?item.playedFrom,
  'page': ?item.page,
  'song_source': ?item.songSource,
  'picture': ?item.picture,
};

/// Read back from [queueItemToJson]; `null` for an entry that makes no
/// sense.
QueueItem? queueItemFromJson(Object? json) {
  if (json is! Json || json['track'] is! Json) return null;
  try {
    return QueueItem(
      track: Track.fromJson(json['track'] as Json),
      albumTitle: json['album_title'] as String? ?? '',
      albumId: json['album_id'] as String?,
      recording: json['recording'] as String?,
      albumMusicbrainzId: json['album_musicbrainz_id'] as String?,
      fromRadio: json['from_radio'] as bool? ?? false,
      playedFrom: json['played_from'] as String?,
      page: json['page'] as String?,
      songSource: json['song_source'] as String?,
      picture: json['picture'] as String?,
    );
  } on Object {
    return null;
  }
}

List<QueueItem> queueFromJson(Object? json) => [
  if (json is List<dynamic>)
    for (final entry in json) ?queueItemFromJson(entry),
];

Repeat _repeatOf(Object? name) =>
    Repeat.values.where((repeat) => repeat.name == name).firstOrNull ??
    Repeat.off;

Duration _ms(Object? value) =>
    Duration(milliseconds: value is num ? value.round() : 0);

/// What a device plays: its queue, where in it, and how.
class PlayerSnapshot {
  const PlayerSnapshot({
    this.queue = const [],
    this.queueVersion = 0,
    this.index = 0,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.repeat = Repeat.off,
    this.shuffled = false,
    this.volume,
    this.radio,
    this.error,
  });

  /// [queue] is the one to keep when the JSON has none, as the server
  /// leaves it out when it has not changed.
  factory PlayerSnapshot.fromJson(Json json, {List<QueueItem>? queue}) =>
      PlayerSnapshot(
        queue: json.containsKey('queue')
            ? queueFromJson(json['queue'])
            : queue ?? const [],
        queueVersion: (json['queue_version'] as num?)?.toInt() ?? 0,
        index: (json['index'] as num?)?.toInt() ?? 0,
        position: _ms(json['position_ms']),
        duration: _ms(json['duration_ms']),
        playing: json['playing'] as bool? ?? false,
        repeat: _repeatOf(json['repeat']),
        shuffled: json['shuffled'] as bool? ?? false,
        volume: (json['volume'] as num?)?.toDouble(),
        radio: RadioStation.fromJson(json['radio']),
        error: json['error'] as String?,
      );

  final List<QueueItem> queue;

  /// The playing device's count of changes to its queue. Commands that name
  /// a place in the queue carry it, so a device whose queue has changed
  /// since can tell.
  final int queueVersion;
  final int index;

  /// How far into the current track, when this was said.
  final Duration position;
  final Duration duration;
  final bool playing;
  final Repeat repeat;
  final bool shuffled;

  /// From 0 to 1, where the device has a volume of its own.
  final double? volume;
  final RadioStation? radio;

  /// Why the device could not play, while that is what it shows.
  final String? error;

  QueueItem? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  bool get isEmpty => queue.isEmpty;

  /// How long the current track is: as the device said, or until it knows,
  /// as the catalog does.
  Duration get length => duration > Duration.zero
      ? duration
      : current?.track.duration ?? Duration.zero;

  /// As sent to the server. [withQueue] false leaves the queue out.
  ///
  /// As a song begins, the engine can say it is a moment before its start:
  /// that is sent as its start, as servers refuse a time below zero.
  Json toJson({bool withQueue = true}) => {
    if (withQueue) 'queue': [for (final item in queue) queueItemToJson(item)],
    'queue_version': queueVersion,
    'index': index,
    'position_ms': position.isNegative ? 0 : position.inMilliseconds,
    'duration_ms': duration.isNegative ? 0 : duration.inMilliseconds,
    'playing': playing,
    'repeat': repeat.name,
    'shuffled': shuffled,
    'volume': ?volume,
    'radio': radio?.toJson(),
    'error': ?error,
  };

  PlayerSnapshot copyWith({
    List<QueueItem>? queue,
    int? index,
    Duration? position,
    Duration? duration,
    bool? playing,
    Repeat? repeat,
    bool? shuffled,
    double? volume,
    bool clearError = false,
  }) => PlayerSnapshot(
    queue: queue ?? this.queue,
    queueVersion: queueVersion,
    index: index ?? this.index,
    position: position ?? this.position,
    duration: duration ?? this.duration,
    playing: playing ?? this.playing,
    repeat: repeat ?? this.repeat,
    shuffled: shuffled ?? this.shuffled,
    volume: volume ?? this.volume,
    radio: radio,
    error: clearError ? null : error,
  );
}

/// When a playing device was where [state] says, by this device's clock:
/// its own word on it, `position_at`, by the server's clock, which is
/// [serverAhead] of this device's. `exact` where it gave it to the
/// microsecond, as an app does that lines its sound up with others; `null`
/// where it gave none, or the clocks have yet to be compared.
({DateTime at, bool exact})? saidAt(Object? state, Duration? serverAhead) {
  if (state is! Json || serverAhead == null) return null;
  final (at, exact) = switch ((state['position_at_us'], state['position_at'])) {
    (final num micros, _) => (micros.round(), true),
    (_, final num millis) => (millis.round() * 1000, false),
    _ => (null, false),
  };
  if (at == null) return null;
  return (
    at: DateTime.fromMicrosecondsSinceEpoch(at).subtract(serverAhead),
    exact: exact,
  );
}

/// Another of the account's devices, or this one, as the server says.
class RemoteDevice {
  const RemoteDevice({
    required this.id,
    required this.name,
    this.platform,
    this.online = false,
    this.asleep = false,
    this.state,
    required this.heardAt,
    required this.seenAt,
    this.exact = false,
    this.toldWhen = false,
  });

  /// [previous] is what was known of it before, whose queue is kept if
  /// this does not bring one. [now] is when this came. With [serverAhead],
  /// how far the server's clock is ahead of this device's, its own word on
  /// when it was where it says is taken: see [saidAt].
  factory RemoteDevice.fromJson(
    Json json, {
    RemoteDevice? previous,
    required DateTime now,
    Duration? serverAhead,
  }) {
    final state = json['state'];
    final updatedAgo = _ms(json['updated_ms_ago']);
    final said = saidAt(state, serverAhead);
    return RemoteDevice(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'A device',
      platform: json['platform'] as String?,
      online: json['online'] as bool? ?? false,
      asleep: json['asleep'] == true,
      state: state is Json
          ? PlayerSnapshot.fromJson(state, queue: previous?.state?.queue)
          : null,
      // When the state was true, by this device's clock: as the device
      // said, or else when the server heard it.
      heardAt: said?.at ?? now.subtract(updatedAgo),
      exact: said?.exact ?? false,
      toldWhen: said != null,
      seenAt: now.subtract(_ms(json['seen_ms_ago'])),
    );
  }

  final String id;
  final String name;

  /// `windows`, `android`, `web`, ..., as the device said.
  final String? platform;
  final bool online;

  /// Online, but out of sight where nothing keeps it awake, as a phone's
  /// browser is: music sent to it can't start until it is opened.
  final bool asleep;
  final PlayerSnapshot? state;

  /// When [state] was true, by this device's clock.
  final DateTime heardAt;

  /// Whether [heardAt] is the device's own word on it, to the microsecond,
  /// as devices playing together line up by: see [saidAt].
  final bool exact;

  /// Whether [heardAt] is the device's own word on it, by the server's
  /// clock, to the millisecond at least: it moves with what is known of
  /// that clock (see [toldAgain]).
  final bool toldWhen;

  /// The same, the server's clock now known to be [by] further behind this
  /// device's than when its word was taken.
  RemoteDevice toldAgain(Duration by) => !toldWhen || state == null
      ? this
      : withState(
          state!,
          heardAt: heardAt.add(by),
          exact: exact,
          toldWhen: true,
        );

  /// When it was last connected, by this device's clock.
  final DateTime seenAt;

  /// Whether it has a queue to carry on from.
  bool get hasQueue => state?.current != null;

  bool get playing => online && (state?.playing ?? false);

  /// How far into its track it is at [now]: further than it said by the
  /// time since, while it plays.
  Duration positionAt(DateTime now) {
    final state = this.state;
    if (state == null) return Duration.zero;
    if (!playing) return state.position;
    final position = state.position + now.difference(heardAt);
    final length = state.length;
    return length > Duration.zero && position > length ? length : position;
  }

  /// The same device, playing [state] as of [heardAt], [exact] as that is.
  RemoteDevice withState(
    PlayerSnapshot state, {
    required DateTime heardAt,
    bool exact = false,
    bool toldWhen = false,
  }) => RemoteDevice(
    id: id,
    name: name,
    platform: platform,
    online: online,
    asleep: asleep,
    state: state,
    heardAt: heardAt,
    seenAt: seenAt,
    exact: exact,
    toldWhen: toldWhen,
  );

  RemoteDevice copyWith({String? name, bool? online, DateTime? seenAt}) =>
      RemoteDevice(
        id: id,
        name: name ?? this.name,
        platform: platform,
        online: online ?? this.online,
        asleep: asleep,
        state: state,
        heardAt: heardAt,
        seenAt: seenAt ?? this.seenAt,
        exact: exact,
        toldWhen: toldWhen,
      );
}
