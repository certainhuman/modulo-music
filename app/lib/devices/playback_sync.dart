import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/devices/this_device.dart';
import 'package:modulo/devices/device_choice.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/queue_window.dart';
import 'package:modulo/devices/remote_link.dart';
import 'package:modulo/devices/server_clock.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/kept_queue.dart';
import 'package:modulo/playback/local_player.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/in_step.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_follow.dart';
import 'package:modulo/system/background_presence.dart';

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

/// The account's devices, as the devices channel tells of them (see
/// [PlaybackSync]), and what is under way with them.
class DevicesNotifier extends Notifier<DevicesState> {
  @override
  DevicesState build() => const DevicesState();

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

/// What kind of device this is, as other devices are told: its system and
/// shape, as `windows/laptop`, which pick the icon they show for it (see
/// [DeviceLook]). Found out once.
String get thisPlatform => _thisPlatform;
final String _thisPlatform = describeThisDevice();

/// Keeps the devices channel open while the app is signed in and online:
/// tells the server what this device plays, keeps [devicesProvider] up to
/// date, passes commands to other devices and obeys theirs.
///
/// When the server cannot be reached it tries again after a while, saying
/// nothing; the rest of the app goes on as it would without it. A device
/// controlled is then waited for: what is meant for it is never done here
/// in its place.
///
/// Devices answer the commands that ask them to ([_answerAction], itself a
/// command): that one came, or what went wrong. A device from before
/// answers is known to have heard by what it says it plays.
class PlaybackSync {
  PlaybackSync(this._ref) {
    _ref
      ..listen(onlineProvider, (_, _) => _reconsider())
      ..listen(sessionProvider.select((session) => session.value?.identity), (
        _,
        _,
      ) {
        // The devices of whoever was signed in are not theirs to control,
        // nor their parties to be in.
        _endMove();
        _controller.controlThisDevice();
        _party = const PartyState();
        _partyOutOfTouch?.cancel();
        _restart();
      })
      ..listen(partyProvider, (_, party) {
        _link.toParty = party.following ? _toParty : null;
        _follower.check();
      })
      ..listen(serverUrlProvider, (_, _) => _restart())
      ..listen(playbackProvider, (_, _) => _playbackChanged())
      ..listen(volumeProvider, (_, _) => _playbackChanged());
    _positions = _ref
        .read(playbackEngineProvider)
        .position
        .listen(_positionChanged);
    _link = _ref.read(remoteLinkProvider)
      ..send = command
      ..outOfTouch = _sayOutOfTouch;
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
        _reportNow();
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

  /// How often a device that is playing says how far in it is.
  static const heartbeat = Duration(seconds: 30);

  /// The same for a device hosting a listen party, whose members keep in
  /// step by it.
  static const hostBeat = Duration(seconds: 5);

  /// The same just after what a party's host plays has changed, a few
  /// times: those listening find sooner that its word holds.
  static const hostBeatAfterChange = Duration(seconds: 1);

  /// How many times the clocks are compared on connecting, [clockGap]
  /// apart: the quickest round trips are the ones trusted.
  static const clockSamples = 5;
  static const clockGap = Duration(milliseconds: 100);

  /// How often the clocks are compared again while in a listen party, as
  /// two clocks drift apart by some milliseconds a minute; and otherwise.
  static const clockEvery = Duration(seconds: 5);
  static const clockEveryAlone = Duration(minutes: 1);

  /// Where a report could only roughly say when this device was where it
  /// says, as when a song begins, it says it again exactly after this long.
  static const exactlyAfter = Duration(milliseconds: 300);

  /// Just after a change, the engine may not say where its sound is for a
  /// moment: a report waits this long at most for it to, rather than say
  /// roughly and then exactly, as those keeping in step would go by the
  /// rough word first. It asks every [askAgainEvery].
  static const exactlyWithin = Duration(milliseconds: 400);
  static const askAgainEvery = Duration(milliseconds: 25);

  /// Changes coming together are told together, after this long.
  static const settle = Duration(milliseconds: 250);

  /// The same for what another device just asked for, which it is waiting
  /// to see.
  static const settleAsked = Duration(milliseconds: 50);

  /// A connection that lasts this long was worth making: the waits between
  /// tries start again from the first. One ended as soon as it opened does
  /// not start them again.
  static const steadyAfter = Duration(seconds: 10);

  /// A command older than this when it arrives is not done: the device was
  /// asleep, and whoever sent it has given up.
  static const tooOld = Duration(seconds: 15);

  /// How long a device has to answer.
  static const answerWait = Duration(seconds: 8);

  /// The slowest connection waited for, in bytes a second: a long queue
  /// takes this long on the way, beyond [answerWait] or [tooOld].
  static const slowestConnection = 50 * 1024;

  /// How long [bytes] may take on the way.
  static Duration onTheWay(int bytes) =>
      Duration(milliseconds: bytes * 1000 ~/ slowestConnection);

  /// The same for starting radio, which first finds songs.
  static const radioWait = Duration(seconds: 25);

  /// How long music being moved has to start where it goes: streamed from
  /// a source, it can take this long.
  static const startWait = Duration(seconds: 35);

  /// How near to where it was sent music called off says it is, starting
  /// late: an older app says so within the half second.
  static const lateStartWithin = Duration(seconds: 3);

  /// Music moved counts as playing where it went once it has played on
  /// this long: a system that will not let an app play pauses it again
  /// straight away, after it has said that it plays.
  static const holdsFor = Duration(seconds: 1);

  /// An answer quicker than this is not shown to be waited for.
  static const waitingShownAfter = Duration(milliseconds: 600);

  /// A device out of touch this long is no longer said to be reconnecting.
  static const cantReachAfter = Duration(seconds: 30);

  /// A volume being dragged is sent no more often than this.
  static const volumeEvery = Duration(milliseconds: 100);

  /// How long one command keeps the next waiting. They are done in the
  /// order they came, but a track slow to open must not hold up a pause.
  static const _turn = Duration(seconds: 2);

  /// The furthest into a track a seek goes. Not written as a shift: past 31
  /// bits, a web browser shifts to zero.
  static final int _furthestMs = const Duration(days: 1).inMilliseconds;

  /// The most of an error another device is told.
  static const _longestError = 300;

  /// The action a device answers a command with.
  static const _answerAction = 'answer';

  /// What can be counted on to be answered, by a device from before
  /// answers too, as each changes what it says it plays.
  static const _seenWhenDone = {
    'play',
    'pause',
    'resume',
    'next',
    'jump',
    'start_radio',
  };

  final Ref _ref;
  late final BackgroundPresence _presence = _ref.read(
    backgroundPresenceProvider,
  );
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

  /// Whether the app is out of sight.
  bool _hidden = switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  /// What the server was last told: that music sent here can't start, as
  /// the app is out of sight where nothing keeps it awake.
  bool _asleepTold = false;

  // What this device has told, to tell only what changed.
  List<QueueItem>? _queue;
  int _queueVersion = 0;
  bool _queueToSend = true;
  String? _told;
  Timer? _settling;
  bool _settlingAsked = false;
  Timer? _beat;
  Duration? _lastPosition;

  /// The part of the queue last told, which is what places in commands are
  /// places in.
  QueueWindow _window = QueueWindow.none;
  List<QueueItem> _windowed = const [];
  bool _windowDue = true;

  /// Running for a moment after another device asked something of this
  /// one.
  Timer? _justAsked;

  /// Whether another device asked this one to play and it has yet to say
  /// that sound has begun.
  bool _awaitingSound = false;

  /// What another device last asked this one to play, to be answered if
  /// it fails as it starts.
  ({Json command, QueueItem wanted, DateTime at})? _startedFor;

  /// Commands from other devices, one after another.
  Future<void> _turns = Future<void>.value();

  /// The server's clock, as far as it is known here.
  final _serverClock = ServerClock();

  /// How far the server's clock is ahead of this device's, where it says.
  Duration? get _serverAhead => _serverClock.ahead;

  /// The same, and the quickest round trip it was found by, for tests and
  /// live checks.
  @visibleForTesting
  ({Duration? ahead, Duration? trip}) get serverClock =>
      (ahead: _serverClock.ahead, trip: _serverClock.quickestTrip);

  /// Compares the clocks again now and then, and how often it has.
  Timer? _clockBeat;
  int _clockBeats = 0;

  /// The next comparison of the clocks on connecting.
  Timer? _clockNext;

  /// Reports, one after another: one that says when this device was where
  /// it says waits a moment to ask the engine.
  Future<void> _sending = Future<void>.value();

  /// Running while a report has said only roughly when this device was
  /// where it says: one that says it exactly follows, a few times at most,
  /// where the engine can tell at all.
  Timer? _exactly;
  int _roughly = 0;
  bool _engineTells = false;

  /// How many of a party host's next beats come quicker, and what was
  /// last said to play, to tell that it changed.
  int _quickBeats = 0;
  ({int index, bool playing, QueueItem? current})? _lastSaid;

  late final PartyFollower _follower = PartyFollower(_ref);

  PartyState get _partyState => _ref.read(partyProvider);

  set _party(PartyState state) => _ref.read(partyProvider.notifier).set(state);

  /// Running while this device, listening to a party, is out of touch with
  /// it, until it can no longer be expected back any moment.
  Timer? _partyOutOfTouch;

  /// The party this device left while out of touch, which the server is
  /// told of once it is back in touch, if it still has it in that party.
  ///
  /// Kept in preferences with whose leaving it is, so that the server is
  /// told even if the app was closed meanwhile: it would otherwise put
  /// this device back in the party. Another account's is not this one's.
  String? get _leaveOwed {
    final account = _ref.read(sessionProvider).value?.user.id;
    final kept = _ref
        .read(sharedPreferencesProvider)
        .getStringList(leaveOwedPreference);
    return switch (kept) {
      [final whose, final party] when whose == account => party,
      _ => null,
    };
  }

  set _leaveOwed(String? party) {
    final preferences = _ref.read(sharedPreferencesProvider);
    final account = _ref.read(sessionProvider).value?.user.id;
    unawaited(
      party == null || account == null
          ? preferences.remove(leaveOwedPreference)
          : preferences.setStringList(leaveOwedPreference, [account, party]),
    );
  }

  /// Where [_leaveOwed] is kept: the account's ID, then the party's.
  static const leaveOwedPreference = 'party.leave_owed';

  Timer? _steady;
  Timer? _outOfTouch;
  Timer? _outOfTouchSaid;
  Timer? _waiting;
  Timer? _volumeGap;
  (RemoteDevice, double)? _volumeNext;

  int _commands = 0;

  /// The name of the device each command was for, by the command's ID.
  final _commandedDevices = <String, String>{};

  /// The commands waiting on an answer, by ID.
  final _asked = <String, _Asked>{};

  /// The devices that have answered, by ID.
  final _answering = <String>{};

  _Move? _move;

  /// What was called off before it had opened where it was sent, by that
  /// device's ID: see [_checkCalledOff].
  final _calledOff = <String, PlayerSnapshot>{};

  /// What was brought here from a device out of touch, by that device's ID,
  /// and when: see [_checkTakenFrom].
  final _takenFrom = <String, ({PlayerSnapshot music, DateTime at})>{};

  DevicesState get _devices => _ref.read(devicesProvider);

  DevicesNotifier get _devicesNow => _ref.read(devicesProvider.notifier);

  PlaybackController get _controller => _ref.read(playbackProvider.notifier);

  /// This device's own playback, whichever device the app controls.
  LocalPlayer get _own => _ref.read(localPlayerProvider.notifier);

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
        if (identical(_channel, channel)) _received(text);
      },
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

