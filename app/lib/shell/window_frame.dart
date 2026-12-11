import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// How the window is: maximized or not, whether it has the focus, and
/// whether it covers the whole screen, with no frame and nothing of the
/// system's over it.
@immutable
class WindowState {
  const WindowState({
    this.maximized = false,
    this.active = true,
    this.fullscreen = false,
    this.canFullscreen = false,
  });

  factory WindowState.from(Object? state) => switch (state) {
    {
      'maximized': final bool maximized,
      'active': final bool active,
      'fullscreen': final bool fullscreen,
    } =>
      WindowState(
        maximized: maximized,
        active: active,
        fullscreen: fullscreen,
        canFullscreen: true,
      ),
    // From a runner built before it could cover the whole screen.
    {'maximized': final bool maximized, 'active': final bool active} =>
      WindowState(maximized: maximized, active: active),
    _ => const WindowState(),
  };

  final bool maximized;
  final bool active;

  /// Whether the window covers the whole screen.
  final bool fullscreen;

  /// Whether the runner can have it do so: it says whether it does, then.
  final bool canFullscreen;
}

/// Talks to the window around the app, where its runner listens: on
/// Windows, where the runner lets the app draw the window's title bar
/// itself, and on Linux, where the system keeps the title bar and the app
/// can only have the window cover the whole screen.
abstract final class WindowChrome {
  static const channel = MethodChannel('modulo/window');

  /// Asks the runner to take the system's title bar away and leave the top
  /// of the window to the app, answering whether it did. It does not where
  /// the runner cannot, as on other systems, or one built before it could;
  /// the system's title bar stays then.
  static Future<WindowState?> takeOver() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return null;
    try {
      final state = await channel.invokeMethod<Object?>('enable');
      return WindowState.from(state);
    } on MissingPluginException {
      return null;
    }
  }

  /// Asks the runner how the window is, where the system keeps its title
  /// bar and the runner still listens, as to have the window cover the
  /// whole screen: on Linux. Nothing elsewhere, nor from a runner built
  /// before it listened.
  static Future<WindowState?> ask() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return null;
    try {
      final state = await channel.invokeMethod<Object?>('state');
      return WindowState.from(state);
    } on MissingPluginException {
      return null;
    }
  }

  static Future<void> minimize() => channel.invokeMethod<void>('minimize');

  static Future<void> toggleMaximize() =>
      channel.invokeMethod<void>('toggleMaximize');

  static Future<void> close() => channel.invokeMethod<void>('close');

  /// Lets the system move the window with the pointer, its left button
  /// held, as from the caption it had: snapping to the screen's edges, and
  /// out of being maximized.
  static Future<void> startDrag() => channel.invokeMethod<void>('startDrag');

  /// Shows the window's menu from the system, where the pointer is, as a
  /// right click on the caption it had did.
  static Future<void> showSystemMenu() =>
      channel.invokeMethod<void>('showSystemMenu');

  /// Has the window cover the whole of the screen it is on, with no frame
  /// and over the taskbar or the desktop's panels, or brings it back to
  /// where it was. Only where the runner can
  /// ([WindowState.canFullscreen]); see [WindowStateNotifier.setFullscreen].
  static Future<void> setFullscreen(bool fullscreen) =>
      channel.invokeMethod<void>('setFullscreen', fullscreen);
}

/// How the window was when the app took its title bar over, or `null`
/// where the system draws the title bar. Set when the app starts.
final windowChromeProvider = Provider<WindowState?>((ref) => null);

/// How the window was when the app started, wherever its runner says:
/// where the app has the window's title bar ([windowChromeProvider]), and
/// on Linux, where the system keeps it. `null` where no runner says, and
/// the window is only what the system makes of it. Set when the app
/// starts.
final windowAtStartProvider = Provider<WindowState?>(
  (ref) => ref.watch(windowChromeProvider),
);

/// How the window is now, as the runner says when it changes.
class WindowStateNotifier extends Notifier<WindowState> {
  @override
  WindowState build() {
    final initial = ref.watch(windowAtStartProvider) ?? const WindowState();
    WindowChrome.channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') state = WindowState.from(call.arguments);
    });
    ref.onDispose(() => WindowChrome.channel.setMethodCallHandler(null));
    return initial;
  }

  /// Has the window cover the whole screen, or brings it back to where it
  /// was. Nothing where the runner cannot, or where it is so already.
  void setFullscreen(bool fullscreen) {
    if (!ref.mounted) return;
    final window = state;
    if (!window.canFullscreen || window.fullscreen == fullscreen) return;
    // So from now, for what is pressed next; the runner says how it went.
    state = WindowState(
      maximized: window.maximized,
      active: window.active,
      fullscreen: fullscreen,
      canFullscreen: true,
    );
    unawaited(WindowChrome.setFullscreen(fullscreen));
  }
}

final windowStateProvider = NotifierProvider<WindowStateNotifier, WindowState>(
  WindowStateNotifier.new,
);

