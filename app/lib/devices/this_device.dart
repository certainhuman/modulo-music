// What kind of device this is, as other devices are told: its system and
// shape, which pick the icon they show for it. See DeviceLook.
export 'this_device_io.dart'
    if (dart.library.js_interop) 'this_device_web.dart';
