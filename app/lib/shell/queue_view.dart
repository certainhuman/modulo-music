import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/drop_bar.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/queue_deck.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/track_row.dart';

/// Autoplay, in Up next's heading: lit while songs like what played are to
/// follow what is queued, dim while they are not, and pressed to turn it the
/// other way. While a station started by hand plays, it is that station,
/// pressed to stop it.
class AutoplayToggle extends ConsumerWidget {
  const AutoplayToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = accentOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final controller = ref.read(playbackProvider.notifier);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final autoplay = ref.watch(autoplayProvider);
    final radio = station != null && !station.autoplay;
    final on = radio || autoplay;
    final label = radio ? 'Radio' : 'Autoplay';
    final tip = radio
        ? 'Radio based on ${station.title}. Stop it'
        : autoplay
        ? 'Autoplay is on: songs like what you played follow. Turn it off'
        : 'Autoplay is off. Turn it on';
    final ink = on ? accent : colors.textSecondary;
    final chip = AnimatedContainer(
      duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
      height: scaler.scale(24),
      padding: EdgeInsets.symmetric(horizontal: scaler.scale(9)),
      decoration: BoxDecoration(
        color: on ? accent.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: on ? Colors.transparent : colors.selected,
          width: 1.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.radio, size: scaler.scale(13), color: ink),
          SizedBox(width: scaler.scale(5)),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return Tooltip(
      message: tip,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        toggled: radio ? null : autoplay,
        label: radio ? 'Radio based on ${station.title}' : 'Autoplay',
        hint: radio ? 'stop it' : null,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => radio
                ? controller.stopRadio(dropSongs: true)
                : controller.setAutoplay(!autoplay),
            // Taller to touch than it looks.
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: scaler.scale(6)),
              child: chip,
            ),
          ),
        ),
      ),
    );
  }
}

/// Where what was queued by hand ends in Up next: Autoplay, to turn on or
/// off, then a rule; a station started by hand says what it is based on.
/// Before the first song a station added, or after the last where none
/// has yet.
class _AutoplayLine extends ConsumerWidget {
  const _AutoplayLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final station = ref.watch(playbackProvider.select((state) => state.radio));
    final text = station != null && !station.autoplay
        ? 'based on ${station.title}'
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
      // Its words whole where they fit, and the rule on to the end.
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            const AutoplayToggle(),
            if (text != null) ...[
              SizedBox(width: scaler.scale(8)),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.5),
                child: ExcludeSemantics(
                  child: Text(
                    text,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            SizedBox(width: scaler.scale(10)),
            Expanded(child: Container(height: 1, color: colors.selected)),
          ],
        ),
      ),
    );
  }
}

/// What is playing and what plays after it, which can be reordered by
/// dragging, taken out, jumped to, or cleared.
class QueueView extends ConsumerStatefulWidget {
  const QueueView({
    super.key,
    this.bare = false,
    this.spread = false,
    this.heading,
  });

  /// With [bare], what heads what is up next: under the played songs,
  /// which are over it, and going with the list as it scrolls.
  final Widget? heading;

  /// For a mouse: the cards of the played songs stacked behind what plays
  /// show their names, each to be clicked and dragged.
  final bool spread;

  /// With neither the track playing nor a heading of its own over what is
  /// up next: in a wide window's player, which gives it a [heading], beside
  /// the track itself, large. The played songs are over that heading, with
  /// no card for what plays in front of them.
  final bool bare;

  @override
  ConsumerState<QueueView> createState() => _QueueViewState();
}

class _QueueViewState extends ConsumerState<QueueView> {
  /// Joins the list to the deck at its head, which says where the list
  /// comes to rest and what is carried out of it.
  final _pull = DeckPull();

  /// The played songs are part of the list, over what plays: it starts
  /// scrolled to just under them, the stack of them over what plays, and
  /// keeps its place as they come and go.
  DeckScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// Where something dragged in goes, at [at] in the window: before the row
  /// it is over, never before what plays after [start].
  int? _dropTo;

  void _dragOver(Offset at, int start) {
    final queue = ref.read(playbackProvider).queue;
    final to = math.max(start, _pull.placeAt(at.dy) ?? queue.length);
    if (to == _dropTo) return;
    _dropTo = to;
    _pull.carrying.value = DeckCarry(to: to, room: _pull.rowHeight);
    final after = to - 1 < queue.length ? queue[to - 1].track.title : null;
    ref
        .read(dropOverProvider.notifier)
        .over(
          DropOver(
            upNextDropId,
            (playable, {required shift}) => after == null
                ? 'Put ${playable.named} in the queue'
                : 'Put ${playable.named} after "$after"',
          ),
        );
  }

  void _dragLeft() {
    _dropTo = null;
    _pull.carrying.value = null;
    ref.read(dropOverProvider.notifier).left(upNextDropId);
  }

