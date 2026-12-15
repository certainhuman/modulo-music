import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/remote_link.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/now_playing.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/stream_quality.dart';

export 'package:modulo/playback/playback_engine.dart' show Repeat;
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/in_step.dart' show hear;
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/system/system_media_session.dart';

/// What [QueueItem.playedFrom] says of a song played from its own album,
/// which [QueueItem.albumId] or [QueueItem.albumMusicbrainzId] tells.
const playedFromAlbum = 'album';

/// A track in the play queue, with what the player shows alongside it.
class QueueItem {
  const QueueItem({
    required this.track,
    required this.albumTitle,
    this.albumId,
    this.recording,
    this.albumMusicbrainzId,
    this.fromRadio = false,
    this.playedFrom,
    this.page,
    this.songSource,
    this.picture,
  });

  /// A song to play next that the server may not have added yet: it adds
  /// it when it starts to stream, and the controller then swaps in the
  /// real track.
  QueueItem.upcoming(
    Upcoming upcoming, {
    required this.albumTitle,
    this.albumMusicbrainzId,
    this.fromRadio = false,
    this.playedFrom,
  }) : page = null,
       songSource = null,
       picture = null,
       track = Track(
         id: 'recording:${upcoming.musicbrainzId}',
         title: upcoming.title,
         duration: upcoming.duration,
         artists: upcoming.artists.isNotEmpty
             ? upcoming.artists
             : [ArtistCredit(name: upcoming.artist)],
         renditions: const [],
       ),
       albumId = null,
       recording = upcoming.musicbrainzId;

  /// From a track in a list of the person's own, such as a playlist.
  /// A song of a page at a link (a YouTube Music album, a playlist) that
  /// the server adds only once it plays: until then it stands for itself,
  /// and nothing of the page is in the catalog.
  QueueItem.fromLink(LinkPreview preview, LinkTrack song, {this.playedFrom})
    : track = Track(
        id: 'link:${song.source}',
        title: song.title,
        duration: song.duration,
        artists: [ArtistCredit(name: song.artist)],
        renditions: const [],
      ),
      albumTitle = preview.kind == 'Album' ? preview.title : '',
      albumId = null,
      recording = null,
      albumMusicbrainzId = null,
      fromRadio = false,
      page = preview.url,
      songSource = song.source,
      // An album's songs have its cover; a playlist's, their own.
      picture = preview.kind == 'Album'
          ? preview.picture ?? song.picture
          : song.picture ?? preview.picture;

  QueueItem.listed(
    ListedTrack listed, {
    this.fromRadio = false,
    this.playedFrom,
  }) : page = null,
       songSource = null,
       picture = null,
       track = listed.track,
       albumTitle = listed.album?.title ?? listed.releaseGroup?.title ?? '',
       albumId = listed.album?.id,
       recording = null,
       albumMusicbrainzId = listed.album == null
           ? listed.releaseGroup?.musicbrainzId
           : null;

  final Track track;

  /// Empty for a track that is on no album.
  final String albumTitle;
  final String? albumId;

  /// For a song not yet added: its MusicBrainz recording.
  final String? recording;

  /// The album's MusicBrainz release group, for an album not in the
  /// catalog: what its cover is found by.
  final String? albumMusicbrainzId;

  /// Put in the queue by a radio station rather than by the person.
  final bool fromRadio;

  /// The list it was played from, as `kind:id`, for that list's page to
  /// tell that its songs are playing: `playlist:…`, `artist:…`,
  /// `favorites`, or [playedFromAlbum] for its own album. `null` for one
  /// put in the queue by itself.
  final String? playedFrom;

  /// For a song of a page: the page, and where the song streams from, as
  /// the page says. Kept once the song is added, so that the page's rows
  /// know it is the one playing.
  final String? page;
  final String? songSource;

  /// Its cover's address on the site it came from, for a song from a page,
  /// which the catalog may not have.
  final String? picture;

  /// The cover of its album.
  ArtSource? get art => switch ((albumId, albumMusicbrainzId, picture)) {
    (final id?, _, _) => ArtSource.album(id),
    (null, final musicbrainzId?, _) => ArtSource.releaseGroup(musicbrainzId),
    (null, null, final picture?) => ArtSource.remote(picture),
    _ => null,
  };

  /// Whether [track] only stands in for a song not yet added.
  bool get isUpcoming =>
      recording != null ||
      (songSource != null && track.id == 'link:$songSource');

  /// The track as favorites and playlists hold one.
  ListedTrack get listed => ListedTrack(
    track: track,
    album: switch (albumId) {
      final id? => AlbumRef(id: id, title: albumTitle),
      null => null,
    },
    releaseGroup: switch ((albumId, albumMusicbrainzId)) {
      (null, final musicbrainzId?) => ReleaseGroupRef(
        musicbrainzId: musicbrainzId,
        title: albumTitle,
      ),
      _ => null,
    },
  );
}

class PlaybackState {
  const PlaybackState({
    this.queue = const [],
    this.index = 0,
    this.playing = false,
    this.duration = Duration.zero,
    this.error,
    this.repeat = Repeat.off,
    this.shuffled = false,
    this.radio,
    this.remote,
    this.here,
    this.startedBy,
    this.waiting = false,
  });

  final List<QueueItem> queue;
  final int index;
  final bool playing;

  /// Whether playback stopped where it needs the server, which cannot be
  /// reached, and nothing after it is on this device: it waits there, and
  /// goes on from there once the server is back.
  final bool waiting;

  /// What the player says in place of who made the track, if anything:
  /// that it could not be played, and why, or that it waits for the
  /// server. Only the first is a failure ([error]).
  String? get notice => switch (error) {
    final error? => 'Could not play: $error',
    null when waiting => waitingNotice,
    null => null,
  };

  static const waitingNotice = 'Waiting for the server';

  /// What happens at the end of a track.
  final Repeat repeat;

  /// Whether what is up next was put in a random order.
  final bool shuffled;

  /// Length of the current track; zero until it is known.
  final Duration duration;

