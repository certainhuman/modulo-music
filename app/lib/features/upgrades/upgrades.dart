import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// How often the server is asked about someone's upgrades while any of them
/// waits or is under way.
const upgradesPollBusy = Duration(seconds: 3);

/// How often otherwise, to hear of upgrades asked for on another device.
const upgradesPollIdle = Duration(minutes: 1);

/// The upgrades the signed-in person asked for that wait or are under way,
/// and those that ended in the last week. Asked again every
/// [upgradesPollBusy] while any is busy, and every [upgradesPollIdle]
/// otherwise; empty while the server cannot be reached.
final upgradesProvider = FutureProvider<Upgrades>((ref) async {
  if (!ref.watch(onlineProvider)) return const Upgrades();
  final api = ref.watch(serverApiProvider);
  var again = upgradesPollIdle;
  try {
    final upgrades = await api.upgrades();
    if (upgrades.busy.isNotEmpty) again = upgradesPollBusy;
    return upgrades;
  } finally {
    if (ref.mounted) {
      final timer = Timer(again, ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }
  }
});

/// The signed-in person's latest upgrade of a track, if they asked for one
/// lately: how it stands, and the track as the server has it now. A row
/// says what audio an upgrade got from [UpgradeItem.audio], not from the
/// list it is in, which may have been loaded before the upgrade ended.
final myUpgradeProvider = Provider.family<UpgradeItem?, String>(
  (ref, trackId) => ref.watch(
    upgradesProvider.select((upgrades) => upgrades.value?.of(trackId)),
  ),
);
