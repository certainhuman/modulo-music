import 'dart:convert';

import 'package:flutter_riverpod/misc.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/browser_offline_store.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/audio_service_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sets up what the app needs from a web browser, and returns the overrides
/// that hand it to the app.
///
/// The browser loaded the app from the server, so that is the server. It is
/// signed in with a cookie the server sets, which the browser sends by
/// itself, the audio element's requests included. It has no folder to keep
/// downloads in, and no Rust bridge.
Future<List<Override>> platformOverrides(SharedPreferences preferences) async {
  return [
    systemMediaSessionProvider.overrideWithValue(await _startMediaSession()),
    offlineStoreProvider.overrideWithValue(
      BrowserOfflineStore(owner: () => _signedInHere(preferences)),
    ),
    fixedServerUrlProvider.overrideWithValue(_pageServer()),
    cookieSessionProvider.overrideWithValue(true),
    downloadsAvailableProvider.overrideWithValue(false),
    // The browser holds pictures in memory, with the rest of the page.
    artOnDeviceProvider.overrideWithValue(50 * 1024 * 1024),
    coreVersionProvider.overrideWithValue(null),
  ];
}

/// The server the app was loaded from: the page's own address, without the
/// part after `#` that says where in the app it is.
Uri _pageServer() =>
    ServerApi.parseBaseUrl(Uri.base.resolve('.').toString()) ?? Uri.base;

/// The ID of the account last signed in here, as the session remembers it
/// under `user:` and the server's address: whose the documents the browser
/// keeps between visits are.
String? _signedInHere(SharedPreferences preferences) {
  final remembered = preferences.getString('user:${_pageServer()}');
  if (remembered == null) return null;
  try {
    return switch (jsonDecode(remembered)) {
      {'id': final String id} => id,
      _ => null,
    };
  } on FormatException {
    return null;
  }
}

/// The browser's Media Session, which media keys and the system's media
/// controls go through. Playback works without it.
Future<SystemMediaSession> _startMediaSession() async {
  try {
    return await AudioServiceSession.start();
  } on Object catch (error, stackTrace) {
    log(
      'The browser has no media controls to offer',
      name: 'modulo.system',
      error: error,
      stackTrace: stackTrace,
    );
    return const NoSystemMediaSession();
  }
}
