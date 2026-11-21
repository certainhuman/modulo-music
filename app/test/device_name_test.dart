// What a computer or phone calls itself when it signs in, which is what the
// server shows for it in the list of where an account is signed in.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/auth/device_name_io.dart';
import 'package:modulo/auth/phone_name.dart';

void main() {
  group('a phone', () {
    test('goes by the name in its settings, and nothing after it', () {
      expect(
        phoneName(
          given: 'Galaxy S24 Ultra',
          manufacturer: 'samsung',
          model: 'SM-S928B',
        ),
        'Galaxy S24 Ultra',
      );
      expect(phoneName(given: '  Kitchen phone '), 'Kitchen phone');
    });

    test('without one, goes by its maker and model', () {
      expect(
        phoneName(manufacturer: 'samsung', model: 'SM-S928B'),
        'Samsung SM-S928B',
      );
      expect(
        phoneName(given: ' ', manufacturer: 'Google', model: 'Pixel 8'),
        'Google Pixel 8',
      );
      // The maker is not said twice where the model already says it.
      expect(
        phoneName(manufacturer: 'OnePlus', model: 'OnePlus 9'),
        'OnePlus 9',
      );
      expect(
        phoneName(manufacturer: 'oneplus', model: 'OnePlus 9'),
        'OnePlus 9',
      );
      expect(phoneName(manufacturer: '', model: 'Pixel 8'), 'Pixel 8');
    });

    test('that says nothing about itself is still an Android phone', () {
      expect(phoneName(), 'Android phone');
      expect(phoneName(manufacturer: 'Google', model: ' '), 'Android phone');
    });
  });

  group('asking the phone', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(phoneChannel, null));

    void phoneSays(Object? Function(MethodCall call) answer) => messenger
        .setMockMethodCallHandler(phoneChannel, (call) async => answer(call));

    test('names it from what it says', () async {
      final asked = <String>[];
      phoneSays((call) {
        asked.add(call.method);
        return {
          'name': 'Galaxy S24 Ultra',
          'manufacturer': 'samsung',
          'model': 'SM-S928B',
        };
      });
      expect(await askPhoneName(), 'Galaxy S24 Ultra');
      expect(asked, ['about']);
    });

    test('an older phone without a name in its settings', () async {
      phoneSays(
        (_) => {'name': null, 'manufacturer': 'motorola', 'model': 'moto g'},
      );
      expect(await askPhoneName(), 'Motorola moto g');
    });

    test('a build that cannot say, or a phone that will not', () async {
      // Nothing answers at all.
      expect(await askPhoneName(), 'Android phone');

      phoneSays((_) => throw PlatformException(code: 'denied'));
      expect(await askPhoneName(), 'Android phone');

      phoneSays((_) => {'name': 7, 'model': null});
      expect(await askPhoneName(), 'Android phone');
    });
  });

  test('a computer goes by its name and system', () async {
    final name = '${Platform.localHostname} (${Platform.operatingSystem})';
    expect(deviceName(), name);
    expect(await loadDeviceName(), name);
  });
}
