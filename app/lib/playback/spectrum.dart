import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/playback/levels.dart';

/// Something that starts suddenly in the low end, a kick drum or a bass
/// note: when, and how hard from 0 to 1.
typedef Hit = ({double ms, double strength});

/// A song's [Levels] made ready to draw from: every band's height from 0 to
/// 1 frame by frame, how full the low end is, and where its hits fall.
///
/// Whatever is asked of it is worked out from the song and the moment
/// alone, so whatever draws the same song at the same moment draws the
/// same thing, wherever playback has just been.
class Spectrum {
  Spectrum._({
    required this.bands,
    required this.frameMs,
    required this.frames,
    required this.heights,
    required this.shownAfterMs,
  }) {
    _lowEnd();
  }

  /// From [levels], of either kind.
  factory Spectrum.of(Levels levels) =>
      levels.rich ? Spectrum._rich(levels) : Spectrum._scaled(levels);

  /// From levels in decibels: each band against how loud it gets in the
  /// song's loud passages (all but its loudest hundredth), over [_richRange].
  /// A band that is nearly empty is not lifted to look as busy as the main
  /// ones, and near-silence is not lifted to fill the height.
  factory Spectrum._rich(Levels levels) {
    final bands = levels.bands;
    final frames = levels.frames;
    final values = levels.values;
    final loud = Float64List(bands);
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
        if (above * 100 >= frames) break;
      }
      loud[band] = (value - 255) * Levels.decibelsPerStep;
    }
    final loudest = frames == 0 ? 0.0 : loud.reduce(math.max);
    final heights = Float32List(frames * bands);
    // A value's height in each band, worked out once for all 256.
    final heightOf = Float32List(256);
    for (var band = 0; band < bands; band++) {
      final top = math.max(
        math.max(loud[band], loudest - _mostLift),
        _quietestTop,
      );
      for (var value = 0; value < 256; value++) {
        final decibels = (value - 255) * Levels.decibelsPerStep;
        heightOf[value] = _bent((decibels - (top - _richRange)) / _richRange);
      }
      for (var frame = 0; frame < frames; frame++) {
        final at = frame * bands + band;
        heights[at] = heightOf[values[at]];
      }
    }
    return Spectrum._(
      bands: bands,
      frameMs: levels.frameMs.toDouble(),
      frames: frames,
      heights: heights,
      // A frame holds the loudest of its own 20 ms: shown from its middle,
      // a hit is drawn within 10 ms of when it sounds.
      shownAfterMs: levels.frameMs * 0.5,
    );
  }

  /// From levels scaled to the song, as servers made before the richer kind
  /// send them: each band over the 40 dB under its loud passages. The top
  /// [_scaledRange] of those are spread over the whole height, so that a
  /// beat moves a bar through much of it rather than a sliver at its top.
  factory Spectrum._scaled(Levels levels) {
    final count = levels.frames * levels.bands;
    final heights = Float32List(count);
    const floor = 1 - _scaledRange / 40;
    final heightOf = Float32List(256);
    for (var value = 0; value < 256; value++) {
      heightOf[value] = _bent((value / 255 - floor) / (1 - floor));
    }
    for (var at = 0; at < count; at++) {
      heights[at] = heightOf[levels.values[at]];
    }
    return Spectrum._(
      bands: levels.bands,
      frameMs: levels.frameMs.toDouble(),
      frames: levels.frames,
      heights: heights,
      // Its frames each look 46 ms either side of their middle, so a hit
      // is partly in the frame before it too. Shown from near the frame's
      // start, a bar is half way up as the hit sounds (measured: it starts
      // 15 ms before, and is up 26 ms after); any later and it trails the
      // sound, which looks worse than leading it.
      shownAfterMs: levels.frameMs * 0.1,
    );
  }

  /// How many decibels fill the height, in each kind of levels. Measured
  /// on a dozen songs: over 30 dB of the richer kind a bar sits a little
  /// under half way up, and reaches four fifths in the loudest tenth.
  static const _richRange = 30.0;
  static const _scaledRange = 26.0;

  /// How far over its own loud passages a quiet band's top may be put: no
  /// lower than this under the loudest band's.
  static const _mostLift = 18.0;

  /// No band's top is quieter than this, in dBFS.
  static const _quietestTop = -50.0;

  /// From 0 to 1, bent so that the middle of the range sits lower and
  /// peaks stand out.
  static double _bent(double value) => value <= 0
      ? 0
      : value >= 1
      ? 1
      : math.pow(value, 1.5).toDouble();

  static const lowestHz = 40.0;
  static const highestHz = 16000.0;

  final int bands;
  final double frameMs;
  final int frames;

  /// Frame after frame, lowest band first, from 0 to 1.
  final Float32List heights;

  /// How far into a frame's time it starts to show.
  final double shownAfterMs;

  /// How full the bands under 180 Hz are in each frame, from 0 to 1.
  late final Float32List low;

  /// The hits in those bands, in order.
  late final List<Hit> kicks;

  void _lowEnd() {
    final lowBands =
        (bands * math.log(180 / lowestHz) / math.log(highestHz / lowestHz))
            .round()
            .clamp(1, bands);
    low = Float32List(frames);
    final rise = Float32List(frames);
    for (var frame = 0; frame < frames; frame++) {
      var full = 0.0, risen = 0.0;
      for (var band = 0; band < lowBands; band++) {
        final at = frame * bands + band;
        full += heights[at];
        if (frame > 0) risen += math.max(0, heights[at] - heights[at - bands]);
      }
      low[frame] = full / lowBands;
      rise[frame] = risen / lowBands;
    }
    kicks = _hits(rise);
  }

  /// Where [rise], how much rose from each frame to the next, stands out
  /// from what is around it. A rise over two frames counts as one, no two
  /// hits are within 90 ms, and a rise of [_hardest] or more is as hard as
  /// a hit gets.
  List<Hit> _hits(Float32List rise) {
    final hits = <Hit>[];
    // About a second either side.
    final around = math.max(1, (1000 / frameMs).round());
    final apart = math.max(1, (90 / frameMs).ceil());
    final running = Float32List(frames + 1);
    for (var frame = 0; frame < frames; frame++) {
      running[frame + 1] = running[frame] + rise[frame];
    }
    double over(int frame) => rise[frame] + 0.6 * rise[frame + 1];
    for (var frame = 1; frame < frames - 1; frame++) {
      final risen = over(frame);
      if (risen < 0.05) continue;
      final from = math.max(0, frame - around);
      final to = math.min(frames, frame + around);
      final usual = (running[to] - running[from]) / (to - from);
      if (risen < usual * 2.2 + 0.03) continue;
      var most = true;
      final last = math.min(frames - 2, frame + apart);
      for (var other = math.max(1, frame - apart); other <= last; other++) {
        if (other == frame) continue;
        final there = over(other);
        if (there > risen || (there == risen && other < frame)) {
          most = false;
          break;
        }
      }
      if (!most) continue;
      hits.add((
        ms: frame * frameMs + shownAfterMs,
        strength: math.min(1, risen / _hardest),
      ));
    }
    return hits;
  }

  static const _hardest = 0.28;

  /// Every band's height [ms] into the song, into [out]: a frame's from
  /// the moment it shows, taking [attackMs] to get there, and what is left
  /// of the frames before as they fall away over [releaseMs]. A frame is
  /// held for its own length and while the next comes up, so that what is
  /// steady in the song is steady here.
  ///
  /// With [dropped], what falls speeds up as it goes, as a thing dropped
  /// does, and is down [releaseMs] after it let go; without, it falls fast
  /// at first and ever slower.
  void bandsAt(
    double ms,
    Float32List out, {
    double releaseMs = 170,
    double attackMs = 10,
    bool dropped = false,
  }) {
    out.fillRange(0, bands, 0);
    final at = (ms - shownAfterMs) / frameMs;
    final newest = at.floor();
    final back = ((dropped ? releaseMs : releaseMs * 4) / frameMs).ceil() + 1;
    for (var frame = newest; frame > newest - back; frame--) {
      if (frame < 0) break;
      if (frame >= frames) continue;
      final age = (at - frame) * frameMs;
      var weight = 1.0;
      var fallen = 0.0;
      if (frame == newest) {
        if (attackMs > 0) weight = math.min(1, age / attackMs);
      } else {
        final falling = math.max(0, age - frameMs - attackMs);
        if (dropped) {
          final along = falling / releaseMs;
          fallen = along * along;
          if (fallen >= 1) continue;
        } else {
          weight = math.exp(-falling / releaseMs);
        }
      }
      final from = frame * bands;
      for (var band = 0; band < bands; band++) {
        final value = heights[from + band] * weight - fallen;
        if (value > out[band]) out[band] = value;
      }
    }
  }

  /// Every band's height [ms] into the song as it is, between the frames
  /// either side, with nothing left of what came before: for looking
  /// ahead.
  void plainAt(double ms, Float32List out) {
    final at = (ms - shownAfterMs) / frameMs;
    final before = at.floor();
    final along = at - before;
    for (var band = 0; band < bands; band++) {
      out[band] =
          (1 - along) * _at(before, band) + along * _at(before + 1, band);
    }
  }

  /// Where each band's marker floats [ms] into the song: at the highest it
  /// has been lately, held there for [holdMs], then sinking by [perSecond]
  /// of the height a second.
  void markersAt(
    double ms,
    Float32List out, {
    double holdMs = 260,
    double perSecond = 0.55,
  }) {
    out.fillRange(0, bands, 0);
    final at = (ms - shownAfterMs) / frameMs;
    final newest = at.floor();
    final back = ((holdMs + 1000 / perSecond) / frameMs).ceil();
    for (var frame = newest; frame > newest - back; frame--) {
      if (frame < 0) break;
      if (frame >= frames) continue;
      final age = (at - frame) * frameMs;
      final sunk = math.max(0, age - holdMs) / 1000 * perSecond;
      if (sunk >= 1) break;
      final from = frame * bands;
      for (var band = 0; band < bands; band++) {
        final value = heights[from + band] - sunk;
        if (value > out[band]) out[band] = value;
      }
    }
  }

  /// How hard the low end is hitting [ms] into the song, from 0 to 1: a
  /// full kick as it lands, fading over a third of a second, over the
  /// steadier swell of the bass.
  double thumpAt(double ms) => math.max(_kickAt(ms), 0.45 * _lowAt(ms));

  /// How much of the hardest kick lately is left: 1 as a full one lands.
  double _kickAt(double ms) {
    const overMs = 320.0;
    var low = 0, high = kicks.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (kicks[middle].ms <= ms) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    var left = 0.0;
    for (var i = low - 1; i >= 0; i--) {
      final age = ms - kicks[i].ms;
      if (age > overMs) break;
      final fading = 1 - age / overMs;
      left = math.max(left, kicks[i].strength * fading * fading);
    }
    return left;
  }

  /// [low] at [ms], rising at once and falling away slowly.
  double _lowAt(double ms) {
    const releaseMs = 260.0;
    final at = (ms - shownAfterMs) / frameMs;
    final newest = at.floor();
    final back = (releaseMs * 4 / frameMs).ceil() + 1;
    var level = 0.0;
    for (var frame = newest; frame > newest - back; frame--) {
      if (frame < 0) break;
      if (frame >= frames) continue;
      final age = (at - frame) * frameMs;
      final weight = frame == newest
          ? math.min(1.0, age / 10)
          : math.exp(-(age - frameMs) / releaseMs);
      level = math.max(level, low[frame] * weight);
    }
    return level;
  }

  double _at(int frame, int band) =>
      frame < 0 || frame >= frames ? 0 : heights[frame * bands + band];
}

