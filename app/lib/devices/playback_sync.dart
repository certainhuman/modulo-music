import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/remote_link.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// What the app knows of the account's devices.
class DevicesState {
  const DevicesState({
    this.connected = false,
    this.thisDevice,
    this.devices = const {},
  });

  /// Whether the devices channel is open. Other devices are only known,
  /// and can only be controlled, while it is.
  final bool connected;

  /// This device's ID, once the server has said.
  final String? thisDevice;

  /// Every device the server told of, this one included.
  final Map<String, RemoteDevice> devices;

  /// This device as the server knows it: its name, mostly.
  RemoteDevice? get self => devices[thisDevice];

  /// The others: those online first, then those with something to carry on
  /// from, the most recently heard from first.
  ///
  /// One that is offline and named like this device or one online is left
  /// out: most likely the same device, signed in again since.
  List<RemoteDevice> get others {
    final names = {
      ?self?.name,
      for (final device in devices.values)
        if (device.online && device.id != thisDevice) device.name,
    };
    final others = [
      for (final device in devices.values)
        if (device.id != thisDevice &&
            (device.online ||
                (device.hasQueue && !names.contains(device.name))))
          device,
    ];
    others.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.seenAgo.compareTo(b.seenAgo);
    });
    return others;
  }

  /// Others that are online.
  List<RemoteDevice> get online => [
    for (final device in others)
      if (device.online) device,
  ];
}

class DevicesNotifier extends Notifier<DevicesState> {
  @override
  DevicesState build() => const DevicesState();

