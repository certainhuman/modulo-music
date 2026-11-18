import 'package:modulo/auth/browser_name.dart';
import 'package:web/web.dart' as web;

/// Which browser this is, on which system, e.g. `Firefox on Linux`. A web
/// page is not told the computer's name.
String deviceName() => browserName(web.window.navigator.userAgent);