/// The window's buttons over the desktop shell: drawn as the app's own
/// round buttons, in line with the top row of the panel furthest right, or
/// of the full player while it is up.
abstract final class SeamlessButtons {
  static const size = 40.0;
  static const gap = 4.0;
  static const width = 3 * size + 2 * gap;

  /// The page's top row, whose middle they line up with.
  static const _pageRow = 56.0;

  /// How far they are from the right of the window, and from its top.
  static double inset({required bool player}) =>
      player ? Space.sm + Space.xs : Space.sm + (_pageRow - size) / 2;

  /// How far in from the right of the panel furthest right they reach:
  /// what else is at the top of that panel keeps clear of it.
  static final fromPanelEnd = inset(player: false) - Space.sm + width;
}

/// How many full players are up: while one is, the window's buttons line
/// up with its top row rather than a panel's.
class FullPlayersUp extends Notifier<int> {
  @override
  int build() => 0;

  // Told after a frame, by when the app may have been put away.
  void up() {
    if (ref.mounted) state++;
  }

  void down() {
    if (ref.mounted) state--;
  }
}

final fullPlayersUpProvider = NotifierProvider<FullPlayersUp, int>(
  FullPlayersUp.new,
);

/// The app in its window, where it has taken the title bar over. Over the
/// desktop shell there is no strip along the top: the panels reach it, and
/// the window's buttons are in the top row of the one furthest right. Over
/// anything else, as signing in or a phone's shell in a narrow window, a
/// strip along the top holds them.
class WindowFrame extends ConsumerWidget {
  const WindowFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(windowChromeProvider) == null) return child;
    final shell =
        ref.watch(sessionProvider.select((session) => session.value != null)) &&
        MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    if (shell) {
      final inset = SeamlessButtons.inset(
        player: ref.watch(fullPlayersUpProvider) > 0,
      );
      // Maximized, the window's corner is the screen's: the buttons reach
      // up to its top and the last to its corner, where the pointer is
      // thrown to close the window.
      final maximized = ref.watch(
        windowStateProvider.select((window) => window.maximized),
      );
      // Over the whole screen it has no buttons: Esc and F11 bring the
      // window back, and them with it.
      final fullscreen = ref.watch(
        windowStateProvider.select((window) => window.fullscreen),
      );
      return Stack(
        children: [
          Positioned.fill(child: child),
          if (!fullscreen)
            Positioned(
              top: maximized ? 0 : inset,
              right: maximized ? 0 : inset,
              // Out of sight with the full player's controls, once the
              // pointer rests; still there to press, and to be told of.
              child: AnimatedOpacity(
                opacity: ref.watch(windowButtonsAwayProvider) ? 0 : 1,
                duration: Motion.reduced(context) ? Duration.zero : Motion.page,
                alwaysIncludeSemantics: true,
                child: _OwnOverlay(
                  child: CaptionButtons(
                    height: SeamlessButtons.size,
                    round: true,
                    reach: maximized
                        ? EdgeInsets.only(top: inset, right: inset)
                        : EdgeInsets.zero,
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Stack(
      children: [
        Positioned.fill(top: WindowTitleBar.height, child: child),
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _OwnOverlay(child: WindowTitleBar()),
        ),
      ],
    );
  }
}

/// The window's buttons need an overlay for their tooltips, and the
/// navigator's is below them. An overlay covering the app, above the
/// navigator, makes the framework send semantics updates the Windows engine
/// refuses ("Failed to update ui::AXTree"), as the seek bar's comment
/// explains for sliders. So they have one of their own, their size, inside
/// a semantics node of its own, painted after the page, so that a tooltip
/// can hang below them over the page.
class _OwnOverlay extends StatelessWidget {
  const _OwnOverlay({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Overlay.wrap(
    clipBehavior: Clip.none,
    alwaysSizeToContent: true,
    child: Semantics(container: true, child: child),
  );
}

/// The strip along the top of the window where the desktop shell is not
/// shown: empty, so it moves the window, with the buttons that minimize,
/// maximize and close it at the right.
class WindowTitleBar extends StatelessWidget {
  const WindowTitleBar({super.key});

  static const height = 32.0;
  static const _buttonWidth = 46.0;

  @override
  Widget build(BuildContext context) => Material(
    color: ModuloColors.of(context).canvas,
    child: const SizedBox(
      height: height,
      child: Row(
        children: [
          Expanded(child: WindowDragArea(child: SizedBox.expand())),
          CaptionButtons(height: height),
        ],
      ),
    ),
  );
}

/// Where the app has the window's title bar, [child] moves the window
/// wherever nothing on it is pressed: dragged, it takes the window with it,
/// double-clicked it maximizes or restores the window, and right-clicked it
/// shows the window's menu, all as the system's caption did. Words on it
/// that should move the window too are kept from being pressed with
/// [IgnorePointer]. Elsewhere it is just [child], and it does nothing
/// while the window covers the whole screen.
class WindowDragArea extends ConsumerWidget {
  const WindowDragArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(windowChromeProvider) == null) return child;
    // Over the whole screen there is nowhere to move the window to.
    final moves = !ref.watch(
      windowStateProvider.select((window) => window.fullscreen),
    );
    // Laid out as [child] would be without it.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // What it does is the window's, which a screen reader reaches
            // through the window's own buttons and menu.
            excludeFromSemantics: true,
            onPanStart: moves ? (_) => WindowChrome.startDrag() : null,
            onDoubleTap: moves ? WindowChrome.toggleMaximize : null,
            onSecondaryTapUp: moves
                ? (_) => WindowChrome.showSystemMenu()
                : null,
          ),
        ),
        child,
      ],
    );
  }
}