  /// The most recent playback failure, until something else is played.
  final String? error;

  /// The radio station that keeps the queue going, if one is on.
  final RadioStation? radio;

  /// Another device this app controls, while it does. All of this state is
  /// then that device's, and the app's controls act on it.
  final RemoteDevice? remote;

  /// While the app controls another device, this device's own playback:
  /// waiting, or playing on alongside.
  final PlaybackState? here;

  /// The name of the device that started what plays here, if another did.
  final String? startedBy;

  QueueItem? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  bool get hasPrevious => index > 0;

  /// Whether there is a track to go on to: after this one, or the first
  /// again when repeating them all.
  bool get hasNext =>
      index < queue.length - 1 || (repeat == Repeat.all && queue.isNotEmpty);

  /// What plays after the current track, in order.
  List<QueueItem> get upNext =>
      index + 1 < queue.length ? queue.sublist(index + 1) : const [];

  PlaybackState copyWith({
    List<QueueItem>? queue,
    int? index,
    bool? playing,
    Duration? duration,
    String? error,
    bool clearError = false,
    String? startedBy,
    bool clearStartedBy = false,
    Repeat? repeat,
    bool? shuffled,
    RadioStation? radio,
    bool clearRadio = false,
    bool? waiting,
  }) => PlaybackState(
    queue: queue ?? this.queue,
    index: index ?? this.index,
    playing: playing ?? this.playing,
    duration: duration ?? this.duration,
    error: clearError ? null : error ?? this.error,
    repeat: repeat ?? this.repeat,
    shuffled: shuffled ?? this.shuffled,
    radio: clearRadio ? null : radio ?? this.radio,
    remote: remote,
    here: here,
    startedBy: clearStartedBy ? null : startedBy ?? this.startedBy,
    waiting: waiting ?? this.waiting,
  );

  /// The other device's state, with [here] as this device's own.
  PlaybackState _beside(PlaybackState here) => PlaybackState(
    queue: queue,
    index: index,
    playing: playing,
    duration: duration,
    error: error,
    repeat: repeat,
    shuffled: shuffled,
    radio: radio,
    remote: remote,
    here: here,
    waiting: waiting,
  );
}

/// The time now, to the microsecond (see [preciseNow]). Replaced in tests.
final clockProvider = Provider<DateTime Function()>((ref) => preciseNow);

final playbackEngineProvider = Provider<PlaybackEngine>((ref) {
  final engine = MediaKitEngine(
    quality: ref.read(qualityPolicyProvider),
    // As any request's failure to reach the server is.
    onUnreachable: (error) {
      if (ref.mounted) {
        unawaited(ref.read(onlineProvider.notifier).unreachable(error));
      }
    },
  );
  ref.onDispose(engine.dispose);
  return engine;
});

/// Position within the current track. Kept apart from [PlaybackState]
/// because it changes several times a second.
///
/// Where the engine can say exactly where the sound heard now is (see
/// [PlaybackEngine.sounding]), it is that, and what the engine says as it
/// plays, which lags the sound, only counts where it tells of a jump:
/// what is shown keeps to what is heard. While the app controls another
/// device, it is that device's, worked out from what it last said.
final playbackPositionProvider = StreamProvider<Duration>((ref) {
  final remote = ref.watch(playbackProvider.select((state) => state.remote));
  final heard = ref.read(heardSoundProvider)..last = null;
  if (remote != null) {
    return _positionOf(remote, ref.watch(clockProvider));
  }
  // Where it stopped to wait for the server, whatever the engine has.
  if (ref.watch(playbackProvider.select((state) => state.waiting))) {
    return Stream.value(ref.read(playbackProvider.notifier).localPosition);
  }
  final engine = ref.watch(playbackEngineProvider);
  // Where it was, until the engine next says: coming back from controlling
  // another device, the engine stays quiet until it plays.
  return _soundOf(
    engine,
    first: ref.read(playbackProvider.notifier).localPosition,
    steady: ref.watch(steadyClockProvider),
    heard: heard,
  );
});

/// Where this device's sound was last heard to be exactly, and when by the
/// [steadyClockProvider]'s time: kept by [playbackPositionProvider] while
/// something watches it, and drawn by, through [playbackClockProvider].
/// `null` while the engine can't tell, as while paused.
class HeardSound {
  ({Duration position, Duration at})? last;
}

final heardSoundProvider = Provider<HeardSound>((ref) => HeardSound());

/// How often where the sound is heard exactly is asked, while it plays:
/// what shows it, as the seek bar's time, is never further behind.
const _hearEvery = Duration(milliseconds: 50);

/// What the engine says as it plays lags the sound by up to a tenth of a
/// second: out by more than this, it tells of a jump.
const _jumpBeyond = Duration(milliseconds: 150);

/// [engine]'s position from [first] on: what it says, and where it can,
/// where its sound is heard to be exactly, every [_hearEvery].
Stream<Duration> _soundOf(
  PlaybackEngine engine, {
  required Duration first,
  required Duration Function() steady,
  required HeardSound heard,
}) {
  StreamSubscription<Duration>? said;
  Timer? asking;
  var waiting = false;
  late final StreamController<Duration> out;
  DateTime steadyTime() =>
      DateTime.fromMicrosecondsSinceEpoch(steady().inMicroseconds);
  Future<void> ask() async {
    if (waiting) return;
    waiting = true;
    try {
      final now = await hear(engine, steadyTime);
      if (out.isClosed) return;
      // Before the song's start, the end of the one before still sounds.
      if (now == null || now.position.isNegative) {
        heard.last = null;
        return;
      }
      final at = Duration(microseconds: now.at.microsecondsSinceEpoch);
      heard.last = (position: now.position, at: at);
      out.add(now.position + (steady() - at));
    } on Object {
      heard.last = null;
    } finally {
      waiting = false;
    }
  }

  out = StreamController<Duration>(
    onListen: () {
      out.add(first);
      said = engine.position.listen((position) {
        final last = heard.last;
        if (last != null) {
          final expected = last.position + (steady() - last.at);
          // Where it is heard to be now, rather than where it said.
          if ((position - expected).abs() <= _jumpBeyond) {
            out.add(expected);
            return;
          }
          // Sought, or on to another song: heard afresh at once.
          heard.last = null;
          unawaited(ask());
        }
        out.add(position);
      }, onError: out.addError);
      asking = Timer.periodic(_hearEvery, (_) => unawaited(ask()));
    },
    onCancel: () async {
      asking?.cancel();
      heard.last = null;
      await said?.cancel();
    },
  );
  return out.stream;
}

