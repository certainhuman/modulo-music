import 'package:material_ui/material_ui.dart';

/// What a device says it is, read from what it tells the server as its
/// platform: its system and its shape, as `windows/laptop`, or from a web
/// browser `web/android/phone`. Apps from before said only the system, as
/// `linux`, or `web`.
@immutable
class DeviceLook {
  const DeviceLook({this.system, this.shape, this.web = false});

  factory DeviceLook.of(String? platform) {
    final parts = (platform ?? '').split('/');
    final web = parts.first == 'web';
    final rest = web ? parts.skip(1).toList() : parts;
    final system = rest.isEmpty || rest.first.isEmpty ? null : rest.first;
    final said = rest.length > 1 ? rest[1] : null;
    final shape = switch (said) {
      'desktop' || 'laptop' || 'phone' || 'tablet' => said,
      // As apps from before said: their system alone.
      _ => switch (system) {
        'windows' || 'linux' || 'macos' => 'desktop',
        'android' || 'ios' => 'phone',
        _ => null,
      },
    };
    return DeviceLook(system: system, shape: shape, web: web);
  }

  /// `windows`, `linux`, `macos`, `android`, `ios`, `chromeos`.
  final String? system;

  /// `desktop`, `laptop`, `phone` or `tablet`; `null` where it is not
  /// known.
  final String? shape;

  /// Whether it is the app in a web browser.
  final bool web;
}

/// What a web browser is, from its user agent string, as this app tells the
/// server: `web/` and its system and shape. A browser does not say whether
/// a computer is a laptop: the larger ones are desktops here.
String webPlatform(String userAgent) {
  // Android says it is Linux, and iPads may say they are Macs.
  final system = switch (userAgent) {
    _ when userAgent.contains('Android') => 'android',
    _ when userAgent.contains('iPhone') || userAgent.contains('iPad') => 'ios',
    _ when userAgent.contains('Windows') => 'windows',
    _ when userAgent.contains('CrOS') => 'chromeos',
    _ when userAgent.contains('Mac OS X') => 'macos',
    _ when userAgent.contains('Linux') => 'linux',
    _ => null,
  };
  if (system == null) return 'web';
  final shape = switch (system) {
    _ when userAgent.contains('iPad') => 'tablet',
    'android' => userAgent.contains('Mobile') ? 'phone' : 'tablet',
    'ios' => 'phone',
    'chromeos' => 'laptop',
    _ => 'desktop',
  };
  return 'web/$system/$shape';
}

/// A device as an icon: its shape, as a desktop's screen on a stand, a
/// laptop, a phone or a tablet, with its system's mark on the screen. One
/// that says too little to draw is a globe for a web browser, or a device
/// of no kind.
class DeviceGlyph extends StatelessWidget {
  const DeviceGlyph(this.platform, {super.key, this.size, this.color});

  /// As the device tells the server: see [DeviceLook].
  final String? platform;

