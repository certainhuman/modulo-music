import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drop_bar.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/settling_width.dart';

/// While the panels at the right slide in or out, how the width of the page
/// beside them is changing: see [SettlingWidth].
final sidePanelSlidingProvider = Provider<ValueNotifier<WidthChange>>((ref) {
  final sliding = ValueNotifier(WidthChange.none);
  ref.onDispose(sliding.dispose);
  return sliding;
});

/// How the width of the page is changing, as the sidebar folds or unfolds
/// and the panels at the right slide, the two together.
final pageWidthChangeProvider = Provider<ValueNotifier<WidthChange>>((ref) {
  final sidebar = ref.watch(sidebarFoldingProvider);
  final panel = ref.watch(sidePanelSlidingProvider);
  final both = ValueNotifier(WidthChange.none);
  void add() => both.value = WidthChange(
    toCome: sidebar.value.toCome + panel.value.toCome,
    all: sidebar.value.all + panel.value.all,
  );
  sidebar.addListener(add);
  panel.addListener(add);
  ref.onDispose(() {
    sidebar.removeListener(add);
    panel.removeListener(add);
    both.dispose();
  });
  return both;
});

/// Desktop-first chrome: the sidebar with the library, the page in a panel
/// beside it, whichever of the queue, the lyrics, the listen party and the
/// devices are open in a column of panels at the right, and the player bar
/// along the foot.
///
/// Where the app has the window's title bar, there is no strip above them:
/// the panels reach the top of the window, the window's buttons are in the
/// top row of the one at the top right, and the account button is at the
/// top of the sidebar. The gaps between the panels and the empty parts of
/// their top rows move the window.
class DesktopShell extends ConsumerWidget {
  const DesktopShell({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.child,
  });

