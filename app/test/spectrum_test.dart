// What the visualizer draws from: a song's levels, of either kind, made
// into heights, and what those are at any moment of the song.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/levels.dart';
import 'package:modulo/playback/spectrum.dart';

import 'support/fakes.dart';

/// 80 dB under full scale, in the richer kind's steps: too quiet to show
/// beside anything loud.
const _quiet = 40;

/// A song of the richer kind: ten seconds, every band quiet, but for what
/// [loud] says of a frame and a band.
Spectrum _song({int Function(int frame, int band)? loud, int frames = 500}) =>
    Spectrum.of(
      Levels.fromBytes(
        richLevelsBytes(
          frames: frames,
          value: (frame, band) => loud?.call(frame, band) ?? _quiet,
        ),
      ),
    );

/// Every band's height [ms] into [song].
Float32List _at(
  Spectrum song,
  double ms, {
  double releaseMs = 170,
  double attackMs = 10,
  bool dropped = false,
}) {
  final out = Float32List(song.bands);
  song.bandsAt(
    ms,
    out,
    releaseMs: releaseMs,
    attackMs: attackMs,
    dropped: dropped,
  );
  return out;
}

void main() {
  group('heights, from levels in decibels', () {
    test('set each band against its own loud passages', () {
      // Band 0 is at 200 through the song, band 1 at 120: each is at the
      // top of its own height.
      final song = _song(
        loud: (frame, band) => switch (band) {
          0 => 200,
          1 => 160,
          _ => _quiet,
        },
      );

      expect(song.bands, 32);
      expect(song.frameMs, 20);
      expect(song.heights[0], 1);
      expect(song.heights[1], 1);
    });

    test('fill the height over 30 dB, bent so that peaks stand out', () {
      // Loud for most of the song, so that is the band's top; then 15 dB
      // under it, then 30 dB under.
      final song = _song(
        loud: (frame, band) => band != 0
            ? _quiet
            : frame < 400
            ? 200
            : frame < 450
            ? 160
            : 120,
      );

      expect(song.heights[0], 1);
      // Half way down the range: 0.5 to the power of 1.5.
      expect(song.heights[420 * 32], closeTo(0.354, 0.005));
      expect(song.heights[470 * 32], 0);
    });

    test('do not lift a band that is all but empty to look busy', () {
      // Band 0 gets to 200; band 1 never over 100, which is 37 dB under.
      final song = _song(
        loud: (frame, band) => switch (band) {
          0 => 200,
          1 => 100,
          _ => 0,
        },
      );

      // Its top is put no lower than 18 dB under the loudest band's, so it
      // stands 19 dB under that: 11 of 30 dB up.
      expect(song.heights[1], closeTo(0.214, 0.01));
    });

    test('leave silence at rest', () {
      final song = _song(loud: (frame, band) => 0);

      expect(song.heights, everyElement(0));
      expect(song.kicks, isEmpty);
    });
  });

  group('heights, from levels scaled to the song', () {
    test('spread the top 26 of their 40 dB over the height', () {
      final song = Spectrum.of(
        Levels.fromBytes(
          levelsBytes(
            frames: 4,
            bands: 3,
            value: (frame, band) => const [255, 172, 89][band],
          ),
        ),
      );

      expect((song.bands, song.frameMs), (3, 50));
      expect(song.heights[0], 1);
      // Half way down the 26 dB.
      expect(song.heights[1], closeTo(0.354, 0.01));
      expect(song.heights[2], 0);
    });
  });

  group('a moment of a song', () {
    // One loud frame in band 0, at 2 seconds; it shows from 2.01.
    final song = _song(
      loud: (frame, band) =>
          band == 0 && (frame == 100 || frame < 20) ? 200 : _quiet,
    );

    test('has a frame from its middle, risen in a hundredth of a second', () {
      expect(_at(song, 2005)[0], 0);
      expect(_at(song, 2015)[0], closeTo(0.5, 0.01));
      expect(_at(song, 2020)[0], 1);
      expect(_at(song, 2029)[0], 1);
      // Nothing of it in another band.
      expect(_at(song, 2020)[1], 0);
    });

    test('is held while the next frame comes up, then falls away fast at '
        'first and ever slower', () {
      // Its own 20 ms, and the 10 the next takes to rise.
      expect(_at(song, 2040)[0], 1);
      expect(_at(song, 2040 + 170)[0], closeTo(0.368, 0.005));
      expect(_at(song, 2040 + 340)[0], closeTo(0.135, 0.005));
      expect(_at(song, 2040 + 2000)[0], 0);
    });

    test('or falls as if dropped, and is down when the time is up', () {
      double at(double ms) => _at(song, ms, releaseMs: 400, dropped: true)[0];

      expect(at(2040), 1);
      // A quarter of the way down half way through, as a thing dropped is.
      expect(at(2040 + 200), closeTo(0.75, 0.005));
      expect(at(2040 + 300), closeTo(0.4375, 0.005));
      expect(at(2040 + 400), 0);
    });

    test('keeps what is steady in the song steady', () {
      final steady = _song(loud: (frame, band) => band == 0 ? 180 : _quiet);

      for (var ms = 1000.0; ms < 1100; ms += 1) {
        expect(_at(steady, ms)[0], 1, reason: '$ms ms');
        expect(_at(steady, ms, dropped: true)[0], 1, reason: '$ms ms');
      }
    });

    test('is the same whenever it is asked for', () {
      expect(_at(song, 2100), _at(song, 2100));
      // Wherever it was asked about just before.
      _at(song, 9000);
      expect(_at(song, 2100)[0], closeTo(0.703, 0.01));
    });

    test('is at rest before the song, and once it is over', () {
      expect(_at(song, -500), everyElement(0));
      expect(_at(song, 60 * 60 * 1000), everyElement(0));
    });

    test('ahead is between the frames either side, as they are', () {
      final out = Float32List(32);
      song.plainAt(2010, out);
      expect(out[0], 1);
      song.plainAt(2000, out);
      expect(out[0], closeTo(0.5, 0.001));
      // With nothing left of what was before it.
      song.plainAt(2100, out);
      expect(out[0], 0);
    });

    test('has a marker held at each peak, then sinking', () {
      final out = Float32List(32);
      double at(double ms) {
        song.markersAt(ms, out);
        return out[0];
      }

      expect(at(2020), 1);
      expect(at(2010 + 260), 1);
      // By 0.55 of the height a second.
      expect(at(2010 + 260 + 1000), closeTo(0.45, 0.005));
      expect(at(2010 + 260 + 2000), 0);
    });
  });

  group('the low end', () {
    // A kick every half second: the four lowest bands jump, and fall back
    // over the next frames.
    int kick(int frame, int band) {
      if (band >= 6) return _quiet + 40;
      final since = frame % 25;
      return 215 - since * 4;
    }

    test('has its hits found, each where it lands', () {
      final song = _song(loud: kick);

      // One at every half second but the very first frame.
      expect(song.kicks, hasLength(19));
      for (final (index, hit) in song.kicks.indexed) {
        expect(hit.ms, (index + 1) * 500 + 10);
        expect(hit.strength, greaterThan(0.5));
      }
    });

    test('thumps as a hit lands, and fades in a third of a second', () {
      final song = _song(loud: kick);
      final landed = song.thumpAt(1010);

      expect(landed, greaterThan(0.5));
      expect(song.thumpAt(1010 + 160), lessThan(landed));
      // Before the next, only the swell of the bass is left.
      expect(song.thumpAt(1490), lessThan(0.5));
      expect(song.thumpAt(1490), greaterThan(0));
    });

    test('does not thump where nothing hits', () {
      final song = _song(loud: (frame, band) => 200);

      expect(song.kicks, isEmpty);
      // The steady swell alone.
      expect(song.thumpAt(3000), closeTo(0.45, 0.001));
    });
  });

  group('across the bands', () {
    final values = Float32List.fromList([0, 1, 0.5, 0.5]);

    test('bars have each band its own through its middle', () {
      for (var band = 0; band < 4; band++) {
        expect(between(values, 4, (band + 0.5) / 4), values[band]);
      }
      // And never above or below the two they lie between.
      for (var along = 0.0; along <= 1; along += 0.01) {
        expect(between(values, 4, along), inInclusiveRange(0, 1));
      }
      expect(between(values, 4, 0.25), closeTo(0.5, 1e-6));
      // Past the first and the last, theirs.
      expect(between(values, 4, 0), 0);
      expect(between(values, 4, 1), 0.5);
    });

    test('a line goes through every band, without corners', () {
      for (var band = 0; band < 4; band++) {
        expect(
          curved(values, 4, (band + 0.5) / 4),
          closeTo(values[band], 1e-6),
        );
      }
      for (var along = 0.0; along <= 1; along += 0.01) {
        expect(curved(values, 4, along), inInclusiveRange(0, 1));
      }
    });
  });
}
