import 'dart:math' as math;

import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/song_pick.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/theme/breakpoints.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/settling_width.dart';
import 'package:modulo/widgets/skeleton.dart';

/// What starts a track's row: its number on the album, or its cover.
sealed class TrackLeading {
  const TrackLeading();
}

/// The track's number, for rows on its own album's page.
final class TrackNumber extends TrackLeading {
  const TrackNumber(this.number);

  final int number;
}

/// A small cover, for rows away from the album: favorites, playlists,
/// search, the queue.
final class TrackCover extends TrackLeading {
  const TrackCover(this.art);

  final ArtSource? art;

  /// How wide it is shown.
  static const size = 44.0;
}

/// What is on a row's cover while its track plays or is readied: [child],
/// in its middle. Given to the cover as its overlay, so it is the cover's
/// size and shape; the cover itself is darkened under it, by
/// [CoverShade].
class CoverMark extends StatelessWidget {
  const CoverMark({super.key, required this.child});

  final Widget child;

  /// How large the mark of what is playing is on a cover [cover] across:
  /// most of it, so that it reads at a glance down a list of covers.
  static double playing(double cover) => (cover * 0.72).roundToDouble();

  @override
  Widget build(BuildContext context) => Center(child: child);
}

/// Whether the pointer is over the row a widget is in. Rows hide what is
/// only wanted when pointed at, such as the heart of a track that is not a
/// favorite; outside a row, or on a touch screen, everything shows.
class RowHover extends InheritedNotifier<ValueNotifier<bool>> {
  const RowHover({super.key, required super.notifier, required super.child});

  /// `null` outside a row.
  static bool? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RowHover>()?.notifier?.value;
}

/// Shows [child] only while its row is pointed at, or it has the
/// keyboard's focus, unless [always].
class RevealOnRowHover extends StatefulWidget {
  const RevealOnRowHover({super.key, required this.child, this.always = false});

  final Widget child;
  final bool always;

  @override
  State<RevealOnRowHover> createState() => _RevealOnRowHoverState();
}

class _RevealOnRowHoverState extends State<RevealOnRowHover> {
  final _node = FocusNode(canRequestFocus: false, skipTraversal: true);
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    // Asked afresh whenever the focus moves: a menu opened from it had the
    // focus inside it, and its rows go without saying they lost it.
    FocusManager.instance.addListener(_focusMoved);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusMoved);
    _node.dispose();
    super.dispose();
  }

  void _focusMoved() {
    final focused = _node.hasFocus;
    if (focused != _focused && mounted) setState(() => _focused = focused);
  }

  @override
  Widget build(BuildContext context) {
    final hovered = RowHover.of(context);
    // Narrow windows are usually touch screens, with nothing to hover.
    final narrow = MediaQuery.sizeOf(context).width < desktopBreakpoint;
    final shown =
        widget.always || _focused || hovered == null || hovered || narrow;
    // Still there when hidden: a keyboard or screen reader can reach it.
    // Kept in what assistive technology is told about, too, rather than
    // added as the pointer arrives, which made the framework send updates
    // the desktop engines refuse.
    return Focus(
      focusNode: _node,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: const Duration(milliseconds: 120),
        alwaysIncludeSemantics: true,
        child: widget.child,
      ),
    );
  }
}

/// One track in a list, the same everywhere: on its album's page, in
/// favorites and playlists, in search results and the queue.
///
/// Built on a [ListTile], so a track that cannot be played now is grayed
/// out ([enabled]) and the one playing stands out ([current]).
class TrackRow extends StatefulWidget {
  const TrackRow({
    super.key,
    required this.title,
    required this.leading,
    this.subtitle,
    this.current = false,
    this.playing = false,
    this.enabled = true,
    this.status,
    this.format,
    this.duration,
    this.availability,
    this.mark,
    this.progress,
    this.favorite,
    this.menu,
    this.contextMenu,
    this.handle,
    this.onTap,
    this.busy = false,
    this.busyLabel,
    this.album,
    this.wideSubtitle,
    this.drag,
    this.pick,
    this.plays,
    this.orderedByPlays = false,
    this.endIsCount = false,
    this.menuArt,
    this.menuDetail,
  });

  final String title;
  final TrackLeading leading;

  /// What the row is picked up as, with a pointer in a window, to drop on a
  /// device or on what to do with it.
  final Playable? drag;

  /// What names the row among the others of its list, where several can
  /// be picked there to be carried together (see [SongPicking]).
  final Object? pick;

  /// Who made it, its album, or why it cannot be played.
  final Widget? subtitle;

