import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/server/server_providers.dart';

/// The most downloads may take up on this device, in gigabytes of 1,024³
/// bytes, as file managers count them: `null` for no limit, as at first.
/// Once they take up that much, new downloads wait until there is room.
///
/// A setting of the device, as most are, whoever is signed in: it is about
/// the device's space. There is none where nothing is downloaded, as in a
/// web browser.
class DownloadLimit extends Notifier<int?> {
  static const _key = 'download_limit_gb';

  /// The limits there are to choose from.
  static const choices = [2, 5, 10, 20, 50];

  @override
  int? build() {
    if (!ref.watch(downloadsAvailableProvider)) return null;
    final saved = ref.watch(sharedPreferencesProvider).getInt(_key);
    return choices.contains(saved) ? saved : null;
  }

  Future<void> set(int? gigabytes) async {
    if (gigabytes != null && !choices.contains(gigabytes)) return;
    state = gigabytes;
    final preferences = ref.read(sharedPreferencesProvider);
    if (gigabytes == null) {
      await preferences.remove(_key);
    } else {
      await preferences.setInt(_key, gigabytes);
    }
  }
}

final downloadLimitProvider = NotifierProvider<DownloadLimit, int?>(
  DownloadLimit.new,
);

/// The limit set in [downloadLimitProvider], in bytes.
final downloadLimitBytesProvider = Provider<int?>(
  (ref) => switch (ref.watch(downloadLimitProvider)) {
    final gigabytes? => gigabytes * 1024 * 1024 * 1024,
    null => null,
  },
);