  /// Without the channel, other devices can no longer be known or
  /// controlled. One being controlled is waited for.
  void _lostTouch() {
    _beat?.cancel();
    _settling?.cancel();
    _steady?.cancel();
    _clockBeat?.cancel();
    _clockNext?.cancel();
    _exactly?.cancel();
    if (_disposed) return;
    final now = _ref.read(clockProvider)();
    _forgetAsked();
    _devicesNow.lostTouch(now);
    final remote = _ref.read(playbackProvider).remote;
    if (remote != null) {
      _controller.mirror(
        _devices.devices[remote.id] ?? remote.copyWith(online: false),
      );
    }
    // Listening to a party, this device plays on by itself, and what would
    // be asked of the host waits, as for a device controlled.
    final party = _partyState;
    if (party.following && !party.outOfTouch) {
      _party = party.copyWith(outOfTouch: true);
      _partyOutOfTouch?.cancel();
      _partyOutOfTouch = Timer(cantReachAfter, () {
        final now = _partyState;
        if (now.following && now.outOfTouch) {
          _party = now.copyWith(cantReach: true);
        }
      });
    }
  }

  /// Says, after a while, that a device controlled that is out of touch
  /// can't be reached, rather than that it is reconnecting.
  void _watchTouch() {
    final remote = _ref.read(playbackProvider).remote;
    if (remote == null || remote.online) {
      _outOfTouch?.cancel();
      _outOfTouch = null;
      if (_devices.cantReach) _devicesNow.cantReach(false);
      return;
    }
    _outOfTouch ??= Timer(cantReachAfter, () {
      _devicesNow.cantReach(true);
    });
  }

  void _sayOutOfTouch(RemoteDevice device) {
    // Once, however far a slider is dragged.
    if (_outOfTouchSaid?.isActive ?? false) return;
    _outOfTouchSaid = Timer(const Duration(seconds: 3), () {});
    _say(
      'Lost touch with ${device.name}. Play it here, or stop controlling '
      'it.',
    );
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
        _steady?.cancel();
        _steady = Timer(steadyAfter, () => _attempts = 0);
        // Roughly, until the clocks are compared.
        _serverClock.forget();
        if (frame['now'] case final num serverNow) {
          _serverClock.roughly(
            server: DateTime.fromMillisecondsSinceEpoch(serverNow.round()),
            heard: now,
          );
        }
        _devicesNow.welcomed(frame, now: now, serverAhead: _serverAhead);
        _devices.devices.values.forEach(_checkTakenFrom);
        final remote = _ref.read(playbackProvider).remote;
        if (remote != null) {
          // Back in touch, if it is there.
          _controller.mirror(
            _devices.devices[remote.id] ?? remote.copyWith(online: false),
          );
        }
        _startClock();
        _heardParty(frame['party'], now: now, welcome: true);
        _queueToSend = true;
        // Whatever it was told before may not have reached it.
        _told = null;
        _reportNow();
        // A new connection starts out awake.
        _asleepTold = false;
        unawaited(_sayAsleep());
        unawaited(_replaceStandInName());
      case 'device':
        final json = frame['device'];
        if (json is! Json || json['id'] is! String) return;
        final (:was, :device) = _devicesNow.heard(
          json,
          now: now,
          serverAhead: _serverAhead,
        );
        final id = device.id;
        _forgetAsked(of: id);
        if (_ref.read(playbackProvider).remote?.id == id) {
          _controller.mirror(device);
        }
        _checkThere(device);
        _checkCalledOff(device, was: was);
        _checkTakenFrom(device);
      case 'device_removed':
        final id = frame['id'];
        final gone = _devicesNow.remove(id);
        // Taken off the list while offline, or else signed out.
        final how = frame['reason'] == 'removed' ? 'removed' : 'signed out';
        if (_move case final move? when move.to?.id == id) {
          _failed(move, 'It was $how.');
        }
        if (gone != null && _ref.read(playbackProvider).remote?.id == id) {
          _controller.controlThisDevice();
          _say('${gone.name} was $how. Back to this device.');
        }
      case 'command':
        if (frame['action'] == _answerAction) {
          _answered(frame);
        } else {
          _commanded(frame, onTheWay(utf8.encode(text).length));
        }
      case 'command_failed':
        _undelivered('${frame['id']}', reason: frame['reason'] as String?);
      case 'clock':
        _heardClock(frame, now);
      case 'party':
        _heardParty(frame['party'], now: now);
      case 'party_state':
        _heardHost(frame, now);
      case 'party_ended':
        _partyEnded('${frame['party']}', frame['reason']);
      case 'party_refused':
        _say(switch (frame['reason']) {
          'ended' => 'That listen party has ended.',
          'no_party' => 'No listen party has that code.',
          'hosting' => 'End your own listen party first.',
          'full' => 'That party is full.',
          _ => "That can't be done in the listen party.",
        });
      case 'replaced':
        _replaced = true;
      case 'error':
        log(
          'The server refused a frame: ${frame['message']}',
          name: 'modulo.devices',
        );
        // It may have been what this device plays, queue and all: the next
        // word brings all of it, rather than leave the others with a queue
        // from before.
        _queueToSend = true;
        _told = null;
    }
  }

