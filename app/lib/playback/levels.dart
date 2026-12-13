import 'dart:async';
import 'dart:convert';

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
/// server works it out: what the bars behind the mini player rise and fall
/// with.
///
/// Each frame holds one value for each band, lowest band first (40 Hz up to
/// 16 kHz, spaced evenly in pitch). 0 is the song's quiet floor in that
/// band, 255 as loud as the band gets in the song's loud passages. Frame k
/// is centered [frameMs] × (k + ½) into the song.
@immutable
class Levels {
  const Levels._({
    required this.bands,
    required this.frameMs,
    required this.frames,
    required this.values,
    required this.bytes,
  });

  /// Reads levels as the server sends them: little-endian, the four bytes
  /// `MLVL`, a format version (1), how many bands, how long a frame is in
  /// milliseconds (two bytes), how many frames (four bytes), then the
  /// values, frame after frame. Throws a [FormatException] for anything
  /// else, or for values that do not fill exactly that many frames.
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
    if (version != formatVersion) {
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
    return Levels._(
      bands: bands,
      frameMs: frameMs,
      frames: frames,
      values: Uint8List.sublistView(bytes, headerLength),
      bytes: bytes,
    );
  }

  static const headerLength = 12;
  static const formatVersion = 1;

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
}

/// How high each band stands at one moment of a song, from 0 to 1, lowest
/// band first.
///
/// Worked out from the song's [Levels] and the moment alone, so whatever
/// draws the same song at the same moment draws the same thing.
@immutable
class LevelsFrame {
  const LevelsFrame._(this.values);

  /// Every band at rest: what is drawn before a song starts and after it
  /// ends.
  LevelsFrame.rest(int bands) : values = Float64List(bands);

  /// The bands [position] into the song: between the two frames nearest
  /// it, or, where the frames before it were louder, what is left of those
  /// as they fall away, so the bars rise at once and fall smoothly.
  factory LevelsFrame.at(Levels levels, Duration position) {
    final bands = levels.bands;
    final values = Float64List(bands);
    // In frames, from the middle of the first.
    final at = position.inMicroseconds / (levels.frameMs * 1000) - 0.5;
    final before = at.floor();
    final along = at - before;
    var weight = 1.0;
    for (var back = 0; back <= fallFrames; back++, weight *= fall) {
      final frame = before - back;
      // This far back, and further, is before the song.
      if (frame + 1 < 0) break;
      if (frame >= levels.frames) continue;
      for (var band = 0; band < bands; band++) {
        final value =
            weight *
            ((1 - along) * levels.at(frame, band) +
                along * levels.at(frame + 1, band)) /
            255;
        if (value > values[band]) values[band] = value;
      }
    }
    return LevelsFrame._(values);
  }

  /// How many frames back a louder moment still shows.
  static const fallFrames = 4;

  /// How much of a louder moment is left a frame later.
  static const fall = 0.7;

  /// Each band's height, from 0 to 1, lowest band first.
  final Float64List values;

  int get bands => values.length;

  bool get isRest => values.every((value) => value == 0);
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
/// Those of songs that stream are only kept in memory.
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
      keep: () => switch (key.rendition) {
        final rendition? =>
          ref.mounted &&
              ref.read(downloadsProvider).renditionFor(key.track) == rendition,
        null => false,
      },
    );
  } on LevelsPendingException {
    askAgainIn(levelsRetry);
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
  LevelsLibrary(this._ref);

  final Ref _ref;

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
  Future<Levels?> saved(String rendition) async {
    for (final name in [documentFor(rendition), cachedDocumentFor(rendition)]) {
      final document = await _store.readDocument(name);
      if (document?['data'] case final String data) {
        try {
          return Levels.fromBytes(base64Decode(data));
        } on FormatException {
          continue;
        }
      }
    }
    return null;
  }

  /// The levels of [key]: kept on the device if they are, and otherwise
  /// from the server. Those of a rendition are kept for next time if
  /// [keep] says that rendition is still the one saved here.
  ///
  /// `null` if there are none. Throws [LevelsPendingException] while the
  /// server works them out, and [FormatException] if what it sent cannot
  /// be read.
  Future<Levels?> load(LevelsKey key, {bool Function()? keep}) async {
    final rendition = key.rendition;
    if (rendition != null) {
      if (await saved(rendition) case final kept?) return kept;
    }
    final bytes = await _api.levels(key.track, rendition: rendition);
    if (bytes == null) return null;
    final levels = Levels.fromBytes(bytes);
    if (rendition != null && (keep?.call() ?? false)) {
      await _write(rendition, bytes);
    }
    return levels;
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
      await _store.writeDocument(name, {'data': base64Encode(bytes)});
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

  Future<void> _write(String rendition, Uint8List bytes) => _store
      .writeDocument(documentFor(rendition), {'data': base64Encode(bytes)});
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