  /// Whether it is the track the player has.
  final bool current;

  /// Whether the player is playing it, rather than paused on it.
  final bool playing;
  final bool enabled;

  /// A word on its audio: what is under way, such as "Getting audio", or
  /// why it cannot be played.
  final String? status;

  /// Its audio's format, such as "FLAC", where [status] has nothing to say.
  /// Not on a phone, where rows are short of room: there it is only in what
  /// its availability mark says.
  final String? format;

  /// How long it is, as shown.
  final String? duration;

  /// Where its audio is: streamed, on the server, or downloaded.
  final Availability? availability;

  /// What stands in place of the [availability] mark while something more
  /// is under way, such as how looking for better audio is going.
  final Widget? mark;

  /// How far what is under way has got, in place of the status words
  /// where there is room for it: not on a phone.
  final Widget? progress;

  /// The heart, for tracks that can be favorites.
  final Widget? favorite;

  /// The button at the end of the row that opens its menu.
  final Widget? menu;

  /// The same entries, for a right click or a long press on the row.
  final MenuEntries? contextMenu;

  /// What the row is dragged by, where rows can be reordered.
  final Widget? handle;
  final VoidCallback? onTap;

  /// Whether it is being readied to play, as a search result is.
  final bool busy;

  /// What is under way while [busy], for screen readers.
  final String? busyLabel;

  /// The album it is on, as a column of its own on a wide screen, for rows
  /// away from it: songs, favorites, playlists.
  final Widget? album;

  /// The subtitle when [album] has a column: who made it, without the album.
  final Widget? wideSubtitle;

  /// How often the person played it, as a column of its own on a wide
  /// screen, under [TrackListHeader]'s "Plays": empty for a song never
  /// played, and `null` where the list has no such column.
  final String? plays;

  /// Whether the list it is in is ordered by [plays]: they are then what
  /// the list is about, and set in the color of its names rather than the
  /// quiet gray they have beside an album's songs.
  final bool orderedByPlays;

  /// Whether what stands where its length would, [duration], is a count
  /// the list is about, as of plays among someone's most played: set in
  /// the color of its name rather than the gray of a length.
  final bool endIsCount;

  /// The cover its menu is headed with on a phone, for a row that starts
  /// with a number rather than a cover.
  final ArtSource? menuArt;

  /// What its menu says under its name on a phone, after [subtitle]: how
  /// often it was played.
  final Widget? menuDetail;

  /// The width from which [album] and [plays] have a column.
  static const columnsFrom = 900.0;

  /// How wide the [plays] column is.
  static const playsWidth = 56.0;

  /// How wide a row's [mark] or [availability] is: as wide as the widest,
  /// an upgrade's, so that every row's columns line up whichever it has.
  static const markWidth = 22.0;

  /// The album column's share of a row's width.
  static const albumShare = 0.28;

  @override
  State<TrackRow> createState() => _TrackRowState();
}

