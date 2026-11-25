import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/home/home_page.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/old_pages.dart';
import 'package:modulo/offline/outbox.dart';
import 'package:modulo/playback/kept_queue.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/shell/desktop_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/mobile_shell.dart';
import 'package:modulo/shell/offline_banner.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/tokens.dart';

/// Window width at which the desktop-first shell replaces the mobile-first
/// one. Matches the start of Material's "expanded" window size class.
const double desktopBreakpoint = 840;

/// Whether the window is on its side, as a phone turned over is: wider than
/// high and too short to stack a title, the page's chips and fields, and
/// what plays above one another. Pages then say in one line what they would
/// say in three, and leave the title out: in the phone's shell the tabs and
/// the mini player share one line too. The player lies on its side below
/// the same height.
bool onItsSide(Size size) => size.width > size.height && size.height < 540;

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

  /// The sections shown so far. Each is kept from then on, so that coming
  /// back to it finds it scrolled where it was.
  final _visited = <Destination>{};

  void _announce(String message) {
    if (!mounted || !MediaQuery.supportsAnnounceOf(context)) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        message,
        Directionality.of(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Looks for the server while it is lost, for as long as the app is
    // signed in and showing the library.
    ref.watch(connectionMonitorProvider);
    // Brings back the queue from when the app last ran, paused, and keeps
    // it as it changes.
    ref.watch(keptQueueProvider);
    // Tells the account's other devices what this one plays, and hears
    // what they play.
    ref.watch(playbackSyncProvider);
    // Downloads go on whatever page is open: those waiting carry on once
    // the server is back, and favourites are kept as they change.
    ref.listen(downloadsProvider, (_, _) {});
    // Copies of pages looked at a while ago are let go.
    ref.watch(oldPagesProvider);
    // What waits to be sent goes once signed in, as after signing in again.
    ref.listen(outboxProvider, (_, _) {});
    // An invitation said in passing is done with once its party is joined.
    ref.listen(partyProvider.select((party) => party.party?.id), (was, now) {
      if (now != null && now != was) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
      }
    });
    ref.listen(deviceNoticeProvider, (_, notice) {
      if (notice == null) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(notice.message),
            // Said in passing, with or without something to do about it:
            // what it offers is in the devices list or on Home as well.
            persist: false,
            duration: notice.action == null
                ? const Duration(seconds: 4)
                : const Duration(seconds: 8),
            action: switch ((notice.action, notice.onAction)) {
              (final String label, final void Function() pressed) =>
                SnackBarAction(label: label, onPressed: pressed),
              _ => null,
            },
          ),
        );
    });
    // Changes of device are spoken, where the platform speaks such things;
    // where not, what the player says of where its music is says them.
    ref
      ..listen(
        playbackProvider.select(
          (state) => (state.remote?.name, state.remote?.online ?? true),
        ),
        (_, controlled) {
          final (name, online) = controlled;
          _announce(switch (name) {
            null => 'Back to this device',
            _ when !online => 'Reconnecting to $name',
            _ => 'Controlling $name',
          });
        },
      )
      ..listen(devicesProvider.select((devices) => devices.moving), (_, to) {
        if (to == null) return;
        _announce(
          to.to == null ? 'Moving to this device' : 'Moving to ${to.name}',
        );
      });
    final selected = ref.watch(selectedDestinationProvider);
    void select(Destination destination) {
      // Choosing the section already on screen goes back to its own page.
      if (destination == selected) {
        ref.read(pageStacksProvider.notifier).popToRoot(destination);
        return;
      }
      ref.read(selectedDestinationProvider.notifier).select(destination);
      // Search is ready to type in on arrival, unless there are results
      // the keyboard would cover.
      if (destination == Destination.search &&
          ref.read(searchProvider).text.isEmpty) {
        ref.read(searchFieldRequestsProvider.notifier).request();
      }
    }

    // The one the app opens on is simply there; the rest fade in.
    final first = _visited.isEmpty;
    _visited.add(selected);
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
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final section in Destination.values)
                    if (_visited.contains(section))
                      _Section(
                        key: ValueKey(section),
                        shown: section == selected,
                        arrives: !first,
                        child: SectionHost(
                          section: section,
                          root: switch (section) {
                            Destination.home => const HomePage(),
                            Destination.search => const SearchPage(),
                            Destination.library => const LibraryPage(),
                          },
                        ),
                      ),
                ],
              ),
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

/// One of the app's sections, there once it has been shown and kept from
/// then on. Going to another, it fades out as the other fades in.
class _Section extends StatefulWidget {
  const _Section({
    super.key,
    required this.shown,
    required this.arrives,
    required this.child,
  });

  final bool shown;

  /// Whether it fades in when first shown, as one gone to does, rather
  /// than being there from the start.
  final bool arrives;
  final Widget child;

  @override
  State<_Section> createState() => _SectionState();
}

class _SectionState extends State<_Section>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(
    vsync: this,
    duration: Motion.page,
    reverseDuration: Motion.hover,
    value: widget.shown && !widget.arrives ? 1 : 0,
  )..addStatusListener((_) => setState(() {}));

  /// What comes waits for what goes to be nearly gone, then slows into
  /// place.
  late final _opacity = CurvedAnimation(
    parent: _fade,
    curve: const Interval(0.3, 1, curve: Curves.easeOut),
    reverseCurve: Curves.easeIn,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _show();
  }

  @override
  void didUpdateWidget(_Section oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) _show();
  }

  void _show() {
    final target = widget.shown ? 1.0 : 0.0;
    if (_fade.value == target && !_fade.isAnimating) return;
    if (Motion.reduced(context)) {
      _fade.value = target;
    } else if (widget.shown) {
      _fade.forward();
    } else {
      _fade.reverse();
    }
  }

  @override
  void dispose() {
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gone = !widget.shown && _fade.isDismissed;
    return Offstage(
      offstage: gone,
      child: TickerMode(
        enabled: !gone,
        child: ExcludeFocus(
          excluding: !widget.shown,
          child: IgnorePointer(
            ignoring: !widget.shown,
            child: ExcludeSemantics(
              excluding: !widget.shown,
              child: FadeTransition(opacity: _opacity, child: widget.child),
            ),
          ),
        ),
      ),
    );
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
