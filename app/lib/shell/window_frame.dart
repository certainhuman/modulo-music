import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';

/// How the window is: maximized or not, and whether it has the focus.
@immutable
class WindowState {
  const WindowState({this.maximized = false, this.active = true});

  factory WindowState.from(Object? state) => switch (state) {
    {'maximized': final bool maximized, 'active': final bool active} =>
      WindowState(maximized: maximized, active: active),
    _ => const WindowState(),
  };

  final bool maximized;
  final bool active;
}

/// Talks to the window around the app, where the runner lets the app draw
/// the window's title bar itself: on Windows.
abstract final class WindowChrome {
  static const channel = MethodChannel('modulo/window');

  /// Asks the runner to take the system's title bar away and leave the top
  /// of the window to [WindowTitleBar], answering whether it did. It does
  /// not where the runner cannot, as on other systems, or one built before
  /// it could; the system's title bar stays then.
  static Future<WindowState?> takeOver() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return null;
    try {
      final state = await channel.invokeMethod<Object?>('enable', {
        'captionHeight': WindowTitleBar.height,
        'buttonsWidth': WindowTitleBar.buttonsWidth,
      });
      return WindowState.from(state);
    } on MissingPluginException {
      return null;
    }
  }

  static Future<void> minimize() => channel.invokeMethod<void>('minimize');

  static Future<void> toggleMaximize() =>
      channel.invokeMethod<void>('toggleMaximize');

  static Future<void> close() => channel.invokeMethod<void>('close');
}

/// How the window was when the app took its title bar over, or `null`
/// where the system draws the title bar. Set when the app starts.
final windowChromeProvider = Provider<WindowState?>((ref) => null);

/// How the window is now, as the runner says when it changes.
class WindowStateNotifier extends Notifier<WindowState> {
  @override
  WindowState build() {
    final initial = ref.watch(windowChromeProvider) ?? const WindowState();
    WindowChrome.channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') state = WindowState.from(call.arguments);
    });
    ref.onDispose(() => WindowChrome.channel.setMethodCallHandler(null));
    return initial;
  }
}

final windowStateProvider = NotifierProvider<WindowStateNotifier, WindowState>(
  WindowStateNotifier.new,
);

/// The app in its window: under the app's own title bar where it has taken
/// that over, and as it is otherwise.
class WindowFrame extends ConsumerWidget {
  const WindowFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(windowChromeProvider) == null) return child;
    return Stack(
      children: [
        Positioned.fill(top: WindowTitleBar.height, child: child),
        // The bar's tooltips need an overlay, and the navigator's is below
        // it. An overlay covering the app, above the navigator, makes the
        // framework send semantics updates the Windows engine refuses
        // ("Failed to update ui::AXTree"), as the seek bar's comment
        // explains for sliders. So the bar has one of its own, its size,
        // inside a semantics node of its own, and is painted after the
        // page, so a tooltip can hang below it over the page.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Overlay.wrap(
            clipBehavior: Clip.none,
            alwaysSizeToContent: true,
            child: Semantics(container: true, child: const WindowTitleBar()),
          ),
        ),
      ],
    );
  }
}

/// The strip along the top of the window: empty, so it moves the window
/// as the system's caption would (the runner sees to that), and with the
/// buttons that minimize, maximize and close it at the right.
class WindowTitleBar extends ConsumerWidget {
  const WindowTitleBar({super.key});

  static const height = 32.0;
  static const _buttonWidth = 46.0;
  static const buttonsWidth = _buttonWidth * 3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final window = ref.watch(windowStateProvider);
    // Like the system's, its buttons are left out when moving through the
    // app with Tab.
    return ExcludeFocus(
      child: Material(
        color: colors.canvas,
        child: SizedBox(
          height: height,
          child: Row(
            children: [
              const Spacer(),
              _CaptionButton(
                tooltip: 'Minimize',
                glyph: _Glyph.minimize,
                active: window.active,
                onPressed: WindowChrome.minimize,
              ),
              _CaptionButton(
                tooltip: window.maximized ? 'Restore' : 'Maximize',
                glyph: window.maximized ? _Glyph.restore : _Glyph.maximize,
                active: window.active,
                onPressed: WindowChrome.toggleMaximize,
              ),
              _CaptionButton(
                tooltip: 'Close',
                glyph: _Glyph.close,
                active: window.active,
                closes: true,
                onPressed: WindowChrome.close,
              ),
            ],
          ),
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
    this.closes = false,
  });

  final String tooltip;
  final _Glyph glyph;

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
            onTapDown: (_) => setState(() => _pressed = true),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: () {
              setState(() => _pressed = false);
              widget.onPressed();
            },
            child: ColoredBox(
              color: background,
              child: SizedBox(
                width: WindowTitleBar._buttonWidth,
                height: WindowTitleBar.height,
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
    );
  }
}
