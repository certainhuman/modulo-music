import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The color at [lightness] (0 to 1), [chroma] and [hue] (in degrees) in
/// OKLCH, where every hue at one lightness looks equally light: with less
/// chroma, where needed, until a screen can show it.
Color oklch(double lightness, double chroma, double hue) =>
    _fromOklch(lightness, chroma, hue * math.pi / 180);

/// Five shades of one color, deepest to palest, for what moves to be drawn
/// in: the accent's, a cover's own, or any other color's. The deep ones turn
/// a little toward blue and the pale ones toward white, as light does, so
/// that a run of them reads as one color lit rather than five.
@immutable
class Shades {
  const Shades._({
    required this.deep,
    required this.dim,
    required this.base,
    required this.bright,
    required this.glow,
    required this.ink,
    required this.well,
  });

  /// The shades of [color], which is the middle one.
  factory Shades.of(Color color) {
    final key = color.toARGB32() | 0xFF000000;
    // Asked for at every frame by whatever moves: worked out once, and the
    // one asked for last kept longest.
    final shades = _known.remove(key) ?? Shades._from(key);
    _known[key] = shades;
    if (_known.length > _kept) _known.remove(_known.keys.first);
    return shades;
  }

  static final _known = <int, Shades>{};
  static const _kept = 48;

  final Color deep;
  final Color dim;
  final Color base;
  final Color bright;
  final Color glow;

  /// Dark enough to draw on [base] and on anything paler.
  final Color ink;

  /// A dark hollow of the color, for what fills to fill.
  final Color well;

  /// The shade [along] the way from [deep], at 0, to [glow], at 1.
  Color at(double along) {
    final stops = [deep, dim, base, bright, glow];
    final scaled = along.clamp(0.0, 1.0) * 4;
    final from = math.min(3, scaled.floor());
    return Color.lerp(stops[from], stops[from + 1], scaled - from)!;
  }

  static Shades _from(int argb) {
    double linear(int value) {
      final v = value / 255;
      return v <= 0.04045
          ? v / 12.92
          : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    }

    double root(double v) => math.pow(math.max(0, v), 1 / 3).toDouble();

    // To Oklab, where equal steps look equal, and a hue can be turned
    // without its lightness changing.
    final r = linear((argb >> 16) & 255);
    final g = linear((argb >> 8) & 255);
    final b = linear(argb & 255);
    final l = root(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    final m = root(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    final s = root(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    final lightness = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
    final greenRed = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
    final blueYellow = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
    final chroma = math.sqrt(greenRed * greenRed + blueYellow * blueYellow);
    final hue = math.atan2(blueYellow, greenRed);

    Color color(double lightness, double chroma, double hue) =>
        _fromOklch(lightness, chroma, hue);

    const degree = math.pi / 180;
    return Shades._(
      deep: color(math.max(0.34, lightness - 0.33), chroma, hue + 22 * degree),
      dim: color(
        math.max(0.46, lightness - 0.17),
        chroma * 1.08,
        hue + 11 * degree,
      ),
      base: Color(argb),
      bright: color(
        math.min(0.93, lightness + 0.075),
        chroma * 0.7,
        hue - 9 * degree,
      ),
      glow: color(0.968, chroma * 0.28, hue - 16 * degree),
      ink: color(0.17, math.min(chroma, 0.05), hue + 14 * degree),
      well: color(0.27, math.min(chroma, 0.06), hue + 18 * degree),
    );
  }
}

/// The color at [lightness], [chroma] and [hue] (in radians) in OKLCH, with
/// less chroma until a screen can show it.
Color _fromOklch(double lightness, double chroma, double hue) {
  for (var tries = 0; ; tries++) {
    final a = chroma * math.cos(hue);
    final b = chroma * math.sin(hue);
    final l = math.pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3);
    final m = math.pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3);
    final s = math.pow(lightness - 0.0894841775 * a - 1.291485548 * b, 3);
    final rgb = [
      4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
    ];
    if (tries > 14 || rgb.every((v) => v > -0.002 && v < 1.002)) {
      int channel(double value) {
        final v = value.clamp(0.0, 1.0);
        return (255 *
                (v <= 0.0031308
                    ? 12.92 * v
                    : 1.055 * math.pow(v, 1 / 2.4) - 0.055))
            .round();
      }

      return Color.fromARGB(
        255,
        channel(rgb[0]),
        channel(rgb[1]),
        channel(rgb[2]),
      );
    }
    chroma *= 0.92;
  }
}