  // ignore: use_setters_to_change_properties
  void _set(DevicesState state) => this.state = state;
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

/// What kind of device this is, as other devices are told: it picks the
/// icon they show for it.
String get thisPlatform =>
    kIsWeb ? 'web' : defaultTargetPlatform.name.toLowerCase();

/// Keeps the devices channel open while the app is signed in and online:
/// tells the server what this device plays, keeps [devicesProvider] up to
/// date, passes commands to other devices and obeys theirs.
///
/// When the server cannot be reached it tries again after a while, saying
/// nothing; the rest of the app goes on as it would without it.
class PlaybackSync {
  PlaybackSync(this._ref) {
    _ref
      ..listen(onlineProvider, (_, _) => _reconsider())
      ..listen(
        sessionProvider.select((session) => session.value?.identity),
        (_, _) => _restart(),
      )
      ..listen(serverUrlProvider, (_, _) => _restart())
      ..listen(playbackProvider, (_, _) => _playbackChanged())
      ..listen(volumeProvider, (_, _) => _playbackChanged());
    _positions = _ref
        .read(playbackEngineProvider)
        .position
        .listen(_positionChanged);
    _link = _ref.read(remoteLinkProvider)..send = command;
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // In use again: if another copy of the app took over meanwhile, this
        // one takes it back.
        _replaced = false;
        _attempts = 0;
        _reconsider();
      },
      onHide: _reportNow,
    );
    _reconsider();
  }

  /// The waits between tries to connect, the last repeated for as long as
  /// it takes.
  static const waits = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// How often a device that is playing says how far in it is.
  static const heartbeat = Duration(seconds: 30);

  /// Changes coming together are told together, after this long.
  static const settle = Duration(milliseconds: 250);

  final Ref _ref;
  late final RemoteLink _link;
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<Duration> _positions;

  SyncChannel? _channel;
  StreamSubscription<String>? _messages;
  bool _connecting = false;
  bool _disposed = false;
  Timer? _retry;
  int _attempts = 0;

  /// The server has no devices channel: not asked again until the app
  /// comes back online.
  bool _unsupported = false;

  /// Another copy of the app, signed in as this device, took over.
  bool _replaced = false;

  // What this device has told, to tell only what changed.
  List<QueueItem>? _queue;
  int _queueVersion = 0;
  bool _queueToSend = true;
  String? _told;
  Timer? _settling;
  Timer? _beat;
  Duration? _lastPosition;

  int _commands = 0;

  /// The device each command waiting on an answer was for, by ID.
  final _commandedDevices = <String, String>{};

  DevicesState get _devices => _ref.read(devicesProvider);

  set _devices(DevicesState state) =>
      _ref.read(devicesProvider.notifier)._set(state);

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  bool get _wanted =>
      !_disposed &&
      !_unsupported &&
      !_replaced &&
      _ref.read(onlineProvider) &&
      _ref.read(sessionProvider).value != null;

  void _reconsider() {
    if (!_ref.read(onlineProvider)) _unsupported = false;
    if (_wanted) {
      if (_channel == null && !_connecting) unawaited(_connect());
    } else {
      _retry?.cancel();
      unawaited(_disconnect());
    }
  }

  void _restart() {
    unawaited(_disconnect().then((_) => _reconsider()));
  }

  Future<void> _connect() async {
    _retry?.cancel();
    _connecting = true;
    final api = _ref.read(serverApiProvider);
    final connector = _ref.read(syncConnectorProvider);
    final identity = _ref.read(sessionProvider).value?.identity;
    SyncChannel channel;
    try {
      channel = await connector(syncUrl(api.baseUrl), api.authHeaders);
    } on SyncRefused catch (error) {
      _connecting = false;
      developer.log(
        'Could not open the devices channel: $error',
        name: 'modulo.devices',
      );
      if (error.status == 404) {
        _unsupported = true;
      } else {
        _tryAgainLater();
      }
      return;
    } on Object catch (error) {
      _connecting = false;
      developer.log(
        'Could not open the devices channel',
        name: 'modulo.devices',
        error: error,
      );
      _tryAgainLater();
      return;
    }
    _connecting = false;
    // Signed out, or someone else signed in, while it opened.
    if (!_wanted || _ref.read(sessionProvider).value?.identity != identity) {
      await channel.close();
      _reconsider();
      return;
    }
    _channel = channel;
    _messages = channel.messages.listen(
      _received,
      onDone: () => _ended(channel),
      cancelOnError: true,
    );
    channel.send(
      jsonEncode({'type': 'hello', 'platform': thisPlatform, 'version': 1}),
    );
  }

  void _tryAgainLater() {
    if (!_wanted) return;
    _retry?.cancel();
    _retry = Timer(waits[_attempts.clamp(0, waits.length - 1)], () {
      if (_channel == null && !_connecting && _wanted) unawaited(_connect());
    });
    _attempts++;
  }

  Future<void> _disconnect() async {
    final channel = _channel;
    if (channel == null) return;
    _channel = null;
    await _messages?.cancel();
    _messages = null;
    _lostTouch();
    await channel.close();
  }

  void _ended(SyncChannel channel) {
    if (!identical(_channel, channel)) return;
    _channel = null;
    _messages = null;
    switch (channel.closeCode) {
      // Replaced by another copy of this device, or signed out: the app
      // finds out about the latter by itself.
      case 4000:
        _replaced = true;
      case 4001:
        break;
      default:
        _tryAgainLater();
    }
    _lostTouch();
  }

  /// Without the channel, other devices can no longer be known or
  /// controlled.
  void _lostTouch() {
    _beat?.cancel();
    _settling?.cancel();
    if (!_disposed) {
      _devices = DevicesState(
        thisDevice: _devices.thisDevice,
        devices: {
          for (final device in _devices.devices.values)
            device.id: device.copyWith(online: false),
        },
      );
    }
    final remote = _disposed ? null : _ref.read(playbackProvider).remote;
    if (remote != null) {
      _controller.controlThisDevice();
      _say("Lost touch with ${remote.name}. Back to this device.");
    }
  }

  void _say(String message) =>
      _ref.read(deviceNoticeProvider.notifier).say(message);

  // --- What the server says ------------------------------------------------

  void _received(String text) {
    final Json frame;
    try {
      frame = jsonDecode(text) as Json;
    } on Object {
      return;
    }
    final now = _ref.read(clockProvider)();
    switch (frame['type']) {
      case 'welcome':
        _attempts = 0;
        final previous = _devices.devices;
        _devices = DevicesState(
          connected: true,
          thisDevice: frame['device_id'] as String?,
          devices: {
            for (final json in frame['devices'] as List<dynamic>? ?? const [])
              if (json case final Json json)
                json['id'] as String: RemoteDevice.fromJson(
                  json,
                  previous: previous[json['id']],
                  now: now,
                ),
          },
        );
        _queueToSend = true;
        _reportNow();
        unawaited(_replaceStandInName());
      case 'device':
        final json = frame['device'];
        if (json is! Json || json['id'] is! String) return;
        final id = json['id'] as String;
        final device = RemoteDevice.fromJson(
          json,
          previous: _devices.devices[id],
          now: now,
        );
        _devices = DevicesState(
          connected: _devices.connected,
          thisDevice: _devices.thisDevice,
          devices: {..._devices.devices, id: device},
        );
        final remote = _ref.read(playbackProvider).remote;
        if (remote?.id == id) {
          if (device.online) {
            _controller.mirror(device);
          } else {
            _controller.controlThisDevice();
            _say('${device.name} went offline. Back to this device.');
          }
        }
      case 'device_removed':
        final id = frame['id'];
        final gone = _devices.devices[id];
        _devices = DevicesState(
          connected: _devices.connected,
          thisDevice: _devices.thisDevice,
          devices: {..._devices.devices}..remove(id),
        );
        if (gone != null && _ref.read(playbackProvider).remote?.id == id) {
          _controller.controlThisDevice();
          _say('${gone.name} was signed out. Back to this device.');
        }
      case 'command':
        unawaited(_obey(frame));
      case 'command_failed':
        final name = _commandedDevices.remove('${frame['id']}');
        _say("${name ?? 'That device'} isn't reachable just now.");
      case 'replaced':
        _replaced = true;
      case 'error':
        developer.log(
          'The server refused a frame: ${frame['message']}',
          name: 'modulo.devices',
        );
    }
  }

  /// Does what another device asked of this one's own playback. Anything
  /// asked of it brings it back if the app was controlling another device.
  Future<void> _obey(Json command) async {
    final controller = _controller;
    controller.controlThisDevice();
    final version = (command['queue_version'] as num?)?.toInt();
    // Asked about a place in a queue that has changed since: not done,
    // rather than done to the wrong track.
    final stale = version != null && version != _queueVersion;
    int number(String key) => (command[key] as num?)?.toInt() ?? -1;
    try {
      switch (command['action']) {
        case 'play':
          await controller.playSnapshot(PlayerSnapshot.fromJson(command));
        case 'pause':
          await controller.pause();
        case 'resume':
          await controller.resume();
        case 'next':
          await controller.next();
        case 'previous':
          await controller.previous();
        case 'seek':
          await controller.seek(
            Duration(milliseconds: number('position_ms').clamp(0, 1 << 40)),
          );
        case 'jump' when !stale:
          await controller.jumpTo(number('index'));
        case 'volume':
          if (command['level'] case final num level) {
            _ref.read(volumeProvider.notifier).set(level.toDouble());
          }
        case 'shuffle':
          final on = command['on'] == true;
          if (on != _ref.read(playbackProvider).shuffled) {
            await controller.toggleShuffle();
          }
        case 'repeat':
          final mode = Repeat.values
              .where((repeat) => repeat.name == command['mode'])
              .firstOrNull;
          if (mode != null) await controller.setRepeat(mode);
        case 'enqueue':
          await controller.enqueue(
            queueFromJson(command['items']),
            next: command['next'] == true,
          );
        case 'move' when !stale:
          await controller.moveInQueue(number('from'), number('to'));
        case 'remove' when !stale:
          await controller.removeFromQueue(number('index'));
        case 'clear_up_next':
          await controller.clearUpNext();
        case 'stop_radio':
          controller.stopRadio();
        case 'start_radio':
          final station = RadioStation.fromJson(command['station']);
          if (station == null) return;
          await controller.startRadio(
            station.seed,
            title: station.title,
            first: queueItemFromJson(command['first']),
          );
      }
    } on Object catch (error, stackTrace) {
      developer.log(
        'Could not do what another device asked',
        name: 'modulo.devices',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // --- Telling the server what this device plays -----------------------------

  void _playbackChanged() {
    // Counted at once, so a command about a place in the queue is checked
    // against the queue as it is.
    final queue = _controller.localState.queue;
    if (!identical(queue, _queue)) {
      _queue = queue;
      _queueVersion++;
      _queueToSend = true;
    }
    if (_channel == null) return;
    if (_settling?.isActive ?? false) return;
    _settling = Timer(settle, _report);
  }

  void _positionChanged(Duration position) {
    final last = _lastPosition;
    _lastPosition = position;
    // A jump, from seeking: worth saying at once. Playing moves it a little
    // at a time.
    if (last == null || (position - last).abs() < const Duration(seconds: 2)) {
      return;
    }
    if (_channel == null || (_settling?.isActive ?? false)) return;
    _settling = Timer(settle, _report);
  }

  void _reportNow() {
    _settling?.cancel();
    _report();
  }

  /// What this device itself plays now.
  PlayerSnapshot _snapshot() {
    final controller = _controller;
    final local = controller.localState;
    return PlayerSnapshot(
      queue: local.queue,
      queueVersion: _queueVersion,
      index: local.index,
      position: controller.localPosition,
      duration: local.duration,
      playing: local.playing,
      repeat: local.repeat,
      shuffled: local.shuffled,
      volume: _ref.read(volumeProvider.notifier).local,
      radio: local.radio,
    );
  }

  void _report() {
    final channel = _channel;
    if (channel == null || _disposed || !_devices.connected) return;
    _playbackChanged();
    _settling?.cancel();
    final snapshot = _snapshot();
    final told = jsonEncode(snapshot.toJson(withQueue: _queueToSend));
    _beat?.cancel();
    if (snapshot.playing) _beat = Timer(heartbeat, _report);
    // Nothing new, and not playing on.
    if (told == _told && !snapshot.playing) return;
    _told = told;
    _queueToSend = false;
    channel.send('{"type":"state","state":$told}');
  }

  // --- Asking other devices ----------------------------------------------------

  /// Asks [device] to do [action]. Says so if it cannot be asked.
  void command(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) {
    final channel = _channel;
    if (channel == null) {
      _say("${device.name} isn't reachable just now.");
      return;
    }
    final id = '${++_commands}';
    _commandedDevices[id] = device.name;
    if (_commandedDevices.length > 50) {
      _commandedDevices.remove(_commandedDevices.keys.first);
    }
    channel.send(
      jsonEncode({
        ...arguments,
        'type': 'command',
        'to': device.id,
        'id': id,
        'action': action,
      }),
    );
  }

  /// "Play on this device": plays here what [device] plays, from where it
  /// is now, and pauses it there.
  Future<void> playHere(RemoteDevice device) async {
    final state = device.state;
    if (state == null || state.current == null) return;
    final now = _ref.read(clockProvider)();
    final snapshot = state.copyWith(
      position: device.positionAt(now),
      playing: true,
    );
    final controller = _controller..controlThisDevice();
    await controller.playSnapshot(snapshot, play: true);
    if (device.playing) command(device, 'pause');
  }

  /// "Play on (device)": moves what is playing, here or on the device the
  /// app controls, to [device], which the app then controls.
  Future<void> playOn(RemoteDevice device) async {
    final controller = _controller;
    final source = _ref.read(playbackProvider).remote;
    final now = _ref.read(clockProvider)();
    final PlayerSnapshot snapshot;
    if (source == null) {
      final local = _snapshot();
      if (local.current == null) return;
      snapshot = local.copyWith(playing: true);
    } else {
      final played = source.state;
      if (played == null || played.current == null) return;
      snapshot = played.copyWith(
        position: source.positionAt(now),
        playing: true,
      );
      if (source.id == device.id) return;
    }
    command(device, 'play', snapshot.toJson());
    if (source != null && source.playing) command(source, 'pause');
    // What it plays is shown at once, as it will be in a moment.
    await controller.control(device.withState(snapshot, heardAt: now));
  }

  /// Has the app control [device].
  Future<void> control(RemoteDevice device) => _controller.control(device);

  /// Has the app control this device again.
  void controlThisDevice() => _controller.controlThisDevice();

  /// What the app called a phone before it could ask the phone its name:
  /// every Android phone's host name is `localhost`. A phone signed in
  /// then keeps it on the server, as names are given at sign-in.
  static const standInNames = {'localhost (android)'};

  /// Gives this device its own name in place of a stand-in it was signed in
  /// with, once the server has said what it calls it. A name its owner gave
  /// it stays.
  Future<void> _replaceStandInName() async {
    final known = _devices.self?.name;
    final name = _ref.read(deviceNameProvider);
    if (known == null || !standInNames.contains(known) || name == known) {
      return;
    }
    try {
      await rename(name);
    } on Object catch (error) {
      // It is tried again the next time the channel opens.
      developer.log(
        'Could not rename this device: $error',
        name: 'modulo.devices',
      );
    }
  }

  /// Renames this device on the server; throws if it cannot be reached.
  Future<void> rename(String name) async {
    final renamed = await _ref.read(serverApiProvider).renameDevice(name);
    final self = _devices.self;
    if (self != null) {
      _devices = DevicesState(
        connected: _devices.connected,
        thisDevice: _devices.thisDevice,
        devices: {
          ..._devices.devices,
          self.id: self.copyWith(name: renamed),
        },
      );
    }
  }

  void dispose() {
    _disposed = true;
    if (_link.send == command) _link.send = null;
    _retry?.cancel();
    _settling?.cancel();
    _beat?.cancel();
    unawaited(_positions.cancel());
    _lifecycle.dispose();
    final channel = _channel;
    _channel = null;
    unawaited(_messages?.cancel());
    if (channel != null) unawaited(channel.close());
  }
}

/// Created while signed in, by the app's shell.
final playbackSyncProvider = Provider<PlaybackSync>((ref) {
  final sync = PlaybackSync(ref);
  ref.onDispose(sync.dispose);
  return sync;
});
