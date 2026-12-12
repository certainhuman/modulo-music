import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// This device's system and shape, as `windows/laptop` or `android/phone`:
/// the system as Flutter has it, so tests may set it, and the shape where
/// the device can say: a computer with a battery of its own is a laptop,
/// and a phone or tablet is told by its screen.
String describeThisDevice() {
  final system = defaultTargetPlatform.name.toLowerCase();
  String? shape;
  try {
    shape = switch (system) {
      'android' || 'ios' => _handheld(),
      'windows' when Platform.isWindows =>
        _windowsLaptop() ? 'laptop' : 'desktop',
      'linux' when Platform.isLinux => _linuxLaptop() ? 'laptop' : 'desktop',
      'macos' when Platform.isMacOS => _macLaptop() ? 'laptop' : 'desktop',
      _ => null,
    };
  } on Object {
    shape = null;
  }
  return shape == null ? system : '$system/$shape';
}

/// A tablet's screen is 600 points across at its narrowest, or more.
String _handheld() {
  final display = PlatformDispatcher.instance.displays.firstOrNull;
  if (display == null) return 'phone';
  final size = display.size / display.devicePixelRatio;
  return size.shortestSide >= 600 ? 'tablet' : 'phone';
}

/// Whether Windows has a battery of its own: `GetSystemPowerStatus` says
/// 128 for none, and 255 where it cannot tell.
bool _windowsLaptop() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final alloc = kernel
      .lookupFunction<
        Pointer<Uint8> Function(Uint32, IntPtr),
        Pointer<Uint8> Function(int, int)
      >('LocalAlloc');
  final free = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Uint8>),
        Pointer<Void> Function(Pointer<Uint8>)
      >('LocalFree');
  final status = kernel
      .lookupFunction<
        Int32 Function(Pointer<Uint8>),
        int Function(Pointer<Uint8>)
      >('GetSystemPowerStatus');
  // SYSTEM_POWER_STATUS: twelve bytes, zeroed; BatteryFlag is the second.
  final power = alloc(0x40, 12);
  if (power == nullptr) return false;
  try {
    if (status(power) == 0) return false;
    final flag = power[1];
    return flag != 128 && flag != 255;
  } finally {
    free(power);
  }
}

/// Whether Linux has a battery of its own, rather than a mouse's or a
/// keyboard's, which say their scope is a device.
bool _linuxLaptop() {
  final supplies = Directory('/sys/class/power_supply');
  if (!supplies.existsSync()) return false;
  String read(FileSystemEntity supply, String name) {
    try {
      return File('${supply.path}/$name').readAsStringSync().trim();
    } on FileSystemException {
      return '';
    }
  }

  return supplies.listSync().any(
    (supply) =>
        read(supply, 'type') == 'Battery' && read(supply, 'scope') != 'Device',
  );
}

/// Whether this Mac has a battery of its own, as `pmset` says.
bool _macLaptop() => '${Process.runSync('pmset', ['-g', 'batt']).stdout}'
    .contains('InternalBattery');
