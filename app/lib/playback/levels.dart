import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// How loud each band of a song's audio is from moment to moment, as the
/// server works it out: what the visualizer draws from.
///
/// Each frame holds one value for each band, lowest band first (40 Hz up to
/// 16 kHz, spaced evenly in pitch). There are two kinds, as the server is
/// new or old:
///
/// - [rich]: 255 is a full-scale sine in the band, and each step down
///   [decibelsPerStep] quieter. Nothing is scaled to the song. A frame's
///   value is the loudest the band got within the frame.
/// - otherwise, as servers made before send them: 0 is the song's quiet
///   floor in that band, 255 as loud as the band gets in the song's loud
///   passages, 40 dB over it. Frame k is centered [frameMs] × (k + ½) into
///   the song.
@immutable
class Levels {
  Levels._({
    required this.rich,
    required this.bands,
    required this.frameMs,
    required this.frames,
    required this.values,
    required this.bytes,
  });

  /// Reads levels as the server sends them: little-endian, the four bytes
  /// `MLVL`, a format version, how many bands, how long a frame is in
  /// milliseconds (two bytes), how many frames (four bytes), then the
  /// values, frame after frame. In format 2, the [rich] kind, each value
  /// after the first frame is sent as its difference from the same band a
  /// frame before, wrapping. Throws a [FormatException] for anything else,
  /// or for values that do not fill exactly that many frames.
  factory Levels.fromBytes(Uint8List bytes) {
    if (bytes.length < headerLength) {
      throw const FormatException('Too short to be levels');
    }
    if (bytes[0] != 0x4D || // M
        bytes[1] != 0x4C || // L
        bytes[2] != 0x56 || // V
        bytes[3] != 0x4C) {
      throw const FormatException('Not levels');
    }
    final version = bytes[4];
    if (version != 1 && version != richFormat) {
      throw FormatException('Levels in an unknown format ($version)');
    }
    final header = ByteData.sublistView(bytes, 0, headerLength);
    final bands = bytes[5];
    final frameMs = header.getUint16(6, Endian.little);
    final frames = header.getUint32(8, Endian.little);
    if (bands == 0 || frameMs == 0) {
      throw const FormatException('Levels without bands or frames');
    }
    if (bytes.length != headerLength + frames * bands) {
      throw FormatException(
        'Levels said to have $frames frames of $bands bands, but '
        '${bytes.length - headerLength} values came',
      );
    }
    final rich = version == richFormat;
    final Uint8List values;
    if (rich) {
      values = Uint8List(frames * bands);
      for (var at = 0; at < values.length; at++) {
        final before = at < bands ? 0 : values[at - bands];
        values[at] = (bytes[headerLength + at] + before) & 0xFF;
      }
    } else {
      values = Uint8List.sublistView(bytes, headerLength);
    }
    return Levels._(
      rich: rich,
      bands: bands,
      frameMs: frameMs,
      frames: frames,
      values: values,
      bytes: bytes,
    );
  }

  static const headerLength = 12;

  /// The format asked for of the server: the [rich] kind.
  static const richFormat = 2;

  /// How much quieter each step down from 255 is, in the [rich] kind.
  static const decibelsPerStep = 0.375;

  /// Whether these are decibels below full scale, not scaled to the song:
  /// what servers send from format 2 on.
  final bool rich;

  final int bands;

  /// How long each frame is.
  final int frameMs;
  final int frames;

  /// Frame after frame, lowest band first.
  final Uint8List values;

  /// As they came, to keep on the device.
  final Uint8List bytes;

  /// How loud [band] is in [frame], from 0 to 255; 0 before the first frame
  /// and after the last.
  int at(int frame, int band) =>
      frame < 0 || frame >= frames ? 0 : values[frame * bands + band];

  /// For each band, the value under which it is as good as silent in this
  /// song: 40 dB under how loud the band gets in the song's loud passages
  /// (all but its loudest fiftieth), a quiet band counted as no more than
  /// 15 dB under the loudest one, and none as quieter than -40 dBFS. What
  /// the other kind has as its 0. Only for the [rich] kind.
  late final Uint8List floors = _floors();

  Uint8List _floors() {
    assert(rich, 'the other kind is scaled to its floor already');
    final loud = Uint8List(bands);
    final counts = Int32List(256);
    for (var band = 0; band < bands; band++) {
      counts.fillRange(0, 256, 0);
      for (var frame = 0; frame < frames; frame++) {
        counts[values[frame * bands + band]]++;
      }
      var above = 0;
      var value = 255;
      for (; value > 0; value--) {
        above += counts[value];
        if (above * 50 > frames) break;
      }
      loud[band] = value;
    }
    final loudest = loud.fold(0, math.max);
    // In steps: 15 dB, -40 dBFS and 40 dB.
    final lift = (15 / decibelsPerStep).round();
    final least = 255 - (40 / decibelsPerStep).round();
    final range = (40 / decibelsPerStep).round();
    return Uint8List.fromList([
      for (final value in loud)
        math.max(0, math.max(math.max(value, loudest - lift), least) - range),
    ]);
  }
}

