import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art_colors.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// The colours of the cover a part of the screen is about, for what is in
/// it to take on: an album's page under its header, the player.
class ArtColorsScope extends InheritedWidget {
  const ArtColorsScope({super.key, required this.colors, required super.child});

  /// `null` until known, or if there is no cover.
  final ArtColors? colors;

  static ArtColors? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ArtColorsScope>()?.colors;

  @override
  bool updateShouldNotify(ArtColorsScope oldWidget) =>
      oldWidget.colors != colors;
}

/// The round button that plays: an album, an artist, a playlist. In the
/// colour of the cover it is under, if any.
class PlayButton extends StatelessWidget {
  const PlayButton({
    super.key,
    required this.onPressed,
    this.size = 56,
    this.tooltip = 'Play',
    this.icon = Icons.play_arrow_rounded,
  });

  final VoidCallback? onPressed;
  final double size;
  final String tooltip;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final background = ArtColorsScope.of(context)?.accent ?? colors.accent;
    return IconButton.filled(
      tooltip: tooltip,
      onPressed: onPressed,
      // An even number of pixels, so that it starts on one.
      iconSize: (size * 0.55 / 2).roundToDouble() * 2,
      style: IconButton.styleFrom(
        // Centred by the circle alone: the usual padding leaves a small
        // one less room than its icon, which then hangs off to one side.
        padding: EdgeInsets.zero,
        backgroundColor: background,
        foregroundColor: colors.onAccent,
        fixedSize: Size.square(size),
        minimumSize: Size.square(size),
        hoverColor: Colors.white24,
      ),
      icon: Icon(icon),
    );
  }
}