  void _dropped(Playable playable) {
    final to = _dropTo;
    ref.read(dropOverProvider.notifier).left(upNextDropId);
    _dropTo = null;
    if (to == null) {
      _pull.carrying.value = null;
      return;
    }
    // Into the room the rows parted for it.
    final rest = _pull.restOf(to);
    final box = context.findRenderObject();
    if (rest != null && box is RenderBox && box.hasSize) {
      landAt(
        ref,
        Rect.fromCenter(
          center: rest,
          width: box.size.width - 2 * Space.lg,
          height: _pull.rowHeight,
        ),
        upNextDropId,
      );
    } else {
      landOn(context, ref, upNextDropId);
    }
    final read = ProviderScope.containerOf(context, listen: false).read;
    unawaited(
      dropIntoPlayerQueue(read, playable, to).whenComplete(() {
        // The rows are where they are to be already: none of them glides.
        _pull
          ..snap = true
          ..carrying.value = null;
        WidgetsBinding.instance.addPostFrameCallback((_) => _pull.snap = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bare = widget.bare;
    final theme = Theme.of(context);
    final playback = ref.watch(playbackProvider);
    final controller = ref.read(playbackProvider.notifier);
    final current = playback.current;
    final upNext = playback.upNext;
    final start = playback.index + 1;
    // The first of what is next that a station added, while it plays: the
    // line with Autoplay goes over it, or after the last where there is none.
    final fromStation = playback.radio == null
        ? -1
        : upNext.indexWhere((item) => item.fromRadio);
    // Said by that line, where anything follows: not again where nothing
    // is next.
    final follows = playback.radio != null || ref.watch(autoplayProvider);
    // Going to another page from a song's menu puts the player away, where
    // the queue is in it rather than in a panel beside the page.
    final leaving = ModalRoute.of(context) is FullPlayerRoute
        ? () => Navigator.of(context).pop()
        : null;
    if (current != null) {
      _scroll ??= DeckScrollController(
        pull: _pull,
        rest: QueueDeck.restOffset(
          context,
          played: playback.index,
          front: !bare,
          spread: widget.spread,
        ),
      );
    }
    Widget heading(String text, {Widget? action}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          // All the room but the button's, which is so at the end.
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text, style: theme.textTheme.titleMedium),
            ),
          ),
          ?action,
        ],
      ),
    );

