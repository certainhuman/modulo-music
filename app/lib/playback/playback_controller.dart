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
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/loudness.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/silences.dart';
import 'package:modulo/playback/stream_quality.dart';

export 'package:modulo/playback/playback_engine.dart' show Repeat;
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/in_step.dart' show hear;
import 'package:modulo/social/party.dart';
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

/// Owns the play queue. It turns what people do, in the app or through the
/// operating system's media controls, into engine calls, and keeps the
/// system informed of what is playing.
class PlaybackController extends Notifier<PlaybackState> {
  /// Pressing "previous" this far into a track restarts it instead of going
  /// to the track before, as music players conventionally do.
  static const restartThreshold = Duration(seconds: 3);

  late PlaybackEngine _engine;
  late SystemMediaSession _system;
  Duration _position = Duration.zero;

  /// What the system was last told, to avoid telling it the same again.
  NowPlayingInfo? _published;

  /// The cover file to show the system for the track [_artworkOf], once
  /// found.
  Uri? _artwork;
  String? _artworkOf;

  /// How wide a cover the system is given.
  static const _artworkSize = 500;

  /// Finds the cover of what is playing, for the system to show, if that
  /// is not done already.
  void _findArtwork(QueueItem current) {
    final trackId = current.track.id;
    if (_artworkOf == trackId) return;
    _artworkOf = trackId;
    _artwork = null;
    final art = current.art;
    if (art == null) return;
    ref
        .read(artCacheProvider)
        .fileOf(art, _artworkSize)
        .then((file) {
          if (!ref.mounted || _artworkOf != trackId || file == null) return;
          _artwork = file;
          _publish();
        })
        .catchError((Object error) {
          log(
            'Could not find the cover to show',
            name: 'modulo.system',
            error: error,
          );
        });
  }

  /// The gain last given to the engine, in dB.
  double? _gain;

  /// How long the current track has been listened to, counting only time
  /// that played through, not jumps made by seeking.
  Duration _listened = Duration.zero;

  /// When the current track was first heard: `null` until it sounds, so
  /// one waiting paused is not dated from when it was queued.
  DateTime? _startedAt;

  /// Whether the current track's play has been recorded.
  bool _counted = false;

  /// The song being listened to, its length as last known, and how far
  /// into it was last heard: what is told of it once it is left, when the
  /// queue has already moved on.
  QueueItem? _heardItem;
  Duration? _heardLength;
  Duration _reached = Duration.zero;

  /// How much of the play the server has been told of, and whether it has
  /// been told how it ended.
  Duration _told = Duration.zero;
  bool _toldEnded = false;

  /// Whether the engine is being asked to seek: where it says it is may
  /// already be where it was sent.
  bool _seeking = false;

  /// The failures that are over as soon as it plays.
  static const _overOnPlaying = {
    PlaybackBlocked.message,
    Refused.message,
    NoAudioOutput.message,
  };

  /// The place in the queue of the track the failure shown is about.
  int? _errorIndex;

  /// Set when the system asks playback to stop, for example when the
  /// Android notification is dismissed. Until something plays again, the
  /// system is told that nothing is playing, although the queue remains.
  bool _stopped = false;

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    _system = ref.watch(systemMediaSessionProvider);
    final subscriptions = <StreamSubscription<void>>[
      _engine.playing.listen((playing) {
        if (playing) _stopped = false;
        // Whatever started it, it plays on alongside, with the system's
        // controls to keep it going in the background.
        if (playing && state.remote != null) _alongside = true;
        // Playing, the browser or the system lets it now.
        _local = _local.copyWith(
          playing: playing,
          clearError: playing && _overOnPlaying.contains(_local.error),
        );
        // In case it never plays on.
        if (!playing) _tellMore();
      }),
      _engine.duration.listen((duration) {
        _local = _local.copyWith(duration: duration);
      }),
      _engine.index.listen((index) {
        // While it waits for the server, the engine may pass over what it
        // cannot open by itself: where playback goes on is decided here.
        if (_heldAt != null) return;
        final local = _local;
        final steered = _steered;
        _steered = false;
        if (index != local.index && index >= 0 && index < local.queue.length) {
          // A song from the server that ended well short of its end, by
          // itself, was most likely cut off with the server.
          final left = local.current;
          final length = local.duration > Duration.zero
              ? local.duration
              : left?.track.duration;
          final cut =
              !steered &&
              left != null &&
              _fromServer(left) &&
              length != null &&
              _position > Duration.zero &&
              length - _position > _cutShortBy;
          final cutAt = _position;
          final lostTouch = _lostTouch;
          if (cut) _cut = (index: local.index, at: cutAt);
          _position = Duration.zero;
          _local = local.copyWith(index: index, duration: Duration.zero);
          _startListening();
          unawaited(_level());
          unawaited(_settleUpcoming(index));
          _keepGoing();
          // Offline, the engine passes over what it cannot play only by
          // failing to: one that needs the server is passed over here.
          if (!_playableNow(local.queue[index])) {
            unawaited(
              _carryOn(index: index, at: Duration.zero, play: local.playing),
            );
          } else if (cut && lostTouch && ref.read(onlineProvider)) {
            // Cut off by the server going for longer than the engine waits,
            // and back by now: it goes on from where it was cut.
            unawaited(_reopen(local.index, cutAt, play: local.playing));
          } else if (_outOfDate(local.queue[index])) {
            // Come to by the engine itself, as back to the start of the
            // queue, from where its audio was when it was queued.
            unawaited(_reopen(index, Duration.zero, play: local.playing));
          }
        }
      }),
      _engine.position.listen(_heard),
      _engine.buffering.listen(_onBuffering),
      _engine.errors.listen((error) {
        // Trying to open what it cannot have while it waits for the server.
        if (_heldAt != null) return;
        // The sound lost its way out, and the engine paused where it was:
        // no failure of the track's, which stays.
        if (error == NoAudioOutput.message) {
          _heldBackBy(error);
          return;
        }
        // A song kept on the device whose file cannot be opened, as one
        // removed from the disk meanwhile, streams again instead.
        if (_keptNamedIn(error) case final trackId?) {
          unawaited(_unkeep(trackId));
          return;
        }
        // The engine opens the next track a little early. If that fails it
        // says so then, about a track that is not playing, and tries again
        // when the track is reached, saying so again if it still fails.
        if (_aboutAnotherTrack(error)) {
          log(
            'Could not open a track ahead of time: $error',
            name: 'modulo.playback',
          );
          return;
        }
        // When the engine could not open the server's address, it only names
        // the address; the server says why.
        final local = _local;
        final current = local.current;
        final address = current == null ? null : _addressOf(current);
        final unopened =
            address != null &&
            (address.isScheme('http') || address.isScheme('https')) &&
            error.contains(address.toString());
        if (!unopened) {
          _local = local.copyWith(error: error);
          _errorIndex = local.index;
          return;
        }
        if (!ref.read(onlineProvider)) {
          // Not the track's doing: it carries on without the server.
          unawaited(_carryOn(index: local.index, at: _position));
          return;
        }
        _troubled = local.index;
        unawaited(_explain(local.index));
      }),
      _system.commands.listen((command) => unawaited(_obey(command))),
    ];
    listenSelf((before, now) {
      _publish();
      final was = before?.here ?? before;
      final local = now.here ?? now;
      if (!identical(was?.queue, local.queue) || was?.index != local.index) {
        _keepAhead(local);
      }
    });
    ref.listen(onlineProvider, (was, online) {
      if (was == online) return;
      online ? unawaited(_serverBack()) : _serverGone();
    });
    // Songs downloaded or kept as they come play from the device, and
    // those no longer there from the server.
    ref.listen(
      audioOnDeviceProvider,
      (_, _) => unawaited(_useWhereAudioIsNow()),
    );
    ref.listen(levelingProvider, (_, _) => unawaited(_level()));
    final silences = SongSilences(ref.read(levelsLibraryProvider));
    _silences = silences;
    ref.onDispose(silences.close);
    ref.listen(
      streamQualityProvider,
      (_, quality) => unawaited(_engine.setQuality(quality)),
      fireImmediately: true,
    );
    ref.onDispose(() {
      _guessing?.cancel();
      _starving?.cancel();
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return const PlaybackState();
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
    final start = items.indexWhere(_canPlay());
    if (start < 0) return false;
    await playList(items, startAt: start);
    return true;
  }

  /// Plays [items] all in a random order, from the first that can be
  /// played. Returns whether any could be.
  Future<bool> playShuffled(List<QueueItem> items) =>
      playFromStart([...items]..shuffle(_random));

  final _random = math.Random();

  /// Whether a track can be played now.
  bool Function(QueueItem) _canPlay() {
    final onDevice = ref.read(audioOnDeviceProvider);
    final online = ref.read(onlineProvider);
    // Without audio of its own, a track can still be streamed from a
    // source, while the server is there and can.
    final streaming = ref.read(canStreamProvider);
    return (item) =>
        onDevice.has(item.track.id) ||
        (online && (item.track.isPlayable || streaming));
  }

  /// Whether [item] plays without the server: downloaded, or kept to play
  /// next (see [SongCache]).
  bool _onDevice(QueueItem item) =>
      ref.read(audioOnDeviceProvider).has(item.track.id);

  /// Whether [item], in the queue, can play now: from this device, or from
  /// the server while it can be reached.
  bool _playableNow(QueueItem item) =>
      _onDevice(item) || ref.read(onlineProvider);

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
    final List<QueueItem> queue;
    var waits = false;
    if (ref.read(onlineProvider)) {
      final canPlay = _canPlay();
      if (!canPlay(items[startAt])) return;
      queue = items.where(canPlay).toList();
      // By place in the list, not by track: a playlist can hold a track
      // twice.
      startAt = items.take(startAt).where(canPlay).length;
    } else {
      // Nothing is left out for needing the server: it plays once back.
      // Only what has no audio there either, and as far as is known cannot
      // stream, is, as it would be with the server; and nothing of a queue
      // put back as it was.
      final mayStream =
          ref.read(capabilitiesProvider).value?.streaming ?? false;
      bool keeps(QueueItem item) =>
          !play ||
          _onDevice(item) ||
          item.track.isPlayable ||
          item.isUpcoming ||
          mayStream;
      if (!keeps(items[startAt])) return;
      queue = items.where(keeps).toList();
      startAt = items.take(startAt).where(keeps).length;
      if (!_onDevice(queue[startAt])) {
        if (play) {
          final first = _onDeviceFrom(queue, startAt);
          if (first == null) return;
          startAt = first;
          at = Duration.zero;
        } else {
          waits = true;
        }
      }
    }

    final server = ref.read(serverApiProvider);
    _position = at;
    _stopped = false;
    _unshuffled = null;
    _keptGoingFor = null;
    _stopWaiting();
    _steered = false;
    if (waits) _heldAt = at;
    if (state.remote != null && play) _alongside = true;
    _local = PlaybackState(
      queue: queue,
      index: startAt,
      repeat: _local.repeat,
      radio: radio,
      startedBy: startedBy,
      waiting: waits,
    );
    _startListening();
    // Before opening, so the first track starts at its own level.
    await _level();
    await _orHeldBack(
      () => _engine.open(
        [for (final item in queue) _give(item)],
        startAt: startAt,
        // Only the streamed items use these; local files need no sign-in.
        headers: server.authHeaders,
        stored: _storedOf(queue),
        at: at,
        play: play,
      ),
    );
    // Opening a new queue may set the engine's own back.
    final repeat = _local.repeat;
    if (repeat != Repeat.off) await _engine.setRepeat(repeat);
    // A song not yet added that it starts with is added as it starts, as
    // the rest are as they come.
    if (_local.current?.isUpcoming ?? false) {
      unawaited(_settleUpcoming(_local.index));
    }
  }

