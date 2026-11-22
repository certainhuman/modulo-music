// Starts a log of this run when the app was asked for one on its command
// line: on a computer. A web browser has no command line.
export 'start_logging_io.dart'
    if (dart.library.js_interop) 'start_logging_web.dart';