  // --- Out of sight ---------------------------------------------------------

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

  // --- The clocks -------------------------------------------------------------

  /// Compares the clocks [clockSamples] times now, and again every
  /// [clockEvery] while in a listen party, or [clockEveryAlone] otherwise.
  void _startClock() {
    _clockNext?.cancel();
    _clockBeat?.cancel();
    _clockBeats = 0;
    _sendClock();
    _clockBeat = Timer.periodic(clockEvery, (_) {
      final often = clockEveryAlone.inMicroseconds ~/ clockEvery.inMicroseconds;
      if (_partyState.party != null || ++_clockBeats % often == 0) {
        _sendClock();
      }
    });
  }

  /// Asks the server its time, saying this device's own to the
  /// microsecond, which comes back as it went.
  void _sendClock() {
    final now = _ref.read(clockProvider)();
    _channel?.send(
      jsonEncode({'type': 'clock', 't': now.microsecondsSinceEpoch}),
    );
  }

  /// Takes a clock frame come back: see [ServerClock]. A server that says
  /// its time only to the millisecond was somewhere in it.
  void _heardClock(Json frame, DateTime now) {
    final sent = frame['t'];
    final server = switch ((frame['now_us'], frame['now'])) {
      (final num micros, _) => micros.round(),
      (_, final num millis) => millis.round() * 1000 + 500,
      _ => null,
    };
    if (sent is! num || server == null) return;
    final before = _serverAhead;
    _serverClock.take(
      sent: DateTime.fromMicrosecondsSinceEpoch(sent.round()),
      heard: now,
      serverMicros: server,
    );
    final after = _serverAhead;
    if (before != null && after != null) _toldAgain(before - after);
    if (_serverClock.trips < clockSamples && _clockNext?.isActive != true) {
      _clockNext = Timer(clockGap, _sendClock);
    }
  }

  /// Moves what devices said of when they were where they were by [by], as
  /// the server's clock is now known better: the welcome's word on it is
  /// out by the time it took to come.
  void _toldAgain(Duration by) {
    if (by.abs() < const Duration(microseconds: 20)) return;
    _devicesNow.toldAgain(by);
    final remote = _ref.read(playbackProvider).remote;
    if (remote != null) {
      _controller.mirror(_devices.devices[remote.id] ?? remote.toldAgain(by));
    }
    final state = _partyState;
    final party = state.party;
    if (party != null && party.host.toldWhen) {
      _party = state.copyWith(
        party: () => party.copyWith(host: party.host.toldAgain(by)),
      );
    }
  }

  // --- Listen parties -----------------------------------------------------------

  /// Takes in what the server says of the party this device is in: on
  /// connecting, the [welcome] says it.
  void _heardParty(
    Object? json, {
    required DateTime now,
    bool welcome = false,
  }) {
    final before = _partyState;
    var party = Party.fromJson(
      json,
      previous: before.party,
      now: now,
      serverAhead: _serverAhead,
    );
    if (welcome) {
      // Left while out of touch, which the server is told now, if it still
      // has this device in it.
      final owed = _leaveOwed;
      _leaveOwed = null;
      if (owed != null && party?.id == owed) {
        _channel?.send(jsonEncode({'type': 'party_leave'}));
        party = null;
      }
    }
    _partyOutOfTouch?.cancel();
    final was = before.party;
    // Ended while this device was out of touch, or gone when it came back.
    final endedAway =
        before.following && before.outOfTouch && party?.id != was!.id
        ? "${was.hostName}'s listen party ended while you were away"
        : null;
    final hosting = party != null && party.host.id == _devices.thisDevice;
    // Hosting now: those listening keep in step by what it says, more
    // often, from now on.
    final hostingNow = hosting && !before.hosting;
    _party = PartyState(
      party: party,
      hosting: hosting,
      sittingOut: party != null && party.id == was?.id
          ? before.sittingOut
          : false,
      endedAway: party == null ? endedAway ?? before.endedAway : null,
    );
    if (endedAway != null) {
      _ref.read(partyHintProvider.notifier).say(endedAway);
    }
    if (hostingNow && !welcome) {
      _quickBeats = 2;
      _reportNow();
    }
    // The host hears who has come, by the party's button, which counts them.
    if (was != null && hosting && was.id == party.id) {
      for (final person in party.people) {
        if (!was.people.any((old) => old.accountId == person.accountId)) {
          _ref
              .read(partyHintProvider.notifier)
              .say('${person.username} is listening along');
        }
      }
    }
  }

  /// Takes in what a party's host now plays.
  void _heardHost(Json frame, DateTime now) {
    final state = _partyState;
    final party = state.party;
    final json = frame['state'];
    if (party == null || party.id != frame['party'] || json is! Json) return;
    final ago = frame['updated_ms_ago'];
    final host = Party.withHostsWord(
      party.host.withState(
        PlayerSnapshot.fromJson(json, queue: party.host.state?.queue),
        heardAt: now.subtract(
          Duration(milliseconds: ago is num ? ago.round() : 0),
        ),
      ),
      json,
      _serverAhead,
    );
    _party = state.copyWith(party: () => party.copyWith(host: host));
  }

  void _partyEnded(String id, Object? reason) {
    final state = _partyState;
    final party = state.party?.id == id ? state.party : null;
    final hosting = state.hosting;
    _party = PartyState(
      party: party == null ? state.party : null,
      hosting: party == null && hosting,
      sittingOut: party == null && state.sittingOut,
    );
    // Another party's, or the host's own doing.
    if (party == null || hosting) return;
    final host = party.hostName;
    final said = switch (reason) {
      'ended' => '$host ended the listen party.',
      'host_gone' => "$host's listen party ended: their device went away.",
      'moved' => 'You listen along on another device now.',
      _ => null,
    };
    if (said != null) _say(said);
  }

  /// Sends [frame], or says why it can't be.
  bool _sendFrame(Json frame) {
    final channel = _channel;
    if (channel == null || !_devices.connected) {
      _say("The server can't be reached just now.");
      return false;
    }
    channel.send(jsonEncode(frame));
    return true;
  }

  /// Starts a listen party, hosted by this device, in which [mode] says
  /// what those listening may do.
  void startParty([PartyMode mode = PartyMode.host]) =>
      _sendFrame({'type': 'party_start', 'mode': mode.name});

  /// Changes what those listening to this device's party may do.
  void setPartyMode(PartyMode mode) =>
      _sendFrame({'type': 'party_mode', 'mode': mode.name});

  /// Ends this device's party.
  void endParty() => _sendFrame({'type': 'party_end'});

  /// Gives this device's party a link anyone may listen in by, without an
  /// account; the party then says what it is.
  void shareParty() => _sendFrame({'type': 'party_share'});

  /// Takes this device's party's link back: it opens nothing from now on.
  void unshareParty() => _sendFrame({'type': 'party_unshare'});

  /// Listens on this device to the party whose code is [code], as typed.
  void joinParty(String code) =>
      _sendFrame({'type': 'party_join', 'code': code});

  /// Stops listening to the party. What plays here plays on.
  ///
  /// Out of touch, it is left here at once, and the server is told once
  /// this device is back in touch.
  void leaveParty() {
    final state = _partyState;
    final party = state.party;
    if (party != null && state.following && state.outOfTouch) {
      _partyOutOfTouch?.cancel();
      _leaveOwed = party.id;
      _party = const PartyState();
      return;
    }
    _sendFrame({'type': 'party_leave'});
  }