  /// Does [start], which starts sound, saying so if the browser holds the
  /// sound back, or the sound has nowhere to go.
  Future<void> _orHeldBack(Future<void> Function() start) async {
    try {
      await start();
    } on PlaybackBlocked {
      _heldBackBy(PlaybackBlocked.message);
    } on NoAudioOutput {
      _heldBackBy(NoAudioOutput.message);
    }
  }

  /// Shows [why] sound did not start, until it does.
  void _heldBackBy(String why) {
    if (!ref.mounted) return;
    _errorIndex = _local.index;
    _local = _local.copyWith(error: why);
  }

  // --- The queue -------------------------------------------------------------

  /// What was up next before it was shuffled, to put it back in that order.
  List<QueueItem>? _unshuffled;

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
    // What another device queues may stream, which may not be known yet.
    if (here && !items.every(_canPlay())) {
      await _learnWhetherTheServerStreams();
    }
    final playable = items.where(_canPlay()).toList();
    if (playable.isEmpty) return 0;
    final local = _local;
    if (local.queue.isEmpty) {
      await playList(playable, startAt: 0, here: here);
      return playable.length;
    }
    final place =
        at?.clamp(0, local.queue.length) ??
        (next ? local.index + 1 : _endOfWhatWasChosen());
    // What plays keeps playing: anything put in before it moves it along.
    final index = place <= local.index ? local.index + playable.length : null;
    _local = local.copyWith(
      queue: [
        ...local.queue.take(place),
        ...playable,
        ...local.queue.skip(place),
      ],
      index: index,
    );
    _unshuffled?.addAll(playable);
    final headers = ref.read(serverApiProvider).authHeaders;
    for (final (offset, item) in playable.indexed) {
      await _engine.insert(
        place + offset,
        _give(item),
        headers: headers,
        stored: _storedOnServer(item),
      );
    }
    return playable.length;
  }

  /// Where songs added to the end of the queue go: before radio's, if a
  /// station is playing, so they are not kept waiting behind it.
  int _endOfWhatWasChosen() {
    final local = _local;
    if (local.radio == null) return local.queue.length;
    final firstFromRadio = local.queue.indexWhere(
      (item) => item.fromRadio,
      local.index + 1,
    );
    return firstFromRadio < 0 ? local.queue.length : firstFromRadio;
  }

  /// Moves the track at [from] in the queue to [to], as
  /// `queue.insert(to, queue.removeAt(from))` would. What is playing keeps
  /// playing.
  Future<void> moveInQueue(int from, int to, {bool here = false}) async {
    final shown = here ? _local : state;
    final length = shown.queue.length;
    if (from == to || from < 0 || to < 0 || from >= length || to >= length) {
      return;
    }
    final current = shown.current;
    final queue = [...shown.queue];
    final moved = queue.removeAt(from);
    queue.insert(to, moved);
    final index = queue.indexWhere((item) => identical(item, current));
    if (!here &&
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
    _local = _local.copyWith(queue: queue, index: index);
    await _engine.move(from, to);
  }

  /// Takes the track at [index] out of the queue. Not the one playing.
  Future<void> removeFromQueue(int index, {bool here = false}) async {
    final shown = here ? _local : state;
    if (index == shown.index || index < 0 || index >= shown.queue.length) {
      return;
    }
    final removed = shown.queue[index];
    final queue = [...shown.queue]..removeAt(index);
    final playing = index < shown.index ? shown.index - 1 : shown.index;
    if (!here &&
        _queueAskedElsewhere('remove', {
          'index': index,
          ..._place(removed),
        }, () => _guess(queue: queue, index: playing, sameTrack: true))) {
      return;
    }
    _local = _local.copyWith(queue: queue, index: playing);
    _unshuffled?.removeWhere((item) => identical(item, removed));
    await _engine.remove(index);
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
    if (_local.radio != null) _local = _local.copyWith(clearRadio: true);
    final local = _local;
    final last = local.queue.length - 1;
    if (last <= local.index) return;
    final keep = local.index + 1;
    _local = local.copyWith(queue: local.queue.sublist(0, keep));
    _unshuffled = _unshuffled == null ? null : [];
    for (var index = last; index >= keep; index--) {
      await _engine.remove(index);
    }
  }

  /// Takes [queue] as this device's own where it differs only after the
  /// track playing, which is at [index] in it and plays on as it is: what
  /// a listen party's host added, took out or put in another order.
  /// Returns whether it could; nothing changes where it could not.
  Future<bool> adoptUpNext(List<QueueItem> queue, int index) async {
    final local = _local;
    if (local.current == null ||
        index != local.index ||
        queue.length <= index ||
        local.queue.length <= index) {
      return false;
    }
    for (var at = 0; at <= index; at++) {
      if (queue[at].track.id != local.queue[at].track.id) return false;
    }
    final keep = index + 1;
    final upNext = queue.sublist(keep);
    final last = local.queue.length - 1;
    _local = local.copyWith(queue: [...local.queue.take(keep), ...upNext]);
    _unshuffled = null;
    for (var at = last; at >= keep; at--) {
      await _engine.remove(at);
    }
    if (upNext.isNotEmpty) {
      await _engine.append(
        [for (final item in upNext) _give(item)],
        headers: ref.read(serverApiProvider).authHeaders,
        stored: _storedOf(upNext),
      );
    }
    return true;
  }

  /// Plays the track at [index] in the queue from its start.
  Future<void> jumpTo(int index, {bool here = false}) async {
    final shown = here ? _local : state;
    if (index < 0 || index >= shown.queue.length) return;
    if (!here &&
        _toRemote('jump', {'index': index, ..._place(shown.queue[index])})) {
      _guess(index: index, position: Duration.zero, playing: true);
      return;
    }
    if (!here) _local = _local.copyWith(clearStartedBy: true);
    // Without the server, one that needs it cannot be played.
    if (!_playableNow(_local.queue[index])) return;
    if (index == _local.index && _heldAt == null) {
      await seek(Duration.zero, here: here);
      await _orHeldBack(_engine.play);
      return;
    }
    await _steer(index);
  }

  /// Puts what is up next in a random order, or back in the order it was.
  Future<void> toggleShuffle({bool here = false}) async {
    if (!here && _toRemote('shuffle', {'on': !state.shuffled})) {
      _guess(shuffled: !state.shuffled);
      return;
    }
    final local = _local;
    final upNext = local.upNext;
    final List<QueueItem> order;
    if (local.shuffled) {
      // As it was, with whatever has been added since after it.
      final before = _unshuffled ?? const [];
      order = [
        for (final item in before)
          if (upNext.any((next) => identical(next, item))) item,
        for (final item in upNext)
          if (!before.any((was) => identical(was, item))) item,
      ];
      _unshuffled = null;
    } else {
      _unshuffled = [...upNext];
      order = [...upNext]..shuffle(_random);
    }
    _local = local.copyWith(shuffled: !local.shuffled);
    await _reorderUpNext(order);
  }

  /// Puts what is up next in [order], one move at a time, as the engine
  /// takes them.
  Future<void> _reorderUpNext(List<QueueItem> order) async {
    final start = _local.index + 1;
    for (final (offset, item) in order.indexed) {
      final to = start + offset;
      final from = _local.queue.indexWhere((queued) => identical(queued, item));
      if (from < 0 || from == to) continue;
      await moveInQueue(from, to, here: true);
    }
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
    _local = _local.copyWith(repeat: repeat);
    await _engine.setRepeat(repeat);
  }

  /// Whether [item] plays from the server, rather than from this device.
  bool _fromServer(QueueItem item) => !_onDevice(item);

  /// Whether [item] plays from a file the server keeps, rather than one it
  /// streams from a source as it goes, or this device's own copy.
  bool _storedOnServer(QueueItem item) =>
      item.recording == null && item.track.isPlayable && _fromServer(item);

  /// Where the items in [items] that the server keeps files of play from.
  Set<Uri> _storedOf(Iterable<QueueItem> items) => {
    for (final item in items)
      if (_storedOnServer(item)) _urlOf(item),
  };

  /// Asks the server why it would not send the track at [index], and says
  /// so, if it is still the one that failed. If the server could not be
  /// asked, that is no failure of the track: playback carries on without
  /// the server (see [_serverGone]).
  Future<void> _explain(int index) async {
    final item = _local.queue.elementAtOrNull(index);
    if (item == null) return;
    final reason = await ref
        .read(serverApiProvider)
        .whyNotSent(_addressOf(item));
    if (!ref.mounted || _troubled != index) return;
    _troubled = null;
    if (!ref.read(onlineProvider)) return;
    _errorIndex = index;
    _local = _local.copyWith(error: reason ?? 'The server could not send it.');
  }

  /// Whether the engine's [error] names the address of a track in the queue
  /// other than the one playing.
  bool _aboutAnotherTrack(String error) {
    final current = _local.current;
    if (current == null || _names(error, _addressOf(current))) return false;
    return _local.queue.any((item) => _names(error, _addressOf(item)));
  }

  /// Whether the engine's [error] names [address]: as it is, or, for a
  /// file, by its path, as libmpv names files.
  static bool _names(String error, Uri address) {
    if (error.contains(address.toString())) return true;
    if (!address.isScheme('file')) return false;
    try {
      return error.contains(address.toFilePath());
    } on UnsupportedError {
      return false;
    }
  }

  /// The track whose song kept on the device the engine's [error] names,
  /// if any.
  String? _keptNamedIn(String error) {
    final cache = ref.read(songCacheProvider);
    for (final item in _local.queue) {
      final kept = cache.locationOf(item.track.id);
      if (kept != null && _given[item] == kept && _names(error, kept)) {
        return item.track.id;
      }
    }
    return null;
  }

  /// Lets go of the song kept of [trackId], which the engine could not
  /// open, and has the engine stream it where it is in the queue: the
  /// track playing from where it was, the rest when they come.
  Future<void> _unkeep(String trackId) async {
    await ref.read(songCacheProvider.notifier).letGo(trackId);
    if (!ref.mounted) return;
    final local = _local;
    final headers = ref.read(serverApiProvider).authHeaders;
    for (final (index, item) in local.queue.indexed) {
      if (item.track.id != trackId || _given[item] == _urlOf(item)) continue;
      if (index == local.index) {
        if (ref.read(onlineProvider)) {
          await _reopen(index, _position, play: local.playing);
        } else {
          await _carryOn(index: index, at: _position, play: local.playing);
        }
        return;
      }
      if (!identical(_local.queue, local.queue)) return;
      await _engine.replace(
        index,
        _give(item),
        headers: headers,
        stored: _storedOnServer(item),
      );
    }
  }

  /// What the engine was given for each item in the queue: see [_give].
  final _given = Expando<Uri>('address given');

  /// Where [item] plays from, as the engine is given it, noted.
  Uri _give(QueueItem item) => _given[item] = _urlOf(item);

  /// Where the engine was given [item] to play from.
  Uri _addressOf(QueueItem item) => _given[item] ?? _urlOf(item);

  /// Where [item] plays from: the device, the server, or for a song not
  /// yet added, the server's stream of the recording.
  Uri _urlOf(QueueItem item) {
    final server = ref.read(serverApiProvider);
    final recording = item.recording;
    final (page, source) = (item.page, item.songSource);
    return ref.read(audioOnDeviceProvider).locationOf(item.track.id) ??
        (recording != null
            ? server.listenUrl(recording, radio: item.fromRadio)
            : item.isUpcoming && page != null && source != null
            ? server.listenLinkUrl(page, source, radio: item.fromRadio)
            : server.streamUrl(item.track.id, radio: item.fromRadio));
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
    _local = _local.copyWith(queue: [..._local.queue, ...items]);
    await _engine.append(
      [for (final item in items) _give(item)],
      headers: ref.read(serverApiProvider).authHeaders,
      stored: _storedOf(items),
    );
  }

  /// Tries again to add what plays, where it is a song not yet added, as
  /// resuming it or seeking in it does; once, at a time.
  Future<void> addPlaying() => _settleUpcoming(_local.index);

  /// The songs not yet added that are being added just now.
  final _settling = Set<QueueItem>.identity();

  /// When a song not yet added starts, the server adds it as it streams.
  /// The real track is swapped in, so it can be made a favorite, put in
  /// a playlist and counted as played. Where that fails it is marked (see
  /// [unaddedProvider]), to be tried again.
  Future<void> _settleUpcoming(int index) async {
    final item = _local.queue.elementAtOrNull(index);
    if (item == null || !item.isUpcoming || !_settling.add(item)) return;
    final unadded = ref.read(unaddedProvider.notifier)
      ..unmark(unaddedKey(item));
    final api = ref.read(serverApiProvider);
    final (recording, page, source) = (
      item.recording,
      item.page,
      item.songSource,
    );
    try {
      final track = recording != null
          ? await api.listen(recording)
          : await api.listenLink(page!, source!);
      if (!ref.mounted) return;
      final queue = [..._local.queue];
      final at = queue.indexWhere((queued) => identical(queued, item));
      if (at < 0) return;
      final settled = QueueItem(
        track: track,
        albumTitle: item.albumTitle,
        albumMusicbrainzId: item.albumMusicbrainzId,
        fromRadio: item.fromRadio,
        playedFrom: item.playedFrom,
        page: item.page,
        songSource: item.songSource,
        picture: item.picture,
      );
      queue[at] = settled;
      // The engine still has it where it was given.
      _given[settled] = _given[item];
      final unshuffled = _unshuffled;
      if (unshuffled != null) {
        final at = unshuffled.indexWhere((was) => identical(was, item));
        if (at >= 0) unshuffled[at] = settled;
      }
      _local = _local.copyWith(queue: queue);
    } on ServerException catch (error) {
      log(
        'Could not add a song as it played',
        name: 'modulo.playback',
        error: error,
      );
      if (ref.mounted) unadded.mark(unaddedKey(item));
    } finally {
      _settling.remove(item);
    }
  }

  // --- Radio -----------------------------------------------------------------

  /// Fewer songs than this up next, and radio asks for more.
  static const _refillBelow = 4;

  /// Songs asked of a station at once.
  static const _batch = 25;

  /// Songs played that stay in the queue, to go back to; older ones go as
  /// radio adds more.
  static const _keptBehind = 50;

  /// Songs whose IDs are sent as already heard or queued, at most.
  static const _excludedAtMost = 200;

  /// How near its end a song is when radio makes sure something follows,
  /// in case the queue was only that song.
  static const _nearTheEnd = Duration(seconds: 45);

  /// The station being asked for more just now, if any.
  RadioStation? _refilling;

  /// The song near whose end [_keepGoing] last ran, so it runs once each.
  QueueItem? _keptGoingFor;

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
    final server = ref.read(serverApiProvider);
    final recording = first?.recording;
    final starting = ref.read(startingProvider.notifier);
    if (recording != null) starting.start(recording);
    try {
      final items = await server.radio(
        seed.toJson(),
        exclude: [if (first != null) ..._idsOf(first)],
        count: _batch,
      );
      await _learnWhetherTheServerStreams();
      if (!ref.mounted) return;
      final canPlay = _canPlay();
      final queued = [for (final item in items) _queueItemOf(item)]
          .where(canPlay)
          .toList();
      final current = _local.current;
      if (first != null && current != null && _same(current, first)) {
        // Playing already: what follows becomes the station.
        await clearUpNext(here: true);
        _local = _local.copyWith(radio: station, startedBy: startedBy);
        await append(queued, here: true);
        return;
      }
      if (queued.isEmpty && first == null) {
        throw const ServerException("Radio couldn't find similar songs.");
      }
      if (recording != null) await server.ready(recording);
      await playList(
        [?first, ...queued],
        startAt: 0,
        radio: station,
        here: true,
        startedBy: startedBy,
      );
    } finally {
      if (recording != null) starting.done(recording);
    }
  }

  /// Stops adding songs from the station. What it queued stays, unless
  /// [dropSongs]: then the songs it added that have not played go too.
  Future<void> stopRadio({bool here = false, bool dropSongs = false}) async {
    if (!here && _toRemote('stop_radio', {if (dropSongs) 'drop': true})) {
      return;
    }
    if (_local.radio == null) return;
    _local = _local.copyWith(clearRadio: true);
    if (!dropSongs) return;
    // From the end, so that each place is still where it was.
    for (var at = _local.queue.length - 1; at > _local.index; at--) {
      final item = _local.queue[at];
      if (!item.fromRadio) continue;
      _local = _local.copyWith(queue: [..._local.queue]..removeAt(at));
      _unshuffled?.removeWhere((other) => identical(other, item));
      await _engine.remove(at);
    }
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
    if (state.remote == null) _keepGoing();
  }

  /// Makes sure music goes on: a station playing is asked for more as its
  /// songs ahead run low; and with none, if autoplay is on, songs like the
  /// last of those chosen follow them as soon as something plays, under
  /// the line in Up next. Autoplay's songs are picked again as the songs
  /// chosen change, and go while everything repeats. [autoplayOnly], as
  /// the queue changes, a station is not asked for more: that waits for
  /// its songs to play.
  void _keepGoing({bool autoplayOnly = false}) {
    if (!ref.mounted) return;
    final local = _local;
    final station = local.radio;
    final current = local.current;
    final autoplayOn = ref.read(autoplayProvider);
    if (station != null) {
      // Not once its own songs play: they are what was chosen to follow.
      if (station.autoplay && current != null && !current.fromRadio) {
        if (local.repeat != Repeat.off || !autoplayOn) {
          unawaited(stopRadio(here: true, dropSongs: true));
          return;
        }
        final like = _autoplaySeed(local);
        if (!_seededBy(station, like)) {
          final again = _autoplayStation(like);
          _local = local.copyWith(radio: again);
          unawaited(_refill(again, replacing: true));
          return;
        }
      }
      if (!autoplayOnly && _radioAhead(local) < _refillBelow) {
        unawaited(_refill(station));
      }
      return;
    }
    if (current == null ||
        local.repeat != Repeat.off ||
        !autoplayOn ||
        !ref.read(onlineProvider)) {
      return;
    }
    final autoplay = _autoplayStation(_autoplaySeed(local));
    _local = local.copyWith(radio: autoplay);
    if (_radioAhead(local) < _refillBelow) unawaited(_refill(autoplay));
  }

  /// Autoplay, built around the songs with the IDs [like].
  static RadioStation _autoplayStation(List<String> like) => RadioStation(
    seed: RecentSeed(like),
    title: 'What you just played',
    autoplay: true,
  );

  /// The songs autoplay picks songs like: the last five of those chosen,
  /// wherever they are among its own, so that moving one past its songs
  /// does not have them picked again.
  static List<String> _autoplaySeed(PlaybackState local) {
    final chosen = [
      for (final item in local.queue)
        if (!item.fromRadio) item.recording ?? item.track.id,
    ];
    return chosen.sublist(math.max(0, chosen.length - 5));
  }

  static bool _seededBy(RadioStation station, List<String> like) =>
      switch (station.seed) {
        RecentSeed(:final ids) =>
          ids.length == like.length &&
              [for (var at = 0; at < ids.length; at++) ids[at] == like[at]]
                  .every((same) => same),
        _ => false,
      };

  /// How many songs a station added are still to play.
  static int _radioAhead(PlaybackState local) =>
      local.queue.skip(local.index + 1).where((item) => item.fromRadio).length;

  /// Adds the next songs of [station] to the end of the queue, unless
  /// something else is playing by the time they come. [replacing], they
  /// take the place of the songs a station added still to play.
  Future<void> _refill(RadioStation station, {bool replacing = false}) async {
    if (identical(_refilling, station) || !ref.read(onlineProvider)) return;
    _refilling = station;
    try {
      final items = await ref
          .read(serverApiProvider)
          .radio(
            station.seed.toJson(),
            exclude: _excluded(butRadioAhead: replacing),
            count: _batch,
          );
      await _learnWhetherTheServerStreams();
      if (!ref.mounted ||
          !identical(_local.radio, station) ||
          !ref.read(onlineProvider)) {
        return;
      }
      final queued = [for (final item in items) _queueItemOf(item)]
          .where(_canPlay())
          .toList();
      if (queued.isEmpty) return;
      // The queue may have run out meanwhile, as without the server: what
      // comes now plays on from its end.
      final ranOut =
          !_local.playing &&
          _heldAt == null &&
          _reachedEnd &&
          _local.index == _local.queue.length - 1;
      if (replacing) await _dropRadioAhead();
      await _trimPlayed();
      final first = _local.queue.length;
      await append(queued, here: true);
      if (ranOut && _local.queue.length > first) {
        await _orHeldBack(() => _engine.jump(first));
      }
    } on ServerException catch (error) {
      log(
        'Could not get more songs for the radio',
        name: 'modulo.playback',
        error: error,
      );
    } finally {
      if (identical(_refilling, station)) _refilling = null;
    }
  }

  /// Takes the songs a station added that are still to play out of the
  /// queue, from the end, so that each place is still where it was.
  Future<void> _dropRadioAhead() async {
    for (var at = _local.queue.length - 1; at > _local.index; at--) {
      final item = _local.queue[at];
      if (!item.fromRadio) continue;
      _local = _local.copyWith(queue: [..._local.queue]..removeAt(at));
      _unshuffled?.removeWhere((other) => identical(other, item));
      await _engine.remove(at);
    }
  }

  /// Radio's songs mostly stream: whether the server can stream is asked
  /// once, by whatever needs it first, and radio may be first.
  Future<void> _learnWhetherTheServerStreams() async {
    try {
      await ref.read(capabilitiesProvider.future);
    } on Object catch (error) {
      log(
        'Could not ask what the server can do',
        name: 'modulo.playback',
        error: error,
      );
    }
  }

  /// Lets go of songs played long ago, so the queue does not grow forever.
  Future<void> _trimPlayed() async {
    final excess = _local.index - _keptBehind;
    for (var removed = 0; removed < excess; removed++) {
      await removeFromQueue(0, here: true);
    }
  }

  /// What a station should not play again: the queue's songs, the latest
  /// first.
  List<String> _excluded({bool butRadioAhead = false}) {
    final ids = <String>{};
    final queue = _local.queue;
    for (var at = queue.length - 1; at >= 0; at--) {
      final item = queue[at];
      if (butRadioAhead && at > _local.index && item.fromRadio) continue;
      ids.addAll(_idsOf(item));
      if (ids.length >= _excludedAtMost) break;
    }
    return ids.take(_excludedAtMost).toList();
  }

  /// What the server knows [item] by: its catalog track and recording.
  static Iterable<String> _idsOf(QueueItem item) => {
    if (!item.isUpcoming) item.track.id,
    ?item.recording,
    ?item.track.musicbrainzId,
  };

  static bool _same(QueueItem a, QueueItem b) =>
      identical(a, b) ||
      (!a.isUpcoming && !b.isUpcoming && a.track.id == b.track.id) ||
      (a.recording != null && a.recording == b.recording);

  static QueueItem _queueItemOf(RadioItem item) => switch (item) {
    RadioTrack(:final listed) => QueueItem.listed(listed, fromRadio: true),
    RadioUpcoming(:final upcoming, :final album) => QueueItem.upcoming(
      upcoming,
      albumTitle: album?.title ?? '',
      albumMusicbrainzId: album?.musicbrainzId,
      fromRadio: true,
    ),
  };

  /// Stops playing and empties the queue, as when signing out.
  Future<void> stop() async {
    controlThisDevice();
    _endListening(stopped: true);
    _stopWaiting();
    await _engine.stop();
    _position = Duration.zero;
    _unshuffled = null;
    state = PlaybackState(repeat: state.repeat);
  }

  Future<void> togglePlaying() => state.playing ? pause() : resume();

  Future<void> pause({bool here = false}) async {
    if (!here && _toRemote('pause')) {
      _guess(playing: false);
      return;
    }
    // Waiting for the server, it then stays paused.
    _playOnReturn = false;
    await _engine.pause();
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
    final current = _local.current;
    if (current == null) return;
    // Played on by the person here, it is no other device's doing. And
    // whether it plays is found out afresh.
    _errorIndex = null;
    _local = _local.copyWith(
      startedBy: startedBy,
      clearStartedBy: startedBy == null,
      clearError: true,
    );
    if (state.remote != null) _alongside = true;
    final held = _heldAt;
    if (held != null || !_playableNow(current)) {
      await _carryOn(index: _local.index, at: held ?? _position);
      return;
    }
    await _orHeldBack(_engine.play);
    // A song that could not be added as it started is tried again.
    unawaited(_settleUpcoming(_local.index));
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
    final local = _local;
    if (!ref.read(onlineProvider)) {
      // On to the next track this device has.
      final to = _onDeviceFrom(
        local.queue,
        local.index + 1,
        wrap: local.repeat == Repeat.all,
      );
      if (to != null && to != local.index) await _steer(to);
      return;
    }
    if (local.hasNext) {
      _steered = true;
      await _orHeldBack(_engine.next);
    }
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
    final local = _local;
    if (!ref.read(onlineProvider)) {
      // Back to the track before that this device has, or to the start of
      // this one, if it has this one.
      final current = local.current;
      final restarts =
          current != null &&
          _heldAt == null &&
          _onDevice(current) &&
          _position > restartThreshold;
      final to = restarts
          ? null
          : _onDeviceBefore(local.queue, local.index - 1);
      if (to != null) {
        await _steer(to);
      } else if (current != null && _heldAt == null && _onDevice(current)) {
        await seek(Duration.zero, here: here);
      }
      return;
    }
    if (_position > restartThreshold || !local.hasPrevious) {
      await seek(Duration.zero, here: here);
    } else {
      _steered = true;
      await _orHeldBack(_engine.previous);
    }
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
    if (!ref.read(onlineProvider)) {
      final to = _onDeviceBefore(_local.queue, index);
      if (to != null) await _steer(to);
      return;
    }
    _steered = true;
    await _orHeldBack(_engine.previous);
  }

  Future<void> seek(Duration position, {bool here = false}) async {
    if (!here && _toRemote('seek', {'position_ms': position.inMilliseconds})) {
      _guess(position: position);
      return;
    }
    _reachedEnd = false;
    if (_heldAt != null) {
      // Where it goes on from once the server is back.
      _heldAt = position;
      _position = position;
      ref.invalidate(playbackPositionProvider);
      return;
    }
    _seeking = true;
    try {
      await _engine.seek(position);
    } finally {
      _seeking = false;
    }
    _position = position;
    _publish(positionJumped: true);
    // A song that could not be added as it started is tried again.
    unawaited(_settleUpcoming(_local.index));
  }

  // --- Without the server -----------------------------------------------------
  //
  // The queue keeps what needs the server while it cannot be reached: it is
  // passed over, for what this device has, and plays again once the server
  // is back. When nothing after it is on this device, playback waits where
  // it stopped, and goes on from there by itself once the server is back.

  /// Where in the track at the queue's [PlaybackState.index] playback
  /// stopped to wait for the server, while it waits. The engine may be
  /// anywhere meanwhile, and what it says is not listened to.
  Duration? _heldAt;

  /// Whether what waits plays once the server is back, rather than waits
  /// there paused, as when paused meanwhile, or put back paused.
  bool _playOnReturn = false;

  /// The place in the queue of a track the engine could not open from the
  /// server, while it is asked why.
  int? _troubled;

  /// The track from the server that ended well short of its end just now,
  /// as when the server went part way through, and where.
  ({int index, Duration at})? _cut;

  /// How far short of its end a track from the server ends for it to be
  /// taken as cut off.
  static const _cutShortBy = Duration(seconds: 5);

  /// Whether the engine was just told to go to another track, which is no
  /// track ending: see [_cut].
  bool _steered = false;

  /// Whether the server could not be reached at some point while the track
  /// playing played.
  bool _lostTouch = false;

  /// Whether the last track in the queue was heard to its end, or nearly.
  bool _reachedEnd = false;

  /// How near its end a track is heard to have reached it.
  static const _endsWithin = Duration(seconds: 2);

  /// Forgets where playback waits, and what led there.
  void _stopWaiting() {
    _heldAt = null;
    _playOnReturn = false;
    _troubled = null;
    _cut = null;
    if (_local.waiting) _local = _local.copyWith(waiting: false);
  }

  /// Has the engine play the track at [index]: from where its audio is
  /// now, opening the queue again there if that changed since the engine
  /// was given it.
  Future<void> _steer(int index) async {
    _stopWaiting();
    _steered = true;
    final item = _local.queue.elementAtOrNull(index);
    if (item != null && _outOfDate(item)) {
      await _openAt(index, play: true);
      return;
    }
    await _orHeldBack(() => _engine.jump(index));
  }

  /// Has the engine play the queue from the track at [index], [at] that far
  /// into it, or wait there unless [play], each track from where its audio
  /// is now.
  Future<void> _openAt(
    int index, {
    Duration at = Duration.zero,
    required bool play,
  }) async {
    final queue = _local.queue;
    await _orHeldBack(
      () => _engine.open(
        [for (final item in queue) _give(item)],
        startAt: index,
        headers: ref.read(serverApiProvider).authHeaders,
        stored: _storedOf(queue),
        at: at,
        play: play,
      ),
    );
    final repeat = _local.repeat;
    if (repeat != Repeat.off) await _engine.setRepeat(repeat);
  }

  /// The place in [queue] of the first track at or after [from] that this
  /// device has, going round to the start if [wrap]; `null` if none.
  int? _onDeviceFrom(List<QueueItem> queue, int from, {bool wrap = false}) {
    for (var step = 0; step < queue.length; step++) {
      final at = from + step;
      if (at >= queue.length && !wrap) return null;
      final index = at % queue.length;
      if (_onDevice(queue[index])) return index;
    }
    return null;
  }

  /// The place in [queue] of the last track at or before [from] that this
  /// device has; `null` if none.
  int? _onDeviceBefore(List<QueueItem> queue, int from) {
    for (var index = from; index >= 0; index--) {
      if (_onDevice(queue[index])) return index;
    }
    return null;
  }

  /// Goes on without the server from where playback stopped needing it:
  /// the track at [index], [at] that far into it, or where the track before
  /// it was cut off, if that was just now.
  ///
  /// That track plays on from there if it is on this device after all, as
  /// one kept while it streamed, and otherwise the next track that is plays,
  /// if [play]. With none, playback waits where it stopped. Should the
  /// server be back already, it plays on from there.
  Future<void> _carryOn({
    required int index,
    required Duration at,
    bool play = true,
  }) async {
    final queue = _local.queue;
    if (index < 0 || index >= queue.length) return;
    var stop = (index: index, at: at);
    if (_cut case final cut?
        when cut.index == index - 1 && at == Duration.zero) {
      stop = cut;
    }
    _troubled = null;
    _cut = null;
    if (ref.read(onlineProvider) || _onDevice(queue[stop.index])) {
      await _reopen(stop.index, stop.at, play: play);
      return;
    }
    final next = play
        ? _onDeviceFrom(
            queue,
            stop.index + 1,
            wrap: _local.repeat == Repeat.all,
          )
        : null;
    if (next != null && next != stop.index) {
      _local = _local.copyWith(clearError: true);
      await _steer(next);
      return;
    }
    final local = _local;
    _heldAt = stop.at;
    _playOnReturn = play;
    _position = stop.at;
    _local = local.copyWith(
      index: stop.index,
      duration: stop.index == local.index ? null : Duration.zero,
      waiting: true,
      clearError: true,
    );
    await _engine.pause();
  }

  /// Plays the queue again from the track at [index], [at] that far into
  /// it, or waits there unless [play]: where the engine is is not known.
  Future<void> _reopen(int index, Duration at, {required bool play}) async {
    final queue = _local.queue;
    if (index < 0 || index >= queue.length) return;
    _stopWaiting();
    _position = at;
    _local = _local.copyWith(
      index: index,
      duration: index == _local.index ? null : Duration.zero,
      clearError: true,
    );
    await _level();
    await _openAt(index, at: at, play: play);
  }

  /// The server cannot be reached now. A track that failed for want of it
  /// is passed over for what this device has; one still playing plays out
  /// what the engine has of it first.
  void _serverGone() {
    _lostTouch = true;
    if (_buffering) _watchStarving();
    final local = _local;
    final current = local.current;
    if (current == null || _heldAt != null || _onDevice(current)) return;
    if (_troubled == local.index ||
        (local.error != null && _errorIndex == local.index)) {
      unawaited(_carryOn(index: local.index, at: _position));
    }
  }

  /// Whether the engine has stopped to wait for more of what plays.
  bool _buffering = false;

  /// Goes off once what plays has waited [_starvedAfter] without the
  /// server: see [_watchStarving].
  Timer? _starving;

  /// How long a song from the server may wait for more of it, without the
  /// server, before playback goes on without it.
  static const _starvedAfter = Duration(seconds: 2);

  void _onBuffering(bool buffering) {
    _buffering = buffering;
    _starving?.cancel();
    _starving = null;
    if (buffering && !ref.read(onlineProvider)) _watchStarving();
  }

  /// Without the server, a song from it whose every byte the engine had has
  /// played waits for more, which does not come: libmpv asks again and
  /// again, for minutes, rather than end it. A moment on, playback carries
  /// on without the server from where it stopped.
  void _watchStarving() {
    _starving?.cancel();
    _starving = Timer(_starvedAfter, () {
      _starving = null;
      if (!ref.mounted ||
          !_buffering ||
          _heldAt != null ||
          ref.read(onlineProvider)) {
        return;
      }
      final local = _local;
      final current = local.current;
      if (current == null || !local.playing) return;
      final address = _addressOf(current);
      if (!address.isScheme('http') && !address.isScheme('https')) return;
      unawaited(_carryOn(index: local.index, at: _position));
    });
  }

  /// The server is back: what waited for it goes on, and so does what could
  /// not be asked of it, such as a station's next songs.
  Future<void> _serverBack() async {
    final held = _heldAt;
    if (held != null) await _reopen(_local.index, held, play: _playOnReturn);
    if (!ref.mounted) return;
    _keepGoing();
  }

  /// Tells the [SongCache] what [local] plays now and next.
  void _keepAhead(PlaybackState local) {
    final current = local.current;
    ref
        .read(songCacheProvider.notifier)
        .follow(
          playing: current == null || current.isUpcoming ? null : current.track,
          next: [
            for (final item in local.upNext.take(SongCache.ahead))
              if (!item.isUpcoming) item.track,
          ],
        );
  }

  /// Whether [item] was given to the engine to play from somewhere other
  /// than where its audio is now: downloaded or kept on this device since,
  /// replaced there by better audio, or no longer there.
  bool _outOfDate(QueueItem item) {
    final given = _given[item];
    return given != null && given != _urlOf(item);
  }

  /// Whether [_useWhereAudioIsNow] is at work, and whether it is to go
  /// through the queue again once done.
  bool _moving = false;
  bool _moveAgain = false;

  /// Has the engine play what is up next from where its audio is now,
  /// where that changed since it was queued: from this device once
  /// downloaded or kept there, and from the server once no longer there.
  /// The track playing carries on as it is, and those before it are put
  /// right when they are gone back to (see [_steer]): changing the engine's
  /// queue before what plays would move what plays along in it.
  ///
  /// One pass at a time, as each takes turns with the engine.
  Future<void> _useWhereAudioIsNow() async {
    if (_moving) {
      _moveAgain = true;
      return;
    }
    _moving = true;
    try {
      do {
        _moveAgain = false;
        final local = _local;
        final headers = ref.read(serverApiProvider).authHeaders;
        for (var index = local.index + 1; index < local.queue.length; index++) {
          final item = local.queue[index];
          if (!_outOfDate(item)) continue;
          // The queue, or where it is in it, may have changed meanwhile.
          if (!identical(_local.queue, local.queue) ||
              _local.index != local.index) {
            break;
          }
          await _engine.replace(
            index,
            _give(item),
            headers: headers,
            stored: _storedOnServer(item),
          );
        }
      } while (_moveAgain && ref.mounted);
    } finally {
      _moving = false;
    }
  }

  // --- Another device ---------------------------------------------------------
  //
  // While the app controls another device, what is done to the player is
  // asked of that device. What is done [here] is done to this device's own
  // playback all the same: what another device asks, and what keeps this
  // device's own music going as it plays on alongside.

  /// This device's own playback, as the engine changes it, whether or not
  /// the app controls another device.
  PlaybackState get _local => state.here ?? state;

  set _local(PlaybackState local) {
    final before = _local;
    final now = local.current;
    // When each song began to play here, for what played to say how long
    // ago: kept on the song itself, so a song gone from the queue takes it
    // with it.
    if (now != null && !identical(now, _local.current)) {
      _beganAt[now] = ref.read(clockProvider)();
    }
    state = state.remote == null ? local : state._beside(local);
    if (!identical(before.queue, local.queue) ||
        before.repeat != local.repeat) {
      _keepGoingSoon();
    }
  }

  /// Whether [_keepGoing] is to run once what is changing the queue now is
  /// done.
  bool _keepGoingQueued = false;

  void _keepGoingSoon() {
    if (_keepGoingQueued) return;
    _keepGoingQueued = true;
    scheduleMicrotask(() {
      _keepGoingQueued = false;
      _keepGoing(autoplayOnly: true);
    });
  }

  final _beganAt = Expando<DateTime>('began at');

  /// When [item] last began to play on this device, while the app has
  /// run; `null` for a song another device played, or one not played yet.
  DateTime? beganAt(QueueItem item) => _beganAt[item];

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
  Duration get localPosition => _position;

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
    final wanted = snapshot.current;
    if (wanted == null) return false;
    final plays = play ?? snapshot.playing;
    if (!ref.read(onlineProvider)) {
      // All of it goes back as it was, to play once the server is: there
      // need only be something to play now, if it is to play now.
      if (plays && _onDeviceFrom(snapshot.queue, snapshot.index) == null) {
        return false;
      }
    } else if (!_canPlay()(wanted)) {
      // It may stream, which an app just opened may not know of yet.
      await _learnWhetherTheServerStreams();
      if (!ref.mounted || !_canPlay()(wanted)) return false;
    }
    controlThisDevice();
    _local = _local.copyWith(repeat: snapshot.repeat);
    await playList(
      snapshot.queue,
      startAt: snapshot.index,
      radio: snapshot.radio,
      at: snapshot.position,
      play: plays,
      here: true,
      startedBy: startedBy,
    );
    if (!ref.mounted) return true;
    if (snapshot.shuffled && !_local.shuffled) {
      // Already in its random order; putting it back in order keeps it.
      _unshuffled = [..._local.upNext];
      _local = _local.copyWith(shuffled: true);
    }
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

  /// Has the engine play the current track at the loudness chosen in
  /// settings, if it is not already.
  ///
  /// The engine moves on to the next track by itself and says so a moment
  /// later, so the first instant of a track can play at the previous track's
  /// level.
  Future<void> _level() async {
    final current = _local.current;
    if (current == null) return;
    final gain = ref
        .read(levelingProvider)
        .gainFor(_renditionOf(current.track));
    if (gain == _gain) return;
    _gain = gain;
    try {
      await _engine.setGain(gain);
    } on Object catch (error, stackTrace) {
      log(
        'Could not set the playback gain',
        name: 'modulo.playback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Plays shorter than this are not recorded.
  static const shortestCounted = Duration(seconds: 30);

  /// A play is recorded after half the track, or this much of it, has been
  /// heard, whichever comes first.
  static const enoughToCount = Duration(minutes: 4);

  /// A song left after less than this of it was heard is not told of: it
  /// was passed over, not listened to.
  static const leastSkipped = Duration(seconds: 2);

  /// How much more of a play must have been heard for the server to be
  /// told again while it may yet play on.
  static const _worthTelling = Duration(seconds: 10);

  /// A song heard to within this of its end ran to its end.
  static const _nearlyAll = Duration(seconds: 3);

  /// Begins a listen to the current song, telling what became of the one
  /// before.
  void _startListening() {
    _endListening();
    _listened = Duration.zero;
    _startedAt = null;
    _counted = false;
    _reachedEnd = false;
    _lostTouch = false;
    _reached = Duration.zero;
    _told = Duration.zero;
    _toldEnded = false;
  }

  /// Whether what was heard reached the song's end.
  bool get _ranOut {
    final length = _heardLength;
    return length != null && _reached >= length - _nearlyAll;
  }

  /// Whether going from [from] to [to] was the song starting over from its
  /// end, as one on repeat does, and not a seek back to its start.
  bool _startedOver({required Duration from, required Duration to}) {
    final length = _heardLength;
    return !_seeking &&
        length != null &&
        length > _nearlyAll * 2 &&
        to < _nearlyAll &&
        from >= length - _nearlyAll;
  }

  /// Tells the server what became of the song that was being listened to:
  /// of its play, how it ended and how much was heard in all, or, of one
  /// left before it counted, that it was.
  void _endListening({bool stopped = false}) {
    final item = _heardItem;
    final startedAt = _startedAt;
    _heardItem = null;
    // Never heard, or not in the catalog yet to count it against.
    if (item == null || startedAt == null || item.isUpcoming) return;
    final finished = _ranOut;
    if (_counted) {
      if (_toldEnded) return;
      _tell(
        item,
        startedAt,
        again: true,
        ended: finished
            ? PlayReport.finished
            : stopped
            ? PlayReport.stopped
            : PlayReport.skipped,
      );
      return;
    }
    final length = _heardLength;
    if (finished || _listened < leastSkipped) return;
    if (length != null && length < shortestCounted) return;
    unawaited(
      ref
          .read(outboxProvider.notifier)
          .add(
            SkipReport(
              trackId: item.track.id,
              startedAt: startedAt.toUtc(),
              listened: _listened,
              heard: _heardOf(item, startedAt),
            ),
          ),
    );
  }

  /// Tells the server more of a play it knows of, when enough more has
  /// been heard: as playing pauses, since it may never go on.
  void _tellMore() {
    final item = _heardItem;
    final startedAt = _startedAt;
    if (item == null || startedAt == null || !_counted || _toldEnded) return;
    if (_listened - _told < _worthTelling) return;
    _tell(
      item,
      startedAt,
      again: true,
      ended: _ranOut ? PlayReport.finished : null,
    );
  }

  /// Puts the play of [item] as it stands in the outbox.
  void _tell(
    QueueItem item,
    DateTime startedAt, {
    required bool again,
    String? ended,
  }) {
    _told = _listened;
    _toldEnded = ended != null;
    final party = ref.read(partyProvider);
    unawaited(
      ref
          .read(outboxProvider.notifier)
          .add(
            PlayReport(
              trackId: item.track.id,
              playedAt: startedAt.toUtc(),
              listened: _listened,
              heard: _heardOf(item, startedAt),
              ended: ended,
              albumId: item.albumId,
              party: party.party == null
                  ? null
                  : party.hosting
                  ? 'host'
                  : 'member',
              again: again,
            ),
          ),
    );
  }

  /// Where and from what [item] was heard, begun at [startedAt].
  static Heard _heardOf(QueueItem item, DateTime startedAt) {
    final from = item.fromRadio ? 'radio' : item.playedFrom;
    final cut = from?.indexOf(':') ?? -1;
    return Heard(
      utcOffset: startedAt.timeZoneOffset,
      source: cut < 0 ? from : from!.substring(0, cut),
      sourceId: cut < 0 ? null : from!.substring(cut + 1),
    );
  }

  /// Notes a new position. Time that passed while playing counts as heard;
  /// a jump, from seeking, does not.
  void _heard(Duration position) {
    // Waiting for the server, it is where it stopped, whatever the engine
    // has.
    if (_heldAt != null) return;
    final local = _local;
    final length = local.duration > Duration.zero
        ? local.duration
        : local.current?.track.duration;
    if (local.index == local.queue.length - 1 &&
        length != null &&
        length - position <= _endsWithin) {
      _reachedEnd = true;
    }
    // A failure is over once another track plays.
    if (local.error != null &&
        local.index != _errorIndex &&
        local.playing &&
        position > Duration.zero) {
      _local = local.copyWith(clearError: true);
    }
    final step = position - _position;
    // The same song again from its start is another listen.
    if (local.playing && _startedOver(from: _position, to: position)) {
      _startListening();
    }
    _position = position;
    _keepGoingNearTheEnd(position);
    _skipSilence(position);
    if (!local.playing || step <= Duration.zero) return;
    if (step > const Duration(seconds: 2)) return;
    final current = local.current;
    if (current == null) return;
    _startedAt ??= ref.read(clockProvider)();
    _listened += step;
    _reached = position;
    _heardItem = current;
    _heardLength = local.duration > Duration.zero
        ? local.duration
        : current.track.duration;
    _countIfHeardEnough();
  }

  // --- Silences ---------------------------------------------------------------

  /// The silences of the songs around what plays here, while they are to
  /// be skipped.
  SongSilences? _silences;

  /// The silence last skipped, and when: not again while the engine is on
  /// its way past it.
  ({QueueItem item, Duration to, DateTime at})? _skipped;

  /// Which levels go with [item] as this device plays it: those of the
  /// audio saved here where it plays from that, and otherwise of what the
  /// server streams.
  LevelsKey _levelsOf(QueueItem item) => (
    track: item.track.id,
    rendition: ref.read(downloadsProvider).renditionFor(item.track.id),
  );

  /// With silences skipped ([skipSilencesProvider]): in the one a song
  /// starts or ends with, this device's playback goes on from the end of it. The silences of what plays, and
  /// of what plays next so that it can start past its own, are found out
  /// as they are needed.
  void _skipSilence(Duration position) {
    final silences = _silences;
    final local = _local;
    final current = local.current;
    if (silences == null || current == null || current.isUpcoming) return;
    if (!local.playing || !ref.read(skipSilencesProvider)) return;
    // Listening to a listen party, it keeps to the host's time, silences
    // and all.
    if (_following) return;
    final key = _levelsOf(current);
    final next = local.index + 1 < local.queue.length
        ? local.queue[local.index + 1]
        : null;
    final nextKey = next == null || next.isUpcoming ? null : _levelsOf(next);
    final known = silences.of(key);
    if (known == null || (nextKey != null && silences.of(nextKey) == null)) {
      silences.want([key, ?nextKey]);
    }
    if (known == null) return;
    final to = pastSilence(known, position);
    if (to == null) return;
    final now = ref.read(clockProvider)();
    if (_skipped case final skipped?
        when identical(skipped.item, current) &&
            skipped.to == to &&
            now.difference(skipped.at) < const Duration(seconds: 2)) {
      return;
    }
    _skipped = (item: current, to: to, at: now);
    unawaited(seek(to, here: true));
  }

  /// Once per song, near its end, makes sure something follows it: the
  /// engine says nothing when the last song starts if it was the first.
  void _keepGoingNearTheEnd(Duration position) {
    final current = _local.current;
    if (current == null || identical(_keptGoingFor, current)) return;
    final length = _local.duration > Duration.zero
        ? _local.duration
        : current.track.duration;
    if (length == null || length - position > _nearTheEnd) return;
    // Nothing can be asked for without the server: it is once it is back.
    if (!ref.read(onlineProvider)) return;
    _keptGoingFor = current;
    _keepGoing();
  }

  void _countIfHeardEnough() {
    final current = _local.current;
    final startedAt = _startedAt;
    if (_counted || current == null || startedAt == null) return;
    // Not added yet, so there is nothing to count it against; it will be
    // in a moment.
    if (current.isUpcoming) return;
    final length = _local.duration > Duration.zero
        ? _local.duration
        : current.track.duration;
    if (length != null && length < shortestCounted) return;
    final enough = length == null || length ~/ 2 > enoughToCount
        ? enoughToCount
        : length ~/ 2;
    if (_listened < enough) return;
    _counted = true;
    _tell(current, startedAt, again: false);
  }

  /// The rendition that plays for [track]: see [renditionPlayedFor].
  Rendition? _renditionOf(Track track) => renditionPlayedFor(ref, track);

  Future<void> _obey(MediaCommand command) async {
    if (command is Refused) {
      // Said first: whoever is waiting to hear that it plays hears why not.
      _errorIndex = _local.index;
      _local = _local.copyWith(error: Refused.message);
      await _engine.pause();
      return;
    }
    // While another device is controlled the system shows only what plays
    // on here alongside, and its buttons are for that.
    if (state.remote != null && !_alongside) return;
    switch (command) {
      case Play():
        await resume(here: true);
      case Pause():
        await pause(here: true);
      case Next():
        await next(here: true);
      case Previous():
        await previous(here: true);
      case SeekTo(:final position):
        await seek(position, here: true);
      case Stop():
        _stopped = true;
        await _engine.pause();
        _publish();
      case Refused():
        // Done with above, whatever is controlled.
        break;
    }
  }

  /// Tells the system what is playing, if that has changed.
  ///
  /// The position moves all the time and the system tracks it by itself, so
  /// it is only sent along with another change or when it has
  /// [positionJumped] through a seek.
  void _publish({bool positionJumped = false}) {
    final own = state.remote == null || _alongside ? _local : null;
    final current = own?.current;
    if (current != null) _findArtwork(current);
    final info = own == null || current == null || _stopped
        ? null
        : NowPlayingInfo(
            id: current.track.id,
            title: current.track.title,
            artist: current.track.artist,
            album: current.albumTitle,
            playing: own.playing,
            hasNext: own.hasNext,
            position: _position,
            // The engine learns the length a moment after a track starts;
            // until then, use what the catalog says.
            duration: own.duration > Duration.zero
                ? own.duration
                : current.track.duration,
            artwork: _artwork,
          );

    if (info == null && _published == null) return;
    if (!positionJumped && (info?.sameExceptPosition(_published) ?? false)) {
      return;
    }
    _published = info;
    unawaited(
      _system.publish(info).catchError((Object error, StackTrace stackTrace) {
        log(
          'Could not update the system media controls',
          name: 'modulo.system',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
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
