import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/upgrades/upgrades_line.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// Mobile-first chrome: the page, edge to edge, with the mini player
/// floating over the tabs at the foot. Each page carries its own title.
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _OverTabs(),
            NavigationBar(
              backgroundColor: Colors.transparent,
              selectedIndex: selected.index,
              onDestinationSelected: (index) =>
                  onSelected(Destination.values[index]),
              destinations: [
                for (final destination in Destination.values)
                  NavigationDestination(
                    icon: Icon(destination.icon),
                    selectedIcon: Icon(destination.selectedIcon),
                    label: destination.label,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The line about devices and the mini player: one over the other, or on a
/// phone on its side, where there is no height to spare, side by side.
class _OverTabs extends ConsumerWidget {
  const _OverTabs();

  /// Shorter than this is a phone on its side.
  static const _short = 480.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const line = PlayingElsewhere();
    const player = NowPlayingBar(compact: true);
    final beside =
        MediaQuery.sizeOf(context).height < _short &&
        ref.watch(playbackProvider.select((state) => state.current != null)) &&
        PlayingElsewhere.shown(ref);
    // Says nothing on a phone on its side, but still notes upgrades ending.
    const upgrades = UpgradesLine();
    if (beside) {
      return const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          upgrades,
          Row(
            children: [
              Expanded(child: line),
              Expanded(child: player),
            ],
          ),
        ],
      );
    }
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: [line, upgrades, player],
    );
  }
}