class _TrackRowState extends State<TrackRow> {
  final _hovered = ValueNotifier(false);

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  /// [mark], centered in the room every row keeps for one, then its gap.
  Widget _markSlot(Widget mark) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: SizedBox(
      width: TrackRow.markWidth,
      child: Center(child: mark),
    ),
  );

  Widget _leading(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final current = widget.current;
    return switch (widget.leading) {
      TrackNumber(:final number) => SizedBox(
        width: 28,
        child: Center(
          child: widget.busy
              ? SmallSpinner(size: 18, label: widget.busyLabel)
              : current
              ? PlayingMark(playing: widget.playing)
              : ValueListenableBuilder(
                  valueListenable: _hovered,
                  builder: (context, hovered, _) =>
                      hovered && widget.enabled && widget.onTap != null
                      ? const Icon(Icons.play_arrow_rounded, size: 20)
                      : Text(
                          '$number',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.textSecondary,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                ),
        ),
      ),
      TrackCover(:final art) => _whole(
        TrackCover.size * SetLarge.of(context),
        ArtImage(
          source: art,
          // Larger where the row's text is, as in a wide window's player.
          size: TrackCover.size * SetLarge.of(context),
          icon: Icons.music_note,
          shaded: widget.busy || current,
          overlay: widget.busy
              ? CoverMark(
                  child: SmallSpinner(size: 18, label: widget.busyLabel),
                )
              : current
              ? CoverMark(
                  child: PlayingMark(
                    playing: widget.playing,
                    size: CoverMark.playing(
                      TrackCover.size * SetLarge.of(context),
                    ),
                  ),
                )
              : null,
        ),
      ),
    };
  }

  /// How tall a list tile lets what leads it be, as close together as
  /// these are: anything taller it squeezes.
  static const _leadingLimit = 48.0;

  /// A [cover] that is [size] across, all of it: set large it is taller
  /// than a tile allows, so it is given the tile's limit to lay out in and
  /// drawn past it, the tile being made tall enough for it (see
  /// [_tileHeight]).
  static Widget _whole(double size, Widget cover) => size <= _leadingLimit
      ? cover
      : SizedBox(
          width: size,
          height: _leadingLimit,
          child: OverflowBox(minHeight: size, maxHeight: size, child: cover),
        );

  /// How tall the row is at least, where its cover is set larger than a
  /// tile allows: the cover, with as much over and under it as the rest
  /// of the row is larger by. `null` where the tile's own height does.
  double? _tileHeight(BuildContext context) {
    if (widget.leading is! TrackCover) return null;
    final large = SetLarge.of(context);
    final size = TrackCover.size * large;
    return size <= _leadingLimit ? null : size + 10 * large;
  }

  /// What the tile keeps over and under its words for the row to be as
  /// tall as [_tileHeight] says: with words this large a tile is as tall
  /// as they are and what it keeps around them, whatever height it is
  /// asked for. `null` where the tile's own does.
  double? _tileRoom(BuildContext context) {
    final height = _tileHeight(context);
    if (height == null) return null;
    final tile = ListTileTheme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: ' ', style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final words =
        line(tile.titleTextStyle) +
        (widget.subtitle == null ? 0 : line(tile.subtitleTextStyle));
    return math.max(tile.minVerticalPadding ?? 4, (height - words) / 2);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final contextMenu = widget.contextMenu;
    // Made as a menu opens.
    MenuSubject subject() => MenuSubject(
      title: widget.title,
      detail: switch ((widget.subtitle, widget.menuDetail)) {
        (final subtitle?, final more?) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [subtitle, more],
        ),
        (final subtitle, final more) => subtitle ?? more,
      },
      art: switch (widget.leading) {
        TrackCover(:final art) => ArtImage(
          source: art,
          size: 44,
          icon: Icons.music_note,
        ),
        TrackNumber() => switch (widget.menuArt) {
          final art? => ArtImage(source: art, size: 44, icon: Icons.music_note),
          null => null,
        },
      },
    );
    // On a phone, holding a row opens its menu, which then has the devices
    // it can play on at its top.
    final playOn = widget.enabled && isPhone(context) ? widget.drag : null;
    final openMenu = contextMenu == null
        ? null
        : () => showMenuAt(
            context,
            centerOf(context),
            contextMenu,
            subject: subject(),
            top: playOn == null ? null : PlayOnRow(playable: playOn),
          );
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: widget.enabled ? colors.textSecondary : colors.textMuted,
      fontFeatures: tabularFigures,
    );
    // Picked with others of its list, in a window: Ctrl-click picks it or
    // lets it go, and Shift-click picks those up to it too. A click alone
    // plays from it, as ever, and lets them go.
    final key = widget.pick;
    final pick = key == null || isPhone(context)
        ? null
        : SongPick.maybeOf(context);
    final picked = pick != null && pick.isPicked(key!);
    final onTap = pick == null
        ? widget.onTap
        : () {
            final keyboard = HardwareKeyboard.instance;
            final adding = keyboard.isControlPressed || keyboard.isMetaPressed;
            if (keyboard.isShiftPressed) {
              pick.pickTo(key!);
            } else if (adding) {
              pick.toggle(key!);
            } else {
              pick.clear();
              widget.onTap?.call();
            }
          };
    final pickedColor = picked ? colors.accent.withValues(alpha: 0.18) : null;
    Widget row = MouseRegion(
      onEnter: (_) => _hovered.value = true,
      onExit: (_) => _hovered.value = false,
      child: RowHover(
        notifier: _hovered,
        // Outside the tile, so a track that cannot be played now still has
        // its menu: going to its artist, finding better audio.
        // And from the keyboard, as on Windows, once the row has its focus.
        child: CallbackShortcuts(
          bindings: {
            if (openMenu != null)
              for (final key in contextMenuKeys) key: openMenu,
          },
          child: GestureDetector(
            onSecondaryTapUp: contextMenu == null
                ? null
                : (details) => showMenuAt(
                    context,
                    details.globalPosition,
                    contextMenu,
                    subject: subject(),
                  ),
            // Held, a row that can be played is the tile's to answer, so that
            // assistive technology hears of it with the rest of the row: on a
            // phone it has no button for its menu.
            onLongPress: widget.enabled ? null : openMenu,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // In columns, under the heads of a track list's columns, each
                // part has the same width in every row.
                final columns =
                    widget.album != null &&
                    settledWidth(context, constraints.maxWidth) >=
                        TrackRow.columnsFrom;
                // Its plays have a column from the same width, whether or
                // not it has an album's too.
                final wide =
                    settledWidth(context, constraints.maxWidth) >=
                    TrackRow.columnsFrom;
                final plays = wide ? widget.plays : null;
                final phone = isPhone(context);
                final status = widget.status ?? (phone ? null : widget.format);
                final progress = phone ? null : widget.progress;
                final statusText =
                    progress ??
                    (status == null || status.isEmpty
                        ? null
                        : Text(
                            status,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: widget.enabled
                                  ? colors.textSecondary
                                  : colors.textMuted,
                            ),
                          ));
                return ListTile(
                  enabled: widget.enabled,
                  selected: widget.current,
                  tileColor: pickedColor,
                  selectedTileColor: pickedColor,
                  // Close together, as a track list is read down.
                  visualDensity: const VisualDensity(vertical: -2),
                  minTileHeight: _tileHeight(context),
                  minVerticalPadding: _tileRoom(context),
                  leading: _leading(context),
                  title: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: columns
                      ? (widget.wideSubtitle ?? widget.subtitle)
                      : widget.subtitle,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (columns)
                        SizedBox(
                          width: constraints.maxWidth * TrackRow.albumShare,
                          child: DefaultTextStyle.merge(
                            style: meta,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: widget.album,
                            ),
                          ),
                        ),
                      if (plays != null)
                        SizedBox(
                          width: TrackRow.playsWidth,
                          child: Text(
                            plays,
                            maxLines: 1,
                            textAlign: TextAlign.end,
                            style: meta?.copyWith(
                              color: widget.orderedByPlays && widget.enabled
                                  ? theme.colorScheme.onSurface
                                  : colors.textMuted,
                            ),
                          ),
                        ),
                      if (columns)
                        SizedBox(
                          width: TrackListHeader.statusWidth,
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: statusText,
                          ),
                        )
                      else if (plays != null)
                        // At least as wide in every row, so the counts
                        // before it line up; its words stay by the mark
                        // they are of, and longer ones have their room.
                        ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: TrackListHeader.statusWidth,
                          ),
                          child: Align(
                            alignment: Alignment.centerRight,
                            widthFactor: 1,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: statusText,
                            ),
                          ),
                        )
                      else if (statusText != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: statusText,
                        ),
                      if (widget.mark case final mark?)
                        _markSlot(mark)
                      else if (widget.availability case final availability?)
                        _markSlot(
                          AvailabilityMark(
                            availability,
                            detail: widget.status ?? widget.format,
                          ),
                        ),
                      ?widget.favorite,
                      if (widget.duration case final duration?)
                        ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 40),
                          child: Text(
                            duration,
                            style: widget.endIsCount && widget.enabled
                                ? meta?.copyWith(
                                    color: theme.colorScheme.onSurface,
                                  )
                                : meta,
                            textAlign: TextAlign.end,
                          ),
                        ),
                      ?widget.menu,
                      // On a desktop, waiting to be pointed at, as the heart does.
                      if (widget.handle case final handle?)
                        RevealOnRowHover(child: handle),
                    ],
                  ),
                  onTap: onTap,
                  onLongPress: openMenu,
                );
              },
            ),
          ),
        ),
      ),
    );
    // On a phone its names are plain words, so that a finger meant to play
    // it cannot open an artist's page instead: its menu goes there.
    row = PlainNames(plain: isPhone(context), child: row);
    if (pick != null) {
      row = Semantics(selected: picked ? true : null, child: row);
      // Carried with the others picked, it stays dimmed where it is.
      if (picked && pick.carried) row = Opacity(opacity: 0.4, child: row);
    }
    // Picked up with a pointer; a finger scrolls, and holds for the menu.
    // Picked with others, it carries them all.
    return switch (widget.drag) {
      final drag? when widget.enabled => PlayableDrag(
        playable: (picked ? pick.several : null) ?? drag,
        child: row,
      ),
      _ => row,
    };
  }
}

