import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:modulo/playback/spectrum.dart';
import 'package:modulo/shell/visualizer.dart';

/// All a look needs to draw: the song, the moment, where, and in what
/// colors.
@immutable
class LookScene {
  const LookScene({
    required this.moment,
    required this.spectrum,
    required this.place,
    required this.colors,
    this.cover,
    this.flash = true,
  });

  final Moment moment;
  final Spectrum spectrum;
  final VisualizerPlace place;
  final LookColors colors;

  /// Where the cover is, in the phone's full player.
  final Rect? cover;

  /// Whether light flashes along the foot on the music's hits.
  final bool flash;

  bool same(LookScene other) =>
      identical(other.moment, moment) &&
      identical(other.spectrum, spectrum) &&
      other.place == place &&
      other.colors == colors &&
      other.cover == cover &&
      other.flash == flash;
}

/// Which way the bands lie across a width.
enum Spread {
  /// Bass on the left, treble on the right.
  rising,

  /// Bass at both edges, treble in the middle.
  bassOut,

  /// Bass in the middle, treble at both edges.
  bassIn;

  /// How far up the bands the place [x] of the way across is, from 0 to 1.
  double at(double x) => switch (this) {
    Spread.rising => x,
    Spread.bassOut => 1 - (2 * x - 1).abs(),
    Spread.bassIn => (2 * x - 1).abs(),
  };
}

/// A way of drawing a song's [Spectrum] at a moment, in each of the places
/// a visualizer has.
abstract class Look extends CustomPainter {
  Look(this.scene) : super(repaint: scene.moment);

  /// The painter that draws [scene] as [look].
  factory Look.of(VisualizerLook look, LookScene scene) => switch (look) {
    VisualizerLook.bars => BarsLook(scene),
    VisualizerLook.ridges => RidgesLook(scene),
  };

  final LookScene scene;

  Spectrum get song => scene.spectrum;
  LookColors get colors => scene.colors;
  VisualizerPlace get place => scene.place;

  /// The bands' heights at the moment drawn, and room for a second set.
  late final Float32List bands = Float32List(song.bands);
  late final Float32List more = Float32List(song.bands);
  final Paint fill = Paint()..isAntiAlias = true;
  final Paint line = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    draw(canvas, size, scene.moment.ms, scene.moment.up);
  }

  /// Draws the song [ms] in, [up] of the way from rest to full height.
  void draw(Canvas canvas, Size size, double ms, double up);

  @override
  bool shouldRepaint(covariant Look oldDelegate) =>
      oldDelegate.runtimeType != runtimeType || !oldDelegate.scene.same(scene);

  // There is nothing to say about it.
  @override
  bool shouldRebuildSemantics(covariant Look oldDelegate) => false;

  /// A color for what lies behind text, which must stay dark: [depth] from
  /// 0 (barely there) to 1 (as strong as it gets). On the card, a deeper
  /// shade of the card; on the bar's near-black, a dark shade of the
  /// cover's color, no lighter than the card is.
  Color ink(double depth) => inkOf(colors, place, depth);

  /// [ink], of [colors] in [place].
  static Color inkOf(LookColors colors, VisualizerPlace place, double depth) =>
      switch (place) {
        VisualizerPlace.card => colors.ink(
          6 + 12 * depth,
          vivid: 4 + 10 * depth,
        ),
        _ => colors.tone(8 + 15 * depth, chroma: math.min(colors.chroma, 36)),
      };

  /// How high the light along the foot reaches behind text: it stays under
  /// the last line of it.
  static double underglowHeight(VisualizerPlace place) =>
      place == VisualizerPlace.card ? 12 : 18;

  /// Light along the foot that swells with the low end, flashing on its
  /// hits; none where the flash is turned off.
  void underglow(Canvas canvas, Size size, double strength, double height) {
    if (!scene.flash || strength <= 0.01) return;
    final rect = Rect.fromLTWH(0, size.height - height, size.width, height);
    fill
      ..color = const Color(0xFFFFFFFF)
      ..shader = ui.Gradient.linear(rect.bottomCenter, rect.topCenter, [
        colors.accent.withValues(alpha: 0.55 * strength.clamp(0, 1)),
        colors.accent.withValues(alpha: 0),
      ]);
    canvas.drawRect(rect, fill);
    fill.shader = null;
  }
}

/// Each band its own bar, rising at once and falling as if dropped, with a
/// marker left floating at its peak.
///
/// Behind text they are a deep shade, with light along the foot on the
/// kick. Under the phone's cover they are a row of pills that open about
/// their middle. Along the foot of the full player in a wide window they
/// all have the same height to rise through, the bass in the middle as in
/// the bar, and a bar is brighter the higher it reaches.
class BarsLook extends Look {
  BarsLook(super.scene);

