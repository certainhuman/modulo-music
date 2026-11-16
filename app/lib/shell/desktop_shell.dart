import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';

/// Desktop-first chrome: a persistent sidebar, the page, and a full-width
/// now-playing bar along the bottom.
class DesktopShell extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                NavigationRail(
                  extended: true,
                  minExtendedWidth: 220,
                  selectedIndex: selected.index,
                  onDestinationSelected: (index) =>
                      onSelected(Destination.values[index]),
                  destinations: [
                    for (final destination in Destination.values)
                      NavigationRailDestination(
                        icon: Icon(destination.icon),
                        selectedIcon: Icon(destination.selectedIcon),
                        label: Text(destination.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                        child: Text(
                          selected.label,
                          style: theme.textTheme.headlineSmall,
                        ),
                      ),
                      Expanded(child: child),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          const NowPlayingBar(),
        ],
      ),
    );
  }
}