  /// As an [Icon]'s, from the [IconTheme] where not given.
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final look = DeviceLook.of(platform);
    final theme = IconTheme.of(context);
    final size = this.size ?? theme.size ?? 24;
    final color = this.color ?? theme.color ?? Colors.white;
    if (look.shape == null) {
      return Icon(
        look.web ? Icons.language : Icons.devices_other,
        size: size,
        color: color,
      );
    }
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _GlyphPainter(look, color)),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.look, this.color);

  final DeviceLook look;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Drawn on a grid of 24, as Material's icons are.
    final unit = size.width / 24;
    canvas.save();
    canvas.scale(unit);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    final ({Offset centre, double mark}) screen;
    switch (look.shape) {
      case 'laptop':
        canvas.drawRRect(
          RRect.fromLTRBR(4, 4.5, 20, 15.6, const Radius.circular(1.4)),
          line,
        );
        canvas.drawRRect(
          RRect.fromLTRBR(1.4, 17.4, 22.6, 19.6, const Radius.circular(1.1)),
          fill,
        );
        screen = (centre: const Offset(12, 10.05), mark: 7.4);
      case 'phone':
        canvas.drawRRect(
          RRect.fromLTRBR(6.4, 1.9, 17.6, 22.1, const Radius.circular(2.6)),
          line,
        );
        screen = (centre: const Offset(12, 12), mark: 7.6);
      case 'tablet':
        canvas.drawRRect(
          RRect.fromLTRBR(4, 2.4, 20, 21.6, const Radius.circular(2.2)),
          line,
        );
        screen = (centre: const Offset(12, 12), mark: 9.4);
      default:
        canvas.drawRRect(
          RRect.fromLTRBR(2.4, 3.4, 21.6, 16.6, const Radius.circular(1.6)),
          line,
        );
        canvas.drawLine(const Offset(12, 16.6), const Offset(12, 20.4), line);
        canvas.drawLine(const Offset(8, 20.6), const Offset(16, 20.6), line);
        screen = (centre: const Offset(12, 10), mark: 8.4);
    }
    _mark(canvas, screen.centre, screen.mark, fill);
    canvas.restore();
  }

  /// The system's mark, [side] across, at [centre].
  void _mark(Canvas canvas, Offset centre, double side, Paint fill) {
    switch (look.system) {
      case 'windows':
        // Four panes.
        final gap = side * 0.1;
        final pane = (side - gap) / 2;
        final left = centre.dx - side / 2;
        final top = centre.dy - side / 2;
        for (final (x, y) in const [(0, 0), (1, 0), (0, 1), (1, 1)]) {
          canvas.drawRect(
            Rect.fromLTWH(
              left + x * (pane + gap),
              top + y * (pane + gap),
              pane,
              pane,
            ),
            fill,
          );
        }
      case 'linux':
        canvas.drawPath(_penguin(centre, side), fill);
      case 'macos' || 'ios':
        _icon(canvas, Icons.apple, centre, side * 1.3);
      case 'android':
        _icon(canvas, Icons.android, centre, side * 1.3);
      case 'chromeos':
        canvas.drawCircle(
          centre,
          side * 0.38,
          Paint()
            ..color = fill.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = side * 0.17,
        );
        canvas.drawCircle(centre, side * 0.15, fill);
    }
  }

  /// A Material icon's glyph, as large as [size], at [centre].
  void _icon(Canvas canvas, IconData icon, Offset centre, double size) {
    final text = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: size,
          height: 1,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, centre - Offset(text.width / 2, text.height / 2));
    text.dispose();
  }

  /// A penguin, standing, as Linux's: round of head and body, flippers out,
  /// on two feet, its front open; [side] tall.
  static Path _penguin(Offset centre, double side) {
    Rect at(double left, double top, double right, double bottom) =>
        Rect.fromLTRB(
          centre.dx + (left - 0.5) * side,
          centre.dy + (top - 0.5) * side,
          centre.dx + (right - 0.5) * side,
          centre.dy + (bottom - 0.5) * side,
        );
    var body = Path()
      ..addOval(at(0.29, 0.0, 0.71, 0.44))
      ..addOval(at(0.17, 0.26, 0.83, 0.94));
    for (final flipper in [
      (at(0.05, 0.44, 0.3, 0.82), -0.35),
      (at(0.7, 0.44, 0.95, 0.82), 0.35),
    ]) {
      final rect = flipper.$1;
      final turn = Matrix4.translationValues(rect.center.dx, rect.center.dy, 0)
          .multiplied(Matrix4.rotationZ(flipper.$2))
          .multiplied(
            Matrix4.translationValues(-rect.center.dx, -rect.center.dy, 0),
          );
      body = Path.combine(
        PathOperation.union,
        body,
        (Path()..addOval(rect)).transform(turn.storage),
      );
    }
    body = Path.combine(
      PathOperation.union,
      body,
      Path()
        ..addOval(at(0.12, 0.86, 0.48, 1.0))
        ..addOval(at(0.52, 0.86, 0.88, 1.0)),
    );
    final front = Path()
      ..addOval(at(0.33, 0.4, 0.67, 0.88))
      ..addOval(at(0.4, 0.13, 0.48, 0.23))
      ..addOval(at(0.52, 0.13, 0.6, 0.23));
    return Path.combine(PathOperation.difference, body, front);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.color != color ||
      old.look.system != look.system ||
      old.look.shape != look.shape;
}
