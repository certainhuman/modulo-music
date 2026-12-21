import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/at_rest.dart';
import 'package:modulo/devices/changes_elsewhere.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/devices/this_device.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/kept_queue.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/system/background_presence.dart';

/// What kind of device this is, as other devices are told: its system and
/// shape, as `windows/laptop`, which pick the icon they show for it (see
/// [DeviceLook]). Found out once.
String get thisPlatform => _thisPlatform;
final String _thisPlatform = describeThisDevice();

/// What comes over the devices channel: a frame, or the channel's end.
sealed class ChannelEvent {
  const ChannelEvent();
}

/// A frame the server sent, as it came.
class ChannelFrame extends ChannelEvent {
  const ChannelFrame(this.text);

  final String text;
}

/// The channel closed, or was given up: other devices can no longer be
/// known or controlled until it opens again.
class ChannelLost extends ChannelEvent {
  const ChannelLost();
}

/// The devices channel to the server: open while the app is signed in and
/// online, unless the device is at rest (see [atRestProvider]), and opened
/// again after a while when the server cannot be reached, saying nothing.
/// What comes over it is on [events]; [send] sends a frame while it is
/// open.
class DevicesChannel {
  DevicesChannel(this._ref) {
    _ref
      ..listen(onlineProvider, (_, _) => _reconsider())
      ..listen(atRestProvider, (_, rest) {
        // Back from rest, it is tried at once.
        if (!rest) _attempts = 0;
        _reconsider();
      })
      ..listen(serverUrlProvider, (_, _) => restart());
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // In use again: if another copy of the app took over meanwhile, this
        // one takes it back.
        _replaced = false;
        _attempts = 0;
        _reconsider();
      },
      onShow: () {
        _hidden = false;
        unawaited(_sayAsleep());
      },
      onHide: () {
        _hidden = true;
        unawaited(_sayAsleep());
      },
    );
    _reconsider();
  }

  /// How long connecting waits for the queue kept on the device to come
  /// back: see [KeptQueue].
  static const restoreWait = Duration(seconds: 10);

  /// The waits between tries to connect, the last repeated for as long as
  /// it takes.
  static const waits = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// A connection that lasts this long was worth making: the waits between
  /// tries start again from the first. One ended as soon as it opened does
  /// not start them again.
  static const steadyAfter = Duration(seconds: 10);

  final Ref _ref;
  late final BackgroundPresence _presence = _ref.read(
    backgroundPresenceProvider,
  );
  late final AppLifecycleListener _lifecycle;

  SyncChannel? _channel;
  StreamSubscription<String>? _messages;
  bool _connecting = false;
  bool _disposed = false;
  Timer? _retry;
  Timer? _steady;
  int _attempts = 0;

  /// The server has no devices channel: not asked again until the app
  /// comes back online.
  bool _unsupported = false;

  /// Another copy of the app, signed in as this device, took over.
  bool _replaced = false;

  /// Whether the app is out of sight.
  bool _hidden = switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  /// What the server was last told: that music sent here can't start, as
  /// the app is out of sight where nothing keeps it awake.
  bool _asleepTold = false;

  /// Single-subscription, so that the channel's end, said while a frame is
  /// being passed on (as when a command came too late), follows it rather
  /// than throw: a broadcast controller can't fire inside its own firing.
  final _events = StreamController<ChannelEvent>(sync: true);

  /// What comes over the channel, as it comes: for [PlaybackSync] alone.
  Stream<ChannelEvent> get events => _events.stream;

  /// The connection while the channel is open: what was sent by one that
  /// has closed since is not sent by another.
  SyncChannel? get current => _channel;

  /// Sends [frame] while the channel is open.
  void send(String frame) => _channel?.send(frame);

  bool get _wanted =>
      !_disposed &&
      !_unsupported &&
      !_replaced &&
      !_ref.read(atRestProvider) &&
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

  /// Closes the channel, and opens it again if it is still wanted.
  void restart() {
    unawaited(_disconnect().then((_) => _reconsider()));
  }

  /// Another copy of the app, signed in as this device, took over: the
  /// channel is not opened again until this one is in use again.
  void replaced() => _replaced = true;

  /// The server welcomed this device: the waits between tries start again
  /// once the connection has lasted.
  void welcomed() {
    _steady?.cancel();
    _steady = Timer(steadyAfter, () => _attempts = 0);
  }

  /// Tells the server afresh whether music sent here can start: a new
  /// connection starts out awake.
  void sayAwake() {
    _asleepTold = false;
    unawaited(_sayAsleep());
  }

  Future<void> _connect() async {
    _retry?.cancel();
    _connecting = true;
    // The queue this device kept from when the app last ran comes back
    // first, so the others are told of it rather than of an empty one.
    await _ref
        .read(keptQueueProvider)
        .restored
        .timeout(restoreWait, onTimeout: () {});
    if (_disposed) {
      _connecting = false;
      return;
    }
    final api = _ref.read(serverApiProvider);
    final connector = _ref.read(syncConnectorProvider);
    final identity = _ref.read(sessionProvider).value?.identity;
    SyncChannel channel;
    try {
      channel = await connector(syncUrl(api.baseUrl), api.authHeaders);
    } on SyncRefused catch (error) {
      _connecting = false;
      log('Could not open the devices channel: $error', name: 'modulo.devices');
      if (error.status == 404) {
        _unsupported = true;
      } else {
        _tryAgainLater();
      }
      return;
    } on Object catch (error) {
      _connecting = false;
      log(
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
      (text) {
        // What was still to come when it was given up is not heard.
        if (identical(_channel, channel)) _events.add(ChannelFrame(text));
      },
      onDone: () => _ended(channel),
      cancelOnError: true,
    );
    channel.send(
      jsonEncode({
        'type': 'hello',
        'platform': thisPlatform,
        'version': 1,
        // For the welcome to say what changed while it was closed.
        'changes_since': ?_ref.read(changesElsewhereProvider).since,
      }),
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
    // It stops at once, whenever the canceling is said to be over.
    unawaited(_messages?.cancel());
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

  void _lostTouch() {
    _steady?.cancel();
    if (!_events.isClosed) _events.add(const ChannelLost());
  }

  /// Tells the server, and so the account's other devices, whether music
  /// sent here can start: not out of sight where nothing keeps the app
  /// awake, such as in a phone's browser.
  Future<void> _sayAsleep() async {
    final asleep = _hidden && !await _presence.canPlayHidden();
    final channel = _channel;
    if (_disposed || channel == null || asleep == _asleepTold) return;
    _asleepTold = asleep;
    channel.send(jsonEncode({'type': 'asleep', 'asleep': asleep}));
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _steady?.cancel();
    _lifecycle.dispose();
    final channel = _channel;
    _channel = null;
    unawaited(_messages?.cancel());
    if (channel != null) unawaited(channel.close());
    unawaited(_events.close());
  }
}

/// The devices channel, opened by [PlaybackSync], which passes on what
/// comes over it.
final devicesChannelProvider = Provider<DevicesChannel>((ref) {
  final channel = DevicesChannel(ref);
  ref.onDispose(channel.dispose);
  return channel;
});
