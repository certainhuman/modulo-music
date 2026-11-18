// What the app needs from the platform it runs on, set up before it starts:
// a computer or phone, or a web browser.
export 'startup_io.dart' if (dart.library.js_interop) 'startup_web.dart';
