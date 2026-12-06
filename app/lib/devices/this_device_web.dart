import 'package:modulo/devices/device_glyph.dart';
import 'package:web/web.dart' as web;

/// This browser's system and shape, as `web/android/phone`.
String describeThisDevice() => webPlatform(web.window.navigator.userAgent);
