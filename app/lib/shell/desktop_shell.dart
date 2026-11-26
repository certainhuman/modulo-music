import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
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

/// Desktop-first chrome: the sidebar with the library, the page in a panel
/// beside it, what is playing in a panel at the right when open, and the
/// player bar along the foot.
///
/// Where the app has the window's title bar, there is no strip above them:
/// the panels reach the top of the window, the window's buttons are in the
/// top row of the one furthest right, and the account button is at the top
/// of the sidebar. The gaps between the panels and the empty parts of their
/// top rows move the window.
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
    // Below this width the panel waits, leaving the page room; it comes
    // back in a wider window.
    final panel = width >= DesktopPanels.from
        ? ref.watch(rightPanelProvider)
        : null;
    // Material rather than a plain color: rows' ink shows on it.
    Widget rounded(Widget child) => Material(
      color: colors.panel,
      borderRadius: BorderRadius.circular(Radii.panel),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
    final ownTitleBar = ref.watch(windowChromeProvider) != null;
    // What the top of the page keeps free at its end: for the account
    // button, or for the window's buttons while the page is furthest
    // right.
    final pageRoom = switch ((ownTitleBar, panel)) {
      (false, _) => AccountButton.cornerRoom,
      (true, null) => SeamlessButtons.fromPanelEnd + Space.md,
      (true, _) => Space.xl,
    };
    return Scaffold(
      backgroundColor: colors.canvas,
      // Clear of what a phone or tablet keeps for itself at its edges: the
      // status bar, a camera, the gesture bar. A desktop keeps nothing.
      body: SafeArea(
        bottom: false,
        child: WindowDragArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Sidebar(
                  selected: selected,
                  onSelected: onSelected,
                  account: ownTitleBar,
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: rounded(
                    Stack(
                      children: [
                        Positioned.fill(
                          child: SettlingWidth(
                            notifier: ref.watch(sidebarFoldingProvider),
                            child: CornerRoom(room: pageRoom, child: child),
                          ),
                        ),
                        if (!ownTitleBar)
                          const Positioned(
                            top: Space.sm,
                            right: Space.md,
                            child: AccountButton(),
                          ),
                      ],
                    ),
                  ),
                ),
                if (panel != null) ...[
                  const SizedBox(width: Space.sm),
                  SizedBox(
                    width: 340,
                    child: rounded(
                      ownTitleBar
                          ? NowPlayingPanel(
                              panel: panel,
                              endRoom: SeamlessButtons.fromPanelEnd,
                              hideAtStart: true,
                              // Its heading in line with the window's
                              // buttons over it.
                              top: Space.xs,
                            )
                          : NowPlayingPanel(panel: panel),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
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
