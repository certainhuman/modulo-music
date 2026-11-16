import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/shell/desktop_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/mobile_shell.dart';

/// Window width at which the desktop-first shell replaces the mobile-first
/// one. Matches the start of Material's "expanded" window size class.
const double desktopBreakpoint = 840;

/// Owns navigation state and picks the shell that fits the window.
///
/// The shells only differ in chrome. The current page is the same widget in
/// both, so resizing across the breakpoint keeps its state.
class AdaptiveShell extends StatefulWidget {
  const AdaptiveShell({super.key});

  @override
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  final _pageKey = GlobalKey();
  Destination _selected = Destination.library;

  void _select(Destination destination) {
    setState(() => _selected = destination);
  }

  @override
  Widget build(BuildContext context) {
    final page = KeyedSubtree(
      key: _pageKey,
      child: switch (_selected) {
        Destination.library => const LibraryPage(),
        Destination.search => const SearchPage(),
        Destination.settings => const SettingsPage(),
      },
    );

    final isDesktop = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    return isDesktop
        ? DesktopShell(selected: _selected, onSelected: _select, child: page)
        : MobileShell(selected: _selected, onSelected: _select, child: page);
  }
}
