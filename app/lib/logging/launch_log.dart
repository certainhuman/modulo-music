import 'package:flutter/foundation.dart';

/// What the app was asked for on its command line, on a computer.
///
/// Only a log so far: `--log` keeps one in the app's data folder, and
/// `--log=<file>` keeps it in that file. Anything else is ignored, so that
/// an argument a launcher adds does not stop the app starting.
class LaunchOptions {
  const LaunchOptions({this.log = false, this.logFile});

  /// The options in [arguments]. The last `--log` given wins.
  factory LaunchOptions.parse(List<String> arguments) {
    var log = false;
    String? logFile;
    for (final argument in arguments) {
      if (argument == '--log') {
        log = true;
        logFile = null;
      } else if (argument.startsWith('--log=')) {
        log = true;
        final file = argument.substring('--log='.length);
        logFile = file.isEmpty ? null : file;
      }
    }
    return LaunchOptions(log: log, logFile: logFile);
  }

  /// Whether to keep a log of this run.
  final bool log;

  /// The file `--log=<file>` named, or `null` for the app's own log file.
  final String? logFile;
}

/// The log the app keeps of a run when it was started with `--log`, and
/// never otherwise.
///
/// Each entry goes straight to the file as it happens, not through a
/// buffer, so the entries before a crash are there even when the crash
/// takes the whole app down. Anything that looks like a token or password
/// is hidden first, so that the file can be shared.
class LaunchLog {
  LaunchLog(this._write, {this._clock = DateTime.now, this._close});

  /// The log of this run, or `null` when the app was started without
  /// `--log`.
  static LaunchLog? current;

  final void Function(String text) _write;

  final DateTime Function() _clock;

  final void Function()? _close;

  /// Closes the file. Entries written after go nowhere. The app never needs
  /// to: the system closes the file when the app ends, however it ends.
  void close() {
    try {
      _close?.call();
    } catch (_) {
      // Already closed.
    }
  }

  /// Adds an entry: [message], what [name] part of the app said it, and the
  /// [error] and [stackTrace] if there are any. [level] is as in
  /// `dart:developer`'s log: 1000 and up is an error, 900 a warning, 800
  /// information, and below that it goes unsaid.
  void write(
    String message, {
    String name = '',
    Object? error,
    StackTrace? stackTrace,
    int level = 0,
  }) {
    final entry = StringBuffer(_clock().toUtc().toIso8601String());
    if (levelName(level) case final label?) entry.write(' $label');
    if (name.isNotEmpty) entry.write(' $name');
    entry.write(': ${message.trimRight()}');
    if (error != null) entry.write('\n${_indent('$error')}');
    if (stackTrace != null && '$stackTrace'.trim().isNotEmpty) {
      entry.write('\n${_indent('$stackTrace')}');
    }
    try {
      _write('${hideSecrets('$entry')}\n');
    } catch (_) {
      // A log that cannot be written, say on a full disk, must not stop the
      // app or the code that was only reporting something.
    }
  }

  static String _indent(String text) => text
      .trimRight()
      .split('\n')
      .map((line) => '  ${line.trimRight()}')
      .join('\n');
}

/// What a log entry of [level] is called, or `null` for one below
/// information.
String? levelName(int level) => switch (level) {
  >= 1000 => 'ERROR',
  >= 900 => 'WARN',
  >= 800 => 'INFO',
  _ => null,
};

/// The level of a libmpv log message, as [LaunchLog.write] takes it.
int levelOfMpv(String level) => switch (level) {
  'fatal' || 'error' => 1000,
  'warn' => 900,
  'info' => 800,
  _ => 500,
};

/// [text] with each sign-in token, password or API key in it that it can
/// recognize replaced by `<hidden>`.
String hideSecrets(String text) {
  var hidden = text;
  for (final pattern in _secrets) {
    hidden = hidden.replaceAllMapped(pattern, (match) => '${match[1]}<hidden>');
  }
  return hidden;
}

final _secrets = [
  // An Authorization header.
  RegExp(r'(\bBearer\s+)[^\s",;]+', caseSensitive: false),
  // In an address or a form: ?token=…, &api_key=….
  RegExp(
    r'((?:^|[?&;\s])(?:token|access_token|password|api_?key)=)[^&\s"]+',
    caseSensitive: false,
  ),
  // In JSON: "token": "…".
  RegExp(
    r'("(?:token|access_token|password|api_?key)"\s*:\s*")[^"]*',
    caseSensitive: false,
  ),
];

/// Has [log] record the errors nothing else caught: those Flutter reports
/// while building, laying out or painting, and those thrown where nothing
/// waits for them. Both are still handled as they were before.
void logUncaughtErrors(LaunchLog log) {
  final present = FlutterError.onError;
  FlutterError.onError = (details) {
    final where = details.context?.toDescription();
    log.write(
      where == null || where.isEmpty
          ? 'Flutter caught an error'
          : 'Flutter caught an error thrown $where',
      name: 'flutter',
      error: details.exception,
      stackTrace: details.stack,
      level: 1000,
    );
    present?.call(details);
  };
  final handle = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    log.write(
      'Uncaught error',
      name: 'modulo',
      error: error,
      stackTrace: stackTrace,
      level: 1000,
    );
    return handle?.call(error, stackTrace) ?? false;
  };
}
