import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show SliverConstraints, SliverGridGeometry, SliverGridLayout;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/settling_width.dart';

/// What a cover's menu offers.
typedef CoverMenu = MenuEntries;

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
/// [CustomScrollView]. While the page's width changes in one movement
/// ([SettlingWidth]), the covers go from the rows the page had at the start
/// to those it will have at the end, as [cellOnTheWay] has them.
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
    _Rows rows(double width) {
      final across = math.max(2, (width + _gap) ~/ (_tileWidth + _gap));
      final tileWidth = (width - _gap * (across - 1)) / across;
      return _Rows(
        across: across,
        width: tileWidth,
        height: CoverTile.heightFor(tileWidth, text, titleLines: titleLines),
      );
    }

    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: _padding),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final change = SettlingWidth.of(context);
          final ends = constraints.crossAxisExtent + change.toCome;
          final layout = _Easing(
            from: rows(ends - change.all),
            to: rows(ends),
            done: change.done,
          );
          return SliverGrid.builder(
            gridDelegate: layout,
            itemCount: count,
            // The same widgets at rest as on the way.
            itemBuilder: (context, index) =>
                Opacity(opacity: layout.cell(index).shown, child: tile(index)),
          );
        },
      ),
    );
  }
}

/// Rows of covers [across] across, each [width] wide and [height] high.
@immutable
class _Rows {
  const _Rows({
    required this.across,
    required this.width,
    required this.height,
  });

  final int across;
  final double width;
  final double height;
}

/// Lays covers out [done] of the way from rows as [from] has them to rows
/// as [to] does.
class _Easing extends SliverGridDelegate {
  const _Easing({required this.from, required this.to, required this.done});

  final _Rows from;
  final _Rows to;
  final double done;

  static const _gap = CoverGrid._gap;

  double _between(double a, double b) => a + (b - a) * done;

  ({double row, double column, double shown}) cell(int index) => cellOnTheWay(
    index,
    fromAcross: from.across,
    toAcross: to.across,
    done: done,
  );

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) => _EasingLayout(
    this,
    width: _between(from.width, to.width),
    height: _between(from.height, to.height),
  );

  @override
  bool shouldRelayout(_Easing oldDelegate) =>
      oldDelegate.done != done ||
      oldDelegate.from.across != from.across ||
      oldDelegate.from.width != from.width ||
      oldDelegate.from.height != from.height ||
      oldDelegate.to.across != to.across ||
      oldDelegate.to.width != to.width ||
      oldDelegate.to.height != to.height;
}

class _EasingLayout extends SliverGridLayout {
  const _EasingLayout(this.easing, {required this.width, required this.height});

  final _Easing easing;
  final double width;
  final double height;

  static const _gap = _Easing._gap;

  int get _fewest => math.min(easing.from.across, easing.to.across);
  int get _most => math.max(easing.from.across, easing.to.across);

  // A cover is in its row in the one rows or the other, so every cover in
  // a row on screen is among these.
  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) =>
      math.max(0, scrollOffset ~/ (height + _gap)) * _fewest;

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) =>
      (scrollOffset ~/ (height + _gap) + 1) * _most - 1;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final cell = easing.cell(index);
    return SliverGridGeometry(
      scrollOffset: cell.row * (height + _gap),
      crossAxisOffset: cell.column * (width + _gap),
      mainAxisExtent: height,
      crossAxisExtent: width,
    );
  }

  @override
  double computeMaxScrollOffset(int childCount) {
    if (childCount == 0) return 0;
    double rowsOf(int across) => ((childCount - 1) ~/ across + 1).toDouble();
    final rows = easing._between(
      rowsOf(easing.from.across),
      rowsOf(easing.to.across),
    );
    return rows * (height + _gap) - _gap;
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
    this.dimmed = false,
    this.drag,
  });

  /// What it is picked up as, with a pointer in a window.
  final Playable? drag;

  final ArtSource? art;

  /// Draws the picture in place of [art], as a playlist's four covers are,
  /// `size` across; as it is at `standIn` until it is ready at `size`.
  final Widget Function(double size, double? standIn)? picture;
  final String title;
  final String detail;

  /// Opens what it is of; `null` where there is nothing to open.
  final VoidCallback? onTap;

  /// Grayed out, as a track's row is while it cannot be played: what it is
  /// of cannot be until the server is back. Its [badge] says why.
  final bool dimmed;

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
    // A round one's name is under the middle of the photo.
    final centered = widget.circle;
    // On a phone the cover opens the same menu when held; with something
    // to play, the menu has the devices it can play on at its top.
    final button = menu != null && !isPhone(context);
    final playOn = menu != null && isPhone(context) ? widget.drag : null;
    final onPlay = widget.onPlay;
    final quick = Motion.reduced(context) ? Duration.zero : Motion.hover;
    // Made as a menu opens.
    MenuSubject subject() => MenuSubject(
      title: widget.title,
      detail: widget.detail.isEmpty ? null : Text(widget.detail),
      art:
          widget.picture?.call(44, null) ??
          ArtImage(
            source: widget.art,
            size: 44,
            icon: widget.icon,
            circle: widget.circle,
          ),
    );
    final Widget tile = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      // Its menu from the keyboard too, as on Windows, once it has the
      // focus.
      child: CallbackShortcuts(
        bindings: {
          if (menu != null)
            for (final key in contextMenuKeys)
              key: () => showMenuAt(
                context,
                centerOf(context),
                menu,
                subject: subject(),
              ),
        },
        child: AnimatedContainer(
          duration: quick,
          decoration: BoxDecoration(
            color: _hovered ? colors.raised : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.card),
          ),
          child: InkWell(
            // Its picture goes with the tap, into the page it opens.
            onTap: switch (widget.onTap) {
              final onTap? => () {
                ArtTakeoff.from(context);
                onTap();
              },
              null => null,
            },
            onLongPress: menu == null
                ? null
                : () => showMenuAt(
                    context,
                    centerOf(context),
                    menu,
                    subject: subject(),
                    top: playOn == null ? null : PlayOnRow(playable: playOn),
                  ),
            onSecondaryTapUp: menu == null
                ? null
                : (details) => showMenuAt(
                    context,
                    details.globalPosition,
                    menu,
                    subject: subject(),
                  ),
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
                      // As much room before the name as the button takes
                      // after it, so a centered name stays in the middle.
                      if (centered && button) const SizedBox(width: 28),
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
                                color: widget.dimmed ? colors.textMuted : null,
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
                                style: widget.dimmed
                                    ? theme.textTheme.bodySmall?.copyWith(
                                        color: colors.textMuted,
                                      )
                                    : theme.textTheme.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                      if (button)
                        SizedBox.square(
                          dimension: 28,
                          child: MoreButton(
                            tooltip: widget.menuTooltip,
                            compact: true,
                            iconSize: 18,
                            entries: menu,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // Picked up with a pointer; a finger scrolls, and holds for the menu.
    return switch (widget.drag) {
      final drag? => PlayableDrag(playable: drag, child: tile),
      null => tile,
    };
  }
}
