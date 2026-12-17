import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/shell/adaptive_shell.dart' show desktopBreakpoint;
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/shell/sidebar.dart' show SidebarLayout;
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// One of the window's buttons.
enum WindowButton { minimize, maximize, close }

/// The window's buttons the app draws: which, at the start of the top row
/// and at its end, in order, and the desktop's pictures of their glyphs.
/// On Windows, all three at the end, drawn as Windows draws them. On Linux,
/// as the desktop has its own: GTK's decoration layout says which and
/// where, and the icon theme draws them. On macOS the system keeps its own,
/// at the start, and the app only leaves them room.
@immutable
class WindowButtons {
  const WindowButtons({
    this.start = const [],
    this.end = WindowButton.values,
    this.glyphs = const {},
  });

  /// As the runner says, or as on Windows where it says nothing.
  factory WindowButtons.from(Object? buttons) {
    if (buttons is! Map) return const WindowButtons();
    List<WindowButton> side(Object? names) => [
      if (names is List)
        for (final name in names)
          ...WindowButton.values.where((button) => button.name == name),
    ];
    return WindowButtons(
      start: side(buttons['start']),
      end: side(buttons['end']),
      glyphs: {
        if (buttons['glyphs'] case final Map glyphs)
          for (final MapEntry(:key, :value) in glyphs.entries)
            if (key is String && value is Uint8List) key: value,
      },
    );
  }

  final List<WindowButton> start;
  final List<WindowButton> end;

  /// Pictures of the glyphs, white on clear, by name: minimize, maximize,
  /// restore and close. The app draws its own of any missing.
  final Map<String, Uint8List> glyphs;

  /// Whether the system's own buttons are at the start, where the app
  /// leaves them room: on macOS.
  static bool get systemsAtStart =>
      defaultTargetPlatform == TargetPlatform.macOS;

  /// Those the app draws at the start and at the end: none on macOS.
  List<WindowButton> get appStart => systemsAtStart ? const [] : start;
  List<WindowButton> get appEnd => systemsAtStart ? const [] : end;
}

/// How the window is: maximized or not, whether it has the focus, whether
/// it covers the whole screen, with no frame and nothing of the system's
/// over it, how round its corners are, its buttons, and on macOS, how tall
/// the system's title bar is and how wide its buttons are.
@immutable
class WindowState {
  const WindowState({
    this.maximized = false,
    this.active = true,
    this.fullscreen = false,
    this.canFullscreen = false,
    this.cornerRadius = 0,
    this.titleBarHeight = 0,
    this.systemButtonsWidth = 0,
    this.buttons = const WindowButtons(),
  });

  /// As the runner says; its buttons, where it says nothing of them, are
  /// [buttons].
  factory WindowState.from(
    Object? state, {
    WindowButtons buttons = const WindowButtons(),
  }) => switch (state) {
    final Map<Object?, Object?> map &&
        {
          'maximized': final bool maximized,
          'active': final bool active,
          'fullscreen': final bool fullscreen,
        } =>
      WindowState(
        maximized: maximized,
        active: active,
        fullscreen: fullscreen,
        // Unless the runner says otherwise, as on macOS, where full screen
        // is only the system's to give.
        canFullscreen: map['canFullscreen'] != false,
        cornerRadius: _length(map['cornerRadius']),
        titleBarHeight: _length(map['titleBarHeight']),
        systemButtonsWidth: _length(map['systemButtonsWidth']),
        buttons: map.containsKey('buttons')
            ? WindowButtons.from(map['buttons'])
            : buttons,
      ),
    // From a runner built before it could cover the whole screen.
    {'maximized': final bool maximized, 'active': final bool active} =>
      WindowState(maximized: maximized, active: active, buttons: buttons),
    _ => WindowState(buttons: buttons),
  };

  final bool maximized;
  final bool active;

  /// Whether the window covers the whole screen.
  final bool fullscreen;

  /// Whether the runner can have it do so: it says whether it does, then.
  final bool canFullscreen;

