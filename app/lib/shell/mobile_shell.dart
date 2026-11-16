import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/now_playing_bar.dart';

/// Mobile-first chrome: an app bar, the page, and a mini player stacked on a
/// bottom navigation bar.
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
    return Scaffold(
      appBar: AppBar(title: Text(selected.label)),
      body: child,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const NowPlayingBar(compact: true),
          NavigationBar(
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
    );
  }
}
