import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_choice.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Music on its way from one device to another: it plays on where it was
/// until the other is heard from.
class Moving {
  const Moving({required this.name, this.to});

  /// The ID of the device it goes to; `null` for this one.
  final String? to;

  /// That device's name.
  final String name;
}

/// What the app knows of the account's devices.
class DevicesState {
  const DevicesState({
    this.connected = false,
    this.thisDevice,
    this.devices = const {},
    this.moving,
    this.waitingFor,
    this.cantReach = false,
    this.handedTo,
  });

  /// Whether the devices channel is open. Other devices are only known,
  /// and can only be controlled, while it is.
  final bool connected;

  /// This device's ID, once the server has said.
  final String? thisDevice;

  /// Every device the server told of, this one included.
  final Map<String, RemoteDevice> devices;

  /// What is on its way to another device, or to this one.
  final Moving? moving;

  /// The name of a device that is taking its time to answer.
  final String? waitingFor;

  /// Whether the device controlled has been out of touch too long to be
  /// expected back any moment.
  final bool cantReach;

  /// The device controlled, where what it plays went to it from this one.
  final String? handedTo;

  /// This device as the server knows it: its name, mostly.
  RemoteDevice? get self => devices[thisDevice];

  /// The others: those online, by name, so each stays where it was, then
  /// those with something to carry on from, the most recently heard from
  /// first.
  ///
  /// One that is offline and named like this device or one online is left
  /// out: most likely the same device, signed in again since.
  List<RemoteDevice> get others => listed(null);

  /// [others], and [controlled] wherever it stands: a device out of touch
  /// is still the one the player controls.
  List<RemoteDevice> listed(RemoteDevice? controlled) {
    final names = {
      ?self?.name,
      for (final device in devices.values)
        if (device.online && device.id != thisDevice) device.name,
    };
    final listed = [
      for (final device in devices.values)
        if (device.id != thisDevice &&
            (device.online ||
                device.id == controlled?.id ||
                (device.hasQueue && !names.contains(device.name))))
          device,
      if (controlled != null && !devices.containsKey(controlled.id)) controlled,
    ];
    listed.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      if (!a.online) {
        final heard = b.seenAt.compareTo(a.seenAt);
        if (heard != 0) return heard;
      }
      final named = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return named != 0 ? named : a.id.compareTo(b.id);
    });
    return listed;
  }

  /// Others that are online.
  List<RemoteDevice> get online => [
    for (final device in others)
      if (device.online) device,
  ];

  DevicesState copyWith({
    bool? connected,
    String? thisDevice,
    Map<String, RemoteDevice>? devices,
    Moving? Function()? moving,
    String? Function()? waitingFor,
    bool? cantReach,
    String? Function()? handedTo,
  }) => DevicesState(
    connected: connected ?? this.connected,
    thisDevice: thisDevice ?? this.thisDevice,
    devices: devices ?? this.devices,
    moving: moving == null ? this.moving : moving(),
    waitingFor: waitingFor == null ? this.waitingFor : waitingFor(),
    cantReach: cantReach ?? this.cantReach,
    handedTo: handedTo == null ? this.handedTo : handedTo(),
  );
}

/// The account's devices, as the devices channel tells of them (see
/// [PlaybackSync]), and what is under way with them.
class DevicesNotifier extends Notifier<DevicesState> {
  @override
  DevicesState build() {
    ref.onDispose(() => _outOfTouch?.cancel());
    return const DevicesState();
  }

  /// A device out of touch this long is no longer said to be reconnecting.
  static const cantReachAfter = Duration(seconds: 30);

  /// Running while the device controlled is out of touch, until it can no
  /// longer be expected back any moment.
  Timer? _outOfTouch;

  /// Says, after a while, that [controlled], the device controlled, being
  /// out of touch, can't be reached, rather than that it is reconnecting.
  void watchTouch(RemoteDevice? controlled) {
    if (controlled == null || controlled.online) {
      _outOfTouch?.cancel();
      _outOfTouch = null;
      if (state.cantReach) cantReach(false);
      return;
    }
    _outOfTouch ??= Timer(cantReachAfter, () {
      cantReach(true);
    });
  }

  /// What the app called a phone before it could ask the phone its name:
  /// every Android phone's host name is `localhost`. A phone signed in
  /// then keeps it on the server, as names are given at sign-in.
  static const standInNames = {'localhost (android)'};

  /// Gives this device its own name in place of a stand-in it was signed in
  /// with, once the server has said what it calls it. A name its owner gave
  /// it stays.
  Future<void> replaceStandInName() async {
    final known = state.self?.name;
    final name = ref.read(deviceNameProvider);
    if (known == null || !standInNames.contains(known) || name == known) {
      return;
    }
    try {
      await rename(name);
    } on Object catch (error) {
      // It is tried again the next time the channel opens.
      log('Could not rename this device: $error', name: 'modulo.devices');
    }
  }

  /// Renames this device on the server; throws if it cannot be reached.
  Future<void> rename(String name) async {
    final named = await ref.read(serverApiProvider).renameDevice(name);
    if (ref.mounted) renamed(named);
  }