  /// What is done to the player while this device listens to a party: see
  /// [RemoteLink.toParty].
  bool? _toParty(String action, Json arguments) {
    final state = _partyState;
    final party = state.party;
    if (party == null || state.hosting) return null;
    if (state.outOfTouch) {
      switch (action) {
        // This device's own, as ever: paused, it sits out until played
        // again, and played, it plays on from where it is, by itself until
        // back in touch.
        case 'pause':
          _party = state.copyWith(sittingOut: true);
          return null;
        case 'resume':
          _party = state.copyWith(sittingOut: false);
          return null;
        case 'volume':
          return null;
      }
      // The rest waits, as the controls look, and as for a device
      // controlled: nothing is done here in the host's place.
      _ref.read(partyHintProvider.notifier).say(partyOutOfTouch(state));
      return false;
    }
    final host = party.host;
    bool ask() {
      final version = host.state?.queueVersion;
      final sent = _link.command(host, action, {
        ...arguments,
        if (arguments.containsKey('queue_version') && version != null)
          'queue_version': version,
      });
      // A change to the queue is made here as well, at once: the host's
      // queue as it was is not to undo it while the change is on its way.
      if (sent && const {'move', 'remove', 'clear_up_next'}.contains(action)) {
        _follower.asked();
      }
      return sent;
    }

    if (party.mode == PartyMode.everyone) {
      // Played after sitting out, as it may have while out of touch, it
      // keeps up again.
      if (action == 'resume' && state.sittingOut) {
        _party = state.copyWith(sittingOut: false);
      }
      // Its volume is this device's own.
      return action == 'volume' ? null : ask();
    }
    switch (action) {
      case 'pause':
        // Only here: it sits out until played again.
        _party = state.copyWith(sittingOut: true);
        return null;
      case 'resume':
        _party = state.copyWith(sittingOut: false);
        return true;
      case 'volume':
        return null;
    }
    if (party.mode.allows(action)) return ask();
    // Said where the player says whose music it is, by what was pressed,
    // rather than over the controls.
    _ref
        .read(partyHintProvider.notifier)
        .say(
          party.mode == PartyMode.add
              ? '${party.hostName} controls the music · you can add songs'
              : '${party.hostName} controls the music',
        );
    return false;
  }

  // --- Doing what other devices ask -----------------------------------------

  void _commanded(Json command, Duration onItsWay) {
    if (_isTooOld(command, onItsWay)) {
      _answer(command, 'It was asleep and missed this.');
      // What else came meanwhile is as old: connected again, none of it is
      // heard, and the clocks are compared afresh.
      _restart();
      return;
    }
    _answer(command);
    if (command['action'] != 'volume') {
      _justAsked?.cancel();
      _justAsked = Timer(const Duration(seconds: 1), () {});
    }
    _turns = _turns.then(
      (_) => _obey(command).timeout(_turn, onTimeout: () {}),
    );
  }

  bool _isTooOld(Json command, Duration onItsWay) {
    final sentAt = command['sent_at'];
    final ahead = _serverAhead;
    if (sentAt is! num || ahead == null) return false;
    final serverNow = _ref.read(clockProvider)().add(ahead);
    final sent = DateTime.fromMillisecondsSinceEpoch(sentAt.round());
    return serverNow.difference(sent) > tooOld + onItsWay;
  }

  /// Answers [command], where it asks for that: that it came, or [problem].
  void _answer(Json command, [String? problem]) {
    if (command['answers'] != true || command['from'] is! String) return;
    _channel?.send(
      jsonEncode({
        'type': 'command',
        'to': command['from'],
        'id': 'a${++_commands}',
        'action': _answerAction,
        're': command['id'],
        'problem': ?problem,
      }),
    );
  }

  /// Does what another device asked of this one's own playback, whichever
  /// device the app controls, and answers with what went wrong.
  Future<void> _obey(Json command) async {
    if (_disposed) return;
    String? problem;
    try {
      problem = await _do(command);
    } on ServerException catch (error) {
      problem = error.message;
    } on Object catch (error, stackTrace) {
      log(
        'Could not do what another device asked',
        name: 'modulo.devices',
        error: error,
        stackTrace: stackTrace,
      );
      problem = 'Something went wrong there.';
    }
    if (problem != null && !_disposed) _answer(command, problem);
  }

  /// Does [command], returning what stopped it, if anything did.
  ///
  /// Only starting music here brings the player back from another device.
  /// What another device does here is shown by the player, not said.
  Future<String?> _do(Json command) async {
    final controller = _controller;
    final own = _own;
    final by = switch (command['from_name']) {
      final String name when name.isNotEmpty => name,
      _ => 'Another device',
    };
    const changed = 'Its queue has changed. Try again.';
    int number(String key) => (command[key] as num?)?.toInt() ?? -1;
    final wasControlling = _ref.read(playbackProvider).remote != null;

    switch (command['action']) {
      case 'play':
        final snapshot = PlayerSnapshot.fromJson(command);
        final wanted = snapshot.current;
        if (wanted == null) return 'There was nothing in it to play.';
        cancelMove();
        _awaitingSound = snapshot.playing;
        _startedFor = (
          command: command,
          wanted: wanted,
          at: _ref.read(clockProvider)(),
        );
        // Moved here as it plays on where it was: in step with it.
        final said = snapshot.playing ? saidAt(command, _serverAhead) : null;
        final played = said == null
            ? await controller.playSnapshot(snapshot, startedBy: by)
            : await _playInStep(
                snapshot,
                (at) => snapshot.position + at.difference(said.at),
                exact: said.exact,
                startedBy: by,
              );
        if (!played) {
          return 'It can\'t play "${wanted.track.title}" just now.';
        }
      case 'resume':
        if (controller.localState.current == null) {
          return 'It has nothing to play.';
        }
        controller.controlThisDevice();
        final resumed = own.resume(startedBy: by);
        final local = controller.localState;
        // A failure that was there already is no answer to this.
        if (local.error == null) {
          _startedFor = (
            command: command,
            wanted: local.current!,
            at: _ref.read(clockProvider)(),
          );
        }
        await resumed;
        return _heldBack;
      case 'start_radio':
        final station = RadioStation.fromJson(command['station']);
        if (station == null) return "It doesn't know that kind of radio.";
        cancelMove();
        _awaitingSound = true;
        await own.startRadio(
          station.seed,
          title: station.title,
          first: queueItemFromJson(command['first']),
          startedBy: by,
        );
        // Only once it has found something to play.
        controller.controlThisDevice();
        return _heldBack;
      case 'pause':
        await own.pause();
      case 'next':
        await own.next();
        return _heldBack;
      case 'previous':
        await own.previous();
        return _heldBack;
      case 'seek':
        await own.seek(
          Duration(milliseconds: number('position_ms').clamp(0, _furthestMs)),
        );
      case 'jump':
        final at = _placeOf(command, number('index'));
        if (at == null) return changed;
        // It starts music here.
        if (wasControlling && !controller.localState.playing) {
          controller.controlThisDevice();
        }
        await own.jumpTo(at, askedElsewhere: true);
        return _heldBack;
      case 'volume':
        if (command['level'] case final num level) {
          _ref.read(volumeProvider.notifier).setHere(level.toDouble());
          // The player may be showing another device's: only this says so.
          _playbackChanged();
        }
      case 'shuffle':
        if ((command['on'] == true) != controller.localState.shuffled) {
          await own.toggleShuffle();
        }
      case 'repeat':
        final mode = Repeat.values
            .where((repeat) => repeat.name == command['mode'])
            .firstOrNull;
        if (mode == null) return null;
        await own.setRepeat(mode);
      case 'enqueue':
        final items = queueFromJson(command['items']);
        // Into an empty queue, it starts playing.
        final starts = controller.localState.queue.isEmpty;
        final at = number('at');
        final added = await own.enqueue(
          items,
          next: command['next'] == true,
          // Where it was asked for, in the part of the queue told of.
          at: at < 0 ? null : _window.start + at,
          fromElsewhere: true,
        );
        if (added == 0) return "It can't play any of that just now.";
        if (starts) controller.controlThisDevice();
      case 'move':
        final at = _placeOf(command, number('from_index'));
        if (at == null) return changed;
        await own.moveInQueue(at, _window.start + number('to_index'));
      case 'remove':
        final at = _placeOf(command, number('index'));
        if (at == null) return changed;
        await own.removeFromQueue(at);
      case 'clear_up_next':
        // Cleared by whoever controls this device, autoplay is turned off
        // here, as it is there; not by someone listening to its party.
        if (command['autoplay'] == false && command['party'] == null) {
          await own.clear();
        } else {
          await own.clearUpNext();
        }
      case 'stop_radio':
        await own.stopRadio(dropSongs: command['drop'] == true);
    }
    return null;
  }

