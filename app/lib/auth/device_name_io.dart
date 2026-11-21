import 'dart:io';

import 'package:flutter/services.dart';
import 'package:modulo/auth/phone_name.dart';

/// This computer's name and its operating system, e.g. `studio-pc
/// (windows)`. A phone's host name is always `localhost`, so on Android it
/// is only a stand-in until [loadDeviceName] has asked the phone.
String deviceName() => Platform.isAndroid
    ? fallbackPhoneName
    : '${Platform.localHostname} (${Platform.operatingSystem})';

/// This device's name as its owner knows it: on a phone, the name in its
/// settings (`Galaxy S24 Ultra`); elsewhere, [deviceName]. Read once when
/// the app starts.
Future<String> loadDeviceName() =>
    Platform.isAndroid ? askPhoneName() : Future.value(deviceName());

/// The app's Android side, which says what the phone is called.
const phoneChannel = MethodChannel('modulo/device');

/// Asks the phone what it is called. A build of the app that cannot say,
/// or a phone that will not, gets [fallbackPhoneName].
Future<String> askPhoneName() async {
  try {
    final about = await phoneChannel.invokeMapMethod<String, Object?>('about');
    String? text(String key) => switch (about?[key]) {
      final String value => value,
      _ => null,
    };
    return phoneName(
      given: text('name'),
      manufacturer: text('manufacturer'),
      model: text('model'),
    );
  } on PlatformException {
    return fallbackPhoneName;
  } on MissingPluginException {
    return fallbackPhoneName;
  }
}