  /// Takes [device], offline, off the account's list until it connects
  /// again, as of now: should the server not take it, it is back, and
  /// why is said.
  Future<void> forget(RemoteDevice device) async {
    final id = device.id;
    final was = state.devices[id];
    if (was == null || was.online) return;
    remove(id);
    try {
      await ref.read(serverApiProvider).removeDevice(id);
    } on Object catch (error) {
      // Heard of since, it stands as the server said.
      if (!ref.mounted || state.devices.containsKey(id)) return;
      putBack(was);
      final name = was.name;
      final said = switch (error) {
        // Online again: that it is shows why.
        ServerException(code: 'device_online') => null,
        ServerException(code: 'not_found') =>
          "Couldn't remove $name: this server is older than the app.",
        _ => "Couldn't remove $name. $error",
      };
      if (said != null) ref.read(deviceNoticeProvider.notifier).say(said);
    }
  }

  /// The channel opened, and the server's [welcome], heard at [now], says
  /// which device this is and which devices the account has.
  void welcomed(Json welcome, {required DateTime now, Duration? serverAhead}) {
    final previous = state.devices;
    state = state.copyWith(
      connected: true,
      thisDevice: welcome['device_id'] as String?,
      devices: {
        for (final json in welcome['devices'] as List<dynamic>? ?? const [])
          if (json case final Json json)
            json['id'] as String: RemoteDevice.fromJson(
              json,
              previous: previous[json['id']],
              now: now,
              serverAhead: serverAhead,
            ),
      },
    );
  }

  /// Takes in what the server says of a device, [json], heard at [now]:
  /// returns it as it was, if known, and as it is now.
  ({RemoteDevice? was, RemoteDevice device}) heard(
    Json json, {
    required DateTime now,
    Duration? serverAhead,
  }) {
    final id = json['id'] as String;
    final was = state.devices[id];
    final device = RemoteDevice.fromJson(
      json,
      previous: was,
      now: now,
      serverAhead: serverAhead,
    );
    state = state.copyWith(devices: {...state.devices, id: device});
    return (was: was, device: device);
  }

  /// Takes the device with [id] off the list, returning it as it was.
  RemoteDevice? remove(Object? id) {
    final gone = state.devices[id];
    state = state.copyWith(devices: {...state.devices}..remove(id));
    return gone;
  }

  /// Puts [device] back on the list, as it was.
  void putBack(RemoteDevice device) =>
      state = state.copyWith(devices: {...state.devices, device.id: device});

  /// The channel closed: no device is known to be online any more, those
  /// that were last seen [now].
  void lostTouch(DateTime now) {
    state = state.copyWith(
      connected: false,
      devices: {
        for (final device in state.devices.values)
          device.id: device.copyWith(
            online: false,
            seenAt: device.online ? now : null,
          ),
      },
    );
  }

  /// Moves what devices said of when they were where they were by [by],
  /// as the server's clock is now known better.
  void toldAgain(Duration by) {
    state = state.copyWith(
      devices: {
        for (final MapEntry(:key, :value) in state.devices.entries)
          key: value.toldAgain(by),
      },
    );
  }

  /// This device's name is [name] now.
  void renamed(String name) {
    final self = state.self;
    if (self == null) return;
    state = state.copyWith(
      devices: {
        ...state.devices,
        self.id: self.copyWith(name: name),
      },
    );
  }

  /// That the device named [name] takes its time to answer, or with
  /// `null`, that none does.
  void waitingFor(String? name) =>
      state = state.copyWith(waitingFor: () => name);

  /// Whether the device controlled has been out of touch too long to be
  /// expected back any moment.
  void cantReach(bool cantReach) =>
      state = state.copyWith(cantReach: cantReach);

  /// The device controlled, where what it plays went to it from this one.
  void handedTo(String? id) => state = state.copyWith(handedTo: () => id);

  /// What is on its way to another device, or to this one.
  void moving(Moving? moving) => state = state.copyWith(moving: () => moving);
}

final devicesProvider = NotifierProvider<DevicesNotifier, DevicesState>(
  DevicesNotifier.new,
);

/// Something about other devices to tell the person in passing.
class DeviceNotice {
  const DeviceNotice(this.message);

  final String message;
}

class DeviceNotices extends Notifier<DeviceNotice?> {
  @override
  DeviceNotice? build() => null;

  void say(String message) => state = DeviceNotice(message);
}

final deviceNoticeProvider = NotifierProvider<DeviceNotices, DeviceNotice?>(
  DeviceNotices.new,
);

/// Whose music is in the player, to move: the device's the app controls,
/// or this one's (`null`), also while that one has none and this one has.
RemoteDevice? musicSource(PlaybackState playback) {
  final remote = playback.remote;
  if (remote == null) return null;
  return remote.hasQueue || playback.here?.current == null ? remote : null;
}

/// What [device] has, to choose by.
Holding holdingOf(RemoteDevice device) =>
    (playing: device.playing && device.hasQueue, hasQueue: device.hasQueue);

/// What this device has, as [local] is its own playback.
Holding holdingHere(PlaybackState local) => (
  playing: local.playing && local.current != null,
  hasQueue: local.current != null,
);
