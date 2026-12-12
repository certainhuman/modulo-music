// Device icons: what each device says it is, its system and shape, and the
// icon drawn from that.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/devices/this_device.dart';

void main() {
  test('a platform says the system and the shape', () {
    final laptop = DeviceLook.of('windows/laptop');
    expect(laptop.system, 'windows');
    expect(laptop.shape, 'laptop');
    expect(laptop.web, isFalse);
    final browser = DeviceLook.of('web/android/phone');
    expect(browser.system, 'android');
    expect(browser.shape, 'phone');
    expect(browser.web, isTrue);
  });

  test('apps from before said only the system, which gives a shape', () {
    expect(DeviceLook.of('linux').shape, 'desktop');
    expect(DeviceLook.of('macos').shape, 'desktop');
    expect(DeviceLook.of('android').shape, 'phone');
    expect(DeviceLook.of('ios').shape, 'phone');
    expect(DeviceLook.of('web').shape, isNull);
    expect(DeviceLook.of('web').web, isTrue);
    expect(DeviceLook.of(null).shape, isNull);
    expect(DeviceLook.of('fuchsia/toaster').shape, isNull);
  });

  test("a browser's system and shape come from its user agent", () {
    expect(
      webPlatform(
        'Mozilla/5.0 (Linux; Android 14; SM-S921B) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36',
      ),
      'web/android/phone',
    );
    expect(
      webPlatform(
        'Mozilla/5.0 (Linux; Android 14; SM-X710) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0 Safari/537.36',
      ),
      'web/android/tablet',
    );
    expect(
      webPlatform(
        'Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15',
      ),
      'web/ios/tablet',
    );
    expect(
      webPlatform(
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 '
        'Firefox/133.0',
      ),
      'web/windows/desktop',
    );
    expect(
      webPlatform('Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) Chrome/131.0'),
      'web/chromeos/laptop',
    );
    expect(webPlatform('curl/8.0'), 'web');
    // Each fits in what the server keeps of it.
    expect(
      webPlatform('Mozilla/5.0 (X11; CrOS x86_64) Chrome/131.0').length,
      lessThanOrEqualTo(20),
    );
  });

  test('this device says its system, and its shape where it can tell', () {
    expect(describeThisDevice(), matches(RegExp(r'^android/(phone|tablet)$')));
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      expect(
        describeThisDevice(),
        matches(RegExp(r'^windows(/(desktop|laptop))?$')),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a device is drawn as its shape, and one that says too '
      'little as a globe or a device of no kind', (tester) async {
    Future<void> show(String? platform) => tester.pumpWidget(
      MaterialApp(home: Center(child: DeviceGlyph(platform, size: 24))),
    );
    await show('linux/laptop');
    expect(find.byType(Icon), findsNothing);
    expect(
      find.descendant(
        of: find.byType(DeviceGlyph),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(DeviceGlyph)), const Size(24, 24));
    await show('web');
    expect(find.byIcon(Icons.language), findsOneWidget);
    await show('something else');
    expect(find.byIcon(Icons.devices_other), findsOneWidget);
  });
}
