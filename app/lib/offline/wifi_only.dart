import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/server_providers.dart';

/// Whether this device can be asked to download only on Wi-Fi: a phone,
/// which is often on mobile data that costs by the byte. `main` turns it on
/// there.
///
/// A computer is taken to be on a network where downloading costs nothing
/// more, and downloads on whatever it is on. Asking one to wait for Wi-Fi
/// would leave one on a cable waiting for ever. A web browser keeps no
/// downloads at all.
final wifiOnlyAvailableProvider = Provider<bool>((ref) => false);

/// Whether the device is on Wi-Fi now, and again whenever that changes.
/// `main` replaces it on phones, with what the system says; anywhere else
/// the device counts as always on Wi-Fi, see [wifiOnlyAvailableProvider].
final onWiFiProvider = StreamProvider<bool>((ref) => Stream.value(true));

/// Whether what the system says of the device's network, as
/// `connectivity_plus` lists it, is Wi-Fi.
///
/// Only Wi-Fi counts: with downloads restricted to Wi-Fi, a phone's system
/// lets them run over nothing else (from Android 9), not even a cable.
bool isWiFi(List<ConnectivityResult> network) =>
    network.contains(ConnectivityResult.wifi);

/// Whether the phone is on Wi-Fi, as the system says, from now on.
Stream<bool> watchWiFi() async* {
  final connectivity = Connectivity();
  yield isWiFi(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(isWiFi);
}

/// Whether downloads wait for Wi-Fi while this device is on another network,
/// such as mobile data, and carry on once it is on Wi-Fi again. On at
/// first, where it can be asked for: downloading every favourite can
/// queue hundreds of songs, too much to take from a data plan by surprise.
///
/// A setting of the device, as most are, whoever is signed in: it is about
/// what the device is on, not what is downloaded. Off wherever it cannot be
/// asked for (see [wifiOnlyAvailableProvider]), so downloads never wait
/// there.
class DownloadOnlyOnWiFi extends Notifier<bool> {
  static const _key = 'download_only_on_wifi';

  @override
  bool build() {
    if (!ref.watch(wifiOnlyAvailableProvider)) return false;
    return ref.watch(sharedPreferencesProvider).getBool(_key) ?? true;
  }

  Future<void> set(bool on) async {
    if (!ref.read(wifiOnlyAvailableProvider)) return;
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(_key, on);
  }
}

final downloadOnlyOnWiFiProvider = NotifierProvider<DownloadOnlyOnWiFi, bool>(
  DownloadOnlyOnWiFi.new,
);

/// Whether downloads wait for Wi-Fi right now: the setting asks for it and
/// the device is on something else. While the network is not known yet it
/// is taken to be Wi-Fi, so nothing is said to wait that may not.
final waitingForWiFiProvider = Provider<bool>(
  (ref) =>
      ref.watch(downloadOnlyOnWiFiProvider) &&
      !(ref.watch(onWiFiProvider).value ?? true),
);