    final stack = Stack(
      fit: StackFit.expand,
      children: [
        ReorderableListView.builder(
          scrollController: _scroll,
          // Dragged even where it is too short to scroll, as a list is when it
          // is given no physics: a drag on it is never the player's.
          physics: DeckPhysics(
            _pull,
            parent: bare ? null : const AlwaysScrollableScrollPhysics(),
          ),
          buildDefaultDragHandles: false,
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // What plays as a card, what played stacked behind it; not beside
              // the track set large, which is what plays already.
              if (current != null)
                QueueDeck(
                  leaving: leaving,
                  pull: _pull,
                  spread: widget.spread,
                  front: !bare,
                ),
              if (bare)
                if (widget.heading case final heading?)
                  Padding(
                    // Clear of the played songs over it.
                    padding: EdgeInsets.only(
                      top: playback.index > 0 ? Space.md : 0,
                    ),
                    child: heading,
                  ),
              if (!bare)
                heading(
                  'Up next',
                  action: upNext.isEmpty
                      ? null
                      : OutlinedButton(
                          onPressed: controller.clear,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          child: const Text('Clear'),
                        ),
                ),
              if (upNext.isEmpty && !follows)
                // Out of the way of a played song carried here, which
                // goes where it was.
                ValueListenableBuilder<DeckCarry?>(
                  valueListenable: _pull.carrying,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Text(
                      'Empty. Add songs with Play next, Add to queue '
                      'or Start radio.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  builder: (context, carry, child) {
                    final shown = carry?.to == null
                        ? child!
                        : const SizedBox(width: double.infinity);
                    // An animation of no length cannot be laid out.
                    if (Motion.reduced(context)) return shown;
                    return AnimatedSize(
                      duration: Motion.hover,
                      alignment: Alignment.topCenter,
                      child: shown,
                    );
                  },
                ),
              // Closing as the first of what was next rises to play,
              // so that the rest glide up after it.
              ValueListenableBuilder<double>(
                valueListenable: _pull.gap,
                builder: (context, gap, _) => SizedBox(height: gap),
              ),
            ],
          ),
          // Where one carried out of the deck goes, past the last.
          footer: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // First, so that the line after the rows moves down with them
              // as they part.
              UpNextEnd(pull: _pull),
              if (current != null && fromStation < 0) const _AutoplayLine(),
              // The empty line, with Autoplay off, is under it.
              if (upNext.isEmpty && !follows && current != null)
                const SizedBox(height: Space.sm),
            ],
          ),
          // The line where what a station added begins is a place in the
          // list of its own, which songs are dragged past.
          itemCount: upNext.length + (fromStation < 0 ? 0 : 1),
          // `to` is the place among the rows once the dragged one is lifted
          // out, which is how the controller counts it too.
          onReorderItem: (from, to) {
            if (fromStation < 0) {
              controller.moveInQueue(start + from, start + to);
              return;
            }
            // Where the line is once the dragged one is lifted out.
            final line = from < fromStation ? fromStation - 1 : fromStation;
            controller.moveInQueue(
              start + (from > fromStation ? from - 1 : from),
              start + (to > line ? to - 1 : to),
            );
          },
          itemBuilder: (context, at) {
            if (at == fromStation) {
              return _PartsWith(
                key: const ValueKey(_AutoplayLine),
                pull: _pull,
                index: start + fromStation,
                child: const _AutoplayLine(),
              );
            }
            // The song this place is, past the line where there is one.
            final index = fromStation >= 0 && at > fromStation ? at - 1 : at;
            final item = upNext[index];
            final row = Dismissible(
              key: ObjectKey(item),
              direction: DismissDirection.endToStart,
              background: ColoredBox(
                color: theme.colorScheme.errorContainer,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 24),
                    child: Icon(
                      Icons.remove_circle_outline,
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
              onDismissed: (_) => controller.removeFromQueue(start + index),
              child: UpNextSlot(
                pull: _pull,
                index: start + index,
                child: _QueueTile(
                  item: item,
                  onTap: () => controller.jumpTo(start + index),
                  menu: (context) => [
                    ...queuedSongMenu(context, ref, item, leaving: leaving),
                    const MenuDivider(),
                    MenuAction(
                      'Remove from the queue',
                      () => controller.removeFromQueue(start + index),
                      icon: Icons.remove_circle_outline,
                    ),
                  ],
                  trailing: [
                    IconButton(
                      tooltip: 'Remove from the queue',
                      icon: const Icon(Icons.close),
                      onPressed: () =>
                          controller.removeFromQueue(start + index),
                    ),
                    DragHandle(index: at),
                  ],
                ),
              ),
            );
            return row;
          },
        ),
        // A played song carried out of the deck, as the row it is to be.
        DeckCarryLayer(
          pull: _pull,
          row: (item) => _QueueTile(
            item: item,
            trailing: [
              IconButton(icon: const Icon(Icons.close), onPressed: () {}),
              const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(Icons.drag_handle),
              ),
            ],
          ),
        ),
        // With so many played songs out that what plays is off the
        // foot of the list, a way back to it.
        ValueListenableBuilder<bool>(
          valueListenable: _pull.nowBelow,
          builder: (context, below, _) => below
              ? Positioned(
                  left: 0,
                  right: 0,
                  bottom: Space.md,
                  child: Center(
                    child: FilledButton.tonalIcon(
                      onPressed: _pull.gather,
                      icon: const Icon(Icons.arrow_downward, size: 18),
                      label: const Text('Now playing'),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
    // Something dragged in from a page goes in where it is let go, the rows
    // parting for it as they do for a played song carried out of the deck;
    // held near the list's top or foot, the list scrolls.
    return DragTarget<Playable>(
      onWillAcceptWithDetails: (details) => !details.data.current,
      onMove: (details) => _dragOver(details.offset, start),
      onLeave: (_) => _dragLeft(),
      onAcceptWithDetails: (details) => _dropped(details.data),
      builder: (context, _, _) =>
          DragEdgeScroll(controller: _scroll, builder: (context, _) => stack),
    );
  }
}

/// The line where what a station added begins, among the rows of what is
/// next, at [index] in the queue: it moves down with the rows under it as
/// they part for a song to go in before it.
class _PartsWith extends StatelessWidget {
  const _PartsWith({
    super.key,
    required this.pull,
    required this.index,
    required this.child,
  });

  final DeckPull pull;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DeckCarry?>(
    valueListenable: pull.carrying,
    child: child,
    builder: (context, carry, child) {
      final to = carry?.to;
      return TweenAnimationBuilder<double>(
        tween: Tween(end: to != null && index >= to ? carry!.room : 0),
        duration: pull.snap || Motion.reduced(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (context, by, child) =>
            Transform.translate(offset: Offset(0, by), child: child),
      );
    },
  );
}

class _QueueTile extends ConsumerWidget {
  const _QueueTile({
    required this.item,
    this.onTap,
    this.trailing = const [],
    this.menu,
  });

  final QueueItem item;
  final VoidCallback? onTap;
  final List<Widget> trailing;

  /// Its menu, for a right click or a long press on the row.
  final MenuEntries? menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Without the server, one that needs it waits, grayed as on its album's
    // page, and is passed over; this device's own playback only.
    final waits =
        ref.watch(playbackProvider.select((state) => state.remote == null)) &&
        !ref.watch(onlineProvider) &&
        !ref.watch(
          audioOnDeviceProvider.select((audio) => audio.has(item.track.id)),
        );
    return TrackRow(
      enabled: !waits,
      availability: waits ? Availability.notDownloaded : null,
      leading: TrackCover(item.art),
      title: item.track.title,
      subtitle: Text(
        [
          item.track.artist,
          if (item.albumTitle.isNotEmpty) item.albumTitle,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      menu: trailing.isEmpty
          ? null
          // Set large, as in a wide window's player, a row is its cover
          // and names until it is pointed at.
          : SetLarge.of(context) > 1
          ? RevealOnRowHover(
              child: Row(mainAxisSize: MainAxisSize.min, children: trailing),
            )
          : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      contextMenu: menu,
      onTap: onTap,
    );
  }
}