/// "Disc 2", over the tracks of each disc on an album of more than one.
class DiscHeading extends StatelessWidget {
  const DiscHeading({super.key, required this.disc});

  final int disc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Row(
        children: [
          Icon(
            Icons.album,
            size: 18,
            color: ModuloColors.of(context).textSecondary,
          ),
          const SizedBox(width: 12),
          Text('Disc $disc', style: theme.textTheme.titleSmall),
        ],
      ),
    );
  }
}

/// [items] as rows, with a [DiscHeading] before each disc's first when they
/// are on more than one.
List<Widget> rowsByDisc<T>(
  List<T> items,
  int Function(T item) discOf,
  Widget Function(int index, T item) row,
) {
  final discs = {for (final item in items) discOf(item)};
  final rows = <Widget>[];
  int? disc;
  for (final (index, item) in items.indexed) {
    final itemDisc = discOf(item);
    if (discs.length > 1 && itemDisc != disc) {
      rows.add(DiscHeading(disc: itemDisc));
    }
    disc = itemDisc;
    rows.add(row(index, item));
  }
  return rows;
}

/// Where a row with a cover will be while its track has not come, shaped
/// like the row, and as tall, so nothing moves when it arrives.
class TrackRowStandIn extends StatelessWidget {
  const TrackRowStandIn({super.key});