  /// How round the window's corners are, which the app leaves clear: where
  /// the runner rounds them itself, on Linux. Square where it does not, or
  /// where the system rounds them, as Windows 11 does.
  final double cornerRadius;

  /// On macOS, how tall the system's title bar is, which the app's page
  /// runs up under, its buttons at the left over a strip that tall. Nothing
  /// elsewhere.
  final double titleBarHeight;

  /// On macOS, how wide the system's three buttons are, from the first's
  /// left edge to the last's right, as the system lays them out: wider
  /// since macOS 26. Nothing where the runner does not say.
  final double systemButtonsWidth;

  final WindowButtons buttons;

  static double _length(Object? length) =>
      length is num ? length.toDouble() : 0;
}

/// Talks to the window around the app, where its runner listens: on
/// Windows, Linux and macOS, where the runner lets the app draw the
/// window's title bar itself (on macOS, all but its buttons), and on Linux
/// where the system keeps it, and the app can only have the window cover
/// the whole screen.
abstract final class WindowChrome {
  static const channel = MethodChannel('modulo/window');

  /// Asks the runner to take the system's title bar away and leave the top
  /// of the window to the app, answering whether it did. It does not where
  /// the runner cannot, as on other systems, or one built before it could,
  /// or where the system is to keep it (on Linux, `MODULO_TITLE_BAR=system`);
  /// the system's title bar stays then.
  static Future<WindowState?> takeOver() async {
    if (kIsWeb ||
        !const {
          TargetPlatform.windows,
          TargetPlatform.linux,
          TargetPlatform.macOS,
        }.contains(defaultTargetPlatform)) {
      return null;
    }
    try {
      final state = await channel.invokeMethod<Object?>('enable');
      return state == null ? null : WindowState.from(state);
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

  /// On macOS, does what a double click on the title bar does, as the
  /// system's settings have it: zoom, fill the screen, minimize, or nothing.
  static Future<void> titleBarDoubleClicked() =>
      channel.invokeMethod<void>('titleBarDoubleClicked');

  /// On macOS, puts the system's buttons with the first's left edge at
  /// [left] and their middles at [middle], from the window's top left; or,
  /// given neither, where the system has them.
  static Future<void> placeSystemButtons({double? left, double? middle}) async {
    try {
      await channel.invokeMethod<void>(
        'placeSystemButtons',
        left == null || middle == null
            ? null
            : {'left': left, 'middle': middle},
      );
    } on MissingPluginException {
      // A runner built before it could leaves them where they are.
    }
  }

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
      if (call.method == 'changed') {
        state = WindowState.from(call.arguments, buttons: state.buttons);
      }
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
    // So from now, for what is pressed next; the runner says how it went,
    // and how round the corners are once back.
    state = WindowState(
      maximized: window.maximized,
      active: window.active,
      fullscreen: fullscreen,
      canFullscreen: true,
      titleBarHeight: window.titleBarHeight,
      systemButtonsWidth: window.systemButtonsWidth,
      buttons: window.buttons,
    );
    unawaited(WindowChrome.setFullscreen(fullscreen));
  }
}

final windowStateProvider = NotifierProvider<WindowStateNotifier, WindowState>(
  WindowStateNotifier.new,
);

/// The window's buttons the app draws, as the runner last said.
final windowButtonsProvider = Provider<WindowButtons>(
  (ref) => ref.watch(windowStateProvider.select((window) => window.buttons)),
);

/// Whether the app draws window buttons at the end of the desktop shell's
/// top row, in the panel furthest right, where the account would be: on
/// Windows, and on Linux unless the desktop has them all at the start.
final ownWindowButtonsProvider = Provider<bool>(
  (ref) =>
      ref.watch(windowChromeProvider) != null &&
      ref.watch(windowButtonsProvider).appEnd.isNotEmpty,
);

/// How much room the window's buttons at the start of the top row take,
/// which what is there keeps clear of: the system's on macOS, the app's own
/// where the desktop has some at the start on Linux, or none. None over the
/// whole screen, where they are gone.
final startButtonsWidthProvider = Provider<double>(
  (ref) => ref.watch(windowChromeProvider) == null
      ? 0
      : ref.watch(
          windowStateProvider.select(
            (window) => window.fullscreen ? 0.0 : StartButtons.widthOf(window),
          ),
        ),
);

/// The window's buttons at the end of the top row, over the desktop shell:
/// drawn as the app's own round buttons, in line with the top row of the
/// panel furthest right, or of the full player while it is up.
abstract final class SeamlessButtons {
  static const size = 40.0;
  static const gap = 4.0;