/// The buttons that minimize, maximize and close the window, [height]
/// tall: drawn as Windows draws its own, or, [round], as the app's own
/// buttons. [reach] is room around them that is pressed as they are: at
/// the top for all of them, at the right for the last.
class CaptionButtons extends ConsumerWidget {
  const CaptionButtons({
    super.key,
    required this.height,
    this.round = false,
    this.reach = EdgeInsets.zero,
  });

  final double height;
  final bool round;
  final EdgeInsets reach;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = ref.watch(windowStateProvider);
    final gap = round ? const SizedBox(width: SeamlessButtons.gap) : null;
    final above = EdgeInsets.only(top: reach.top);
    // Like the system's, its buttons are left out when moving through the
    // app with Tab. A Material of its own for the glyphs' text style, where
    // they sit over the page rather than in the strip.
    return ExcludeFocus(
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CaptionButton(
              tooltip: 'Minimize',
              glyph: _Glyph.minimize,
              active: window.active,
              height: height,
              round: round,
              reach: above,
              onPressed: WindowChrome.minimize,
            ),
            ?gap,
            _CaptionButton(
              tooltip: window.maximized ? 'Restore' : 'Maximize',
              glyph: window.maximized ? _Glyph.restore : _Glyph.maximize,
              active: window.active,
              height: height,
              round: round,
              reach: above,
              onPressed: WindowChrome.toggleMaximize,
            ),
            ?gap,
            _CaptionButton(
              tooltip: 'Close',
              glyph: _Glyph.close,
              active: window.active,
              closes: true,
              height: height,
              round: round,
              reach: reach,
              onPressed: WindowChrome.close,
            ),
          ],
        ),
      ),
    );
  }
}

/// The glyphs Windows draws its own caption buttons with, from its icon
/// font: Segoe Fluent Icons on Windows 11, Segoe MDL2 Assets before.
enum _Glyph {
  minimize(0xE921),
  maximize(0xE922),
  restore(0xE923),
  close(0xE8BB);

  const _Glyph(this.codePoint);

  final int codePoint;
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.glyph,
    required this.active,
    required this.onPressed,
    required this.height,
    required this.round,
    required this.reach,
    this.closes = false,
  });

  final String tooltip;
  final _Glyph glyph;
  final double height;

  /// A circle [height] across, as the app's own buttons, rather than a
  /// rectangle as Windows' own.
  final bool round;

  /// Room around it that is pressed as it is.
  final EdgeInsets reach;

  /// Whether the window has the focus; the glyph is dimmed when not.
  final bool active;
  final VoidCallback onPressed;

  /// The close button, red under the pointer as Windows' is.
  final bool closes;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hovered = false;
  bool _pressed = false;

  static const _closeRed = Color(0xFFC42B1C);

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final background = switch ((widget.closes, _hovered, _pressed)) {
      (true, _, true) => _closeRed.withValues(alpha: 0.9),
      (true, true, _) => _closeRed,
      (false, _, true) => const Color(0x1FFFFFFF),
      (false, true, _) => const Color(0x14FFFFFF),
      _ => Colors.transparent,
    };
    final foreground = widget.closes && (_hovered || _pressed)
        ? Colors.white
        : widget.active
        ? colors.textSecondary
        : colors.textMuted;
    // The tooltip is what screen readers say it is, as for IconButton.
    return Semantics(
      button: true,
      child: Tooltip(
        message: widget.tooltip,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: GestureDetector(
            // All of it, the room around it too.
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: () {
              setState(() => _pressed = false);
              widget.onPressed();
            },
            child: Padding(
              padding: widget.reach,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: background,
                  shape: widget.round ? BoxShape.circle : BoxShape.rectangle,
                ),
                child: SizedBox(
                  width: widget.round
                      ? widget.height
                      : WindowTitleBar._buttonWidth,
                  height: widget.height,
                  child: Center(
                    child: ExcludeSemantics(
                      child: Text(
                        String.fromCharCode(widget.glyph.codePoint),
                        style: TextStyle(
                          fontFamily: 'Segoe Fluent Icons',
                          fontFamilyFallback: const ['Segoe MDL2 Assets'],
                          fontSize: 10,
                          color: foreground,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
