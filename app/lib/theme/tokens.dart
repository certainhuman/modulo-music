import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';

/// Modulo's colours. Dark only: music, and its covers, are the colour.
abstract final class Palette {
  /// Behind everything, between panels.
  static const canvas = Color(0xFF0B0B0B);

  /// Pages and panels.
  static const panel = Color(0xFF121212);

  /// Cards and bars that sit on a panel.
  static const raised = Color(0xFF1A1A1A);

  /// Under the pointer.
  static const hover = Color(0xFF232323);

  /// Chosen, or pressed.
  static const selected = Color(0xFF2A2A2A);

  /// Menus, dialogs and sheets.
  static const menu = Color(0xFF282828);

  /// Dividers and outlines.
  static const line = Color(0xFF2E2E2E);

  static const text = Color(0xFFF2F2F2);

  /// Supporting text: who made it, when, how long. Light enough to read
  /// on the darkest colour a cover gives a page, as well as on panels.
  static const textSecondary = Color(0xFFB3B3B3);

  /// Hints, and what cannot be used now. Still 5:1 on [panel].
  static const textMuted = Color(0xFF8C8C8C);

  /// For when there is no cover to take a colour from.
  static const accent = Color(0xFFF2B544);
  static const onAccent = Color(0xFF1A1200);

  static const danger = Color(0xFFF3727F);
  static const onDanger = Color(0xFF2A0006);
}

/// Distances, on a 4-point scale.
abstract final class Space {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

/// Corner radii.
abstract final class Radii {
  static const cover = 6.0;
  static const card = 8.0;
  static const panel = 10.0;

  /// Dialogs, and the top of sheets.
  static const sheet = 16.0;
  static const pill = 999.0;
}

/// How long changes take.
abstract final class Motion {
  static const hover = Duration(milliseconds: 120);
  static const tint = Duration(milliseconds: 300);
  static const page = Duration(milliseconds: 220);

  /// A page sliding in over another, or back off it.
  static const slide = Duration(milliseconds: 300);

  /// The player coming up from the foot of the screen, or going back down.
  static const sheet = Duration(milliseconds: 340);

  /// What arrives slows into place; what leaves gets out of the way.
  static const enter = Curves.easeOutCubic;
  static const leave = Curves.easeInOutCubic;

  /// A flick faster than this, in logical pixels a second, means it: the
  /// page goes back, the player closes, the next track plays.
  static const flick = 300.0;

  /// Whether the system asks for as little movement as can be.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// What a finger, or a pen, drags: pages back, the player up and down. A
/// mouse does not, so that on a desktop a drag stays what it was, such as
/// selecting text.
const touchOnly = {
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
};