  /// The room under the phone's cover the pills want, the gap to the cover
  /// included.
  static const roomUnderCover = 84.0;

  @override
  void draw(Canvas canvas, Size size, double ms, double up) {
    switch (place) {
      case VisualizerPlace.card:
      case VisualizerPlace.bar:
        _behindText(canvas, size, ms, up);
      case VisualizerPlace.phone:
        _pills(canvas, size, ms, up);
      case VisualizerPlace.wide:
        _wide(canvas, size, ms, up);
    }
  }

  void _behindText(Canvas canvas, Size size, double ms, double up) {
    if (up <= 0) return;
    final card = place == VisualizerPlace.card;
    final bar = card ? 5.0 : 6.0;
    const gap = 3.0;
    final step = bar + gap;
    final count = ((size.width + gap) / step).floor();
    final left = (size.width - (count * step - gap)) / 2;
    final spread = card ? Spread.rising : Spread.bassIn;
    final tallest = size.height * (card ? 0.76 : 0.8) * up;
    song.bandsAt(ms, bands, releaseMs: 420, dropped: true);
    fill
      ..color = const Color(0xFFFFFFFF)
      ..shader = ui.Gradient.linear(
        Offset(0, size.height - tallest),
        Offset(0, size.height),
        [ink(1), ink(0.55)],
      );
    const radius = Radius.circular(2.5);
    // All in one path: drawn one by one, a hundred bars with a gradient
    // took several milliseconds a frame.
    final all = Path();
    for (var i = 0; i < count; i++) {
      final x = left + i * step;
      final height =
          tallest *
          between(bands, song.bands, spread.at((x + bar / 2) / size.width));
      if (height < 1) continue;
      all.addRRect(
        RRect.fromLTRBAndCorners(
          x,
          size.height - height,
          x + bar,
          size.height,
          topLeft: radius,
          topRight: radius,
        ),
      );
    }
    canvas.drawPath(all, fill);
    fill.shader = null;
    underglow(canvas, size, up * song.thumpAt(ms), Look.underglowHeight(place));
  }

  void _pills(Canvas canvas, Size size, double ms, double up) {
    final cover = scene.cover;
    if (cover == null) return;
    final top = cover.bottom + 16;
    final room = math.min(72.0, size.height - top - 2);
    if (room < 24) return;
    final rect = Rect.fromLTWH(cover.left, top, cover.width, room);
    const bar = 5.0;
    const gap = 3.5;
    const step = bar + gap;
    final count = ((rect.width + gap) / step).floor();
    final left = rect.left + (rect.width - (count * step - gap)) / 2;
    song.bandsAt(ms, bands, releaseMs: 380, dropped: true);
    // At rest, a row of dots, fainter.
    final strength = 0.45 + 0.55 * up;
    fill
      ..color = const Color(0xFFFFFFFF)
      ..shader = ui.Gradient.linear(
        rect.centerLeft,
        rect.centerRight,
        [
          colors.tone(78).withValues(alpha: strength),
          colors.accent.withValues(alpha: strength),
          colors.tone(86).withValues(alpha: strength),
        ],
        const [0, 0.5, 1],
      );
    final half = rect.height / 2;
    final middle = rect.center.dy;
    final all = Path();
    for (var i = 0; i < count; i++) {
      final x = left + i * step;
      final value = between(
        bands,
        song.bands,
        (x + bar / 2 - rect.left) / rect.width,
      );
      final reach = math.max(bar / 2, half * value * up);
      all.addRRect(
        RRect.fromLTRBR(
          x,
          middle - reach,
          x + bar,
          middle + reach,
          const Radius.circular(bar / 2),
        ),
      );
    }
    canvas.drawPath(all, fill);
    fill.shader = null;
  }

