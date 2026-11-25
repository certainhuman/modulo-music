import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/library_search.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/page_stack.dart';

/// The keys that work anywhere in the app while someone is signed in:
///
/// - Space plays or pauses;
/// - Ctrl+K searches the library, over whatever is on screen, and closes
///   that search again;
/// - Ctrl+F goes to Search, ready to type;
/// - Alt+← goes back a page, or closes the player;
/// - Ctrl+← and Ctrl+→ go to the previous and the next track.
///
/// On a Mac, ⌘ takes the place of Ctrl, and ⌘[ also goes back. None of
/// them take a key from a text field that has the cursor, and Space still
/// presses a button that has the keyboard's focus.
///
/// Placed above the navigator, so they work over the full player too.
class AppShortcuts extends ConsumerWidget {
  const AppShortcuts({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// The app's navigator, whose routes over the shell (the player, a
  /// dialog) going back closes first.
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  /// The keys, and what each asks for, on [platform].
  static Map<ShortcutActivator, Intent> keysFor(TargetPlatform platform) {
    final apple =
        platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
    SingleActivator command(LogicalKeyboardKey key) =>
        SingleActivator(key, control: !apple, meta: apple);
    return {
      const SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
          const PlayPauseIntent(),
      command(LogicalKeyboardKey.keyK): const SearchLibraryIntent(),
      command(LogicalKeyboardKey.keyF): const GoToSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
          const GoBackIntent(),
      if (apple)
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
            const GoBackIntent(),
      command(LogicalKeyboardKey.arrowLeft): const PreviousTrackIntent(),
      command(LogicalKeyboardKey.arrowRight): const NextTrackIntent(),
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(
      sessionProvider.select((session) => session.value != null),
    );
    if (!signedIn) return child;
    final playback = ref.read(playbackProvider.notifier);
    bool playing() => ref.read(playbackProvider).current != null;
    return Shortcuts(
      shortcuts: keysFor(defaultTargetPlatform),
      child: Actions(
        actions: {
          PlayPauseIntent: _KeyAction<PlayPauseIntent>(
            enabled: () => playing() && !_typing() && !_onAButton(),
            run: playback.togglePlaying,
          ),
          SearchLibraryIntent: _KeyAction<SearchLibraryIntent>(
            enabled: () => navigatorKey.currentState != null,
            run: () => toggleLibrarySearch(navigatorKey.currentState!),
          ),
          GoToSearchIntent: _KeyAction<GoToSearchIntent>(
            enabled: () => true,
            run: () {
              navigatorKey.currentState?.popUntil((route) => route.isFirst);
              goToSearch(ref);
            },
          ),
          GoBackIntent: _KeyAction<GoBackIntent>(
            enabled: () => !_typing(),
            run: () {
              final navigator = navigatorKey.currentState;
              if (navigator != null && navigator.canPop()) {
                navigator.maybePop();
              } else {
                goBack(ref);
              }
            },
          ),
          PreviousTrackIntent: _KeyAction<PreviousTrackIntent>(
            enabled: () => playing() && !_typing(),
            run: playback.previous,
          ),
          NextTrackIntent: _KeyAction<NextTrackIntent>(
            enabled: () => playing() && !_typing(),
            run: playback.next,
          ),
        },
        child: child,
      ),
    );
  }
}

/// Whether the cursor is in a text field, which needs its keys for itself.
bool _typing() =>
    primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;

/// Whether what has the keyboard's focus is pressed by Space: a button, a
/// chip, a row.
bool _onAButton() {
  final focused = primaryFocus?.context;
  return focused != null && Actions.maybeFind<ActivateIntent>(focused) != null;
}

class PlayPauseIntent extends Intent {
  const PlayPauseIntent();
}

class SearchLibraryIntent extends Intent {
  const SearchLibraryIntent();
}

class GoToSearchIntent extends Intent {
  const GoToSearchIntent();
}

class GoBackIntent extends Intent {
  const GoBackIntent();
}

class PreviousTrackIntent extends Intent {
  const PreviousTrackIntent();
}

class NextTrackIntent extends Intent {
  const NextTrackIntent();
}

/// Runs [run] when its key is pressed, if [enabled] says it may; if not,
/// the key goes on to whatever else wants it.
class _KeyAction<T extends Intent> extends Action<T> {
  _KeyAction({required this.enabled, required this.run});

  final bool Function() enabled;
  final void Function() run;

  @override
  bool isEnabled(T intent) => enabled();

  @override
  Object? invoke(T intent) {
    run();
    return null;
  }
}
