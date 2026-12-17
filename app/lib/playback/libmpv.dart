// Which libmpv media_kit is to play with: on Linux, the one the app brings
// in its folder. A web browser plays with its own media element.
export 'libmpv_io.dart' if (dart.library.js_interop) 'libmpv_web.dart';