  String? get _heldBack => switch (_controller.localState.error) {
    final error? when _heldBackBy.contains(error) => error,
    _ => null,
  };

  /// Why this device may not start sound when told to, as it says.
  static const _heldBackBy = {PlaybackBlocked.message, NoAudioOutput.message};

  /// Where in the queue a place another device named is. A place in a queue
  /// that has changed since is `null`, rather than the wrong track's,
  /// unless the track named is still there.
  int? _placeOf(Json command, int told) {
    if (told < 0) return null;
    final at = _window.start + told;
    final version = (command['queue_version'] as num?)?.toInt();
    if (version == null || version == _queueVersion) return at;
    final track = _controller.localState.queue.elementAtOrNull(at)?.track.id;
    return track != null && track == command['track'] ? at : null;
  }

  // --- Telling the server what this device plays -----------------------------

  void _playbackChanged() {
    // Counted at once, so a command about a place in the queue is checked
    // against the queue as it is.
    final local = _controller.localState;
    if (!identical(local.queue, _queue)) {
      _queue = local.queue;
      _queueVersion++;
      _queueToSend = true;
      _windowDue = true;
    }
    if (_startedFor case (:final command, :final wanted, :final at)?
        when identical(local.current, wanted)) {
      if (local.error case final error?) {
        _startedFor = null;
        // Long after, it is no answer: the player shows it.
        if (_ref.read(clockProvider)().difference(at) < startWait) {
          _answer(command, _short(error));
        }
      }
    }
    if (_devices.handedTo != null &&
        _ref.read(playbackProvider).remote == null) {
      _devicesNow.handedTo(null);
    }
    _watchTouch();
    _checkHere();
    _scheduleReport();
  }

  void _scheduleReport() {
    if (_channel == null) return;
    final asked = _justAsked?.isActive ?? false;
    if ((_settling?.isActive ?? false) && (!asked || _settlingAsked)) return;
    _settling?.cancel();
    _settlingAsked = asked;
    _settling = Timer(asked ? settleAsked : settle, _report);
  }

  void _positionChanged(Duration position) {
    final last = _lastPosition;
    _lastPosition = position;
    if (last == null) return;
    final step = position - last;
    const jump = Duration(seconds: 2);
    if (step.abs() < jump) {
      // Playing moves it a little at a time, and the first little is sound
      // begun, which whoever asked for it is waiting to hear of.
      if (step <= Duration.zero) return;
      _checkHere();
      if (!_awaitingSound || !_controller.localState.playing) return;
      _awaitingSound = false;
    }
    // Otherwise a jump, from seeking: worth saying at once.
    _quickBeats = 2;
    _scheduleReport();
  }

  void _reportNow() {
    _settling?.cancel();
    _report();
  }