/// The height at [along] of the way through [values]' first [count] bands
/// (0 at the first band's start, 1 at the last one's end): each band's own
/// through its middle, easing into the next, never above or below the two
/// it lies between, so that each band still reads as its own.
double between(Float32List values, int count, double along) {
  final at = along * count - 0.5;
  final before = at.floor();
  final t = at - before;
  double value(int band) =>
      values[band < 0
          ? 0
          : band >= count
          ? count - 1
          : band];
  final from = value(before);
  return from + (value(before + 1) - from) * t * t * (3 - 2 * t);
}

/// A smooth curve through [values]' first [count] bands at [along], which
/// may swing a little past them: for a line, where [between] is for bars.
double curved(Float32List values, int count, double along) {
  final at = along * count - 0.5;
  final before = at.floor();
  final t = at - before;
  double value(int band) =>
      values[band < 0
          ? 0
          : band >= count
          ? count - 1
          : band];
  final p0 = value(before - 1);
  final p1 = value(before);
  final p2 = value(before + 1);
  final p3 = value(before + 2);
  // Catmull-Rom: through each band's value, without corners.
  final height =
      0.5 *
      (2 * p1 +
          (p2 - p0) * t +
          (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t +
          (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);
  return height < 0
      ? 0
      : height > 1
      ? 1
      : height;
}

/// What the visualizer draws [LevelsKey]'s song from, or `null` while its
/// levels are fetched, or if there are none.
final spectrumProvider = Provider.autoDispose.family<Spectrum?, LevelsKey>((
  ref,
  key,
) {
  final levels = ref.watch(levelsProvider(key)).value;
  return levels == null ? null : Spectrum.of(levels);
});