  /// How wide [count] of them are, side by side.
  static double widthOf(int count) =>
      count == 0 ? 0 : count * size + (count - 1) * gap;

  /// The page's top row, whose middle they line up with.
  static const _pageRow = 56.0;

  /// The middle of the page's top row, from the window's top.
  static const rowMiddle = Space.sm + _pageRow / 2;

  /// The middle of the full player's top row, from the window's top.
  static const playerMiddle = Space.sm + Space.xs + size / 2;

  /// How far they are from the right of the window, and from its top.
  static double inset({required bool player}) =>
      player ? Space.sm + Space.xs : Space.sm + (_pageRow - size) / 2;

  /// How far in from the right of the panel furthest right [count] of them
  /// reach: what else is at the top of that panel keeps clear of it.
  static double fromPanelEnd(int count) =>
      count == 0 ? 0 : inset(player: false) - Space.sm + widthOf(count);
}

/// The window's buttons at the start of the top row. Over the desktop
/// shell they are in the middle of the folded sidebar's top row, folded or
/// not, the app's name after them while it is unfolded; over the full
/// player, at the start of its top row, before the way back. On macOS they
/// are the system's own, which the runner is asked to put there; on Linux,
/// where the desktop has some at the start, the app's own, smaller than
/// those at the end, so that three fit across the folded sidebar.
abstract final class StartButtons {
  static const size = 18.0;
  static const gap = 4.0;

  /// How wide the system's three are on macOS where the runner does not
  /// say: as macOS 15 lays them out.
  static const systems = 54.0;

  /// How tall the sidebar's top row is with them in it: the page's.
  static const row = SeamlessButtons._pageRow;

  /// How far the app's name is from them: well clear, so that it reads as
  /// the app's rather than as one more of them.
  static const nameGap = Space.lg;

  /// How wide they are in [window]: the system's on macOS, as the runner
  /// says; the app's own elsewhere.
  static double widthOf(WindowState window) {
    if (WindowButtons.systemsAtStart) {
      return window.systemButtonsWidth > 0
          ? window.systemButtonsWidth
          : systems;
    }
    final count = window.buttons.appStart.length;
    return count == 0 ? 0 : count * size + (count - 1) * gap;
  }

  /// Where [width] of them start from the window's left, over the shell.
  static double leftOf(double width) =>
      Space.sm + (SidebarLayout.collapsedWidth - width) / 2;

  /// Where they start from the window's left, over the full player.
  static const playerLeft = Space.sm + Space.xs;

  /// Where the app's name starts in the sidebar, from its edge, after
  /// [width] of them.
  static double nameAfter(double width) =>
      leftOf(width) - Space.sm + width + nameGap;

  /// Where the full player's way back starts, after [width] of them.
  static double playerAfter(double width) => playerLeft + width + Space.xs;

  /// How far in from the window's left [width] of them reach over the
  /// shell, which what is at the top of a page over all of it keeps clear
  /// of: none where there are none.
  static double reach(double width) => width == 0 ? 0 : leftOf(width) + width;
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
/// desktop shell there is no strip along the top: the panels reach it, the
/// window's buttons at the end are in the top row of the one furthest
/// right, and those at the start, or on macOS the system's, in the
/// sidebar's. Over anything else, as signing in or a phone's shell in a
/// narrow window, a strip along the top holds them.
class WindowFrame extends ConsumerWidget {
  const WindowFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(windowChromeProvider) == null) return child;
    // Where the runner rounds the window's corners, the app is clipped to
    // them, and what is outside shows through. Always there, so that the
    // app is not built again when the window is maximized.
    final radius = ref.watch(
      windowStateProvider.select((window) => window.cornerRadius),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: radius > 0 ? Clip.antiAlias : Clip.none,
      child: _framed(context, ref),
    );
  }

