import 'dart:io';

import 'package:flutter_riverpod/misc.dart';
import 'package:modulo/auth/device_name_io.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/offline/background_transport.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/wifi_only.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/src/rust/frb_generated.dart';
import 'package:modulo/system/start_system_media_session.dart';
import 'package:modulo/system/system_media_session.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sets up what the app needs from a computer or phone, and returns the
/// overrides that hand it to the app: the Rust bridge, the system's media
/// controls and credential store, a folder to keep downloads in, what the
/// device is called, and on a phone, how downloads go and what network it
/// is on.
Future<List<Override>> platformOverrides(SharedPreferences preferences) async {
  // A phone is asked what it is called while the rest is set up.
  final name = loadDeviceName();
  await RustLib.init();
  final systemMedia = await startSystemMediaSession();
  // The app's own data folder, which the system does not clear on a whim the
  // way it may clear a cache folder: downloads are meant to stay.
  final dataFolder = await getApplicationSupportDirectory();
  // On Windows, Linux and macOS the app draws the window's title bar
  // itself (on macOS, all but its buttons), from its first frame. Where
  // the system keeps it, on Linux when asked to, the runner says how the
  // window is, and can have it cover the whole screen.
  final chrome = await WindowChrome.takeOver();
  final window = chrome ?? await WindowChrome.ask();

  return [
    deviceNameProvider.overrideWithValue(await name),
    windowChromeProvider.overrideWithValue(chrome),
    windowAtStartProvider.overrideWithValue(window),
    systemMediaSessionProvider.overrideWithValue(systemMedia),
    tokenStoreProvider.overrideWithValue(createTokenStore(preferences)),
    offlineStoreProvider.overrideWithValue(
      FileOfflineStore(Directory('${dataFolder.path}/offline')),
    ),
    if (Platform.isAndroid || Platform.isIOS) ...[
      // On a phone the app is often in the background or closed, and the
      // system can download for it meanwhile: iOS suspends an app soon after
      // it leaves the screen unless it is playing. On a computer it stays
      // open.
      downloadTransportProvider.overrideWith(
        (ref) => BackgroundTransport(
          api: () => ref.read(serverApiProvider),
          store: () => ref.read(offlineStoreProvider),
        ),
      ),
      // And it is often on mobile data, where downloads may wait for Wi-Fi.
      wifiOnlyAvailableProvider.overrideWithValue(true),
      onWiFiProvider.overrideWith((ref) => watchWiFi()),
    ],
  ];
}
