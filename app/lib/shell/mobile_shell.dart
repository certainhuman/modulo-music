import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrades_status.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// Mobile-first chrome: the page, edge to edge, with the mini player
/// floating over the tabs at the foot. Each page carries its own title.
///
/// On its side ([onItsSide]) the tabs and the mini player share one line,
/// the account button at its start, where the page's title would have had
/// it: the page keeps the height.
class MobileShell extends StatelessWidget {
  const MobileShell({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.child,
  });

  final Destination selected;
  final ValueChanged<Destination> onSelected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final sideways = onItsSide(MediaQuery.sizeOf(context));
    final tabs = NavigationBar(
      backgroundColor: Colors.transparent,
      // Their names are said, and shown on a long press; on its side the
      // line has no room for them under the icons.
      labelBehavior: sideways
          ? NavigationDestinationLabelBehavior.alwaysHide
          : null,
      height: sideways ? _SideLine.height : null,
      selectedIndex: selected.index,
      onDestinationSelected: (index) => onSelected(Destination.values[index]),
      destinations: [
        for (final destination in Destination.values)
          NavigationDestination(
            icon: Icon(destination.icon),
            selectedIcon: Icon(destination.selectedIcon),
            label: destination.label,
          ),
      ],
    );
    return Scaffold(
      backgroundColor: colors.panel,
      body: SafeArea(bottom: false, child: child),
      bottomNavigationBar: DecoratedBox(
        // The page fades into the tabs rather than stopping at a line.
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.panel, colors.canvas],
          ),
        ),
        child: sideways
            ? _SideLine(tabs: tabs)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [const _OverTabs(), tabs],
              ),
      ),
    );
  }
}

/// The foot of a phone on its side: the account button and the tabs under
/// the left thumb, the mini player beside them, its play button under the
/// right.
class _SideLine extends StatelessWidget {
  const _SideLine({required this.tabs});

  final Widget tabs;

  /// As high as the mini player's card.
  static const height = 56.0;

  /// Room for each tab: more than a thumb needs.
  static const _tabWidth = 64.0;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    // What is in the line is clear of the edges already: the tabs need not
    // keep clear of them again.
    child: MediaQuery.removePadding(
      context: context,
      removeLeft: true,
      removeRight: true,
      removeBottom: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Padding(
            // Level with the mini player, whose card stands this far up.
            padding: const EdgeInsets.fromLTRB(Space.sm, 0, 0, Space.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AccountButton(padding: 8),
                SizedBox(
                  width: _tabWidth * Destination.values.length,
                  child: tabs,
                ),
              ],
            ),
          ),
          const Expanded(child: _OverTabs()),
        ],
      ),
    ),
  );
}

/// What is over the tabs: the mini player, which says where the music is
/// when that is not here. With nothing in the player there is no mini
/// player, and a card in its place says what another device has.
class _OverTabs extends StatelessWidget {
  const _OverTabs();

  @override
  Widget build(BuildContext context) => const Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      // Shows nothing: it notes upgrades ending.
      UpgradesNotes(),
      PlayingElsewhereCard(),
      NowPlayingBar(compact: true),
    ],
  );
}