  Widget _framed(BuildContext context, WidgetRef ref) {
    final mac = WindowButtons.systemsAtStart;
    final shell =
        ref.watch(sessionProvider.select((session) => session.value != null)) &&
        MediaQuery.sizeOf(context).width >= desktopBreakpoint;
    // Over the whole screen it has no buttons: Esc and F11 bring the
    // window back, and them with it.
    final fullscreen = ref.watch(
      windowStateProvider.select((window) => window.fullscreen),
    );
    if (shell) {
      final player = ref.watch(fullPlayersUpProvider) > 0;
      final inset = SeamlessButtons.inset(player: player);
      final middle = player
          ? SeamlessButtons.playerMiddle
          : SeamlessButtons.rowMiddle;
      // Maximized, the window's corner is the screen's: the buttons reach
      // up to its top and the last to its corner, where the pointer is
      // thrown to close the window.
      final maximized = ref.watch(
        windowStateProvider.select((window) => window.maximized),
      );
      final buttons = ref.watch(windowButtonsProvider);
      // Where they are put stays as it is over the whole screen, where the
      // system hides its own, so that they are not moved on the way out.
      final start = ref.watch(windowStateProvider.select(StartButtons.widthOf));
      final startLeft = player
          ? StartButtons.playerLeft
          : StartButtons.leftOf(start);
      // Out of sight with the full player's controls, once the pointer
      // rests; still there to press, and to be told of.
      final away = ref.watch(windowButtonsAwayProvider);
      Widget fades(Widget child) => AnimatedOpacity(
        opacity: away ? 0 : 1,
        duration: Motion.reduced(context) ? Duration.zero : Motion.page,
        alwaysIncludeSemantics: true,
        child: _OwnOverlay(child: child),
      );
      return Stack(
        children: [
          Positioned.fill(child: child),
          if (mac)
            _SystemButtons(left: startLeft, middle: middle)
          else if (!fullscreen && buttons.appStart.isNotEmpty)
            Positioned(
              left: startLeft,
              top: middle - StartButtons.size / 2,
              child: fades(
                CaptionButtons(
                  buttons: buttons.appStart,
                  height: StartButtons.size,
                  round: true,
                ),
              ),
            ),
          if (!fullscreen && buttons.appEnd.isNotEmpty)
            Positioned(
              top: maximized ? 0 : inset,
              right: maximized ? 0 : inset,
              child: fades(
                CaptionButtons(
                  buttons: buttons.appEnd,
                  height: SeamlessButtons.size,
                  round: true,
                  reach: maximized
                      ? EdgeInsets.only(top: inset, right: inset)
                      : EdgeInsets.zero,
                ),
              ),
            ),
        ],
      );
    }
    if (mac) {
      final strip = fullscreen
          ? 0.0
          : ref.watch(windowStateProvider.select(MacTitleBar.heightOf));
      return Stack(
        children: [
          Positioned.fill(top: strip, child: child),
          if (strip > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: strip,
              child: const MacTitleBar(),
            ),
          // Where the system has them, in the strip.
          const _SystemButtons(),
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

/// Has the runner put the system's buttons with the first's left edge at
/// [left] and their middles at [middle], or, given neither, where the
/// system has them; it draws nothing itself. On macOS.
class _SystemButtons extends StatefulWidget {
  const _SystemButtons({this.left, this.middle});

  final double? left;
  final double? middle;

  @override
  State<_SystemButtons> createState() => _SystemButtonsState();
}

class _SystemButtonsState extends State<_SystemButtons> {
  @override
  void initState() {
    super.initState();
    _place();
  }

  @override
  void didUpdateWidget(_SystemButtons old) {
    super.didUpdateWidget(old);
    if (old.left != widget.left || old.middle != widget.middle) _place();
  }

  void _place() => unawaited(
    WindowChrome.placeSystemButtons(left: widget.left, middle: widget.middle),
  );

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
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
/// shown: empty, so it moves the window, with the window's buttons at its
/// ends, as the desktop has them (Windows' at the right).
class WindowTitleBar extends ConsumerWidget {
  const WindowTitleBar({super.key});

  static const height = 32.0;
  static const _buttonWidth = 46.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final buttons = ref.watch(windowButtonsProvider);
    return Material(
      color: ModuloColors.of(context).canvas,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            if (buttons.appStart.isNotEmpty)
              CaptionButtons(buttons: buttons.appStart, height: height),
            const Expanded(child: WindowDragArea(child: SizedBox.expand())),
            if (buttons.appEnd.isNotEmpty)
              CaptionButtons(buttons: buttons.appEnd, height: height),
          ],
        ),
      ),
    );
  }
}

/// The strip along the top of the window on macOS, where the title bar was,
/// as tall: the system's buttons are at its left, and the rest of it is
/// empty, so it moves the window.
class MacTitleBar extends StatelessWidget {
  const MacTitleBar({super.key});

  /// The system's title bar's height, where a runner does not say.
  static const height = 28.0;

  static double heightOf(WindowState window) =>
      window.titleBarHeight > 0 ? window.titleBarHeight : height;

  @override
  Widget build(BuildContext context) => Material(
    color: ModuloColors.of(context).canvas,
    // The system's buttons, in front of the app, take what is pressed over
    // them; around them the strip moves the window.
    child: const WindowDragArea(child: SizedBox.expand()),
  );
}

/// Where the app has the window's title bar, [child] moves the window
/// wherever nothing on it is pressed: dragged, it takes the window with it,
/// double-clicked it maximizes or restores the window (on macOS, does what
/// the system's setting says), and right-clicked it shows the window's
/// menu, all as the system's caption did. Words on it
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
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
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
            onDoubleTap: !moves
                ? null
                : mac
                ? WindowChrome.titleBarDoubleClicked
                : WindowChrome.toggleMaximize,
            // A Mac's title bar has no menu.
            onSecondaryTapUp: moves && !mac
                ? (_) => WindowChrome.showSystemMenu()
                : null,
          ),
        ),
        child,
      ],
    );
  }
}