  void _wide(Canvas canvas, Size size, double ms, double up) {
    if (up <= 0) return;
    const bar = 9.0;
    const gap = 5.0;
    const step = bar + gap;
    final count = ((size.width + gap) / step).floor();
    final left = (size.width - (count * step - gap)) / 2;
    song
      ..bandsAt(ms, bands, releaseMs: 460, dropped: true)
      ..markersAt(ms, more);
    // The same for every bar, with room over the tallest for its marker.
    final tallest = (size.height - _overMarker) * up;
    // Brighter the higher it reaches; dim along the foot, where the
    // controls are.
    final accent = colors.accent;
    final double controls = 1 - math.min(0.6, 76 / size.height);
    fill
      ..color = const Color(0xFFFFFFFF)
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, size.height),
        [
          accent.withValues(alpha: 0.95),
          accent.withValues(alpha: 0.6),
          accent.withValues(alpha: 0.22),
          accent.withValues(alpha: 0.08),
        ],
        [0, controls * 0.5, controls, 1],
      );
    const radius = Radius.circular(3);
    final all = Path();
    final markers = Path();
    for (var i = 0; i < count; i++) {
      final x = left + i * step;
      final along = Spread.bassIn.at((x + bar / 2) / size.width);
      final height = tallest * between(bands, song.bands, along);
      if (height >= 1) {
        all.addRRect(
          RRect.fromLTRBAndCorners(
            x,
            size.height - height,
            x + bar,
            size.height,
            topLeft: radius,
            topRight: radius,
          ),
        );
      }
      final held = tallest * between(more, song.bands, along);
      if (held > 6) {
        final y = size.height - held - 5;
        markers.addRRect(
          RRect.fromLTRBR(
            x,
            y - 1.25,
            x + bar,
            y + 1.25,
            const Radius.circular(1.25),
          ),
        );
      }
    }
    canvas.drawPath(all, fill);
    // The markers, fainter the lower they float, as the bars are.
    final marker = colors.tone(93);
    fill.shader = ui.Gradient.linear(
      Offset.zero,
      Offset(0, size.height),
      [
        marker.withValues(alpha: 0.95 * up),
        marker.withValues(alpha: 0.75 * up),
        marker.withValues(alpha: 0.2 * up),
      ],
      [0, controls, 1],
    );
    canvas.drawPath(markers, fill);
    fill.shader = null;
    underglow(canvas, size, 0.3 * up * song.thumpAt(ms), size.height * 0.6);
  }

  /// How far under the top of its band the tallest bar stops, for its
  /// marker to float over it.
  static const _overMarker = 8.0;
}

/// The song's next moments as ridges, one behind another, coming nearer as
/// their time comes; the one in front is what sounds now. It can be drawn
/// because a song's levels are known ahead.
///
/// Behind text they are five lines in a deep shade. Under the phone's
/// cover, and along the foot of the full player in a wide window, they are
/// a land in the cover's color.
class RidgesLook extends Look {
  RidgesLook(super.scene);

  /// The room under the phone's cover the land wants, the gap to the cover
  /// included.
  static const roomUnderCover = 100.0;

  /// Evens [bands] out across their neighbors, [passes] times, which a
  /// line through many bands needs and one through few does not.
  void _soften() {
    final count = song.bands;
    if (count < 24) return;
    for (var pass = 0; pass < 2; pass++) {
      for (var band = 0; band < count; band++) {
        final before = bands[band == 0 ? 0 : band - 1];
        final after = bands[band == count - 1 ? band : band + 1];
        more[band] = 0.25 * before + 0.5 * bands[band] + 0.25 * after;
      }
      bands.setAll(0, more);
    }
  }

  /// Fills [bands] with the ridge [row] rows back, and says how many rows
  /// ahead of now it is: the nearest is what sounds now, and each one
  /// behind is [apartMs] later in the song, at a moment that does not move
  /// with playback, so that a ridge keeps its shape as it comes.
  double _row(int row, double ms, double apartMs) {
    final double ahead;
    if (row == 0) {
      ahead = 0;
      song.bandsAt(ms, bands, releaseMs: 230);
    } else {
      final at = ((ms / apartMs).floor() + row) * apartMs;
      ahead = (at - ms) / apartMs;
      song.plainAt(at, bands);
    }
    _soften();
    return ahead;
  }

  @override
  void draw(Canvas canvas, Size size, double ms, double up) {
    if (up <= 0) return;
    switch (place) {
      case VisualizerPlace.card:
      case VisualizerPlace.bar:
        _behindText(canvas, size, ms, up);
      case VisualizerPlace.phone:
        _underCover(canvas, size, ms, up);
      case VisualizerPlace.wide:
        // All of it within its band: nothing behind the names, the lyrics
        // or the panel. The bass in the middle, as in the bar.
        _land(
          canvas,
          size,
          ms,
          up,
          rows: 10,
          apartMs: 130,
          spread: Spread.bassIn,
          narrowest: 0.86,
          horizon: size.height * 0.08,
          front: size.height - 4,
          tallest: size.height * 0.6,
        );
    }
  }

  /// A ridge of [bands] along [y], [tallest] at most, drawn over a width
  /// [narrow] of the whole; closed down to the foot if [closed].
  Path _ridge(
    Size size,
    Spread spread,
    double y,
    double tallest, {
    double narrow = 1,
    bool closed = true,
  }) {
    final steps = (size.width / 8).clamp(24, 320).round();
    final path = Path();
    final middle = size.width / 2;
    for (var i = 0; i <= steps; i++) {
      final along = i / steps;
      final x = middle + (size.width * along - middle) * narrow;
      final height = tallest * curved(bands, song.bands, spread.at(along));
      if (i == 0) {
        path.moveTo(x, y - height);
      } else {
        path.lineTo(x, y - height);
      }
    }
    if (closed) {
      path
        ..lineTo(middle + size.width / 2 * narrow, size.height + 4)
        ..lineTo(middle - size.width / 2 * narrow, size.height + 4)
        ..close();
    }
    return path;
  }