Stream<Duration> _positionOf(
  RemoteDevice remote,
  DateTime Function() clock,
) async* {
  yield remote.positionAt(clock());
  if (!remote.playing) return;
  // As often as the engine here says where it is, so that what moves with
  // it moves as smoothly: every quarter second, the seek bar stepped.
  yield* Stream.periodic(
    const Duration(milliseconds: 50),
    (_) => remote.positionAt(clock()),
  );
}

/// Time that only moves forward, whatever the wall clock does, as a
/// duration from some fixed moment. Replaced in tests.
final steadyClockProvider = Provider<Duration Function()>((ref) {
  final stopwatch = Stopwatch()..start();
  return () => stopwatch.elapsed;
});

/// Where playback is, between the moments the engine says: the position it
/// last said, and when that was on the [steadyClockProvider].
@immutable
class PlaybackClock {
  const PlaybackClock({
    required this.position,
    required this.at,
    required this.playing,
  });

  /// The position last said.
  final Duration position;

  /// When it was said.
  final Duration at;
  final bool playing;

  /// How far past what was last said the position is worked out to be. If
  /// the engine says nothing for longer, it has most likely stopped to
  /// wait for audio.
  static const furthestAhead = Duration(seconds: 1);

  /// Where playback is worked out to be at [now].
  Duration positionAt(Duration now) {
    if (!playing) return position;
    final since = now - at;
    return position +
        (since < Duration.zero
            ? Duration.zero
            : since > furthestAhead
            ? furthestAhead
            : since);
  }
}

/// Where playback is, smoothly, for what moves with the music: the same
/// for whatever asks at the same moment. Like [playbackPositionProvider],
/// it follows another device while the app controls one.
final playbackClockProvider = NotifierProvider<PlaybackClocks, PlaybackClock>(
  PlaybackClocks.new,
);

class PlaybackClocks extends Notifier<PlaybackClock> {
  /// What the engine last said of where it is, as it said it: each time it
  /// says, even the same, the clock starts again from there.
  AsyncValue<Duration>? _heard;

  // Worked out again from what it watches, rather than set as that changes:
  // it may change as a widget first asks for it, which is no time to tell
  // others that something changed.
  @override
  PlaybackClock build() {
    final now = ref.watch(steadyClockProvider);
    final heard = ref.watch(playbackPositionProvider);
    final playing = ref.watch(
      playbackProvider.select((state) => state.playing),
    );
    final remote = ref.watch(playbackProvider.select((state) => state.remote));
    final said = identical(heard, _heard) ? null : heard.value;
    _heard = heard;
    final at = now();
    if (remote != null) {
      // As that device last said, by when it said it: the same moment of
      // the song as is heard there.
      return PlaybackClock(
        position: remote.positionAt(ref.read(clockProvider)()),
        at: now(),
        playing: remote.playing,
      );
    }
    // Where the sound was heard exactly, by when it was.
    final exact = ref.read(heardSoundProvider).last;
    var clock = stateOrNull;
    if (clock == null) {
      return exact != null && playing
          ? PlaybackClock(position: exact.position, at: exact.at, playing: true)
          : PlaybackClock(
              position: heard.value ?? Duration.zero,
              at: at,
              playing: playing,
            );
    }
    if (said != null) {
      clock = exact != null && clock.playing
          ? PlaybackClock(position: exact.position, at: exact.at, playing: true)
          : PlaybackClock(position: said, at: at, playing: clock.playing);
    }
    if (playing != clock.playing) {
      // From where it had got to, so that pausing leaves it there.
      clock = PlaybackClock(
        position: clock.positionAt(at),
        at: at,
        playing: playing,
      );
    }
    return clock;
  }
}

/// The recording being started, from a search or an album looked at, while
/// the server makes sure it can be played.
final startingProvider = NotifierProvider<Starting, String?>(Starting.new);

class Starting extends Notifier<String?> {
  @override
  String? build() => null;

  void start(String musicbrainzId) => state = musicbrainzId;

  /// Done with [musicbrainzId], unless another has been started since.
  void done(String musicbrainzId) {
    if (state == musicbrainzId) state = null;
  }
}

/// Songs not yet added that could not be added as they started to play,
/// named as [unaddedKey] names them: what is looked up by the song, such
/// as its lyrics, waits, and adding it is tried again (see
/// [PlaybackController.addPlaying]).
final unaddedProvider = NotifierProvider<Unadded, Set<String>>(Unadded.new);

class Unadded extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void mark(String key) => state = {...state, key};

  void unmark(String key) {
    if (state.contains(key)) state = {...state}..remove(key);
  }
}

/// What a song not yet added is known by among [unaddedProvider]'s.
String unaddedKey(QueueItem item) =>
    item.recording ?? '${item.page} ${item.songSource}';

final playbackProvider = NotifierProvider<PlaybackController, PlaybackState>(
  PlaybackController.new,
);

/// The rendition that plays for [track]: the one saved or kept on this
/// device if there is one, and otherwise the best the server has.
Rendition? renditionPlayedFor(Ref ref, Track track) {
  final downloads = ref.read(downloadsProvider);
  final saved =
      downloads.renditionFor(track.id) ??
      ref.read(songCacheProvider).renditionOf(track.id);
  final listed = track.renditions.where((r) => r.id == saved).firstOrNull;
  // What the download knows of its audio, kept up to date with it, over
  // what the list it was queued from says: that may be older, from before
  // the audio was measured, or not list the rendition saved at all.
  if (downloads.savedRendition(track.id) case final known?
      when listed?.loudnessLufs == null) {
    return known;
  }
  return listed ?? track.renditions.firstOrNull;
}