/// The window's [buttons] that minimize, maximize and close it, in that
/// order, [height] tall: drawn as Windows draws its own, or, [round], as
/// the app's own buttons, their glyphs the desktop's where it has given
/// them. [reach] is room around them that is pressed as they are: at the
/// top for all of them, at the right for the last.
class CaptionButtons extends ConsumerWidget {
  const CaptionButtons({
    super.key,
    required this.height,
    this.buttons = WindowButton.values,
    this.round = false,
    this.reach = EdgeInsets.zero,
  });

  final List<WindowButton> buttons;
  final double height;
  final bool round;
  final EdgeInsets reach;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = ref.watch(windowStateProvider);
    final glyphs = window.buttons.glyphs;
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
            for (final (index, button) in buttons.indexed) ...[
              if (index > 0) ?gap,
              () {
                final glyph = switch (button) {
                  WindowButton.minimize => _Glyph.minimize,
                  WindowButton.maximize =>
                    window.maximized ? _Glyph.restore : _Glyph.maximize,
                  WindowButton.close => _Glyph.close,
                };
                return _CaptionButton(
                  tooltip: switch (glyph) {
                    _Glyph.minimize => 'Minimize',
                    _Glyph.maximize => 'Maximize',
                    _Glyph.restore => 'Restore',
                    _Glyph.close => 'Close',
                  },
                  glyph: glyph,
                  picture: glyphs[glyph.name],
                  active: window.active,
                  closes: button == WindowButton.close,
                  height: height,
                  round: round,
                  reach: index == buttons.length - 1 ? reach : above,
                  onPressed: switch (button) {
                    WindowButton.minimize => WindowChrome.minimize,
                    WindowButton.maximize => WindowChrome.toggleMaximize,
                    WindowButton.close => WindowChrome.close,
                  },
                );
              }(),
            ],
          ],
        ),
      ),
    );
  }
}

