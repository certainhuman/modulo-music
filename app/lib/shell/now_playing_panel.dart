import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/queue_view.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// Where the panels at the desktop's right have room, and how wide they are.
abstract final class DesktopPanels {
  /// The window width from which they open; below, the page has the room.
  static const from = 1100.0;

  /// How wide they are until their edge is dragged, and again once it is
  /// double-clicked.
  static const standardWidth = 340.0;

  /// As narrow as their headings and rows still fit.
  static const narrowest = 280.0;
  static const widest = 560.0;

  /// The least the page beside them keeps as they widen: a phone's width,
  /// which every page fits. In a window too narrow for that they are still
  /// [narrowest].
  static const pageLeast = 400.0;

  /// How much one press of an arrow key on their edge widens or narrows
  /// them.
  static const step = 16.0;

  /// How wide they are with [chosen] wanted, where [room] is what they and
  /// the page beside them share: as wide as leaves the page [pageLeast], at
  /// most.
  static double widthIn(double chosen, {required double room}) =>
      chosen.clamp(narrowest, mostIn(room));

  /// The widest they go where [room] is what they and the page share.
  static double mostIn(double room) =>
      (room - pageLeast).clamp(narrowest, widest);
}

/// What can be open at the desktop's right, in the order they stack there
/// and their buttons are in the player bar.
enum RightPanel {
  lyrics('Lyrics'),
  queue('Up next'),

  /// Who listens along with this device, or whose music it listens to.
  party('Listen party'),

  /// The account's devices, to move the music between and to control.
  devices('Devices');

  const RightPanel(this.title);

  final String title;
}

/// Which panels are open at the right, as left on this device: any of
/// them, together.
class RightPanelsNotifier extends Notifier<Set<RightPanel>> {
  static const _key = 'right_panels';

  /// Where one at most was open, before several could be: its name.
  static const _oldKey = 'right_panel';

  /// None for a name no longer one of them, as the Now playing panel's,
  /// which there was once.
  @override
  Set<RightPanel> build() {
    final preferences = ref.read(sharedPreferencesProvider);
    final names =
        preferences.getStringList(_key) ?? [?preferences.getString(_oldKey)];
    final byName = RightPanel.values.asNameMap();
    return Set.unmodifiable({for (final name in names) ?byName[name]});
  }

  /// Opens [panel], or closes it if it is open.
  void toggle(RightPanel panel) =>
      state.contains(panel) ? close(panel) : _set({...state, panel});

  void show(RightPanel panel) {
    if (!state.contains(panel)) _set({...state, panel});
  }

  void close(RightPanel panel) {
    if (state.contains(panel)) _set(state.difference({panel}));
  }

  void _set(Set<RightPanel> panels) {
    state = Set.unmodifiable(panels);
    final preferences = ref.read(sharedPreferencesProvider);
    unawaited(
      preferences.setStringList(_key, [
        for (final panel in RightPanel.values)
          if (panels.contains(panel)) panel.name,
      ]),
    );
    unawaited(preferences.remove(_oldKey));
  }
}

final rightPanelsProvider =
    NotifierProvider<RightPanelsNotifier, Set<RightPanel>>(
      RightPanelsNotifier.new,
    );

/// Whether Up next shows at the right only for what is being dragged: a
/// drag opened it there, rather than its button, and it goes once the drag
/// is over.
final upNextForDragProvider = NotifierProvider<UpNextForDrag, bool>(
  UpNextForDrag.new,
);

class UpNextForDrag extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool shown) => state = shown;
}

/// The panels showing at the right where a window is wide enough for them,
/// in their order: those open, and Up next while a drag has it open.
final shownRightPanelsProvider = Provider<List<RightPanel>>((ref) {
  final open = ref.watch(rightPanelsProvider);
  final forDrag = ref.watch(upNextForDragProvider);
  return [
    for (final panel in RightPanel.values)
      if (open.contains(panel) || panel == RightPanel.queue && forDrag) panel,
  ];
});

/// How much of the height that Lyrics and Up next share is Lyrics', where
/// both are open, as left on this device.
class LyricsShareNotifier extends Notifier<double> {
  static const _key = 'right_panels_lyrics_share';

  /// The least either has.
  static const least = 0.2;

  /// Up next has the more of it at first, as its heading and what plays
  /// take some of what it has.
  @override
  double build() => (ref.read(sharedPreferencesProvider).getDouble(_key) ?? 0.4)
      .clamp(least, 1 - least);

