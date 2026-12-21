import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

import 'package:media_kit/media_kit.dart';
import 'package:modulo/logging/launch_log.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/player_backend.dart';
import 'package:modulo/playback/stream_addresses.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/server_api.dart' show ServerUnreachableException;

/// Plays audio through media_kit, which wraps libmpv on every platform but
/// the web, where it plays through the browser's own media element.
///
/// It asks for songs at the most kbps [quality] says, and tells
/// [onUnreachable] when the server could not be reached for one, as any
/// request does. What libmpv says goes to [onLog] too, if given, as to the
/// app's log when it keeps one.
///
/// With [silent] (as [MediaKitEngine.silent] by default) libmpv plays into
/// nothing.
class MediaKitEngine implements PlaybackEngine {
  MediaKitEngine({
    QualityPolicy? quality,
    this.onUnreachable,
    this.onLog,
    bool? silent,
  }) : quality = quality ?? QualityPolicy(),
       _silent = silent ?? MediaKitEngine.silent,
       _player = Player(
         // libmpv says more about what it does when someone reads it.
         configuration: LaunchLog.current == null && onLog == null
             ? const PlayerConfiguration()
             : const PlayerConfiguration(logLevel: MPVLogLevel.info),
       ) {
    // Skipping or pausing before the sound starts is no error.
    allowInterruptedPlay(_player);
    _failures = _player.stream.error.listen((error) {
      if (!_errors.isClosed) _errors.add(_addresses.restore(error));
    });
    if (_mpv case final mpv?) {
      if (_silent) unawaited(mpv.setProperty('ao', 'null'));
      // With no audio output that opens, as in a Remote Desktop session
      // that was disconnected, libmpv fails each song in turn and so passes
      // over the whole queue in a moment. It plays into nothing instead,
      // which [_onOutput] hears of, and pauses.
      unawaited(mpv.setProperty('audio-fallback-to-null', 'yes'));
      unawaited(mpv.observe('current-ao', _onOutput));
      // At the end of the queue libmpv stops, paused, but on Android leaves
      // its audio output started with nothing to play, and Android keeps
      // the phone awake for it. Opened afresh, the output waits for sound.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        unawaited(mpv.observe('eof-reached', _onEnd));
      }
      // On iOS libmpv would set the app's audio session to mix with other
      // apps' sound, which leaves them playing and takes Modulo off the lock
      // screen. AudioServiceSession sets it up and opens it instead.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        unawaited(mpv.setProperty('audiounit-skip-session-management', 'yes'));
      }
      // A small change of speed, to keep in step with another device, is
      // made by resampling, smoothly as the speed changes, rather than by
      // stretching the sound, which has to be set up afresh.
      unawaited(mpv.setProperty('audio-pitch-correction', 'no'));
      // Opens the next track before the current one ends, so one that has
      // to be streamed from a source is ready when it is reached.
      unawaited(mpv.setProperty('prefetch-playlist', 'yes'));
      // media_kit gives up on an address after 5 seconds. A track the server
      // streams from a source can take longer than that to start, while the
      // server looks it up, so it is given time.
      unawaited(
        mpv.setProperty('network-timeout', '${networkTimeout.inSeconds}'),
      );
      // FFmpeg reads on to a place further into a file, rather than ask for
      // it afresh, if it is less far than the connection takes in at once:
      // on a phone, megabytes. Opening a song, a player looks at its end,
      // as for an Ogg file's length, and would wait for all of it to come
      // first. Asked for afresh, it comes through the proxy in a moment.
      unawaited(
        mpv.setProperty('stream-lavf-o', 'short_seek_size=$_readOnAtMost'),
      );
    }
    // A song that stops to wait for more of it, once it has begun to
    // arrive, may be more than the connection carries.
    _buffering = _player.stream.buffering.listen(_onBuffering);
    // What libmpv says goes into the log, when the app keeps one.
    final log = LaunchLog.current;
    if (log != null || onLog != null) {
      _logged = _player.stream.log
          // libmpv also sends blank lines, to space out what it prints.
          .where((entry) => entry.text.trim().isNotEmpty)
          .listen((entry) {
            log?.write(
              entry.text,
              name: 'mpv.${entry.prefix}',
              level: levelOfMpv(entry.level),
            );
            onLog?.call('${entry.prefix}: ${entry.text.trim()}');
          });
    }
  }

  /// Whether no sound comes out, as tests run on a computer where someone
  /// may be listening ask with `--dart-define=MODULO_SILENT=true`. libmpv
  /// plays as ever, in real time, into nothing.
  static const silent = bool.fromEnvironment('MODULO_SILENT');

  /// Whether this one plays into nothing, by choice.
  final bool _silent;

  /// The failures libmpv reports, and those of the engine's own.
  final _errors = StreamController<String>.broadcast();

  late final StreamSubscription<String> _failures;

  bool _disposed = false;

  /// Whether the sound goes nowhere: libmpv found no audio output it could
  /// open, and plays into its stand-in for one.
  bool _noOutput = false;

  /// Whether it paused for want of an audio output as it played, and plays
  /// on by itself if one opens within moments.
  bool _awaitingOutput = false;

  /// Counts the waits for an output to come back, so that one can tell it
  /// is over: the output came back, or something else was asked.
  int _outputWaits = 0;

  /// Completed when libmpv next says which audio output it has.
  Completer<void>? _outputSaid;

  /// How long after the output went it is opened afresh, each time, before
  /// the sound is taken to have nowhere to go: when the system's default
  /// output changes, the one it had can go a moment before the next comes.
  static const outputRetries = [
    Duration(milliseconds: 300),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];

  /// Told what libmpv says, line by line.
  final void Function(String line)? onLog;

  /// What libmpv says, while it goes into the log.
  StreamSubscription<PlayerLog>? _logged;

  late final StreamSubscription<bool> _buffering;

  /// Goes off when a song has waited for more of it for [stallAfter].
  Timer? _stalling;

  /// How long a song may wait for more of it before it is taken to have
  /// stalled.
  static const stallAfter = Duration(seconds: 6);

  /// The most kbps songs are asked for at, as the person's streaming
  /// quality and the connection say.
  final QualityPolicy quality;

  final void Function(ServerUnreachableException error)? onUnreachable;

  /// The addresses given to libmpv of files the server keeps: only those
  /// can be sent at fewer kbps.
  final _storedAddresses = <String>{};

  /// libmpv, on a computer or phone; `null` in a web browser.
  late final Mpv? _mpv = mpvOf(_player);

  /// In a web browser, how the player is heard: how loud, and where its
  /// sound is; `null` elsewhere.
  late final WebOutput? _webOutput = webOutputFor(_player);

  /// Counts what was asked to play in place of what was, so that an [open]
  /// still on its way can tell it has been overtaken.
  int _opening = 0;

  /// Counts jumps within the queue. One made once a queue is on its way to
  /// the player chooses where it plays, so that [open] then does not seek.
  /// It never stops a queue opening.
  int _jumps = 0;

  /// Whether it was paused since the last [open] or [play]: what is still
  /// opening then waits.
  bool _paused = false;

  /// The change to libmpv's queue asked for last: each waits for the one
  /// before to be done, so that none lands part way through another, as a
  /// jump between the steps of a [replace] would, onto the song it takes
  /// out. Its turn is taken as it is asked for.
  Future<void> _lastChange = Future.value();

  /// Makes [change] to libmpv's queue once those asked for before are done.
  Future<T> _inTurn<T>(Future<T> Function() change) {
    final done = _lastChange.then((_) => change());
    _lastChange = done.then<void>((_) {}, onError: (Object _) {});
    return done;
  }

  /// How many items libmpv's queue has, and which plays, as libmpv says:
  /// media_kit's own account of them lags behind just after a queue is
  /// opened. In a web browser, media_kit's.
  Future<({int count, int current})> _queueNow() async {
    if (_mpv case final mpv?) {
      final count = int.tryParse(await mpv.getProperty('playlist-count'));
      final current = int.tryParse(await mpv.getProperty('playlist-pos'));
      if (count != null && current != null) {
        return (count: count, current: current);
      }
    }
    final playlist = _player.state.playlist;
    return (count: playlist.medias.length, current: playlist.index);
  }

  /// Whether sound may come out: always, but in a web browser.
  Future<bool> _mayPlay() async => await _webOutput?.resume() ?? true;

  /// How long a track may take to start sending, or stall, before it fails.
  static const networkTimeout = Duration(seconds: 30);

  /// The furthest on in a file FFmpeg reads to, rather than ask for that
  /// place afresh: what a computer's connection takes in at once.
  static const _readOnAtMost = 64 * 1024;

  final Player _player;

  /// Where libmpv fetches the server's audio from: through a proxy on this
  /// device that keeps its connections to the server open, because libmpv
  /// opens a new one for every jump within a file, and opening a file
  /// takes several.
  late final _addresses = StreamAddresses(
    quality,
    onUnreachable: (error) => onUnreachable?.call(error),
  );

  /// What libmpv is to open for [url].
  Future<Media> _media(
    Uri url,
    Map<String, String> headers, {
    required bool stored,
  }) async {
    final (address, own) = await _addresses.of(
      url,
      headers: headers,
      stored: stored,
    );
    if (stored) _storedAddresses.add(address);
    return Media(address, httpHeaders: own);
  }

  /// Whether libmpv has the `volume-gain` property (mpv 0.38 and later),
  /// once known. Without it, gain goes through the `volume` property.
  bool? _hasVolumeGain;

  /// The `volume` that plays [decibels] louder than the audio is. mpv's
  /// volume is a percentage on a cubic scale: 100 leaves audio as it is,
  /// and the signal is multiplied by (volume / 100)^3.
  static double volumeFor(double decibels) =>
      100 * math.pow(10, decibels / 60).toDouble();

  /// How much a web player's audio is multiplied by to play at [level],
  /// from 0 to 1, and [decibels] louder. The level is on mpv's cubic scale,
  /// so the volume slider sounds the same everywhere.
  static double amplitudeFor({
    required double level,
    required double decibels,
  }) => (math.pow(level, 3) * math.pow(10, decibels / 20)).toDouble();

  /// The gain, in dB, that [volume] plays at.
  static double decibelsOf(double volume) => volume <= 0
      ? double.negativeInfinity
      : 60 * math.log(volume / 100) / math.ln10;

  @override
  Stream<bool> get playing => _player.stream.playing;

  @override
  Stream<Duration> get position => _player.stream.position;

  @override
  Stream<Duration> get duration => _player.stream.duration;

  @override
  Stream<int> get index =>
      _player.stream.playlist.map((playlist) => playlist.index).distinct();

  @override
  Stream<bool> get buffering => _player.stream.buffering;

  @override
  Stream<String> get errors => _errors.stream;

  /// libmpv says which audio output it has, as it opens one: [output] is
  /// `null` for its stand-in that plays into nothing.
  /// The end of the queue reached, or left (see where it is observed).
  void _onEnd(String reached) {
    if (reached != 'yes' || _disposed) return;
    unawaited(_mpv?.command(['ao-reload']));
  }

  void _onOutput(String output) {
    if (_disposed) return;
    final none = output == 'null' && !_silent;
    _noOutput = none;
    _outputSaid?.complete();
    _outputSaid = null;
    if (none) {
      unawaited(_lostOutput());
    } else if (_awaitingOutput) {
      // Back, as once the system has chosen another default output.
      _stopAwaitingOutput();
      LaunchLog.current?.write(
        'The sound has a way out again: $output',
        name: 'playback',
        level: 800,
      );
      unawaited(_player.play());
    }
  }

  /// The sound went nowhere as it played: it pauses there, and plays on if
  /// an output opens again within moments. If none does, it says so, and
  /// waits for Play.
  Future<void> _lostOutput() async {
    final mpv = _mpv;
    if (mpv == null || _awaitingOutput || _disposed) return;
    // Paused already, it waits for Play, which looks for an output first.
    if (await mpv.getProperty('pause') != 'no' || _awaitingOutput) return;
    final waiting = ++_outputWaits;
    _awaitingOutput = true;
    await _player.pause();
    LaunchLog.current?.write(
      'The sound has nowhere to go: paused',
      name: 'playback',
      level: 900,
    );
    for (final wait in outputRetries) {
      await Future<void>.delayed(wait);
      if (waiting != _outputWaits) return;
      // Opened, it plays on as libmpv says so.
      if (await _reopenOutput() || waiting != _outputWaits) return;
    }
    _stopAwaitingOutput();
    _paused = true;
    if (!_errors.isClosed) _errors.add(NoAudioOutput.message);
  }

  /// No longer plays on by itself once an output opens again: the person
  /// has asked for something else.
  void _stopAwaitingOutput() {
    _awaitingOutput = false;
    _outputWaits++;
  }

  /// Opens libmpv's audio output afresh where its sound goes nowhere, and
  /// returns whether it has a way out.
  Future<bool> _reopenOutput() async {
    final mpv = _mpv;
    if (mpv == null || _disposed || _silent) return true;
    // Only the stand-in is opened afresh. With no output open at all,
    // libmpv looks for one as it next plays.
    if (await mpv.getProperty('current-ao') != 'null') {
      _noOutput = false;
      return true;
    }
    // Paused, as it is whenever its sound goes nowhere: what was heard last.
    final at = _player.state.position;
    final said = _outputSaid = Completer<void>();
    await mpv.command(['ao-reload']);
    await said.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    // libmpv goes on from what it had read of the song, which passes over
    // what the output before still held: a moment, each time. (It may not
    // say so yet.)
    if (!_disposed && at > Duration.zero) await _player.seek(at);
    return !_noOutput;
  }

  /// Makes sure the sound has somewhere to go before it is started, and if
  /// it cannot have, pauses and throws [NoAudioOutput].
  Future<void> _toOutput() async {
    if (!_noOutput || await _reopenOutput()) return;
    _paused = true;
    await _player.pause();
    throw const NoAudioOutput();
  }

  @override
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
    Duration at = Duration.zero,
    bool play = true,
  }) async {
    final opening = ++_opening;
    _paused = false;
    _stopAwaitingOutput();
    final later = at > Duration.zero;
    var blocked = false;
    var nowhere = false;
    var jumps = _jumps;
    // In its turn, taken now: what is asked of the queue from here on is
    // done to this one, once it is in libmpv.
    final opened = await _inTurn(() async {
      blocked = play && !await _mayPlay();
      // Where the sound went nowhere, it opens paused unless it can now.
      nowhere = play && !blocked && _noOutput && !await _reopenOutput();
      Future<Media> media(Uri url) =>
          _media(url, headers, stored: stored.contains(url));
      // What libmpv reads first of the first track is on its way before it
      // asks, and while the rest of a long queue is made ready.
      final first = switch (queue.elementAtOrNull(startAt)) {
        final url? => await media(url),
        null => null,
      };
      if (opening != _opening) return false;
      if (first != null) _addresses.prefetch(first.uri);
      final medias = [
        for (final (index, url) in queue.indexed)
          index == startAt ? first! : await media(url),
      ];
      if (opening != _opening) return false;
      jumps = _jumps;
      await _player.open(
        Playlist(medias, index: startAt),
        // Started part way in, it waits until it is there, so the start of
        // the track is not heard first.
        play: play && !later && !blocked && !nowhere && !_paused,
      );
      return true;
    });
    if (!opened) return;
    // It waits, as if paused, for Play.
    if (nowhere && opening == _opening) _paused = true;
    if (later && opening == _opening) {
      // A track can only be sought once it is open, which its length shows.
      if (_player.state.duration <= Duration.zero) {
        try {
          await _player.stream.duration
              .firstWhere((duration) => duration > Duration.zero)
              .timeout(networkTimeout);
        } on TimeoutException {
          // Played from its start, then, rather than not at all.
        }
      }
      // Something else may have been asked to play meanwhile, or this one
      // paused.
      if (opening != _opening || jumps != _jumps) return;
      await _player.seek(at);
      if (play &&
          !blocked &&
          !nowhere &&
          !_paused &&
          !_awaitingOutput &&
          opening == _opening) {
        await _player.play();
      }
    }
    if (blocked && opening == _opening) throw const PlaybackBlocked();
    if (nowhere && opening == _opening) throw const NoAudioOutput();
  }

  @override
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
  }) => _inTurn(() async {
    for (final url in queue) {
      await _player.add(
        await _media(url, headers, stored: stored.contains(url)),
      );
    }
  });

  @override
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) => _inTurn(() async {
    final media = await _media(url, headers, stored: stored);
    final end = (await _queueNow()).count;
    await _player.add(media);
    if (index < end) await _player.move(end, index);
  });

  @override
  Future<void> replace(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) {
    final opening = _opening;
    return _inTurn(() async {
      final media = await _media(url, headers, stored: stored);
      // Only while the queue is still the one it was meant for, and not the
      // song playing, which carries on as it is.
      final queue = await _queueNow();
      if (opening != _opening ||
          index >= queue.count ||
          index == queue.current) {
        return;
      }
      final end = queue.count;
      await _player.add(media);
      // In its place, before what was there, which is then taken out.
      await _player.move(end, index);
      await _player.remove(index + 1);
    });
  }

  // mpv puts the moved item before the one at the place given, so moving
  // down the list names the place after where it is to end up.
  @override
  Future<void> move(int from, int to) =>
      _inTurn(() => _player.move(from, from < to ? to + 1 : to));

  @override
  Future<void> remove(int index) => _inTurn(() => _player.remove(index));

  @override
  Future<void> jump(int index) async {
    _paused = false;
    _stopAwaitingOutput();
    if (!await _mayPlay()) throw const PlaybackBlocked();
    await _toOutput();
    await _inTurn(() async {
      final to = _player.state.playlist.medias.elementAtOrNull(index);
      if (to != null) _addresses.prefetch(to.uri);
      _jumps++;
      await _player.jump(index);
    });
  }

  @override
  Future<void> setQuality(StreamQuality quality) async {
    this.quality.quality = quality;
  }

  void _onBuffering(bool buffering) {
    _stalling?.cancel();
    _stalling = buffering
        ? Timer(stallAfter, () => unawaited(_stalled()))
        : null;
  }

  /// The song playing has waited [stallAfter] for more of it: if it is
  /// a file the server keeps, and arriving, and there is a step down to
  /// take, it is opened again a step down, where it had got to.
  Future<void> _stalled() async {
    final mpv = _mpv;
    if (_paused || mpv == null) return;
    final playlist = _player.state.playlist;
    final index = playlist.index;
    final address = playlist.medias.elementAtOrNull(index)?.uri;
    if (address == null ||
        // Not for want of the server, which is only out of reach: the same
        // song at fewer kbps would not arrive either.
        _addresses.outOfReach ||
        !_storedAddresses.contains(address) ||
        !_addresses.begun(address) ||
        !quality.stalled() ||
        !_addresses.requality(address)) {
      return;
    }
    LaunchLog.current?.write(
      'A song stalled: opened again at ${quality.ceiling} kbps at most',
      name: 'playback',
      level: 800,
    );
    final at = _player.state.position;
    final opening = _opening;
    final jumps = ++_jumps;
    // Unloaded and played again from its start, which asks for it afresh.
    // Setting the place in the playlist to where it is does nothing.
    await mpv.command(['playlist-play-index', 'current']);
    if (at <= Duration.zero) return;
    try {
      await _player.stream.duration
          .firstWhere((duration) => duration > Duration.zero)
          .timeout(networkTimeout);
    } on Object {
      // Not opened in time, or the player has gone.
      return;
    }
    if (opening != _opening || jumps != _jumps) return;
    await _player.seek(at);
  }

  @override
  Future<void> setRepeat(Repeat mode) => _player.setPlaylistMode(switch (mode) {
    Repeat.off => PlaylistMode.none,
    Repeat.all => PlaylistMode.loop,
    Repeat.one => PlaylistMode.single,
  });

  @override
  Future<void> play() async {
    _paused = false;
    _stopAwaitingOutput();
    if (!await _mayPlay()) throw const PlaybackBlocked();
    await _toOutput();
    await _player.play();
  }

  @override
  Future<void> pause() {
    _paused = true;
    _stopAwaitingOutput();
    return _player.pause();
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<Duration?> sounding() async {
    if (_disposed || _awaitingOutput) return null;
    // In a web browser, as near as it says, a millisecond or two out.
    if (_webOutput case final web?) return web.heard();
    final mpv = _mpv;
    if (mpv == null) return null;
    // libmpv's own reckoning as it is asked, from what it has sent to the
    // audio output less what that has yet to play; `time-pos` lags it by
    // up to a tenth of a second.
    final seconds = double.tryParse(await mpv.getProperty('audio-pts'));
    // Only while sound comes out: not paused, waiting or seeking.
    if (seconds == null || await mpv.getProperty('core-idle') != 'no') {
      return null;
    }
    return Duration(microseconds: (seconds * 1e6).round());
  }

  @override
  Future<void> setRate(double rate) async {
    if (_mpv case final mpv?) {
      await mpv.setProperty('speed', rate.toStringAsFixed(6));
    } else if (_webOutput case final web?) {
      web.setRate(rate);
    } else {
      await _player.setRate(rate);
    }
  }

  // A browser's player plays the track it skips to, paused or not, and
  // would say it plays while the page holds the sound back.
  @override
  Future<void> next() => _skip(_player.next);

  @override
  Future<void> previous() => _skip(_player.previous);

  /// Goes on to another track with [skip], playing if it was, or if only
  /// paused while it waited for an output to come back.
  Future<void> _skip(Future<void> Function() skip) async {
    final waited = _awaitingOutput;
    _stopAwaitingOutput();
    if (!await _mayPlay()) throw const PlaybackBlocked();
    await _toOutput();
    await _inTurn(skip);
    if (waited && !_paused) await _player.play();
  }

  /// The gain and volume set last, which share mpv's `volume` where it
  /// has no `volume-gain`.
  double _gain = 0;
  double _level = 1;

  /// Whether libmpv has `volume-gain`, finding out the first time.
  Future<bool> _volumeGain(Mpv mpv) async {
    if (_hasVolumeGain case final known?) return known;
    final has = (await mpv.getProperty('volume-gain')).isNotEmpty;
    if (!has) {
      // Room for the largest boost leveling asks for, 12 dB.
      await mpv.setProperty('volume-max', '400');
    }
    return _hasVolumeGain = has;
  }

  @override
  Future<void> setGain(double decibels) async {
    _gain = decibels;
    if (_webOutput case final web?) {
      web.set(amplitudeFor(level: _level, decibels: _gain));
      return;
    }
    final mpv = _mpv;
    if (mpv == null) return;
    if (await _volumeGain(mpv)) {
      await mpv.setProperty('volume-gain', decibels.toStringAsFixed(2));
    } else {
      await _setSharedVolume(mpv);
    }
  }

  @override
  Future<void> setVolume(double level) async {
    _level = level.clamp(0.0, 1.0);
    if (_webOutput case final web?) {
      web.set(amplitudeFor(level: _level, decibels: _gain));
      return;
    }
    final mpv = _mpv;
    if (mpv == null) return;
    if (await _volumeGain(mpv)) {
      // mpv's volume is on a cubic scale already, which is how loudness is
      // heard: halfway along sounds about half as loud.
      await mpv.setProperty('volume', (_level * 100).toStringAsFixed(3));
    } else {
      await _setSharedVolume(mpv);
    }
  }

  /// Both the gain and the volume, through `volume` alone.
  Future<void> _setSharedVolume(Mpv mpv) =>
      mpv.setProperty('volume', (volumeFor(_gain) * _level).toStringAsFixed(3));

  /// The gain libmpv is applying now, in dB, for tests.
  Future<double?> appliedGain() async {
    final mpv = _mpv;
    if (mpv == null) return null;
    if (_hasVolumeGain ?? true) {
      return double.tryParse(await mpv.getProperty('volume-gain'));
    }
    final volume = double.tryParse(await mpv.getProperty('volume'));
    return volume == null ? null : decibelsOf(volume);
  }

  /// The address of what libmpv is playing, for tests.
  String? get playingUrl {
    final playlist = _player.state.playlist;
    final index = playlist.index;
    return index >= 0 && index < playlist.medias.length
        ? _addresses.restore(playlist.medias[index].uri)
        : null;
  }

  /// The addresses of libmpv's queue, as the server's own where they are
  /// the proxy's, for tests.
  List<String> get queued => [
    for (final media in _player.state.playlist.medias)
      _addresses.restore(media.uri),
  ];

  /// Where libmpv's sound goes, once it has begun to play, for tests:
  /// `null` while silent.
  Future<String> audioOutput() async =>
      await _mpv?.getProperty('current-ao') ?? '';

  /// libmpv's version, for tests.
  Future<String> mpvVersion() async =>
      await _mpv?.getProperty('mpv-version') ?? '';

  /// Sends the sound to [device], as libmpv names it (`wasapi/{…}` on
  /// Windows), or `auto` for the system's default, for tests: one that is
  /// not there is an output that cannot be opened.
  Future<void> useAudioDevice(String device) async =>
      _mpv?.setProperty('audio-device', device);

  @override
  Future<void> stop() {
    _opening++;
    _stopAwaitingOutput();
    return _player.stop();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _stopAwaitingOutput();
    _stalling?.cancel();
    await _buffering.cancel();
    await _logged?.cancel();
    await _failures.cancel();
    await _errors.close();
    await _player.dispose();
    await _addresses.close();
  }
}
