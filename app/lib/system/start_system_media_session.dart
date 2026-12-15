import 'dart:io';

import 'package:modulo/logging/log.dart';
import 'package:modulo/src/rust/api/media_controls.dart' as rust;
import 'package:modulo/system/audio_service_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:modulo/system/windows_media_session.dart';

/// Connects to this platform's media controls.
///
/// System integration is a convenience, not a requirement: if it cannot be
/// set up, say on a Linux desktop without a session bus, the app still
/// plays, just without media keys.
Future<SystemMediaSession> startSystemMediaSession() async {
  try {
    if (rust.mediaControlsAvailable()) return WindowsMediaSession();
    if (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isMacOS ||
        Platform.isLinux) {
      return await AudioServiceSession.start();
    }
  } on Object catch (error, stackTrace) {
    log(
      'System media controls are unavailable',
      name: 'modulo.system',
      error: error,
      stackTrace: stackTrace,
    );
  }
  return const NoSystemMediaSession();
}
