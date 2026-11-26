import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// How long a song downloaded only for being a favorite stays on the
/// device after it is no longer one: long enough that a heart taken back
/// by mistake, and given again, costs no second download.
const favoriteGrace = Duration(days: 1);

/// Whether every favorite of the signed-in account is downloaded to this
/// device. Off at first.
///
/// Other settings are the device's, but this one is kept for each account
/// on each server: it decides what fills that account's downloads, which
/// are its own (see `OfflineOwner`), and someone else signing in here
/// should not find their favorites downloading because of it.
class DownloadFavoritesSetting extends Notifier<bool> {
  String? _key;

  @override
  bool build() {
    final server = ref.watch(serverUrlProvider);
    final userId = ref.watch(
      sessionProvider.select((session) => session.value?.user.id),
    );
    if (userId == null || !ref.watch(downloadsAvailableProvider)) {
      _key = null;
      return false;
    }
    final key = _key = 'download_favourites:$server:$userId';
    return ref.watch(sharedPreferencesProvider).getBool(key) ?? false;
  }

  Future<void> set(bool on) async {
    final key = _key;
    if (key == null) return;
    state = on;
    await ref.read(sharedPreferencesProvider).setBool(key, on);
  }
}

final downloadFavoritesProvider =
    NotifierProvider<DownloadFavoritesSetting, bool>(
      DownloadFavoritesSetting.new,
    );

/// What [downloadFavoritesProvider] asks to keep on the device: nothing
/// while it is off, and while it is on the favorites, or `null` for them
/// while they are not known, as when they are still loading, could not be
/// loaded, or are being looked at again after a change.
typedef FavoritesToKeep = ({bool on, List<ListedTrack>? tracks});

final favoritesToKeepProvider = Provider<FavoritesToKeep>((ref) {
  if (!ref.watch(downloadFavoritesProvider)) return (on: false, tracks: null);
  final favorites = ref.watch(favoritesProvider);
  // While loading again, the value is the one from before, which may even
  // be another account's: no reason to keep or let go of anything.
  if (favorites.isLoading || favorites.hasError) {
    return (on: true, tracks: null);
  }
  return (on: true, tracks: favorites.value);
});
