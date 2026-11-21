import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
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
            const PlayingElsewhere(),
            const NowPlayingBar(compact: true),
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