  @override
  Widget build(BuildContext context) => const Skeleton(
    child: ListTile(
      enabled: false,
      visualDensity: VisualDensity(vertical: -2),
      leading: SkeletonBox(width: TrackCover.size, height: TrackCover.size),
      title: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SkeletonBox(width: 160),
      ),
      subtitle: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SkeletonBox(width: 96, height: 10),
      ),
    ),
  );
}

/// The heads of a track list's columns, on a wide screen: the number, the
/// title, and how long. Nothing on a narrow one, where the rows say it all.
class TrackListHeader extends StatelessWidget {
  const TrackListHeader({
    super.key,
    this.album = false,
    this.handles = false,
    this.plays = false,
    this.playsNamed = true,
  });

  /// Whether the rows under it have an album column and covers, rather
  /// than numbers.
  final bool album;

  /// Whether the rows under it say how often each was played, in a column
  /// of its own from [TrackRow.columnsFrom].
  final bool plays;

  /// Whether "Plays" heads that column: not while the counts are on their
  /// way, nor where none was played. Its room is there all the same, so
  /// nothing moves when it comes.
  final bool playsNamed;

  /// Whether the rows under it have drag handles at their ends.
  final bool handles;

  /// The width of a row's status, in columns.
  static const statusWidth = 72.0;

  /// From the end of the plays to the clock over the lengths, in a list of
  /// numbered rows: the status, the mark with its gap, the heart, and the
  /// lengths less the clock itself, which stands 12 short of their end.
  static const _afterPlays = statusWidth + _markRoom + 40 + 40 - 16 - 12;

  /// A row's mark with its gap.
  static const _markRoom = TrackRow.markWidth + 8;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      color: colors.textSecondary,
    );
    // Laid out wherever the column is, and seen once it is [playsNamed]:
    // on one line, smaller where large text would not fit, so the heads
    // are as high with it as without.
    final playsHeading = SizedBox(
      width: TrackRow.playsWidth,
      child: AnimatedOpacity(
        opacity: playsNamed ? 1 : 0,
        duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
        curve: Motion.enter,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text('Plays', style: style),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = settledWidth(context, constraints.maxWidth);
        if (width < (album ? TrackRow.columnsFrom : 600)) {
          return const SizedBox.shrink();
        }
        return ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Column(
              children: [
                Row(
                  children: [
                    if (album)
                      const SizedBox(width: TrackCover.size)
                    else
                      SizedBox(
                        width: 28,
                        child: Center(child: Text('#', style: style)),
                      ),
                    const SizedBox(width: 12),
                    Expanded(child: Text('Title', style: style)),
                    if (album) ...[
                      SizedBox(
                        width: width * TrackRow.albumShare,
                        child: Text('Album', style: style),
                      ),
                      if (plays) playsHeading,
                      // Over the status and the heart, and with the
                      // plays, which are set to the right, the mark too.
                      SizedBox(
                        width: statusWidth + 40 + (plays ? _markRoom : 0),
                      ),
                      // Over the lengths, then the menu, and the handles.
                      SizedBox(
                        width: 40,
                        child: Icon(
                          Icons.schedule,
                          size: 16,
                          color: colors.textSecondary,
                        ),
                      ),
                      SizedBox(width: handles ? 80 : 40),
                    ] else ...[
                      if (plays && width >= TrackRow.columnsFrom) ...[
                        playsHeading,
                        // Over the status, the mark and the heart.
                        const SizedBox(width: _afterPlays),
                      ],
                      Icon(
                        Icons.schedule,
                        size: 16,
                        color: colors.textSecondary,
                      ),
                      // Over the lengths, before the menu.
                      const SizedBox(width: 52),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                const Divider(),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }
}
