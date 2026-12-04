// The runner the app's window is in, as on Windows, for tests: it notes
// what the app asks of it and, asked to have the window cover the whole
// screen or to bring it back, says how the window then is, as the real one
// does.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/shell/window_frame.dart';

/// How the window is as the app starts, in a runner that can have it cover
/// the whole screen.
const windowThatCanCoverTheScreen = WindowState(canFullscreen: true);

class FakeWindowRunner {
  FakeWindowRunner(this._tester) {
    final messenger = _tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(WindowChrome.channel, _asked);
    addTearDown(
      () => messenger.setMockMethodCallHandler(WindowChrome.channel, null),
    );
  }

  final WidgetTester _tester;

  /// What the app asked of it, by method, in turn.
  final calls = <String>[];

  /// Whether the window covers the whole screen.
  bool fullscreen = false;

  Future<Object?> _asked(MethodCall call) async {
    calls.add(call.method);
    if (call.method == 'setFullscreen') {
      fullscreen = call.arguments as bool;
      await _tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        WindowChrome.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('changed', {
            'maximized': false,
            'active': true,
            'fullscreen': fullscreen,
          }),
        ),
        (_) {},
      );
    }
    return null;
  }
}