/// The glyphs Windows draws its own caption buttons with, from its icon
/// font: Segoe Fluent Icons on Windows 11, Segoe MDL2 Assets before.
/// Elsewhere, where the font is not, they are drawn as it draws them.
enum _Glyph {
  minimize(0xE921),
  maximize(0xE922),
  restore(0xE923),
  close(0xE8BB);

  const _Glyph(this.codePoint);

  final int codePoint;

  /// How wide and tall they are: as the font's, at the size they are shown.
  static const size = 10.0;

  /// The glyph in [color]: the desktop's [picture] of it, [pictureSize]
  /// across, where it has given one, else as Windows draws it.
  Widget draw(Color color, {Uint8List? picture, double pictureSize = 16}) {
    if (picture != null) {
      return Image.memory(
        picture,
        width: pictureSize,
        height: pictureSize,
        color: color,
        colorBlendMode: BlendMode.srcIn,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        excludeFromSemantics: true,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return Text(
        String.fromCharCode(codePoint),
        style: TextStyle(
          fontFamily: 'Segoe Fluent Icons',
          fontFamilyFallback: const ['Segoe MDL2 Assets'],
          fontSize: size,
          color: color,
        ),
      );
    }
    return CustomPaint(
      size: const Size.square(size),
      painter: _GlyphPainter(this, color),
    );
  }
}

/// A glyph of [_Glyph] in lines a logical pixel wide, as the font has it.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final _Glyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // Lines down the middle of whole pixels, so they are crisp.
    const a = 0.5, b = _Glyph.size - 0.5;
    switch (glyph) {
      case _Glyph.minimize:
        canvas.drawLine(
          const Offset(0, _Glyph.size / 2),
          const Offset(_Glyph.size, _Glyph.size / 2),
          pen,
        );
      case _Glyph.maximize:
        canvas.drawRRect(
          RRect.fromLTRBR(a, a, b, b, const Radius.circular(1)),
          pen,
        );
      case _Glyph.restore:
        // The window in front, and the edges of the one behind it.
        canvas.drawRRect(
          RRect.fromLTRBR(a, a + 2, b - 2, b, const Radius.circular(1)),
          pen,
        );
        canvas.drawPath(
          Path()
            ..moveTo(a + 2, a + 2)
            ..lineTo(a + 2, a)
            ..lineTo(b, a)
            ..lineTo(b, b - 2)
            ..lineTo(b - 2, b - 2),
          pen,
        );
      case _Glyph.close:
        canvas
          ..drawLine(Offset.zero, const Offset(_Glyph.size, _Glyph.size), pen)
          ..drawLine(
            const Offset(_Glyph.size, 0),
            const Offset(0, _Glyph.size),
            pen,
          );
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.glyph,
    required this.picture,
    required this.active,
    required this.onPressed,
    required this.height,
    required this.round,
    required this.reach,
    this.closes = false,
  });

  final String tooltip;
  final _Glyph glyph;

  /// The desktop's picture of [glyph], if it gave one.
  final Uint8List? picture;
  final double height;

  /// A circle [height] across, as the app's own buttons, rather than a
  /// rectangle as Windows' own.
  final bool round;

  /// Room around it that is pressed as it is.
  final EdgeInsets reach;

  /// Whether the window has the focus; the glyph is dimmed when not.
  final bool active;
  final VoidCallback onPressed;

  /// The close button, red under the pointer as Windows' and KDE's are.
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
                      child: widget.glyph.draw(
                        foreground,
                        picture: widget.picture,
                        // As the desktop's own: on a 16 grid, a little less
                        // in the small ones.
                        pictureSize: widget.height >= 32 ? 16 : 12,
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
