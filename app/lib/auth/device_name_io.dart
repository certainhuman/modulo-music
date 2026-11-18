import 'dart:io';

/// This device's name and its operating system, e.g. `studio-pc (windows)`.
String deviceName() =>
    '${Platform.localHostname} (${Platform.operatingSystem})';
