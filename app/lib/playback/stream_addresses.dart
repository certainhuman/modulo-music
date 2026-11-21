// Where the player fetches what it plays from: through a proxy on this
// device's loopback on a computer or phone, which only compiles where
// dart:io does, and straight from the server in a web browser, which keeps
// its connections open by itself.
export 'stream_addresses_native.dart'
    if (dart.library.js_interop) 'stream_addresses_web.dart';