/// Which levels go with what plays: the track's, of the rendition saved or
/// kept on this device when it plays from there, and otherwise (`rendition`
/// null) of whatever the server streams for it.
typedef LevelsKey = ({String track, String? rendition});

/// The levels for what plays now: `null` when nothing does, or when it is
/// a song the server has not added yet, which has no levels to ask for.
final currentLevelsKeyProvider = Provider<LevelsKey?>((ref) {
  final current = ref.watch(playbackProvider.select((state) => state.current));
  if (current == null || current.isUpcoming) return null;
  final track = current.track.id;
  // Another device plays what it plays: from the server, as far as can be
  // told here.
  final remote = ref.watch(
    playbackProvider.select((state) => state.remote != null),
  );
  final rendition = remote
      ? null
      : ref.watch(downloadsProvider.select((d) => d.renditionFor(track))) ??
            ref.watch(songCacheProvider.select((c) => c.renditionOf(track)));
  return (track: track, rendition: rendition);
});

/// How often the server is asked again while it works levels out.
const levelsRetry = Duration(seconds: 3);

/// How long to leave it after the server could not be reached.
const _levelsRetryUnreachable = Duration(seconds: 20);

/// The levels of [LevelsKey], or `null` while they are fetched, or if
/// there are none.
///
/// Those of audio saved on the device are kept beside it, and read from
/// there. The server is asked for the rest, and asked again every
/// [levelsRetry] while it works them out, as long as something watches.
/// Meanwhile, for a song still downloading to the server from its source,
/// they are those of what has arrived of it. Those of songs that stream are
/// only kept in memory.
final levelsProvider = FutureProvider.autoDispose.family<Levels?, LevelsKey>((
  ref,
  key,
) async {
  void askAgainIn(Duration delay) {
    // Whatever was watching may have gone while the server answered.
    if (!ref.mounted) return;
    final timer = Timer(delay, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }

  final library = ref.watch(levelsLibraryProvider);
  try {
    return await library.load(
      key,
      soFar: true,
      keep: () => switch (key.rendition) {
        final rendition? =>
          ref.mounted &&
              ref.read(downloadsProvider).renditionFor(key.track) == rendition,
        null => false,
      },
      // What is kept is drawn from until then.
      onBetter: () {
        if (ref.mounted) ref.invalidateSelf();
      },
    );
  } on LevelsPendingException catch (pending) {
    askAgainIn(levelsRetry);
    if (pending.soFar case final soFar?) {
      try {
        return Levels.fromBytes(soFar);
      } on FormatException {
        // Not to be drawn from: the rest is asked for all the same.
      }
    }
  } on ServerUnreachableException {
    askAgainIn(_levelsRetryUnreachable);
  } on ServerException catch (error) {
    log(
      'Could not get the levels of a track',
      name: 'modulo.levels',
      error: error,
    );
  } on FormatException catch (error) {
    log(
      'The server sent levels that cannot be read',
      name: 'modulo.levels',
      error: error,
    );
  }
  return null;
});

/// Fetches levels, and keeps those of audio saved on the device with it, so
/// the bars move offline too.
class LevelsLibrary {
  LevelsLibrary(this._ref) {
    _ref.onDispose(() {
      for (final timer in _again) {
        timer.cancel();
      }
    });
  }

  final Ref _ref;

  /// What waits to ask the server again for better levels.
  final _again = <Timer>{};

  OfflineStore get _store => _ref.read(offlineStoreProvider);
  ServerApi get _api => _ref.read(serverApiProvider);

  /// Where the levels of [rendition] are kept on the device.
  static String documentFor(String rendition) => 'levels-$rendition';

  /// Where they are kept for a song the song cache keeps: apart from those
  /// of downloads, so that they go with the song, and on signing out.
  static String cachedDocumentFor(String rendition) =>
      'song-cache-levels-$rendition';

  /// The levels kept on the device for [rendition], if any: with a
  /// download, or with a song kept to play next.
  Future<Levels?> saved(String rendition) async =>
      (await _saved(rendition))?.levels;

  Future<({Levels levels, String document})?> _saved(String rendition) async {
    for (final name in [documentFor(rendition), cachedDocumentFor(rendition)]) {
      final levels = _read(await _store.readDocument(name));
      if (levels != null) return (levels: levels, document: name);
    }
    return null;
  }

  /// The levels a document holds: as they came, or packed (see [_document]).
  static Levels? _read(Map<String, dynamic>? document) {
    if (document?['data'] case final String data) {
      try {
        final kept = base64Decode(data);
        return Levels.fromBytes(
          document?['packed'] == 'gzip'
              ? const GZipDecoder().decodeBytes(kept)
              : kept,
        );
      } on FormatException {
        // Not levels, or not packed as said: as if there were none.
        return null;
      }
    }
    return null;
  }

  /// The document levels are kept in. The richer kind is packed, which
  /// leaves two thirds of it: it is five times the size of the other.
  static Map<String, dynamic> _document(Uint8List bytes) {
    if (bytes.length > Levels.headerLength && bytes[4] == Levels.richFormat) {
      return {
        'packed': 'gzip',
        'data': base64Encode(const GZipEncoder().encodeBytes(bytes)),
      };
    }
    return {'data': base64Encode(bytes)};
  }

  /// Renditions whose kept levels the server has been asked to better this
  /// run, or is being asked.
  final _asked = <String>{};

  /// How many times the server is asked again for better levels while it
  /// works them out, [levelsRetry] apart.
  static const _betterTries = 5;

  /// The levels of [key]: kept on the device if they are, and otherwise
  /// from the server. Those of a rendition are kept for next time if
  /// [keep] says that rendition is still the one saved here.
  ///
  /// Levels kept from a server made before the richer kind are returned as
  /// they are, at once, and the server asked, once a run, whether it has
  /// richer ones now. If it has, they take the place of what is kept and
  /// [onBetter] is called, for whoever asked to ask again.
  ///
  /// `null` if there are none. Throws [LevelsPendingException] while the
  /// server works them out, holding those of what has arrived of the song
  /// meanwhile if [soFar] asks for them, and [FormatException] if what it
  /// sent cannot be read.
  Future<Levels?> load(
    LevelsKey key, {
    bool Function()? keep,
    void Function()? onBetter,
    bool soFar = false,
  }) async {
    final rendition = key.rendition;
    final kept = rendition == null ? null : await _saved(rendition);
    if (kept != null) {
      if (!kept.levels.rich && _asked.add(rendition!)) {
        unawaited(_better(key, kept.document, onBetter, _betterTries));
      }
      return kept.levels;
    }
    final bytes = await _api.levels(
      key.track,
      rendition: rendition,
      soFar: soFar,
    );
    if (bytes == null) return null;
    final levels = Levels.fromBytes(bytes);
    if (rendition != null && (keep?.call() ?? false)) {
      await _store.writeDocument(documentFor(rendition), _document(bytes));
    }
    return levels;
  }

  /// Puts richer levels from the server in [document], in place of what is
  /// kept there for [key], if the server has them.
  Future<void> _better(
    LevelsKey key,
    String document,
    void Function()? onBetter,
    int tries,
  ) async {
    final rendition = key.rendition!;
    try {
      final bytes = await _api.levels(key.track, rendition: rendition);
      if (bytes == null || !Levels.fromBytes(bytes).rich) return;
      // Unless what was kept has gone meanwhile, with its song.
      if (await _store.readDocument(document) == null) return;
      await _store.writeDocument(document, _document(bytes));
      onBetter?.call();
    } on LevelsPendingException {
      // It is measuring the song again: there in a moment.
      if (tries > 1 && _ref.mounted) {
        late final Timer timer;
        timer = Timer(levelsRetry, () {
          _again.remove(timer);
          unawaited(_better(key, document, onBetter, tries - 1));
        });
        _again.add(timer);
      } else {
        _asked.remove(rendition);
      }
    } on ServerException {
      // Offline, most likely: asked again the next time it plays.
      _asked.remove(rendition);
    } on FormatException {
      // What it has cannot be read here: what is kept will do.
    }
  }

  /// Keeps the levels of [track]'s [rendition] on the device, unless they
  /// are already. If the server is still working them out, or cannot be
  /// asked now, they are fetched the next time the track plays, or the
  /// downloads look again.
  ///
  /// Says whether that is done with: they are on the device, or the server
  /// says there are none to be had for that audio.
  Future<bool> keep(String track, String rendition) =>
      _keepAs(documentFor(rendition), track, rendition);

  /// Keeps them as [keep] does, with a song the song cache keeps.
  Future<bool> keepCached(String track, String rendition) =>
      _keepAs(cachedDocumentFor(rendition), track, rendition);

  /// Whether the levels of [rendition] are kept with its download.
  Future<bool> has(String rendition) async =>
      await _store.readDocument(documentFor(rendition)) != null;

  Future<bool> _keepAs(String name, String track, String rendition) async {
    if (await _store.readDocument(name) != null) return true;
    try {
      final bytes = await _api.levels(track, rendition: rendition);
      if (bytes == null) return true;
      Levels.fromBytes(bytes);
      await _store.writeDocument(name, _document(bytes));
      return true;
    } on LevelsPendingException {
      // Fetched when it plays.
    } on ServerException catch (error) {
      log(
        'Could not keep the levels of a track',
        name: 'modulo.levels',
        error: error,
      );
    } on FormatException catch (error) {
      log(
        'The server sent levels that cannot be read',
        name: 'modulo.levels',
        error: error,
      );
    }
    return false;
  }

  /// Forgets the levels kept for [rendition].
  Future<void> forget(String rendition) =>
      _store.removeDocument(documentFor(rendition));

  /// Forgets those kept with a song the song cache let go of.
  Future<void> forgetCached(String rendition) =>
      _store.removeDocument(cachedDocumentFor(rendition));
}

final levelsLibraryProvider = Provider<LevelsLibrary>(LevelsLibrary.new);

/// Whether bars rise and fall with the music behind the mini player. On
/// unless turned off, remembered between runs.
class VisualizerSetting extends Notifier<bool> {
  static const _key = 'visualizer';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? true;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final visualizerProvider = NotifierProvider<VisualizerSetting, bool>(
  VisualizerSetting.new,
);
