import 'dart:async';
import 'dart:io';

/// How often the device's network addresses are looked at.
const _every = Duration(seconds: 3);

/// Each time the device's network addresses are not what they were: see
/// `networkChangesProvider`.
Stream<void> networkChanges() {
  late final StreamController<void> changes;
  Timer? timer;
  String? last;
  var looking = false;

  Future<void> look() async {
    if (looking) return;
    looking = true;
    try {
      final interfaces = await NetworkInterface.list();
      final now = [
        for (final interface in interfaces)
          for (final address in interface.addresses)
            '${interface.name} ${address.address}',
      ]..sort();
      final joined = now.join(',');
      if (last != null && joined != last && !changes.isClosed) {
        changes.add(null);
      }
      last = joined;
    } on Object {
      // Not to be had just now: looked at again next time.
    } finally {
      looking = false;
    }
  }

  changes = StreamController<void>(
    onListen: () {
      unawaited(look());
      timer = Timer.periodic(_every, (_) => unawaited(look()));
    },
    onCancel: () {
      timer?.cancel();
      timer = null;
    },
  );
  return changes.stream;
}
