import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/shades.dart';

/// An account's picture: a mirrored grid of five by five cells, as GitHub
/// draws one, in a hue of its own on a dark ground of that hue. It is worked
/// out from the account's id, so it is the same on every device and through
/// a rename, and nothing is stored or sent for it.
class AccountPicture extends StatelessWidget {
  const AccountPicture(this.accountId, {super.key, this.size = 32});

  /// Whose picture it is.
  final String accountId;

  /// How far across it is.
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _CellsPainter(
        AccountLook.of(accountId),
        MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
      ),
    ),
  );
}

/// What an account's picture is drawn with: which cells are lit, and in
/// what colors.
@immutable
class AccountLook {
  const AccountLook._({
    required this.accountId,
    required this.cells,
    required this.ground,
    required this.lit,
    required this.top,
    required this.bottom,
  });

  /// The look of [accountId]'s picture.
  factory AccountLook.of(String accountId) {
    // Asked for by every row that shows someone, at every build: worked out
    // once, and the one asked for last kept longest.
    final look = _known.remove(accountId) ?? AccountLook._from(accountId);
    _known[accountId] = look;
    if (_known.length > _kept) _known.remove(_known.keys.first);
    return look;
  }

  static final _known = <String, AccountLook>{};
  static const _kept = 64;

  final String accountId;

  /// The 25 cells, row by row from the top, whether each is lit: the right
  /// two columns mirror the left two.
  final List<bool> cells;

  /// The ground at its edge.
  final Color ground;

  /// The ground where the light falls on it, up and to the left.
  final Color lit;

  /// The cells of the top row; those below turn by rows toward [bottom].
  final Color top;
  final Color bottom;

  static AccountLook _from(String accountId) {
    final bytes = sha256.convert(utf8.encode(accountId)).bytes;
    final hue = ((bytes[0] << 8) | bytes[1]) / 65536 * 360;
    // A second hue, turned well away from the first, that the lower cells
    // lean toward.
    final turn = (bytes[2].isEven ? 1 : -1) * (55 + bytes[3] / 255 * 70);
    // The left three columns: fifteen bits.
    final half = [
      for (var i = 0; i < 15; i++) (bytes[4 + i ~/ 8] >> (i % 8)) & 1 == 1,
    ];
    // Never so few lit that it looks empty, nor so many that it looks solid.
    var lit = half.where((on) => on).length;
    for (var k = 6; k < bytes.length && (lit < 6 || lit > 10); k++) {
      final i = bytes[k] % 15;
      if (lit < 6 && !half[i]) {
        half[i] = true;
        lit++;
      } else if (lit > 10 && half[i]) {
        half[i] = false;
        lit--;
      }
    }
    for (var i = 0; i < 15 && lit < 6; i++) {
      if (!half[i]) {
        half[i] = true;
        lit++;
      }
    }
    for (var i = 0; i < 15 && lit > 10; i++) {
      if (half[i]) {
        half[i] = false;
        lit--;
      }
    }
    final ground = oklch(0.27, 0.045, hue);
    final main = oklch(0.79, 0.135, hue);
    return AccountLook._(
      accountId: accountId,
      cells: List.unmodifiable([
        for (var row = 0; row < 5; row++)
          for (var column = 0; column < 5; column++)
            half[row * 3 + (column < 3 ? column : 4 - column)],
      ]),
      ground: ground,
      lit: Color.lerp(ground, oklch(0.46, 0.105, hue), 0.42)!,
      top: main,
      bottom: Color.lerp(main, oklch(0.89, 0.075, hue + turn * 1.7), 0.5)!,
    );
  }
}

class _CellsPainter extends CustomPainter {
  _CellsPainter(this.look, this.pixelRatio);

  final AccountLook look;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final across = size.shortestSide;
    if (across <= 0) return;
    final origin = Offset(
      (size.width - across) / 2,
      (size.height - across) / 2,
    );
    final box = origin & Size.square(across);
    canvas.drawCircle(
      box.center,
      across / 2,
      Paint()
        ..shader = RadialGradient(
          radius: 0.525,
          focal: const Alignment(-0.2, -0.38),
          colors: [look.lit, look.ground],
        ).createShader(box),
    );
    // The grid spans three fifths of the circle, in whole device pixels so
    // that the cells stay crisp, and its corners stay inside the circle.
    final ratio = pixelRatio > 0 ? pixelRatio : 1.0;
    final cell = math.max(1, (across * 0.6 / 5 * ratio).round()) / ratio;
    final start = ((across - cell * 5) / 2 * ratio).round() / ratio;
    // Lit cells side by side are one rectangle, and each reaches half a
    // pixel under a lit cell below, which covers it, so no seam shows.
    final overlap = 0.5 / ratio;
    final paint = Paint();
    for (var row = 0; row < 5; row++) {
      paint.color = Color.lerp(look.top, look.bottom, row / 4)!;
      var column = 0;
      while (column < 5) {
        if (!look.cells[row * 5 + column]) {
          column++;
          continue;
        }
        final from = column;
        final top = origin.dy + start + row * cell;
        while (column < 5 && look.cells[row * 5 + column]) {
          if (row < 4 && look.cells[(row + 1) * 5 + column]) {
            final left = origin.dx + start + column * cell;
            canvas.drawRect(
              Rect.fromLTWH(left, top + cell - overlap, cell, overlap * 2),
              paint,
            );
          }
          column++;
        }
        canvas.drawRect(
          Rect.fromLTWH(
            origin.dx + start + from * cell,
            top,
            (column - from) * cell,
            cell,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CellsPainter old) =>
      old.look.accountId != look.accountId || old.pixelRatio != pixelRatio;
}
