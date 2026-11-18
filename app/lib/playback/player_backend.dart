// What plays underneath media_kit's player: libmpv on a computer or phone,
// and in a web browser, the browser's own media element. Each reaches parts
// of it that media_kit leaves out, and only compiles where it runs.
export 'player_backend_native.dart'
    if (dart.library.js_interop) 'player_backend_web.dart';