/// The gain leveling plays the song playing here with, in dB: `null` while
/// leveling is off, nothing plays here, or the song is not measured yet.
final playingGainProvider = Provider<double?>((ref) {
  final leveling = ref.watch(levelingProvider);
  if (!leveling.enabled) return null;
  final (track, remote) = ref.watch(
    playbackProvider.select(
      (state) => (state.current?.track, state.remote != null),
    ),
  );
  if (track == null || remote) return null;
  // Again when what is saved or kept here changes.
  ref
    ..watch(downloadsProvider)
    ..watch(songCacheProvider);
  final rendition = renditionPlayedFor(ref, track);
  if (rendition?.loudnessLufs == null) return null;
  return leveling.gainFor(rendition);
});

/// What the player shows and acts on: this device's own playback (see
/// [LocalPlayer]), or another device the app controls, which it then shows
/// and asks. It turns what people do, in the app or through the operating
/// system's media controls, into what the device that plays is asked, and
/// keeps the system informed of what plays here.
class PlaybackController extends Notifier<PlaybackState> {
  /// Pressing "previous" this far into a track restarts it instead of going
  /// to the track before, as music players conventionally do.
  static const restartThreshold = LocalPlayer.restartThreshold;

  late PlaybackEngine _engine;
  late SystemMediaSession _system;

  LocalPlayer get _localPlayer => ref.read(localPlayerProvider.notifier);

  /// This device's own playback, whether or not the app controls another
  /// device.
  PlaybackState get _local => ref.read(localPlayerProvider);