  /// Gives Lyrics [share], kept for next time only once [keep]: as the gap
  /// between them is let go, not with each move of it.
  void set(double share, {bool keep = true}) {
    state = share.clamp(least, 1 - least);
    if (keep) {
      unawaited(ref.read(sharedPreferencesProvider).setDouble(_key, state));
    }
  }
}

final lyricsShareProvider = NotifierProvider<LyricsShareNotifier, double>(
  LyricsShareNotifier.new,
);

/// How wide the panels at the right are wanted, as their edge was last left
/// on this device. A window too narrow for it has them narrower, for the
/// page: see [DesktopPanels.widthIn].
class SidePanelsWidthNotifier extends Notifier<double> {
  static const _key = 'right_panels_width';

  @override
  double build() =>
      (ref.read(sharedPreferencesProvider).getDouble(_key) ??
              DesktopPanels.standardWidth)
          .clamp(DesktopPanels.narrowest, DesktopPanels.widest);

  /// Makes them [width] wide, kept for next time only once [keep]: as their
  /// edge is let go, not with each move of it.
  void set(double width, {bool keep = true}) {
    state = width.clamp(DesktopPanels.narrowest, DesktopPanels.widest);
    if (keep) {
      unawaited(ref.read(sharedPreferencesProvider).setDouble(_key, state));
    }
  }

  /// Back to [DesktopPanels.standardWidth], and to whatever that is later.
  void reset() {
    state = DesktopPanels.standardWidth;
    unawaited(ref.read(sharedPreferencesProvider).remove(_key));
  }
}

final sidePanelsWidthProvider =
    NotifierProvider<SidePanelsWidthNotifier, double>(
      SidePanelsWidthNotifier.new,
    );

/// Between two panels in the stack.
const _gap = Space.sm;

/// How tall Devices and the listen party are, with their headings, where
/// there is the room: about what they hold, past which they scroll.
double _wants(RightPanel panel, {required bool inParty}) => switch (panel) {
  RightPanel.devices => 388,
  RightPanel.party => inParty ? 320 : 200,
  _ => double.infinity,
};

/// The least they are, where they make room for others: Devices closes up
/// around this device and two others.
double _least(RightPanel panel) => switch (panel) {
  RightPanel.devices => 272,
  RightPanel.party => 140,
  _ => 0,
};

/// How tall each of [panels] is in [height], with a gap between each two.
/// Devices and the listen party are as tall as they want to be where Lyrics
/// or Up next is there too, together two fifths of it at most, though no
/// less than their least; Lyrics and Up next share the rest, [share] of it
/// Lyrics'. With neither of those, the last takes what the others leave.
@visibleForTesting
Map<RightPanel, double> stackHeights(
  List<RightPanel> panels,
  double height, {
  required double share,
  bool inParty = false,
}) {
  if (panels.isEmpty) return const {};
  final room = math.max(0.0, height - _gap * (panels.length - 1));
  final sharing = [
    for (final panel in panels)
      if (panel == RightPanel.lyrics || panel == RightPanel.queue) panel,
  ];
  final fixed = [
    for (final panel in panels)
      if (!sharing.contains(panel)) panel,
  ];
  final wanted = {
    for (final panel in fixed) panel: _wants(panel, inParty: inParty),
  };
  final least = {for (final panel in fixed) panel: _least(panel)};
  double sum(Map<RightPanel, double> each) =>
      each.values.fold(0.0, (sum, one) => sum + one);
  final most = sharing.isEmpty ? room : math.max(sum(least), room * 0.4);
  // Each the same part of the way from its least to what it wants.
  final over = sum(wanted) - sum(least);
  final along = sum(wanted) <= most || over <= 0
      ? 1.0
      : ((most - sum(least)) / over).clamp(0.0, 1.0);
  final heights = {
    for (final panel in fixed)
      panel: (least[panel]! + (wanted[panel]! - least[panel]!) * along)
          .floorToDouble(),
  };
  final left = room - heights.values.fold(0.0, (sum, each) => sum + each);
  if (sharing.length == 2) {
    final lyrics = (left * share).roundToDouble();
    heights[RightPanel.lyrics] = lyrics;
    heights[RightPanel.queue] = left - lyrics;
  } else if (sharing.length == 1) {
    heights[sharing.single] = left;
  } else {
    heights[fixed.last] = heights[fixed.last]! + left;
  }
  return heights;
}

/// The panels at the desktop's right, one under another in their order,
/// each a card of its own: Lyrics and Up next share the height between
/// them, and the gap between those two drags to give one more of it;
/// Devices and the listen party keep what they need. Each opens and closes
/// in its place, the others making room or taking it back.
class SidePanels extends ConsumerStatefulWidget {
  const SidePanels({super.key, required this.panels, this.ownTitleBar = false});

