import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the app's window is in sight: false while it is minimized, in
/// the background, or the screen is off.
///
/// What only moves on screen, such as the seek bar's time asked of the
/// engine many times a second, stops while it is out of sight, rather than
/// keep a phone busy in a pocket.
final appShownProvider = NotifierProvider<AppShown, bool>(AppShown.new);

class AppShown extends Notifier<bool> {
  @override
  bool build() {
    final listener = AppLifecycleListener(
      onShow: () => state = true,
      onHide: () => state = false,
    );
    ref.onDispose(listener.dispose);
    return switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => false,
      _ => true,
    };
  }
}
