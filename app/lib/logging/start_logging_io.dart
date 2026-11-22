import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:modulo/logging/launch_log.dart';
import 'package:path_provider/path_provider.dart';

/// Starts the log of this run when [arguments] ask for one with `--log`,
/// and says where it is on the app's standard output. Without `--log` it
/// does nothing at all. A phone starts the app with no arguments.
Future<void> startLogging(List<String> arguments) async {
  final options = LaunchOptions.parse(arguments);
  if (!options.log) return;
  final file = File(options.logFile ?? await defaultLogFile());
  final log = openLaunchLog(file, arguments);
  if (log == null) return;
  LaunchLog.current = log;
  logUncaughtErrors(log);
}

/// The app's own log file, in its data folder: on Linux, for example,
/// `~/.local/share/com.modulomusic.modulo/modulo.log`.
Future<String> defaultLogFile() async {
  final folder = await getApplicationSupportDirectory();
  return '${folder.path}${Platform.pathSeparator}modulo.log';
}

/// A log file grown past this many bytes is started over when the app
/// starts, so that one left on for weeks cannot fill the disk.
const maxLogBytes = 10 * 1024 * 1024;

/// A log that adds to [file], beginning with an entry that says a run
/// started, how, and on what. `null`, and said why, if [file] cannot be
/// written.
LaunchLog? openLaunchLog(
  File file,
  List<String> arguments, {
  int maxBytes = maxLogBytes,
}) {
  try {
    file.parent.createSync(recursive: true);
    final full = file.existsSync() && file.lengthSync() > maxBytes;
    final out = file.openSync(
      mode: full ? FileMode.writeOnly : FileMode.writeOnlyAppend,
    );
    final log = LaunchLog(out.writeStringSync, close: out.closeSync)
      ..write(
        'Modulo started on ${Platform.operatingSystem} '
        '(${Platform.operatingSystemVersion}), locale ${Platform.localeName}, '
        'process $pid, arguments: ${arguments.join(' ')}',
        name: 'modulo',
        level: 800,
      );
    debugPrint('Modulo logs to ${file.absolute.path}');
    return log;
  } on FileSystemException catch (error) {
    debugPrint('Modulo cannot log to ${file.path}: $error');
    return null;
  }
}