  void _behindText(Canvas canvas, Size size, double ms, double up) {
    final card = place == VisualizerPlace.card;
    final spread = card ? Spread.rising : Spread.bassIn;
    const rows = 5;
    const apartMs = 120.0;
    final apart = size.height * 0.13;
    final tallest = size.height * 0.5 * up;
    for (var row = rows; row >= 0; row--) {
      final ahead = _row(row, ms, apartMs);
      final y = size.height - 3 - ahead * apart;
      final fade = ((rows - ahead) / 1.5).clamp(0.0, 1.0);
      // Each hides what is behind it.
      fill
        ..shader = null
        ..color = row == 0
            ? Color.lerp(colors.ground, ink(0.7), up)!
            : colors.ground;
      canvas.drawPath(_ridge(size, spread, y, tallest), fill);
      line
        ..strokeWidth = row == 0 ? 2 : 1.4
        ..color = Color.lerp(
          colors.ground,
          ink(row == 0 ? 1 : 0.85),
          fade * up,
        )!;
      canvas.drawPath(_ridge(size, spread, y, tallest, closed: false), line);
    }
    underglow(canvas, size, up * song.thumpAt(ms), Look.underglowHeight(place));
  }

  void _underCover(Canvas canvas, Size size, double ms, double up) {
    final cover = scene.cover;
    if (cover == null) return;
    final top = cover.bottom + 12;
    if (size.height - top < 40) return;
    // The land ends above the names: it fades out there rather than being
    // cut off.
    const fade = 26.0;
    final foot = size.height + 4;
    canvas.saveLayer(Rect.fromLTRB(0, top - 60, size.width, foot + 2), Paint());
    _land(
      canvas,
      size,
      ms,
      up,
      rows: 10,
      apartMs: 110,
      horizon: top,
      front: size.height - fade * 0.6,
      tallest: math.min(46, (size.height - top) * 0.5),
      spread: Spread.bassOut,
      narrowest: 0.62,
    );
    fill
      ..color = const Color(0xFFFFFFFF)
      ..blendMode = BlendMode.dstIn
      ..shader = ui.Gradient.linear(
        Offset(0, foot - fade),
        Offset(0, foot),
        const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
      );
    canvas.drawRect(Rect.fromLTRB(0, foot - fade, size.width, foot + 2), fill);
    fill
      ..shader = null
      ..blendMode = BlendMode.srcOver;
    canvas.restore();
  }

  void _land(
    Canvas canvas,
    Size size,
    double ms,
    double up, {
    required int rows,
    required double apartMs,
    required double horizon,
    required double front,
    required double tallest,
    required Spread spread,
    required double narrowest,
  }) {
    final shade = colors.ground.withValues(alpha: 0.82);
    for (var row = rows; row >= 0; row--) {
      final ahead = _row(row, ms, apartMs);
      // Nearer rows lie lower, wider apart, and stand taller.
      final near = 1 / (1 + 0.22 * ahead);
      final y = horizon + (front - horizon) * near;
      final narrow = narrowest + (1 - narrowest) * near;
      final fade = ((rows - ahead) / (rows * 0.3)).clamp(0.0, 1.0);
      final high = tallest * math.pow(near, 0.8) * up;
      final path = _ridge(size, spread, y, high, narrow: narrow);
      if (row == 0) {
        // What sounds now, lit from under.
        final bounds = Rect.fromLTRB(0, y - high, size.width, size.height);
        fill
          ..color = const Color(0xFFFFFFFF)
          ..shader = ui.Gradient.linear(bounds.topCenter, bounds.bottomCenter, [
            Color.alphaBlend(
              colors.accent.withValues(alpha: 0.34 * up),
              colors.ground,
            ),
            colors.ground,
          ]);
      } else {
        // Each hides most of what is behind it.
        fill
          ..shader = null
          ..color = shade;
      }
      canvas.drawPath(path, fill);
      fill.shader = null;
      line
        ..strokeWidth = row == 0 ? 2.2 : 0.9 + 0.9 * near
        ..color = (row == 0 ? colors.tone(90) : colors.tone(74)).withValues(
          alpha: (row == 0 ? 0.95 : 0.1 + 0.75 * near) * fade * up,
        );
      canvas.drawPath(
        _ridge(size, spread, y, high, narrow: narrow, closed: false),
        line,
      );
    }
  }
}