  /// What shows, in order.
  final List<RightPanel> panels;

  /// Whether the app has the window's title bar, whose buttons are then
  /// over the first's corner: its heading keeps room for them, and each
  /// panel is hidden by a button at the start of its heading rather than
  /// closed by a cross at its end, the only cross in the corner being the
  /// window's.
  final bool ownTitleBar;

  @override
  ConsumerState<SidePanels> createState() => _SidePanelsState();
}

class _SidePanelsState extends ConsumerState<SidePanels>
    with SingleTickerProviderStateMixin {
  late final _change = AnimationController(
    vsync: this,
    duration: Motion.page,
    value: 1,
  );

  /// What each took of the height, its gap above included, as the change
  /// under way set off; and in the frame drawn last.
  var _from = <RightPanel, double>{};
  var _drawn = <RightPanel, double>{};

  /// How tall each was last as it showed, for one closing to keep.
  final _heights = <RightPanel, double>{};

  /// Where each was first, before the change, for one closing to keep its
  /// gap above.
  var _firstBefore = <RightPanel>{};

  bool _gripHovered = false;
  bool _gripHeld = false;

  @override
  void didUpdateWidget(covariant SidePanels old) {
    super.didUpdateWidget(old);
    if (listEquals(old.panels, widget.panels)) return;
    _from = Map.of(_drawn);
    _firstBefore = {?old.panels.firstOrNull};
    if (Motion.reduced(context)) {
      _change.value = 1;
    } else {
      unawaited(_change.forward(from: 0));
    }
  }

  @override
  void dispose() {
    _change.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inParty = ref.watch(
      partyProvider.select((party) => party.party != null),
    );
    final byHand = ref.watch(lyricsShareProvider);
    // Opened for a drag, Up next has the larger part, to drop into.
    final forDrag =
        ref.watch(upNextForDragProvider) &&
        !ref.watch(rightPanelsProvider).contains(RightPanel.queue);
    final share = forDrag ? math.min(byHand, 0.3) : byHand;
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: _change,
        builder: (context, _) =>
            _stack(context, constraints.maxHeight, share, inParty),
      ),
    );
  }

  Widget _stack(
    BuildContext context,
    double height,
    double share,
    bool inParty,
  ) {
    final panels = widget.panels;
    final heights = stackHeights(
      panels,
      height,
      share: share,
      inParty: inParty,
    );
    _heights.addAll(heights);
    final to = {
      for (final (at, panel) in panels.indexed)
        panel: heights[panel]! + (at == 0 ? 0 : _gap),
    };
    final moving = _change.value < 1;
    final t = Motion.leave.transform(_change.value);
    final all = [
      for (final panel in RightPanel.values)
        if (to.containsKey(panel) || moving && (_from[panel] ?? 0) > 0) panel,
    ];
    final slots = {
      for (final panel in all)
        panel: moving
            ? lerpDouble(_from[panel] ?? 0, to[panel] ?? 0, t)!
            : to[panel]!,
    };
    _drawn = slots;
    final children = <Widget>[];
    var top = 0.0;
    double? gripAt;
    for (final panel in all) {
      final slot = slots[panel]!;
      final shows = to.containsKey(panel);
      final first = shows
          ? panels.first == panel
          : _firstBefore.contains(panel);
      final above = first ? 0.0 : _gap;
      final card = math.max(0.0, slot - above);
      final full = heights[panel] ?? _heights[panel] ?? card;
      final opacity = !moving
          ? 1.0
          : shows && (_from[panel] ?? 0) == 0
          ? t
          : !shows
          ? 1 - t
          : 1.0;
      if (panel == RightPanel.queue &&
          !moving &&
          to.containsKey(RightPanel.lyrics)) {
        gripAt = top;
      }
      children.add(
        Positioned(
          key: ValueKey(panel),
          top: top + above,
          left: 0,
          right: 0,
          height: card,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: IgnorePointer(
              ignoring: !shows,
              child: ExcludeSemantics(
                excluding: !shows,
                child: Material(
                  color: ModuloColors.of(context).panel,
                  borderRadius: BorderRadius.circular(Radii.panel),
                  clipBehavior: Clip.antiAlias,
                  // Laid out as tall as it is once open, and cut off while
                  // it gets there: nothing in it moves.
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: full,
                    maxHeight: full,
                    child: _Panel(
                      panel: panel,
                      hideAtStart: widget.ownTitleBar,
                      // The window's buttons over the corner of the first.
                      endRoom: widget.ownTitleBar && first
                          ? SeamlessButtons.fromPanelEnd(
                              ref.watch(windowButtonsProvider).appEnd.length,
                            )
                          : 0,
                      // Its heading in line with the window's buttons.
                      top: widget.ownTitleBar && first ? Space.xs : Space.sm,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      top += slot;
    }
    if (gripAt != null) {
      final lyrics = heights[RightPanel.lyrics]!;
      final both = lyrics + heights[RightPanel.queue]!;
      children.add(
        Positioned(
          key: const ValueKey('grip'),
          top: gripAt,
          left: 0,
          right: 0,
          height: _gap,
          child: _Grip(
            lit: _gripHovered || _gripHeld,
            onHover: (hovered) => setState(() => _gripHovered = hovered),
            onStart: () => setState(() => _gripHeld = true),
            onMove: (by) => ref
                .read(lyricsShareProvider.notifier)
                .set(
                  (ref.read(lyricsShareProvider) * both + by) / both,
                  keep: false,
                ),
            onEnd: () {
              setState(() => _gripHeld = false);
              final share = ref.read(lyricsShareProvider);
              ref.read(lyricsShareProvider.notifier).set(share);
            },
          ),
        ),
      );
    }
    return Stack(clipBehavior: Clip.hardEdge, children: children);
  }
}

/// The gap between Lyrics and Up next, which drags to give one of them
/// more of the height they share: lit while pointed at or held. Only for a
/// pointer; each panel works as well however much it has.
class _Grip extends StatelessWidget {
  const _Grip({
    required this.lit,
    required this.onHover,
    required this.onStart,
    required this.onMove,
    required this.onEnd,
  });

  final bool lit;
  final ValueChanged<bool> onHover;
  final VoidCallback onStart;
  final ValueChanged<double> onMove;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => onStart(),
        onVerticalDragUpdate: (details) => onMove(details.delta.dy),
        onVerticalDragEnd: (_) => onEnd(),
        onVerticalDragCancel: onEnd,
        child: Center(
          child: AnimatedOpacity(
            duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
            opacity: lit ? 1 : 0,
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: ModuloColors.of(context).accent,
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// One of the panels at the desktop's right: its heading, and the whole
/// queue, the lyrics, the devices or the listen party under it.
class _Panel extends ConsumerWidget {
  const _Panel({
    required this.panel,
    required this.hideAtStart,
    required this.endRoom,
    required this.top,
  });

  final RightPanel panel;

  /// Hidden by a button at the start of its heading, pointing where it
  /// goes, rather than closed by a cross at the end: see
  /// [SidePanels.ownTitleBar].
  final bool hideAtStart;

  /// Left at the end of its heading, for what sits over its corner.
  final double endRoom;

  /// Above its heading.
  final double top;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final playing = ref.watch(
      playbackProvider.select((state) => state.current != null),
    );
    void close() => ref.read(rightPanelsProvider.notifier).close(panel);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Where the app has the window's title bar, what is not pressed on
        // the heading moves the window: the heading's words too.
        WindowDragArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              hideAtStart ? Space.xs : Space.lg,
              top,
              Space.xs + endRoom,
              0,
            ),
            child: Row(
              children: [
                if (hideAtStart)
                  IconButton(
                    tooltip: 'Hide ${panel.title}',
                    icon: const Icon(Icons.last_page),
                    onPressed: close,
                  ),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: IgnorePointer(
                      child: Text(
                        panel.title,
                        style: theme.textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                if (!hideAtStart)
                  IconButton(
                    tooltip: 'Close ${panel.title}',
                    icon: const Icon(Icons.close),
                    onPressed: close,
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: switch (panel) {
            // Whatever plays, and with nothing playing: what another
            // device has can be brought here. The volume of the one
            // controlled is in the player bar under it.
            RightPanel.devices => const DevicesList(volume: false),
            RightPanel.party => const PartyList(),
            _ when !playing => Center(
              child: Text('Nothing playing', style: theme.textTheme.bodySmall),
            ),
            RightPanel.queue => const QueueView(spread: true),
            RightPanel.lyrics => const LyricsView(),
          },
        ),
      ],
    );
  }
}

/// The buttons in the player bar that open the panels, and close them.
class PanelButton extends ConsumerWidget {
  const PanelButton({super.key, required this.panel, required this.icon});

  final RightPanel panel;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(rightPanelsProvider).contains(panel);
    final colors = ModuloColors.of(context);
    return IconButton(
      tooltip: panel.title,
      isSelected: open,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: colors.textSecondary,
      selectedIcon: Icon(icon, color: colors.accent),
      icon: Icon(icon),
      onPressed: () => ref.read(rightPanelsProvider.notifier).toggle(panel),
    );
  }
}