  /// What this device itself plays now, with all of its queue.
  PlayerSnapshot _ownSnapshot() {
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
      error: switch (local.error) {
        final error? => _short(error),
        null => null,
      },
    );
  }

  /// The same, as other devices are told of it: with as much of the queue
  /// as can be.
  PlayerSnapshot _snapshot() {
    final own = _ownSnapshot();
    if (_windowDue || !_window.holds(own.index)) {
      final window = QueueWindow.around(own.queue, own.index);
      final moved = !_windowDue && !window.sameAs(_window);
      if (_windowDue || moved) {
        // Another part of it: places in the one before are places in this
        // one no longer.
        if (moved) _queueVersion++;
        _queueToSend = true;
        _window = window;
        _windowed = window.of(own.queue);
        _windowDue = false;
      }
    }
    return PlayerSnapshot(
      queue: _windowed,
      queueVersion: _queueVersion,
      index: own.current == null ? 0 : own.index - _window.start,
      position: own.position,
      duration: own.duration,
      playing: own.playing,
      repeat: own.repeat,
      shuffled: own.shuffled,
      volume: own.volume,
      radio: own.radio,
      error: own.error,
    );
  }

  static String _short(String error) =>
      error.length > _longestError ? error.substring(0, _longestError) : error;

  void _report() {
    final channel = _channel;
    if (channel == null || _disposed || !_devices.connected) return;
    _playbackChanged();
    _settling?.cancel();
    final snapshot = _snapshot();
    final json = snapshot.toJson(withQueue: _queueToSend);
    final hosting = _partyState.hosting;
    final said = (
      index: snapshot.index,
      playing: snapshot.playing,
      current: snapshot.current,
    );
    if (said != _lastSaid) _quickBeats = 2;
    _lastSaid = said;
    _beat?.cancel();
    if (snapshot.playing) {
      final beat = !hosting
          ? heartbeat
          : _quickBeats-- > 0
          ? hostBeatAfterChange
          : hostBeat;
      _beat = Timer(beat, _report);
    }
    if (snapshot.playing && _serverAhead != null) {
      // Playing, it says when it was where it was, by the server's clock:
      // those listening to its party keep in step by it, and a device
      // controlling it shows how far in it is.
      _queueToSend = false;
      _sending = _sending
          .then((_) => _sendWhenItWas(channel, json, snapshot.position))
          // One that failed holds up none after it.
          .catchError((Object error) {
            log(
              'Could not say what this device plays',
              name: 'modulo.devices',
              error: error,
            );
          });
      return;
    }
    final told = jsonEncode(json);
    // Nothing new, and not playing on.
    if (told == _told && !snapshot.playing) return;
    _told = told;
    _queueToSend = false;
    channel.send('{"type":"state","state":$told}');
  }

  /// Sends [json], what this device plays at [position] as the player last
  /// heard, saying when it was where it says: as exactly as the engine can
  /// tell, to the microsecond, or else roughly, and exactly soon after.
  Future<void> _sendWhenItWas(
    SyncChannel channel,
    Json json,
    Duration position,
  ) async {
    final clock = _ref.read(clockProvider);
    final engine = _ref.read(playbackEngineProvider);
    bool exactly(Heard? heard) =>
        heard != null &&
        !heard.position.isNegative &&
        (heard.position - position).abs() < const Duration(seconds: 2);
    Heard? heard;
    try {
      heard = await hear(engine, clock);
      final until = clock().add(exactlyWithin);
      while (!exactly(heard) &&
          _engineTells &&
          clock().isBefore(until) &&
          !_disposed &&
          identical(_channel, channel)) {
        await Future<void>.delayed(askAgainEvery);
        heard = await hear(engine, clock);
      }
    } on Object catch (error) {
      log(
        'Could not hear where the sound is',
        name: 'modulo.devices',
        error: error,
      );
    }
    final ahead = _serverAhead;
    if (_disposed || !identical(_channel, channel) || ahead == null) return;
    // As the engine says, unless that is of another moment than the
    // player's, as just as the next song begins.
    final exact = exactly(heard);
    if (exact) position = heard!.position;
    json.addAll(
      _whenItWas(position, exact ? heard!.at : clock(), ahead, exact: exact),
    );
    if (heard != null) _engineTells = true;
    if (exact) {
      _exactly?.cancel();
      _roughly = 0;
    } else if (_engineTells && _exactly?.isActive != true && _roughly++ < 5) {
      _exactly = Timer(exactlyAfter, _report);
    }
    final told = jsonEncode(json);
    _told = told;
    channel.send('{"type":"state","state":$told}');
  }

  /// What says that music was at [position] at [at] by this device's
  /// clock, the server's being [ahead]: the whole millisecond it was at,
  /// and when it was there by the server's clock, to the microsecond where
  /// that is known [exact]ly.
  static Json _whenItWas(
    Duration position,
    DateTime at,
    Duration ahead, {
    required bool exact,
  }) {
    final whole = Duration(
      milliseconds: position.isNegative ? 0 : position.inMilliseconds,
    );
    final then = at.subtract(position - whole).add(ahead);
    return {
      'position_ms': whole.inMilliseconds,
      'position_at': (then.microsecondsSinceEpoch / 1000).round(),
      if (exact) 'position_at_us': then.microsecondsSinceEpoch,
    };
  }

  /// Where music moving from this device or [source] is, and when, for the
  /// device it goes to to start in step with it while it plays on here or
  /// there: see [_playInStep].
  Future<Json> _whereItIs(RemoteDevice? source, PlayerSnapshot music) async {
    final ahead = _serverAhead;
    if (!music.playing || ahead == null) return const {};
    final clock = _ref.read(clockProvider);
    if (source != null) {
      final now = clock();
      return _whenItWas(
        source.positionAt(now),
        now,
        ahead,
        exact: source.exact,
      );
    }
    Heard? heard;
    try {
      heard = await hear(_ref.read(playbackEngineProvider), clock);
    } on Object {
      // Said roughly, then.
    }
    final exact =
        heard != null &&
        !heard.position.isNegative &&
        (heard.position - music.position).abs() < const Duration(seconds: 2);
    return exact
        ? _whenItWas(heard.position, heard.at, ahead, exact: true)
        : _whenItWas(music.position, clock(), ahead, exact: false);
  }

  // --- Asking other devices ----------------------------------------------------

  /// Asks [device] to do [action], and watches for its answer. Says so if
  /// it cannot be asked.
  void command(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) {
    switch (action) {
      case 'volume':
        if (arguments['level'] case final num level) {
          _sendVolume(device, level.toDouble());
        }
      case 'enqueue' when arguments['at'] is num:
        // At a place in its queue: each lot after the one before.
        var at = (arguments['at'] as num).toInt();
        for (final lot in QueueWindow.lots(queueFromJson(arguments['items']))) {
          _ask(device, 'enqueue', {
            'items': [for (final item in lot) queueItemToJson(item)],
            'next': false,
            'at': at,
          });
          at += lot.length;
        }
      case 'enqueue':
        final next = arguments['next'] == true;
        final lots = QueueWindow.lots(queueFromJson(arguments['items']));
        // Each lot to play next goes in ahead of the one before it, unless
        // there is nothing there: then the first starts playing, and the
        // rest follow it.
        final ahead = next && device.hasQueue;
        for (final (at, lot) in (ahead ? lots.reversed : lots).indexed) {
          _ask(device, action, {
            'items': [for (final item in lot) queueItemToJson(item)],
            'next': ahead || (next && at == 0),
          });
        }
      default:
        _ask(device, action, arguments);
    }
  }

  /// Sends [action] to [device], returning the command's ID and how long it
  /// may be on the way, or `null` if there is nothing to send it by.
  ({String id, Duration onItsWay})? _send(
    RemoteDevice device,
    String action,
    Json arguments, {
    bool answers = true,
  }) {
    final channel = _channel;
    if (channel == null) return null;
    final id = '${++_commands}';
    _commandedDevices[id] = device.name;
    if (_commandedDevices.length > 50) {
      _commandedDevices.remove(_commandedDevices.keys.first);
    }
    final frame = jsonEncode({
      ...arguments,
      'type': 'command',
      'to': device.id,
      'id': id,
      'action': action,
      if (answers) 'answers': true,
    });
    channel.send(frame);
    return (id: id, onItsWay: onTheWay(utf8.encode(frame).length));
  }

  void _ask(RemoteDevice device, String action, Json arguments) {
    // Asked to play after all.
    if (const {'play', 'resume', 'jump'}.contains(action)) {
      _calledOff.remove(device.id);
      _takenFrom.remove(device.id);
    }
    final sent = _send(device, action, arguments);
    if (sent == null) return _sayOutOfTouch(device);
    final id = sent.id;
    final wait =
        (action == 'start_radio' ? radioWait : answerWait) + sent.onItsWay;
    _asked[id] = _Asked(
      device: device.id,
      action: action,
      timer: Timer(wait, () => _unanswered(id)),
    );
    _waiting ??= Timer(waitingShownAfter, () {
      if (_asked.isNotEmpty) {
        _devicesNow.waitingFor(device.name);
      }
    });
  }

  void _sendVolume(RemoteDevice device, double level) {
    if (_volumeGap?.isActive ?? false) {
      _volumeNext = (device, level);
      return;
    }
    // Not waited on: a drag would be all waiting.
    if (_send(device, 'volume', {'level': level}, answers: false) == null) {
      return _sayOutOfTouch(device);
    }
    _volumeGap = Timer(volumeEvery, () {
      final next = _volumeNext;
      _volumeNext = null;
      if (next != null) _sendVolume(next.$1, next.$2);
    });
  }

  /// Stops waiting on [id].
  _Asked? _heardBack(String id) {
    final asked = _asked.remove(id);
    asked?.timer.cancel();
    if (_asked.isEmpty) {
      _waiting?.cancel();
      _waiting = null;
      if (_devices.waitingFor != null) {
        _devicesNow.waitingFor(null);
      }
    }
    return asked;
  }

  /// Stops waiting on what was asked [of] a device, or of any.
  void _forgetAsked({String? of}) {
    for (final id in [
      for (final MapEntry(:key, :value) in _asked.entries)
        if (of == null || value.device == of) key,
    ]) {
      _heardBack(id);
    }
  }

  void _unanswered(String id) {
    final name = _commandedDevices[id];
    final asked = _heardBack(id);
    if (asked == null) return;
    // One from before answers says nothing of what changed nothing.
    if (!_seenWhenDone.contains(asked.action) &&
        !_answering.contains(asked.device)) {
      return;
    }
    if (_ref.read(playbackProvider).remote?.id == asked.device) {
      _controller.undoGuess();
    }
    _say("$name didn't answer. It may be asleep: open Modulo there.");
  }

  void _answered(Json answer) {
    final id = '${answer['re']}';
    final problem = answer['problem'] as String?;
    if (answer['from'] case final String from) _answering.add(from);
    if (_move case final move? when move.command == id) {
      if (problem == null) {
        move.heard = true;
      } else {
        _failed(move, problem);
      }
      return;
    }
    _heardBack(id);
    if (problem == null) return;
    final name = _commandedDevices.remove(id);
    if (name == null) return;
    _controller.undoGuess();
    _say("$name couldn't do that. $problem");
  }

  void _undelivered(String id, {String? reason}) {
    if (_move case final move? when move.command == id) {
      _failed(move, "It isn't reachable just now.");
      return;
    }
    _heardBack(id);
    final name = _commandedDevices.remove(id);
    // An answer, which nobody is waiting to hear failed.
    if (name == null) return;
    _controller.undoGuess();
    _say(
      reason == 'not_allowed'
          ? "$name doesn't let those listening do that."
          : "$name isn't reachable just now.",
    );
  }

  // --- Moving music between devices -------------------------------------------
  //
  // Where it was, it plays on until it is heard playing where it goes, and
  // only then pauses. If it never is, nothing has been lost.

  /// Moves the music in the player, this device's or the one's the app
  /// controls, to [device], which the app then controls. Paused music
  /// moves paused.
  ///
  /// What moves is the music in the player, unless it is another's: what
  /// device [from] has, or this one's own with [fromHere]. The player only
  /// follows music that was in it; music moved between two others leaves
  /// it where it was.
  Future<void> moveTo(
    RemoteDevice device, {
    RemoteDevice? from,
    bool fromHere = false,
  }) async {
    final playback = _ref.read(playbackProvider);
    final inPlayer = musicSource(playback);
    final RemoteDevice? source = fromHere
        ? null
        : from == null
        ? inPlayer
        : _devices.devices[from.id] ?? from;
    if (source?.id == device.id) return;
    final follow = source?.id == inPlayer?.id;
    final now = _ref.read(clockProvider)();
    final PlayerSnapshot music;
    if (source == null) {
      music = _ownSnapshot();
    } else {
      final played = source.state;
      if (played == null) return;
      music = played.copyWith(
        position: source.positionAt(now),
        playing: source.playing,
      );
    }
    if (music.current == null) return;
    final fitted = QueueWindow.fit(music.copyWith(clearError: true));
    final when = await _whereItIs(source, fitted);
    cancelMove(except: device.id);
    _calledOff.remove(device.id);
    final sent = _send(device, 'play', {...fitted.toJson(), ...when});
    if (sent == null) return _sayOutOfTouch(device);
    final move = _Move(
      music: fitted,
      from: source,
      to: device,
      command: sent.id,
      handed: _devices.handedTo,
      follow: follow,
    );
    _move = move;
    move.timers.addAll([
      Timer(answerWait + sent.onItsWay, () {
        if (!move.heard) {
          _failed(move, "It didn't answer, and may be asleep.");
        }
      }),
      Timer(startWait + sent.onItsWay, () {
        final there = _devices.devices[device.id];
        if (there != null &&
            there.playing &&
            _sameSong(there.state?.current, fitted.current)) {
          unawaited(_arrivedThere(move));
        } else {
          _failed(move, "It didn't start there.");
        }
      }),
    ]);
    _devicesNow.moving(Moving(name: device.name, to: device.id));
  }

  /// Starts [items] on [device], or on this device where it is `null`, in
  /// place of what it plays. The player stays on the device it was on,
  /// unless it is this one they start on: it comes back here. Returns what
  /// puts back what was replaced, where something was.
  Future<void Function()?> playOn(
    RemoteDevice? device,
    List<QueueItem> items, {
    int startAt = 0,
  }) async {
    if (items.isEmpty) return null;
    if (device == null) {
      final before = _ownSnapshot();
      cancelMove();
      await _own.playList(items, startAt: startAt);
      _controller.controlThisDevice();
      if (before.current == null) return null;
      return () => unawaited(_controller.playSnapshot(before));
    }
    final there = _devices.devices[device.id] ?? device;
    final said = there.state;
    final before = said?.current == null
        ? null
        : said!.copyWith(
            position: there.positionAt(_ref.read(clockProvider)()),
            playing: there.playing,
          );
    _calledOff.remove(device.id);
    _ask(
      device,
      'play',
      QueueWindow.fit(
        PlayerSnapshot(queue: items, index: startAt, playing: true),
      ).toJson(),
    );
    return () => before == null
        ? _ask(device, 'pause', const {})
        : _ask(device, 'play', QueueWindow.fit(before).toJson());
  }

  /// Brings what [device] plays, or last played, to this device, from where
  /// it is. It pauses there once it plays here. Paused music comes paused,
  /// unless told to [play].
  Future<void> moveHere(RemoteDevice device, {bool? play}) async {
    final playback = _ref.read(playbackProvider);
    final controlled = playback.remote;
    final from = controlled?.id == device.id ? controlled! : device;
    final played = from.state;
    if (played == null || played.current == null) return;
    final music = played.copyWith(
      position: from.positionAt(_ref.read(clockProvider)()),
      playing: play ?? from.playing,
      clearError: true,
    );
    cancelMove(except: device.id);
    final move = _Move(
      music: music,
      from: from,
      wasControlled: controlled?.id == device.id,
      handed: _devices.handedTo,
    );
    _move = move;
    move.timers.add(Timer(startWait, () => _hereTimedOut(move)));
    _devicesNow.moving(
      Moving(name: _devices.self?.name ?? _ref.read(deviceNameProvider)),
    );
    move.inStep = music.playing && from.playing;
    final loaded = move.inStep
        ? await _playInStep(music, from.positionAt, exact: from.exact)
        : await _controller.playSnapshot(music);
    if (!identical(_move, move)) return;
    if (!loaded) {
      _failed(move, '"${music.current!.track.title}" can\'t be played here.');
      return;
    }
    if (move.inStep) move.startedAt = _controller.localPosition;
    move.heard = true;
    _checkHere();
  }

  /// How long music moved here is kept in step with where it was, which
  /// plays on until it hears that it plays here, and a moment more.
  static const inStepAfterMove = Duration(seconds: 4);

  /// Keeps music moved here in step with where it was, for a while.
  Timer? _moveStepping;
  InStep? _moveStep;

  /// Plays [snapshot] here in step with where it plays on, [other] saying
  /// where that is at a moment of this device's clock: opened paused, and
  /// started where the other will be as its sound begins, then kept in
  /// step for [inStepAfterMove], unless something else is played or
  /// sought meanwhile. [exact] as the other's word is. Returns whether it
  /// could be played.
  Future<bool> _playInStep(
    PlayerSnapshot snapshot,
    Duration Function(DateTime at) other, {
    required bool exact,
    String? startedBy,
  }) async {
    final controller = _controller;
    final own = _own;
    final clock = _ref.read(clockProvider);
    final at = other(clock());
    final opened = await controller.playSnapshot(
      // A moment in, it waits until it is open, ready to start.
      snapshot.copyWith(
        position: at > Duration.zero ? at : const Duration(milliseconds: 1),
      ),
      play: false,
      startedBy: startedBy,
    );
    if (!opened || _disposed) return opened;
    _stopMoveStep();
    final inStep = _moveStep = InStep(
      engine: _ref.read(playbackEngineProvider),
      clock: clock,
      seek: own.seek,
      play: () => own.resume(startedBy: startedBy),
    );
    await inStep.start(other);
    final item = controller.localState.current;
    final until = clock().add(inStepAfterMove);
    var stepping = false;
    _moveStepping = Timer.periodic(PartyFollower.stepEvery, (_) async {
      final local = controller.localState;
      final now = clock();
      if (now.isAfter(until) ||
          !identical(local.current, item) ||
          !local.playing ||
          // The party's host is followed instead.
          _partyState.following ||
          // Sought by the person meanwhile.
          (controller.localPosition - other(now)).abs() >
              const Duration(seconds: 2)) {
        _stopMoveStep();
        return;
      }
      if (stepping) return;
      stepping = true;
      try {
        await inStep.step(other, exact: exact);
      } finally {
        stepping = false;
      }
    });
    return true;
  }

  void _stopMoveStep() {
    _moveStepping?.cancel();
    _moveStepping = null;
    final inStep = _moveStep;
    _moveStep = null;
    if (inStep != null && !_disposed) unawaited(inStep.stop());
  }

  static bool _sameSong(QueueItem? a, QueueItem? b) =>
      a != null &&
      b != null &&
      // A song not yet added has another ID once it has been.
      (a.track.id == b.track.id ||
          a.track.title == b.track.title && a.track.artist == b.track.artist);

  /// Whether music being moved has got to [device].
  void _checkThere(RemoteDevice device) {
    final move = _move;
    if (move == null || move.to?.id != device.id || !device.online) return;
    move.heard = true;
    final said = device.state;
    final music = move.music;
    if (said == null || !_sameSong(said.current, music.current)) return;
    if (said.duration > Duration.zero) move.opened = true;
    if (said.error case final error?) return _failed(move, error);
    if (music.playing) {
      if (!said.playing) {
        if (move.holding != null) {
          _failed(
            move,
            'It paused right away. Modulo may need to be open on screen '
            'there.',
          );
        }
        return;
      }
      if (move.holding != null) return;
      final along = said.position - music.position;
      // Open, as its length says, or under way.
      final began =
          said.duration > Duration.zero ||
          along > Duration.zero && along < const Duration(seconds: 10);
      if (!began) return;
      move.holding = Timer(holdsFor, () {
        move.holding = null;
        final there = _devices.devices[device.id];
        // Out of touch meanwhile, it is waited for again.
        if (there != null && there.online && there.playing) {
          unawaited(_arrivedThere(move));
        }
      });
      return;
    }
    unawaited(_arrivedThere(move));
  }

  /// Whether music being moved here plays here.
  void _checkHere() {
    final move = _move;
    if (move == null || move.to != null) return;
    final local = _controller.localState;
    final music = move.music;
    // The very one asked for, until it is added and takes its place.
    final there =
        identical(local.current, music.current) ||
        move.heard && _sameSong(local.current, music.current);
    if (!there) return;
    if (local.error case final error?) return _failed(move, error);
    if (!music.playing) {
      if (move.heard) _arrivedHere(move);
      return;
    }
    if (!local.playing) return;
    // Started in step, it was sought on from where it was sent: under way
    // from there.
    final from = move.inStep ? move.startedAt : music.position;
    final along = from == null ? null : _controller.localPosition - from;
    if (local.duration > Duration.zero ||
        along != null &&
            along > Duration.zero &&
            along < const Duration(seconds: 10)) {
      _arrivedHere(move);
    }
  }

  void _hereTimedOut(_Move move) {
    final local = _controller.localState;
    if (!_sameSong(local.current, move.music.current)) {
      // Something else was chosen meanwhile.
      _endMove();
    } else if (local.playing || local.duration > Duration.zero) {
      _arrivedHere(move);
    } else {
      _failed(move, "It didn't start.");
    }
  }

  Future<void> _arrivedThere(_Move move) async {
    _endMove();
    final to = move.to!;
    var device = _devices.devices[to.id] ?? to;
    final from = move.from;
    final fromNow = from == null ? null : _devices.devices[from.id] ?? from;
    final playsOn = fromNow?.playing ?? _controller.localState.playing;
    if (move.music.playing && !playsOn && (fromNow?.online ?? true)) {
      // Paused as it went: paused is what was wanted.
      _send(device, 'pause', const {});
      if (device.state case final said?) {
        device = device.withState(
          said.copyWith(playing: false),
          heardAt: _ref.read(clockProvider)(),
        );
      }
    } else if (fromNow != null && fromNow.playing) {
      _send(fromNow, 'pause', const {});
    }
    if (!move.follow) {
      // Moved between devices the player was not on: it stays where it
      // was, and what moved stops where it came from.
      if (from == null) await _own.pause();
      return;
    }
    final fromHere = from == null || move.handed == from.id;
    final controlled = _controller.control(device, pauseHere: from == null);
    _devicesNow.handedTo(fromHere ? device.id : null);
    await controlled;
  }

  void _arrivedHere(_Move move) {
    _endMove();
    final from = _devices.devices[move.from!.id] ?? move.from!;
    if (!move.music.playing) return;
    if (from.playing) {
      _send(from, 'pause', const {});
    } else if (!from.online) {
      // Out of touch, it may be playing on there: paused once heard from.
      _takenFrom[from.id] = (music: move.music, at: _ref.read(clockProvider)());
    }
  }

  /// What was brought here from a device out of touch may have played on
  /// there. Heard from again, still playing it, the device is paused: only
  /// what it says once back counts, not what it said before it went, which
  /// the server tells first. Playing something else, it is left be.
  void _checkTakenFrom(RemoteDevice device) {
    final taken = _takenFrom[device.id];
    final said = device.state;
    if (taken == null || !device.online || said == null) return;
    if (!device.heardAt.isAfter(taken.at)) return;
    _takenFrom.remove(device.id);
    if (device.playing &&
        taken.music.queue.any((item) => _sameSong(item, said.current))) {
      _send(device, 'pause', const {});
    }
  }

  /// Music being moved did not get there: it plays on where it was.
  void _failed(_Move move, String problem) {
    if (!identical(_move, move)) return;
    _endMove();
    final from = move.from;
    final fromNow = from == null ? null : _devices.devices[from.id] ?? from;
    if (move.to case final to?) {
      _callOff(move);
      final playsOn = fromNow?.playing ?? _controller.localState.playing;
      final where = fromNow == null ? 'here' : 'on ${fromNow.name}';
      _say(
        "Couldn't move to ${to.name}. $problem"
        "${playsOn ? ' Still playing $where.' : ''}",
      );
    } else if (fromNow != null) {
      // Where the player never came here, nothing here has changed.
      if (move.wasControlled && _ref.read(playbackProvider).remote == null) {
        // Also where it has yet to say that it plays: it may be about to.
        unawaited(_own.pause());
        unawaited(_controller.control(fromNow, pauseHere: true));
        _devicesNow.handedTo(move.handed);
      }
      _say(
        "Couldn't play it on this device. $problem"
        "${fromNow.playing ? ' Still playing on ${fromNow.name}.' : ''}",
      );
    }
  }

  /// Gives up moving music, which stays where it was: where it was sent
  /// is told to, unless that is [except].
  void cancelMove({String? except}) {
    final move = _move;
    if (move == null) return;
    if (move.to != null && move.to!.id != except) _callOff(move);
    _endMove();
  }

  /// The device music was sent to may yet act on it, so it is paused there.
  /// Not if that plays on with something of its own.
  void _callOff(_Move move) {
    final to = move.to;
    if (to == null || !move.music.playing) return;
    final there = _devices.devices[to.id] ?? to;
    if (!there.playing || _sameSong(there.state?.current, move.music.current)) {
      _send(there, 'pause', const {});
      if (!move.opened) _calledOff[to.id] = move.music;
    }
  }

  /// An app from before commands went in turns takes in a pause while it
  /// opens the music, and then plays: as a phone asleep does once it wakes.
  /// So what was called off before it opened is paused again, once, if it
  /// starts where it was sent. Playing on past there is not starting.
  void _checkCalledOff(RemoteDevice device, {RemoteDevice? was}) {
    final music = _calledOff[device.id];
    final said = device.state;
    if (music == null || said == null || !device.online || !device.playing) {
      return;
    }
    if (!_sameSong(said.current, music.current)) return;
    final before = was?.state;
    if (before != null &&
        was!.playing &&
        before.duration > Duration.zero &&
        _sameSong(before.current, said.current)) {
      return;
    }
    if ((said.position - music.position).abs() > lateStartWithin) return;
    _calledOff.remove(device.id);
    _send(device, 'pause', const {});
  }

  void _endMove() {
    final move = _move;
    if (move == null) return;
    _move = null;
    move.holding?.cancel();
    for (final timer in move.timers) {
      timer.cancel();
    }
    if (!_disposed) _devicesNow.moving(null);
  }

  /// Has the app control [device]. Nothing stops.
  Future<void> control(RemoteDevice device) =>
      _controller.control(_devices.devices[device.id] ?? device);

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
      log('Could not rename this device: $error', name: 'modulo.devices');
    }
  }

  /// Renames this device on the server; throws if it cannot be reached.
  Future<void> rename(String name) async {
    final renamed = await _ref.read(serverApiProvider).renameDevice(name);
    _devicesNow.renamed(renamed);
  }

  /// Takes [device], offline, off the account's list until it connects
  /// again, as of now: should the server not take it, it is back, and
  /// why is said.
  Future<void> forget(RemoteDevice device) async {
    final id = device.id;
    final was = _devices.devices[id];
    if (was == null || was.online) return;
    _devicesNow.remove(id);
    try {
      await _ref.read(serverApiProvider).removeDevice(id);
    } on Object catch (error) {
      // Heard of since, it stands as the server said.
      if (_disposed || _devices.devices.containsKey(id)) return;
      _devicesNow.putBack(was);
      final name = was.name;
      final said = switch (error) {
        // Online again: that it is shows why.
        ServerException(code: 'device_online') => null,
        ServerException(code: 'not_found') =>
          "Couldn't remove $name: this server is older than the app.",
        _ => "Couldn't remove $name. $error",
      };
      if (said != null) _say(said);
    }
  }

  void dispose() {
    _disposed = true;
    _follower.stop();
    if (_link.send == command) {
      _link
        ..send = null
        ..outOfTouch = null
        ..toParty = null;
    }
    for (final timer in [
      _retry,
      _settling,
      _beat,
      _partyOutOfTouch,
      _justAsked,
      _steady,
      _clockBeat,
      _clockNext,
      _exactly,
      _moveStepping,
      _outOfTouch,
      _outOfTouchSaid,
      _waiting,
      _volumeGap,
      for (final asked in _asked.values) asked.timer,
      ...?_move?.timers,
      _move?.holding,
    ]) {
      timer?.cancel();
    }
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

/// A command waiting on an answer.
class _Asked {
  const _Asked({
    required this.device,
    required this.action,
    required this.timer,
  });

  /// The ID of the device asked.
  final String device;
  final String action;
  final Timer timer;
}

/// Music on its way between devices.
class _Move {
  _Move({
    required this.music,
    this.from,
    this.to,
    this.command,
    this.wasControlled = false,
    this.handed,
    this.follow = true,
  });

  /// Whether the player goes with it: only where it was the music in it.
  final bool follow;

  /// What moves, as it was.
  final PlayerSnapshot music;

  /// The device it comes from; `null` for this one.
  final RemoteDevice? from;

  /// The device it goes to; `null` for this one.
  final RemoteDevice? to;

  /// The ID of the command that sent it, where it was sent.
  final String? command;

  /// Whether the app controlled the device it comes from.
  final bool wasControlled;

  /// [DevicesState.handedTo], as it was.
  final String? handed;

  /// Whether where it goes has been heard from since.
  bool heard = false;

  /// Whether it has said it has the music open.
  bool opened = false;

  /// Whether it comes here in step with where it plays on, and where it
  /// started here, once it has.
  bool inStep = false;
  Duration? startedAt;

  /// Running while it has begun playing there and has yet to hold.
  Timer? holding;

  final timers = <Timer>[];
}
