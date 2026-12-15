import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/breakpoints.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/play_button.dart';
import 'package:modulo/widgets/settling_width.dart';

/// Something to go straight back to, at the top of Home.
class Shortcut {
  const Shortcut({
    required this.title,
    required this.art,
    required this.place,
    this.play,
    this.notHere,
    this.drag,
    this.picture,
    this.open,
  });

  final String title;
  final CollectionArt art;

  /// The page it opens, or, for one that [open]s something else, the page
  /// that thing is kept on.
  final Place place;

  /// Plays it without opening it, where that can be done from here.
  final VoidCallback? play;

  /// Why it is grayed out, where it cannot be played until the server is
  /// back; `null` where it can be.
  final String? notHere;

  /// What it is picked up as, with a pointer in a window.
  final Playable? drag;

  /// Drawn in [art]'s place, [size] across, for what no kind of art the
  /// app has stands for: a year's mark.
  final Widget Function(double size)? picture;

  /// What pressing it does, where that is not to open [place]: a year's
  /// look back opens over everything.
  final void Function(BuildContext context)? open;
}

/// The places most likely wanted next, two to four across as the width
/// allows: favorites, what was played lately, playlists, what was added.
/// While the page's width changes in one movement ([SettlingWidth]), they
/// go from the rows at the start to those at the end, as [cellOnTheWay]
/// has them.
class ShortcutGrid extends StatelessWidget {
  const ShortcutGrid({super.key, required this.shortcuts});

  final List<Shortcut> shortcuts;

  static const _gap = Space.sm;

  static int _across(double width) =>
      width >= 1000 ? 4 : (width >= 600 ? 3 : 2);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final height = _ShortcutTile.heightIn(context);
        final change = SettlingWidth.of(context);
        final ends = constraints.maxWidth + change.toCome;
        final starts = ends - change.all;
        final fromAcross = _across(starts);
        final toAcross = _across(ends);
        double tileIn(double width, int across) =>
            (width - _gap * (across - 1)) / across;
        final from = tileIn(starts, fromAcross);
        final tile = from + (tileIn(ends, toAcross) - from) * change.done;
        final cells = [
          for (var index = 0; index < shortcuts.length; index++)
            cellOnTheWay(
              index,
              fromAcross: fromAcross,
              toAcross: toAcross,
              done: change.done,
            ),
        ];
        double rowsOf(int across) =>
            ((shortcuts.length - 1) ~/ across + 1).toDouble();
        final rows = shortcuts.isEmpty
            ? 0.0
            : rowsOf(fromAcross) +
                  (rowsOf(toAcross) - rowsOf(fromAcross)) * change.done;
        return SizedBox(
          height: math.max(0, rows * (height + _gap) - _gap),
          child: Stack(
            children: [
              for (final (index, cell) in cells.indexed)
                Positioned(
                  left: cell.column * (tile + _gap),
                  top: cell.row * (height + _gap),
                  width: tile,
                  height: height,
                  child: Opacity(
                    opacity: cell.shown,
                    child: _ShortcutTile(shortcut: shortcuts[index]),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}

class _ShortcutTile extends ConsumerStatefulWidget {
  const _ShortcutTile({required this.shortcut});

  static bool narrowIn(BuildContext context) =>
      MediaQuery.sizeOf(context).width < desktopBreakpoint;

  /// Lower in a narrow window.
  static double heightIn(BuildContext context) => narrowIn(context) ? 56 : 64;

  final Shortcut shortcut;

  @override
  ConsumerState<_ShortcutTile> createState() => _ShortcutTileState();
}

class _ShortcutTileState extends ConsumerState<_ShortcutTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final shortcut = widget.shortcut;
    final notHere = shortcut.notHere;
    final play = notHere == null ? shortcut.play : null;
    final narrow = _ShortcutTile.narrowIn(context);
    final height = _ShortcutTile.heightIn(context);
    final tile = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered ? colors.selected : colors.raised,
        borderRadius: BorderRadius.circular(Radii.cover),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            if (shortcut.open case final open?) {
              open(context);
              return;
            }
            ArtTakeoff.from(context);
            openPlace(ref, shortcut.place);
          },
          child: SizedBox(
            height: height,
            child: Row(
              children: [
                if (shortcut.picture case final picture?)
                  picture(height)
                else if (shortcut.art is MosaicArt)
                  CollectionArtView(art: shortcut.art, size: height)
                else
                  ArtTakeoff(
                    size: height,
                    circle: shortcut.art is PhotoArt,
                    tag: shortcut.place,
                    picture: (size, standIn) => CollectionArtView(
                      art: shortcut.art,
                      size: size,
                      standIn: standIn,
                    ),
                  ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Text(
                    shortcut.title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: notHere == null ? null : colors.textMuted,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Grayed out, the mark its tracks have, saying why.
                if (notHere != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                    child: AvailabilityMark(
                      Availability.notDownloaded,
                      explanation: notHere,
                    ),
                  )
                // On a phone, with no pointer to bring it up and little
                // room, a shortcut opens; the page has the play button.
                else if (play != null && !narrow)
                  AnimatedOpacity(
                    opacity: _hovered ? 1 : 0,
                    duration: Motion.reduced(context)
                        ? Duration.zero
                        : Motion.hover,
                    child: Padding(
                      padding: const EdgeInsets.only(right: Space.sm),
                      child: PlayButton(
                        size: 36,
                        tooltip: 'Play ${shortcut.title}',
                        onPressed: play,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: Space.sm),
              ],
            ),
          ),
        ),
      ),
    );
    return switch (shortcut.drag) {
      final drag? => PlayableDrag(playable: drag, child: tile),
      null => tile,
    };
  }
}
