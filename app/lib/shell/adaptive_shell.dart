import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/home/home_page.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/desktop_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/mobile_shell.dart';
import 'package:modulo/shell/offline_banner.dart';
import 'package:modulo/shell/page_stack.dart';

/// Window width at which the desktop-first shell replaces the mobile-first
/// one. Matches the start of Material's "expanded" window size class.
const double desktopBreakpoint = 840;

/// Shows the selected section in the shell that fits the window.
///
/// The shells only differ in chrome. The current page is the same widget in
/// both, so resizing across the breakpoint keeps its state.
class AdaptiveShell extends ConsumerStatefulWidget {
  const AdaptiveShell({super.key});

  @override
  ConsumerState<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends ConsumerState<AdaptiveShell> {
  final _pageKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    // Looks for the server while it is lost, for as long as the app is
    // signed in and showing the library.
    ref.watch(connectionMonitorProvider);
    final selected = ref.watch(selectedDestinationProvider);
    void select(Destination destination) {
      // Choosing the section already on screen goes back to its own page.
      if (destination == selected) {
        ref.read(pageStacksProvider.notifier).popToRoot(destination);
      } else {
        ref.read(selectedDestinationProvider.notifier).select(destination);
      }
    }

    final isDesktop = MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    final page = CurrentPage(
      child: Column(
        children: [
          // The desktop shell's account button sits over the page's top
          // right, where the banner's "Try again" would otherwise be.
          OfflineBanner(endRoom: isDesktop ? AccountButton.cornerRoom : 0),
          Expanded(
            child: KeyedSubtree(
              key: _pageKey,
              child: switch (selected) {
                Destination.home => const SectionHost(
                  key: ValueKey(Destination.home),
                  section: Destination.home,
                  root: HomePage(),
                ),
                Destination.search => const SectionHost(
                  key: ValueKey(Destination.search),
                  section: Destination.search,
                  root: SearchPage(),
                ),
                Destination.library => const SectionHost(
                  key: ValueKey(Destination.library),
                  section: Destination.library,
                  root: LibraryPage(),
                ),
              },
            ),
          ),
        ],
      ),
    );

    return isDesktop
        ? DesktopShell(selected: selected, onSelected: select, child: page)
        : MobileShell(selected: selected, onSelected: select, child: page);
  }
}

/// The page on screen, apart from the shell around it: the sidebar, the
/// player and the panels.
class CurrentPage extends StatelessWidget {
  const CurrentPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