  /// Keeps the system's media controls told what plays here.
  late final _nowPlaying = NowPlayingPublisher(
    ref,
    _system,
    () => (
      own: state.remote == null || _alongside ? _local : null,
      position: _localPlayer.position,
    ),
  );

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    _system = ref.watch(systemMediaSessionProvider);
    // As it changes, at once: what listens to the player counts on that.
    ref.listen(localPlayerProvider, (_, local) {
      state = state.remote == null ? local : state._beside(local);
    });
    final subscriptions = <StreamSubscription<void>>[
      _localPlayer.happened.listen(_happenedHere),
      _system.commands.listen((command) => unawaited(_obey(command))),
    ];
    listenSelf((_, _) => _nowPlaying.publish());
    ref.onDispose(() {
      _guessing?.cancel();
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return _local;
  }

  /// [album]'s tracks, as the queue holds them when played from it.
  static List<QueueItem> albumItems(AlbumDetail album) => [
    for (final entry in album.tracks)
      QueueItem(
        track: entry.track,
        albumTitle: album.album.title,
        albumId: album.album.id,
        playedFrom: playedFromAlbum,
      ),
  ];

  /// Plays [album] starting at the track with [startTrackId].
  Future<void> playAlbum(AlbumDetail album, {required String startTrackId}) {
    final items = albumItems(album);
    return playList(
      items,
      startAt: items.indexWhere((item) => item.track.id == startTrackId),
    );
  }

  /// Plays a whole album from its first track that can be played, or all
  /// of it in a random order. Returns whether anything could be.
  Future<bool> playWholeAlbum(AlbumDetail album, {bool shuffle = false}) async {
    final items = albumItems(album);
    if (shuffle) items.shuffle(_random);
    return playFromStart(items);
  }

  /// Plays [items] from the first that can be played, as a playlist's
  /// cover does. Returns whether any could be.
  Future<bool> playFromStart(List<QueueItem> items) async {
    final start = items.indexWhere(_localPlayer.canPlay());
    if (start < 0) return false;
    await playList(items, startAt: start);
    return true;
  }

  /// Plays [items] all in a random order, from the first that can be
  /// played. Returns whether any could be.
  Future<bool> playShuffled(List<QueueItem> items) =>
      playFromStart([...items]..shuffle(_random));

  final _random = math.Random();

  /// Plays [items] in order, starting with the one at [startAt].
  ///
  /// Not all of them need be playable. Tracks on this device play from
  /// there. The rest are streamed: tracks the server has no audio for are
  /// never queued, and if the one at [startAt] cannot be played, nothing
  /// is. Without the server, those it has audio for are queued all the
  /// same, to play once it is back, and it starts at the first at or after
  /// [startAt] that this device has; with none, nothing plays. Asked only
  /// to wait there ([play] false), it queues every one and waits at
  /// [startAt].
  ///
  /// A radio station playing stops, unless [radio] is the one to play on.
  ///
  /// It starts [at] that far into the first track, and paused unless
  /// [play]. While the app controls another device, that device plays it,
  /// unless it is to play [here] all the same, as another device asked:
  /// [startedBy] is then that device's name.
  Future<void> playList(
    List<QueueItem> items, {
    required int startAt,
    RadioStation? radio,
    Duration at = Duration.zero,
    bool play = true,
    bool here = false,
    String? startedBy,
  }) async {
    if (startAt < 0 || startAt >= items.length) return;
    if (!here && state.remote == null && _following) {
      // The party's host plays it, if it lets those listening.
      _toParty(
        'play',
        QueueWindow.fit(
          PlayerSnapshot(
            queue: items,
            index: startAt,
            position: at,
            playing: play,
            repeat: state.repeat,
            radio: radio,
          ),
        ).toJson(),
      );
      return;
    }
    if (!here && state.remote != null) {
      final asked = QueueWindow.fit(
        PlayerSnapshot(
          queue: items,
          index: startAt,
          position: at,
          playing: play,
          repeat: state.repeat,
          radio: radio,
        ),
      );
      _toRemote('play', asked.toJson());
      _guess(
        queue: asked.queue,
        index: asked.index,
        position: at,
        playing: play,
        shuffled: false,
      );
      return;
    }
    await _localPlayer.playList(
      items,
      startAt: startAt,
      radio: radio,
      at: at,
      play: play,
      startedBy: startedBy,
    );
  }

  /// Puts [items] into the queue as [enqueue] does, and says so in [say]:
  /// that [what] plays next or was added, or that none of it can be played
  /// now.
  Future<void> enqueueAndSay(
    List<QueueItem> items, {
    required bool next,
    required String what,
    required void Function(String message) say,
  }) async {
    final wasPlaying = state.queue.isNotEmpty;
    final added = await enqueue(items, next: next);
    if (added == 0) {
      // Said already: the device controlled is out of touch, or the
      // party's host does not let those listening add songs.
      if (state.remote != null || _following) return;
      say('Nothing in "$what" can be played right now.');
    } else if (wasPlaying) {
      say(next ? 'Playing "$what" next.' : 'Added "$what" to the queue.');
    }
  }

  /// Puts [items] into the queue: right after what is playing if [next],
  /// and otherwise at the end. With nothing playing, they start playing.
  /// Those that cannot be played now are left out. Returns how many went
  /// in.
  ///
  /// While the app controls another device they go into that one's queue,
  /// unless they are to go in [here], as another device asked.
  ///
  /// [at] puts them at that place in the queue instead, as where they were
  /// dropped in it.
  Future<int> enqueue(
    List<QueueItem> items, {
    required bool next,
    bool here = false,
    int? at,
  }) async {
    if (items.isEmpty) return 0;
    final remote = here ? null : state.remote;
    if (remote != null) {
      final asked = ref.read(remoteLinkProvider).command(remote, 'enqueue', {
        'items': [for (final item in items) queueItemToJson(item)],
        'next': next,
        'at': ?at,
      });
      return asked ? items.length : 0;
    }
    if (!here && _following) {
      final asked = _toParty('enqueue', {
        'items': [for (final item in items) queueItemToJson(item)],
        'next': next,
      });
      if (asked != null) return asked ? items.length : 0;
    }
    return _localPlayer.enqueue(items, next: next, at: at, fromElsewhere: here);
  }

  /// Moves the track at [from] in the queue to [to], as
  /// `queue.insert(to, queue.removeAt(from))` would. What is playing keeps
  /// playing.
  Future<void> moveInQueue(int from, int to, {bool here = false}) async {
    if (here) return _localPlayer.moveInQueue(from, to);
    final shown = state;
    final length = shown.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final current = shown.current;
    final queue = [...shown.queue];
    final moved = queue.removeAt(from);
    queue.insert(to, moved);
    final index = queue.indexWhere((item) => identical(item, current));
    if (
    // Not `from` and `to`, which a command already has: the devices it
    // is from and to.
    _queueAskedElsewhere(
      'move',
      {'from_index': from, 'to_index': to, ..._place(moved)},
      // The other device's own word follows, and replaces this.
      () => _guess(queue: queue, index: index, sameTrack: true),
    )) {
      return;
    }
    await _localPlayer.moveInQueue(from, to);
  }

  /// Takes the track at [index] out of the queue. Not the one playing.
  Future<void> removeFromQueue(int index, {bool here = false}) async {
    if (here) return _localPlayer.removeFromQueue(index);
    final shown = state;
    if (index == shown.index || index < 0 || index >= shown.queue.length) {
      return;
    }
    final removed = shown.queue[index];
    final queue = [...shown.queue]..removeAt(index);
    final playing = index < shown.index ? shown.index - 1 : shown.index;
    if (_queueAskedElsewhere('remove', {
      'index': index,
      ..._place(removed),
    }, () => _guess(queue: queue, index: playing, sameTrack: true))) {
      return;
    }
    await _localPlayer.removeFromQueue(index);
  }

  /// What Clear in Up next does: everything after what is playing goes, and
  /// so does what would fill it again, a station and autoplay alike. Autoplay
  /// stays off until it is turned on again.
  Future<void> clear({bool here = false}) async {
    await ref.read(autoplayProvider.notifier).set(false);
    if (!ref.mounted) return;
    await clearUpNext(here: here, autoplayToo: true);
  }

  /// Takes everything after what is playing out of the queue, and stops a
  /// station that would fill it again. With [autoplayToo], the device that
  /// plays turns autoplay off as well.
  Future<void> clearUpNext({
    bool here = false,
    bool autoplayToo = false,
  }) async {
    if (!here &&
        _queueAskedElsewhere('clear_up_next', {
          if (autoplayToo) 'autoplay': false,
        }, () => _guess(queue: state.queue.take(state.index + 1).toList()))) {
      return;
    }
    await _localPlayer.clearUpNext();
  }

  /// Takes [queue] as this device's own where it differs only after the
  /// track playing, which is at [index] in it and plays on as it is: what
  /// a listen party's host added, took out or put in another order.
  /// Returns whether it could; nothing changes where it could not.
  Future<bool> adoptUpNext(List<QueueItem> queue, int index) =>
      _localPlayer.adoptUpNext(queue, index);

  /// Plays the track at [index] in the queue from its start.
  Future<void> jumpTo(int index, {bool here = false}) async {
    final shown = here ? _local : state;
    if (index < 0 || index >= shown.queue.length) return;
    if (!here &&
        _toRemote('jump', {'index': index, ..._place(shown.queue[index])})) {
      _guess(index: index, position: Duration.zero, playing: true);
      return;
    }
    await _localPlayer.jumpTo(index, startedHere: !here);
  }

  /// Puts what is up next in a random order, or back in the order it was.
  Future<void> toggleShuffle({bool here = false}) async {
    if (!here && _toRemote('shuffle', {'on': !state.shuffled})) {
      _guess(shuffled: !state.shuffled);
      return;
    }
    await _localPlayer.toggleShuffle();
  }

  /// Goes from not repeating, to repeating everything, to repeating the
  /// track, and back.
  Future<void> cycleRepeat() async {
    final repeat = switch (state.repeat) {
      Repeat.off => Repeat.all,
      Repeat.all => Repeat.one,
      Repeat.one => Repeat.off,
    };
    await setRepeat(repeat);
  }

  /// What happens at the end of a track, from now on.
  Future<void> setRepeat(Repeat repeat, {bool here = false}) async {
    if (!here && _toRemote('repeat', {'mode': repeat.name})) {
      _guess(repeat: repeat);
      return;
    }
    await _localPlayer.setRepeat(repeat);
  }

  /// Plays a song found in a search at once, the server adding it as a
  /// song on its own, then queues the rest of its album after it.
  ///
  /// The server first makes sure it can be played: if it cannot, this
  /// throws saying why, and what was playing carries on.
  Future<void> playFound(TrackSearchResult found) async {
    final starting = ref.read(startingProvider.notifier)
      ..start(found.musicbrainzId);
    try {
      final item = await readyFound(found);
      final playsOn = state.remote?.id;
      await playList([item], startAt: 0);
      // Finding the rest takes MusicBrainz a moment, so the song is not
      // kept waiting for it.
      unawaited(_queueRestOfAlbum(found, item.track, playsOn));
    } finally {
      starting.done(found.musicbrainzId);
    }
  }

  /// A song found in a search, as [playFound] plays it: the server makes
  /// sure it can be played, and adds it as a song on its own. If it cannot
  /// be played, this throws saying why.
  Future<QueueItem> readyFound(TrackSearchResult found) async {
    final server = ref.read(serverApiProvider);
    await server.ready(found.musicbrainzId);
    final track = await server.listen(found.musicbrainzId);
    final album = found.album;
    return QueueItem(
      track: track,
      albumTitle: album?.title ?? '',
      albumId: album?.catalogId,
      albumMusicbrainzId: album?.musicbrainzId,
    );
  }

  /// Queues the songs after [found] on its album, behind [track], which
  /// is [found] as added, on the device with the ID [playsOn], or on this
  /// one.
  Future<void> _queueRestOfAlbum(
    TrackSearchResult found,
    Track track,
    String? playsOn,
  ) async {
    final album = found.album;
    if (album == null || !ref.mounted) return;
    final server = ref.read(serverApiProvider);
    try {
      final rest = await server.upNext(
        found.musicbrainzId,
        album.musicbrainzId,
      );
      // Something else may have been played meanwhile.
      if (!ref.mounted ||
          state.remote?.id != playsOn ||
          state.queue.length != 1 ||
          state.current?.track.id != track.id) {
        return;
      }
      await append([
        for (final upcoming in rest)
          QueueItem.upcoming(
            upcoming,
            albumTitle: album.title,
            albumMusicbrainzId: album.musicbrainzId,
          ),
      ]);
    } on ServerException catch (error, stackTrace) {
      log(
        'Could not find what comes after a song',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Plays an album looked at without adding it, from the track at
  /// [startAt]. Each song streams by its recording, and the server adds it
  /// as a song on its own as it starts.
  ///
  /// The server first makes sure the one tapped can be played: if it
  /// cannot, this throws saying why, and what was playing carries on.
  ///
  /// [shuffle] plays all of it in a random order instead.
  Future<void> playPreview(
    AlbumPreview album, {
    int startAt = 0,
    bool shuffle = false,
  }) async {
    final items = previewItems(album);
    if (shuffle) {
      items.shuffle(_random);
      startAt = 0;
    }
    final tapped = items.elementAtOrNull(startAt)?.recording;
    if (tapped == null) return;
    final starting = ref.read(startingProvider.notifier)..start(tapped);
    try {
      await ref.read(serverApiProvider).ready(tapped);
      await playList(items, startAt: startAt);
    } finally {
      starting.done(tapped);
    }
  }

  /// An album looked at without adding it, as the queue holds it: each
  /// song by its recording, added as it starts.
  static List<QueueItem> previewItems(AlbumPreview album) => [
    for (final track in album.tracks)
      QueueItem.upcoming(
        track.upcoming,
        albumTitle: album.title,
        albumMusicbrainzId: album.musicbrainzId,
        playedFrom: playedFromAlbum,
      ),
  ];

  /// Adds [items] to the end of the queue.
  Future<void> append(List<QueueItem> items, {bool here = false}) async {
    final shown = here ? _local : state;
    if (items.isEmpty || shown.queue.isEmpty) return;
    if (!here &&
        _toRemote('enqueue', {
          'items': [for (final item in items) queueItemToJson(item)],
          'next': false,
        })) {
      return;
    }
    await _localPlayer.append(items);
  }

  /// Tries again to add what plays, where it is a song not yet added, as
  /// resuming it or seeking in it does; once, at a time.
  Future<void> addPlaying() => _localPlayer.addPlaying();

  /// Plays a station built around [seed], named [title]: [first], if
  /// given, then songs like it, more coming as the queue runs low. With
  /// [first] already playing, it plays on and the station follows it.
  ///
  /// Throws, saying why, if nothing like it could be found.
  Future<void> startRadio(
    RadioSeed seed, {
    required String title,
    QueueItem? first,
    bool here = false,
    String? startedBy,
  }) async {
    final station = RadioStation(seed: seed, title: title);
    if (!here &&
        _toRemote('start_radio', {
          'station': station.toJson(),
          if (first != null) 'first': queueItemToJson(first),
        })) {
      return;
    }
    await _localPlayer.startRadio(
      seed,
      title: title,
      first: first,
      startedBy: startedBy,
    );
  }

  /// Stops adding songs from the station. What it queued stays, unless
  /// [dropSongs]: then the songs it added that have not played go too.
  Future<void> stopRadio({bool here = false, bool dropSongs = false}) async {
    if (!here && _toRemote('stop_radio', {if (dropSongs) 'drop': true})) {
      return;
    }
    await _localPlayer.stopRadio(dropSongs: dropSongs);
  }

  /// Turns autoplay on or off, as the setting does. Off, the songs it
  /// added go with it; on, with nothing up next, they follow at once.
  Future<void> setAutoplay(bool on) async {
    await ref.read(autoplayProvider.notifier).set(on);
    if (!ref.mounted) return;
    if (!on) {
      if (state.radio?.autoplay ?? false) await stopRadio(dropSongs: true);
      return;
    }
    if (state.remote == null) _localPlayer.keepGoing();
  }

  /// Stops playing and empties the queue, as when signing out.
  Future<void> stop() async {
    controlThisDevice();
    await _localPlayer.stop();
  }

  Future<void> togglePlaying() => state.playing ? pause() : resume();

  Future<void> pause({bool here = false}) async {
    if (!here && _toRemote('pause')) {
      _guess(playing: false);
      return;
    }
    await _localPlayer.pause();
  }

  /// Plays on, if there is anything to play. Another device that asked is
  /// [startedBy].
  ///
  /// Without the server, a track that needs it is passed over for the next
  /// that this device has, or with none, waits for the server.
  Future<void> resume({bool here = false, String? startedBy}) async {
    if (!here && _toRemote('resume')) {
      _guess(playing: true);
      return;
    }
    await _localPlayer.resume(startedBy: startedBy);
  }

  Future<void> next({bool here = false}) async {
    if (!here && _toRemote('next')) {
      if (state.hasNext) {
        _guess(
          index: (state.index + 1) % state.queue.length,
          position: Duration.zero,
        );
      }
      return;
    }
    await _localPlayer.next();
  }

  Future<void> previous({bool here = false}) async {
    if (!here && state.remote == null && _following) {
      _toParty('previous');
      return;
    }
    final remote = here ? null : state.remote;
    if (remote != null) {
      final position = remote.positionAt(ref.read(clockProvider)());
      final restarts = position > restartThreshold || !state.hasPrevious;
      _toRemote('previous');
      _guess(index: restarts ? null : state.index - 1, position: Duration.zero);
      return;
    }
    await _localPlayer.previous();
  }

  /// Goes to the track before this one however far into this one it is:
  /// what swiping back to its cover does. [previous], the button, first
  /// starts this one again.
  Future<void> stepBack() async {
    if (!state.hasPrevious) return;
    final index = state.index - 1;
    if (_toRemote('jump', {'index': index, ..._place(state.queue[index])})) {
      _guess(index: index, position: Duration.zero, playing: true);
      return;
    }
    await _localPlayer.stepBack();
  }

  Future<void> seek(Duration position, {bool here = false}) async {
    if (!here && _toRemote('seek', {'position_ms': position.inMilliseconds})) {
      _guess(position: position);
      return;
    }
    await _localPlayer.seek(position);
  }

  // --- Another device ---------------------------------------------------------
  //
  // While the app controls another device, what is done to the player is
  // asked of that device. What is done [here] is done to this device's own
  // playback all the same: what another device asks, and what keeps this
  // device's own music going as it plays on alongside.

  /// When [item] last began to play on this device, while the app has
  /// run; `null` for a song another device played, or one not played yet.
  DateTime? beganAt(QueueItem item) => _localPlayer.beganAt(item);

  /// Whether this device's own playback goes on while the app controls
  /// another: the system's media controls are then still its.
  bool _alongside = false;

  /// What the device controlled last said of itself.
  RemoteDevice? _reported;

  /// What was asked of it since, shown as it will most likely turn out.
  _Guess? _guessed;
  Timer? _guessing;

  /// How long a guess stands in for the device's own word. What it says
  /// meanwhile may be from before it was asked: shown, it would flick the
  /// controls back.
  static const guessHolds = Duration(seconds: 2);

  /// This device's own playback, as other devices are told of it, whether
  /// or not the app controls another device just now.
  PlaybackState get localState => _local;

  /// How far into its track this device's own playback is.
  Duration get localPosition => _localPlayer.position;

  /// Has the app control [device]: it shows what that device plays, and
  /// its controls act there. Nothing stops, here or there, unless
  /// [pauseHere], as when what played here has moved to it.
  Future<void> control(RemoteDevice device, {bool pauseHere = false}) async {
    final local = _local;
    if (state.remote == null) _alongside = local.playing;
    if (pauseHere) _alongside = false;
    _forgetGuess();
    _reported = device;
    state = _mirrorOf(device, local);
    if (pauseHere && local.playing) await _engine.pause();
  }

  /// Takes in what the device the app controls now says it plays.
  void mirror(RemoteDevice device) {
    if (state.remote?.id != device.id) return;
    _reported = device;
    _showRemote();
  }

  /// Shows the device controlled as it last said it was, what was asked of
  /// it since having come to nothing.
  void undoGuess() {
    if (_guessed == null) return;
    _forgetGuess();
    _showRemote();
  }

  /// Shows the volume asked of the device controlled at once.
  void guessVolume(double level) => _guess(volume: level);

  /// Has the app control this device again: what it plays, or what waits
  /// where it was.
  void controlThisDevice() {
    if (state.remote == null) return;
    _forgetGuess();
    _reported = null;
    _alongside = false;
    state = _local;
  }

  /// Plays [snapshot]'s queue here from where it was: what another device
  /// hands over, [startedBy] it if it asked for that itself. Plays or waits
  /// as [snapshot] did, unless told [play]. Returns whether it could be
  /// played; if not, nothing has changed.
  Future<bool> playSnapshot(
    PlayerSnapshot snapshot, {
    bool? play,
    String? startedBy,
  }) async {
    final plays = play ?? snapshot.playing;
    if (!await _localPlayer.canPlaySnapshot(snapshot, play: plays)) {
      return false;
    }
    controlThisDevice();
    await _localPlayer.playSnapshot(
      snapshot,
      play: plays,
      startedBy: startedBy,
    );
    return true;
  }

  static PlaybackState _mirrorOf(RemoteDevice device, PlaybackState here) {
    final played = device.state ?? const PlayerSnapshot();
    return PlaybackState(
      queue: played.queue,
      index: played.index,
      playing: device.playing,
      duration: played.length,
      error: played.error,
      repeat: played.repeat,
      shuffled: played.shuffled,
      radio: played.radio,
      remote: device,
      here: here,
    );
  }

  void _showRemote() {
    final reported = _reported;
    if (reported == null || state.remote == null) return;
    final shown = _guessed?.appliedTo(reported) ?? reported;
    state = _mirrorOf(shown, _local);
  }

  /// Sends [action] to the device the app controls, if it controls one.
  /// Returns whether it controls one: what is meant for that device is
  /// never done here instead, even while it is out of touch.
  ///
  /// While this device listens to a listen party it goes to the party's
  /// host instead, unless it is to be done here all the same.
  bool _toRemote(String action, [Json arguments = const {}]) {
    final remote = state.remote;
    if (remote == null) return _toParty(action, arguments) != null;
    ref.read(remoteLinkProvider).command(remote, action, arguments);
    return true;
  }

  /// Asks [action], a change to the queue, of the device the app controls,
  /// showing it at once with [guess]; or of the listen party's host, as far
  /// as it lets this device. Returns whether nothing more is to be done
  /// here: listening to a party, the change is made here too, at once, as
  /// the host makes it, rather than show the queue as it was until the
  /// host says so (see [PartyFollower.asked]).
  bool _queueAskedElsewhere(
    String action,
    Json arguments,
    void Function() guess,
  ) {
    if (state.remote != null) {
      _toRemote(action, arguments);
      guess();
      return true;
    }
    return _toParty(action, arguments) == false;
  }

  /// Whether this device listens to a listen party.
  bool get _following => ref.read(remoteLinkProvider).toParty != null;

  /// Asks a listen party's host to do [action]: see [RemoteLink.toParty].
  bool? _toParty(String action, [Json arguments = const {}]) =>
      ref.read(remoteLinkProvider).toParty?.call(action, arguments);

  /// For commands that name a place in the other device's queue: its count
  /// of changes to it, and the track that is there, by which it can still
  /// tell the place once the count has moved on.
  Json _place(QueueItem item) => {
    'queue_version': state.remote?.state?.queueVersion ?? 0,
    'track': item.track.id,
  };

  /// Shows a change asked of the other device at once, as it most likely
  /// turns out, until its own word replaces it. [sameTrack] is that the
  /// track playing only changed its place.
  void _guess({
    List<QueueItem>? queue,
    int? index,
    Duration? position,
    bool? playing,
    Repeat? repeat,
    bool? shuffled,
    double? volume,
    bool sameTrack = false,
  }) {
    final remote = state.remote;
    if (remote == null || !remote.online) return;
    final now = ref.read(clockProvider)();
    // Playing or not changes how it moves on from where it is.
    final moved = position ?? (playing == null ? null : remote.positionAt(now));
    _guessed = (_guessed ?? const _Guess()).and(
      _Guess(
        queue: queue,
        index: index,
        position: moved,
        at: moved == null ? null : now,
        playing: playing,
        repeat: repeat,
        shuffled: shuffled,
        volume: volume,
        otherTrack:
            !sameTrack &&
            (queue != null && index != null ||
                index != null && index != state.index),
      ),
    );
    _guessing?.cancel();
    _guessing = Timer(guessHolds, undoGuess);
    _showRemote();
  }

  void _forgetGuess() {
    _guessing?.cancel();
    _guessing = null;
    _guessed = null;
  }

  /// Takes in what happened here that its state does not show.
  void _happenedHere(PlayedHere what) {
    switch (what) {
      case PlayedHere.playing:
        _nowPlaying.stopped = false;
        if (state.remote != null) _alongside = true;
      case PlayedHere.opened:
        _nowPlaying.stopped = false;
      case PlayedHere.toPlay:
        if (state.remote != null) _alongside = true;
      case PlayedHere.sought:
        _nowPlaying.publish(positionJumped: true);
    }
  }

  Future<void> _obey(MediaCommand command) async {
    if (command is Refused) {
      await _localPlayer.refused();
      return;
    }
    // While another device is controlled the system shows only what plays
    // on here alongside, and its buttons are for that.
    if (state.remote != null && !_alongside) return;
    switch (command) {
      case Play():
        await _localPlayer.resume();
      case Pause():
        await _localPlayer.pause();
      case Next():
        await _localPlayer.next();
      case Previous():
        await _localPlayer.previous();
      case SeekTo(:final position):
        await _localPlayer.seek(position);
      case Stop():
        _nowPlaying.stopped = true;
        await _engine.pause();
        _nowPlaying.publish();
      case Refused():
        // Done with above, whatever is controlled.
        break;
    }
  }
}

/// What was asked of the device controlled, as it most likely turns out.
class _Guess {
  const _Guess({
    this.queue,
    this.index,
    this.position,
    this.at,
    this.playing,
    this.repeat,
    this.shuffled,
    this.volume,
    this.otherTrack = false,
  });

  final List<QueueItem>? queue;
  final int? index;
  final Duration? position;

  /// When it was to be at [position].
  final DateTime? at;
  final bool? playing;
  final Repeat? repeat;
  final bool? shuffled;
  final double? volume;

  /// Whether it goes on to another track, whose length is its own and to
  /// which no failure of the last belongs.
  final bool otherTrack;

  /// This, and then [later].
  _Guess and(_Guess later) => _Guess(
    queue: later.queue ?? queue,
    index: later.index ?? index,
    position: later.position ?? position,
    at: later.at ?? at,
    playing: later.playing ?? playing,
    repeat: later.repeat ?? repeat,
    shuffled: later.shuffled ?? shuffled,
    volume: later.volume ?? volume,
    otherTrack: later.otherTrack || otherTrack,
  );

  RemoteDevice appliedTo(RemoteDevice device) {
    final said = device.state ?? const PlayerSnapshot();
    return device.withState(
      said.copyWith(
        queue: queue,
        index: index,
        position: position,
        duration: otherTrack ? Duration.zero : null,
        playing: playing,
        repeat: repeat,
        shuffled: shuffled,
        volume: volume,
        clearError: otherTrack || (playing ?? false),
      ),
      heardAt: at ?? device.heardAt,
    );
  }
}
