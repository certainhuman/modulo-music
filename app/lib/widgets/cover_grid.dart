import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/play_button.dart';

/// What a cover's menu offers: each entry's value is what choosing it does.
typedef CoverMenu = List<PopupMenuEntry<VoidCallback>> Function(BuildContext);

/// A mark in the corner of a cover, and what it means.
/// A mark on a cover. A [muted] one is gray rather than in the accent.
typedef CoverBadge = ({IconData icon, String label, bool muted});

/// Marks an album in the signed-in person's library.
const inLibraryBadge = (
  icon: Icons.check,
  label: 'In your library',
  muted: false,
);

/// Covers in rows, as many across as fit at about 180 wide, for a
/// [CustomScrollView].
class CoverGrid extends StatelessWidget {
  const CoverGrid({
    super.key,
    required this.count,
    required this.tile,
    this.titleLines = 2,
  });

  final int count;
  final Widget Function(int index) tile;

  /// How many lines each tile's title may take, as [CoverTile] is given.
  final int titleLines;

  static const _padding = Space.sm;
  static const _gap = Space.xs;
  static const _tileWidth = 180.0;

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _padding),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.crossAxisExtent;
          final across = math.max(2, (width + _gap) ~/ (_tileWidth + _gap));
          final tileWidth = (width - _gap * (across - 1)) / across;
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: across,
              crossAxisSpacing: _gap,
              mainAxisSpacing: _gap,
              mainAxisExtent: CoverTile.heightFor(
                tileWidth,
                text,
                titleLines: titleLines,
              ),
            ),
            itemCount: count,
            itemBuilder: (context, index) => tile(index),
          );
        },
      ),
    );
  }
}

/// A cover with its title under it, on a card that lights up when pointed
/// at. Tapping it opens what it is of; [onPlay], if given, is a round
/// button that comes up over the cover when pointed at. Its [menu], if it
/// has one, opens from the button beside the title, a long press, or a
/// right click.
class CoverTile extends StatefulWidget {
  const CoverTile({
    super.key,
    required this.art,
    required this.title,
    required this.onTap,
    this.detail = '',
    this.badge,
    this.circle = false,
    this.icon = Icons.album,
    this.titleLines = 2,
    this.menu,
    this.menuTooltip = 'More',
    this.onPlay,
    this.picture,
  });

  final ArtSource? art;

  /// Draws the picture in place of [art], as a playlist's four covers are,
  /// `size` across; as it is at `standIn` until it is ready at `size`.
  final Widget Function(double size, double? standIn)? picture;
  final String title;
  final String detail;
  final VoidCallback onTap;

  /// Marked in the cover's corner.
  final CoverBadge? badge;

  /// Round, as for an artist.
  final bool circle;

  /// Shown where there is no picture.
  final IconData icon;
  final int titleLines;
  final CoverMenu? menu;
  final String menuTooltip;

  /// Plays what it is of without opening it.
  final VoidCallback? onPlay;

  /// The padding around a tile's cover and words.
  static const padding = Space.sm;

  /// How tall a tile [width] wide is, with [titleLines] of title.
  static double heightFor(
    double width,
    TextScaler text, {
    int titleLines = 2,
  }) => width + Space.sm + text.scale(20) * titleLines + text.scale(18) + 2;

  @override
  State<CoverTile> createState() => _CoverTileState();
}

class _CoverTileState extends State<CoverTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final menu = widget.menu;
    final centered = widget.circle && menu == null;
    final onPlay = widget.onPlay;
    final quick = Motion.reduced(context) ? Duration.zero : Motion.hover;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: quick,
        decoration: BoxDecoration(
          color: _hovered ? colors.raised : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: InkWell(
          // Its picture goes with the tap, into the page it opens.
          onTap: () {
            ArtTakeoff.from(context);
            widget.onTap();
          },
          onLongPress: menu == null
              ? null
              : () => showMenuAt(context, centerOf(context), menu),
          onSecondaryTapUp: menu == null
              ? null
              : (details) => showMenuAt(context, details.globalPosition, menu),
          borderRadius: BorderRadius.circular(Radii.card),
          child: Padding(
            padding: const EdgeInsets.all(CoverTile.padding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) => Stack(
                    children: [
                      ArtTakeoff(
                        size: constraints.maxWidth,
                        circle: widget.circle,
                        tag: widget.art,
                        picture:
                            widget.picture ??
                            (size, standIn) => ArtImage(
                              source: widget.art,
                              size: size,
                              icon: widget.icon,
                              circle: widget.circle,
                              standIn: standIn,
                            ),
                      ),
                      if (widget.badge case final badge?)
                        Positioned(
                          right: 6,
                          top: 6,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              color: Color(0xCC000000),
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(3),
                              child: Icon(
                                badge.icon,
                                size: 14,
                                color: badge.muted
                                    ? colors.textSecondary
                                    : colors.accent,
                                semanticLabel: badge.label,
                              ),
                            ),
                          ),
                        ),
                      if (onPlay != null)
                        Positioned(
                          right: 8,
                          bottom: 8,
                          child: AnimatedSlide(
                            duration: quick,
                            offset: _hovered
                                ? Offset.zero
                                : const Offset(0, 0.25),
                            child: AnimatedOpacity(
                              duration: quick,
                              opacity: _hovered ? 1 : 0,
                              child: IgnorePointer(
                                ignoring: !_hovered,
                                child: PlayButton(
                                  size: 44,
                                  tooltip: 'Play ${widget.title}',
                                  onPressed: onPlay,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: Space.sm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: centered
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: widget.titleLines,
                            overflow: TextOverflow.ellipsis,
                            textAlign: centered
                                ? TextAlign.center
                                : TextAlign.start,
                          ),
                          if (widget.detail.isNotEmpty)
                            Text(
                              widget.detail,
                              style: theme.textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    // On a phone the cover opens the same menu when held.
                    if (menu != null && !isPhone(context))
                      SizedBox.square(
                        dimension: 28,
                        child: PopupMenuButton<VoidCallback>(
                          tooltip: widget.menuTooltip,
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          icon: const Icon(Icons.more_horiz),
                          onSelected: (run) => run(),
                          itemBuilder: menu,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
