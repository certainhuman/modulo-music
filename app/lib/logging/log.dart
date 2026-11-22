import 'dart:developer' as developer;

import 'package:modulo/logging/launch_log.dart';

/// Reports something that went wrong, or is worth knowing, while the app
/// runs.
///
/// It goes to the debugger, as `dart:developer`'s log does, and also into
/// the log file when the app was started with `--log` (see [LaunchLog]).
void log(
  String message, {
  String name = '',
  Object? error,
  StackTrace? stackTrace,
  int level = 0,
}) {
  developer.log(
    message,
    name: name,
    error: error,
    stackTrace: stackTrace,
    level: level,
  );
  LaunchLog.current?.write(
    message,
    name: name,
    error: error,
    stackTrace: stackTrace,
    level: level,
  );
}