  final Destination selected;
  final ValueChanged<Destination> onSelected;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final width = MediaQuery.sizeOf(context).width;
    // Below this width the panels wait, leaving the page room; they come
    // back in a wider window.
    final panels = width >= DesktopPanels.from
        ? ref.watch(shownRightPanelsProvider)
        : const <RightPanel>[];
    // Material rather than a plain color: rows' ink shows on it.
    Widget rounded(Widget child) => Material(
      color: colors.panel,
      borderRadius: BorderRadius.circular(Radii.panel),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
    final ownTitleBar = ref.watch(ownWindowButtonsProvider);
    final endButtons = ref.watch(windowButtonsProvider).appEnd.length;
    // The same widgets each frame of the panels' slide, so not built again.
    final sidebar = Sidebar(
      selected: selected,
      onSelected: onSelected,
      account: ownTitleBar,
    );
    final page = SettlingWidth(
      notifier: ref.watch(pageWidthChangeProvider),
      child: child,
    );
    return Scaffold(
      backgroundColor: colors.canvas,
      // Clear of what a phone or tablet keeps for itself at its edges: the
      // status bar, a camera, the gesture bar. A desktop keeps nothing.
      body: Stack(
        children: [
          Positioned.fill(
            child: SafeArea(
              bottom: false,
              child: WindowDragArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.sm,
                    Space.sm,
                    Space.sm,
                    0,
                  ),
                  child: _Sliding(
                    panels: panels,
                    page: ref.read(sidePanelSlidingProvider),
                    builder: (context, shown, at) {
                      final taken = _Sliding._all * Motion.leave.transform(at);
                      // What the top of the page keeps free at its end: for the
                      // account button, or for the window's buttons as far as
                      // they are over the page and not over the panels.
                      final pageRoom = ownTitleBar
                          ? math.max(
                              Space.xl,
                              SeamlessButtons.fromPanelEnd(endButtons) +
                                  Space.md -
                                  taken,
                            )
                          : AccountButton.cornerRoom;
                      final gap = math.min(taken, Space.sm);
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          sidebar,
                          const SizedBox(width: Space.sm),
                          Expanded(
                            child: rounded(
                              Stack(
                                children: [
                                  Positioned.fill(
                                    child: CornerRoom(
                                      room: pageRoom,
                                      child: page,
                                    ),
                                  ),
                                  if (!ownTitleBar)
                                    const Positioned(
                                      top: Space.sm,
                                      right: Space.md,
                                      child: AccountButton(atEnd: true),
                                    ),
                                  // While something is dragged, Up next at
                                  // the page's edge, until it shows.
                                  Positioned(
                                    top: Space.sm,
                                    right: Space.sm,
                                    bottom: Space.sm,
                                    child: UpNextTab(
                                      can:
                                          width >= DesktopPanels.from &&
                                          !panels.contains(RightPanel.queue),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (shown.isNotEmpty) ...[
                            SizedBox(width: gap),
                            // As wide as they are open all the way, in their
                            // place at the window's edge, and cut off at their
                            // own as that moves: nothing in them moves or is
                            // laid out again, and nothing passes under the
                            // window's buttons. They fade in as they open, and
                            // out before they close.
                            SizedBox(
                              width: taken - gap,
                              child: ClipRect(
                                child: OverflowBox(
                                  alignment: AlignmentDirectional.topEnd,
                                  minWidth: _Sliding.width,
                                  maxWidth: _Sliding.width,
                                  child: Opacity(
                                    opacity: _Sliding.shows.transform(at),
                                    child: SidePanels(
                                      panels: shown,
                                      ownTitleBar: ownTitleBar,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      // In this slot rather than in the body so that passing messages
      // appear above the player, not over its controls.
      bottomNavigationBar: const SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [UpgradesNotes(), NowPlayingBar()],
        ),
      ),
    );
  }
}

/// Slides the panels at the right in as the first of [panels] opens and out
/// as the last closes, and tells the page beside them, frame by frame, how
/// its width is changing ([page]: see [SettlingWidth]). [builder] is given
/// the panels to show, which are those going while they slide out, and how
/// far open they are.
class _Sliding extends StatefulWidget {
  const _Sliding({
    required this.panels,
    required this.page,
    required this.builder,
  });

  final List<RightPanel> panels;
  final ValueNotifier<WidthChange> page;

  /// Given how far along it is from closed, at 0, to open, at 1: in time,
  /// not eased.
  final Widget Function(BuildContext context, List<RightPanel> shown, double at)
  builder;

  /// How wide the panels are open.
  static const width = 340.0;

  /// What it takes of the row open, with the gap before it.
  static const _all = width + Space.sm;

  /// How much of what is in it shows, by how far along it is: none while
  /// only a sliver of it is open, and fading over most of the way, slowly
  /// enough to be seen to.
  static const shows = Interval(0.15, 0.8, curve: Curves.easeInOut);

  @override
  State<_Sliding> createState() => _SlidingState();
}

class _SlidingState extends State<_Sliding>
    with SingleTickerProviderStateMixin {
  // As long as the sidebar's movement, and eased as it is.
  late final _open = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: widget.panels.isEmpty ? 0 : 1,
  )..addListener(_tellPage);

  late List<RightPanel> _shown = widget.panels;

  @override
  void initState() {
    super.initState();
    // Over what panels gone mid-way, as the window narrowed to a phone's,
    // last told it.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tellPage();
    });
  }

  /// How far open it is, eased as the sidebar's movement is.
  double get _eased => Motion.leave.transform(_open.value);

  double get _taken => _Sliding._all * _eased;

  /// What it took as it set off.
  late double _from = _taken;

  /// The page narrows as much as the panel widens.
  void _tellPage() {
    final ends = widget.panels.isEmpty ? 0.0 : _Sliding._all;
    final change = _open.value == 0 || _open.value == 1
        ? WidthChange.none
        : WidthChange(toCome: _taken - ends, all: _from - ends);
    if (widget.page.value == change) return;
    // Not while the screen is being built, when the page cannot be built
    // again: just after.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tellPage();
      });
      return;
    }
    widget.page.value = change;
  }

  @override
  void didUpdateWidget(covariant _Sliding old) {
    super.didUpdateWidget(old);
    if (widget.panels.isNotEmpty) _shown = widget.panels;
    // While any is open they stay: what is in them changes.
    if (old.panels.isEmpty == widget.panels.isEmpty) return;
    _from = _taken;
    final to = widget.panels.isEmpty ? 0.0 : 1.0;
    if (Motion.reduced(context)) {
      _open.value = to;
    } else {
      unawaited(_open.animateTo(to));
    }
  }

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _open,
    builder: (context, _) => widget.builder(
      context,
      _open.value == 0 ? const [] : _shown,
      _open.value,
    ),
  );
}
