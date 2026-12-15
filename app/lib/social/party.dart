import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/device_commands.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_channel.dart';
import 'package:modulo/devices/devices_state.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/social/party_follow.dart';

/// What those listening to a listen party may do, besides listen, as its
/// host chooses.
enum PartyMode {
  host('Listen', 'Only you change the music'),
  add('Add songs', 'They can add to the queue'),
  everyone('Control', 'They can skip, pause and change the queue');

  const PartyMode(this.label, this.meaning);

  /// As the host chooses it: what they may do.
  final String label;

  /// What it lets them do, in a few words to the host.
  final String meaning;

  static PartyMode of(Object? name) =>
      values.where((mode) => mode.name == name).firstOrNull ?? host;

  /// What it means for those listening, [host] being the host's name.
  String forListeners(String host) => switch (this) {
    PartyMode.host => '$host controls the music',
    PartyMode.add => 'You can add songs',
    PartyMode.everyone => 'Everyone controls the music',
  };

  /// Whether those listening may ask the host's device to do [action].
  bool allows(String action) => switch (this) {
    PartyMode.host => false,
    PartyMode.add => action == 'enqueue',
    PartyMode.everyone => action != 'volume',
  };
}

/// Someone listening to a party.
class PartyPerson {
  const PartyPerson({
    required this.accountId,
    required this.username,
    this.online = false,
  });

  factory PartyPerson.fromJson(Json json) => PartyPerson(
    accountId: json['account_id'] as String,
    username: json['username'] as String? ?? '',
    online: json['online'] as bool? ?? false,
  );

  final String accountId;
  final String username;

  /// Whether the device they listen on is connected.
  final bool online;
}

/// A party's link, as its host is told of it: anyone with it may listen,
/// without an account.
class PartyLink {
  const PartyLink({required this.url, this.guests = 0});

  static PartyLink? fromJson(Object? json) =>
      json is Json && json['url'] is String
      ? PartyLink(
          url: json['url'] as String,
          guests: (json['guests'] as num?)?.toInt() ?? 0,
        )
      : null;

  final String url;

  /// How many listen by it now.
  final int guests;
}

/// A listen party: one device's music, heard by others on the server in
/// step.
class Party {
  const Party({
    required this.id,
    required this.hostAccount,
    required this.host,
    required this.mode,
    this.code = '',
    this.people = const [],
    this.link,
  });

  /// Read from what the server says of it. [previous] is what was known of
  /// it before, whose host's queue is kept if this brings none; [now] is
  /// when this came, and [serverAhead] how far the server's clock is ahead
  /// of this device's, by which the host's own word on when it was where
  /// is read.
  static Party? fromJson(
    Object? json, {
    Party? previous,
    required DateTime now,
    Duration? serverAhead,
  }) {
    if (json is! Json || json['id'] is! String || json['host'] is! Json) {
      return null;
    }
    final host = json['host'] as Json;
    final kept = previous?.id == json['id'] ? previous?.host : null;
    var device = RemoteDevice.fromJson(
      {
        'id': host['device_id'] ?? '',
        'name': host['username'] ?? '',
        'online': host['online'] ?? true,
        'state': json['state'],
        'updated_ms_ago': json['updated_ms_ago'],
      },
      previous: kept,
      now: now,
    );
    if (json['state'] is! Json && kept?.state != null) {
      // Only who is in it changed: what the host plays is as it was.
      device = kept!.copyWith(online: host['online'] as bool? ?? true);
    } else {
      device = withHostsWord(device, json['state'], serverAhead);
    }
    return Party(
      id: json['id'] as String,
      hostAccount: host['account_id'] as String? ?? '',
      host: device,
      mode: PartyMode.of(json['mode']),
      code: json['code'] as String? ?? '',
      people: [
        for (final person in json['people'] as List<dynamic>? ?? const [])
          if (person case final Json person) PartyPerson.fromJson(person),
      ],
      link: PartyLink.fromJson(json['link']),
    );
  }

  /// [device] as of when its state says it was where it was, by the
  /// server's clock, where that is said and the clocks compared: see
  /// [saidAt].
  static RemoteDevice withHostsWord(
    RemoteDevice device,
    Object? state,
    Duration? serverAhead,
  ) {
    final said = saidAt(state, serverAhead);
    final snapshot = device.state;
    if (said == null || snapshot == null) return device;
    return device.withState(
      snapshot,
      heardAt: said.at,
      exact: said.exact,
      toldWhen: true,
    );
  }

  final String id;
  final String hostAccount;

  /// What others on the server join it with: six letters and digits.
  final String code;

  /// [code] as it is shown, and read out: in two threes.
  String get spacedCode =>
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

  /// The host's device, as the party is told of it: what it plays.
  final RemoteDevice host;

  String get hostName => host.name;
  final PartyMode mode;

  /// Those listening, by name.
  final List<PartyPerson> people;

  /// The link anyone may listen in by, while the host shares one. Only
  /// its host is told of it.
  final PartyLink? link;

  /// How many listen: those in it, and those listening by its link, which
  /// only its host is told of.
  int get listening => people.length + (link?.guests ?? 0);

  Party copyWith({RemoteDevice? host}) => Party(
    id: id,
    hostAccount: hostAccount,
    host: host ?? this.host,
    mode: mode,
    code: code,
    people: people,
    link: link,
  );
}

/// The party this device is in, if any.
class PartyState {
  const PartyState({
    this.party,
    this.hosting = false,
    this.sittingOut = false,
    this.outOfTouch = false,
    this.cantReach = false,
    this.endedAway,
  });

  final Party? party;

  /// Whether this device is the party's host, rather than listening.
  final bool hosting;

  /// Whether this device, listening, has paused itself: it follows again
  /// once played.
  final bool sittingOut;

  /// Whether this device, listening, has lost touch with the server, and
  /// so with the host: it plays on by itself, and what would be asked of
  /// the host waits, until it is back in touch or leaves.
  final bool outOfTouch;

  /// Whether it has been out of touch too long to be expected back any
  /// moment.
  final bool cantReach;

  /// In a few words, that the party this device listened to ended while
  /// it was out of touch, or was gone when it came back.
  final String? endedAway;

  /// Whether this device listens to a party.
  bool get following => party != null && !hosting;

  PartyState copyWith({
    Party? Function()? party,
    bool? hosting,
    bool? sittingOut,
    bool? outOfTouch,
    bool? cantReach,
  }) => PartyState(
    party: party == null ? this.party : party(),
    hosting: hosting ?? this.hosting,
    sittingOut: sittingOut ?? this.sittingOut,
    outOfTouch: outOfTouch ?? this.outOfTouch,
    cantReach: cantReach ?? this.cantReach,
    endedAway: endedAway,
  );
}

/// The listen party this device is in, as the devices channel tells of it
/// (see [PlaybackSync], which passes on what the server says), and what
/// this device does about it.
class PartyNotifier extends Notifier<PartyState> {
  @override
  PartyState build() {
    ref.onDispose(() => _outOfTouch?.cancel());
    return const PartyState();
  }

  /// While this device listens to a party, what is done to the player goes
  /// to the host's device, as far as the host allows. Returns whether
  /// [action] was asked of the host (`false`: it was not allowed, which is
  /// said), or `null` for it to be done here all the same, as it is while
  /// this device listens to none.
  bool? askHost(String action, [Json arguments = const {}]) {
    final state = this.state;
    final party = state.party;
    if (party == null || state.hosting) return null;
    if (state.outOfTouch) {
      switch (action) {
        // This device's own, as ever: paused, it sits out until played
        // again, and played, it plays on from where it is, by itself until
        // back in touch.
        case 'pause':
          sitOut(true);
          return null;
        case 'resume':
          sitOut(false);
          return null;
        case 'volume':
          return null;
      }
      // The rest waits, as the controls look, and as for a device
      // controlled: nothing is done here in the host's place.
      ref.read(partyHintProvider.notifier).say(partyOutOfTouch(state));
      return false;
    }
    final host = party.host;
    bool ask() {
      final version = host.state?.queueVersion;
      final sent = ref.read(deviceCommandsProvider).askIfInTouch(host, action, {
        ...arguments,
        if (arguments.containsKey('queue_version') && version != null)
          'queue_version': version,
      });
      // A change to the queue is made here as well, at once: the host's
      // queue as it was is not to undo it while the change is on its way.
      if (sent && const {'move', 'remove', 'clear_up_next'}.contains(action)) {
        ref.read(partyFollowerProvider).asked();
      }
      return sent;
    }

    if (party.mode == PartyMode.everyone) {
      // Played after sitting out, as it may have while out of touch, it
      // keeps up again.
      if (action == 'resume' && state.sittingOut) {
        sitOut(false);
      }
      // Its volume is this device's own.
      return action == 'volume' ? null : ask();
    }
    switch (action) {
      case 'pause':
        // Only here: it sits out until played again.
        sitOut(true);
        return null;
      case 'resume':
        sitOut(false);
        return true;
      case 'volume':
        return null;
    }
    if (party.mode.allows(action)) return ask();
    // Said where the player says whose music it is, by what was pressed,
    // rather than over the controls.
    ref
        .read(partyHintProvider.notifier)
        .say(
          party.mode == PartyMode.add
              ? '${party.hostName} controls the music · you can add songs'
              : '${party.hostName} controls the music',
        );
    return false;
  }

  /// How long this device, listening, is out of touch before it is no
  /// longer said to be reconnecting.
  static const cantReachAfter = Duration(seconds: 30);

  /// Running while this device, listening to a party, is out of touch with
  /// it, until it can no longer be expected back any moment.
  Timer? _outOfTouch;

  /// The party this device left while out of touch, which the server is
  /// told of once it is back in touch, if it still has it in that party.
  ///
  /// Kept in preferences with whose leaving it is, so that the server is
  /// told even if the app was closed meanwhile: it would otherwise put
  /// this device back in the party. Another account's is not this one's.
  String? get _leaveOwed {
    final account = ref.read(sessionProvider).value?.user.id;
    final kept = ref
        .read(sharedPreferencesProvider)
        .getStringList(leaveOwedPreference);
    return switch (kept) {
      [final whose, final party] when whose == account => party,
      _ => null,
    };
  }

  set _leaveOwed(String? party) {
    final preferences = ref.read(sharedPreferencesProvider);
    final account = ref.read(sessionProvider).value?.user.id;
    unawaited(
      party == null || account == null
          ? preferences.remove(leaveOwedPreference)
          : preferences.setStringList(leaveOwedPreference, [account, party]),
    );
  }

  /// Where [_leaveOwed] is kept: the account's ID, then the party's.
  static const leaveOwedPreference = 'party.leave_owed';

  void _say(String message) =>
      ref.read(deviceNoticeProvider.notifier).say(message);

  /// Someone else is signed in, or no one: their parties are not this
  /// device's to be in.
  void forget() {
    state = const PartyState();
    _outOfTouch?.cancel();
  }

  /// The devices channel closed: listening to a party, this device plays
  /// on by itself, and what would be asked of the host waits, as for a
  /// device controlled.
  void lostTouch() {
    final party = state;
    if (party.following && !party.outOfTouch) {
      state = party.copyWith(outOfTouch: true);
      _outOfTouch?.cancel();
      _outOfTouch = Timer(cantReachAfter, () {
        final now = state;
        if (now.following && now.outOfTouch) {
          state = now.copyWith(cantReach: true);
        }
      });
    }
  }

  /// Moves what the host said of when it was where it was by [by], as the
  /// server's clock is now known better.
  void toldAgain(Duration by) {
    final party = state.party;
    if (party != null && party.host.toldWhen) {
      state = state.copyWith(
        party: () => party.copyWith(host: party.host.toldAgain(by)),
      );
    }
  }

  /// Takes in what the server says of the party this device is in, heard
  /// at [now], the server's clock being [serverAhead]: on connecting, the
  /// [welcome] says it. Returns whether this device has just come to host
  /// it, those listening keeping in step by what it says from now on.
  bool heard(
    Object? json, {
    required DateTime now,
    Duration? serverAhead,
    bool welcome = false,
  }) {
    final before = state;
    var party = Party.fromJson(
      json,
      previous: before.party,
      now: now,
      serverAhead: serverAhead,
    );
    if (welcome) {
      // Left while out of touch, which the server is told now, if it still
      // has this device in it.
      final owed = _leaveOwed;
      _leaveOwed = null;
      if (owed != null && party?.id == owed) {
        ref
            .read(devicesChannelProvider)
            .send(jsonEncode({'type': 'party_leave'}));
        party = null;
      }
    }
    _outOfTouch?.cancel();
    final was = before.party;
    // Ended while this device was out of touch, or gone when it came back.
    final endedAway =
        before.following && before.outOfTouch && party?.id != was!.id
        ? "${was.hostName}'s listen party ended while you were away"
        : null;
    final hosting =
        party != null && party.host.id == ref.read(devicesProvider).thisDevice;
    state = PartyState(
      party: party,
      hosting: hosting,
      sittingOut: party != null && party.id == was?.id
          ? before.sittingOut
          : false,
      endedAway: party == null ? endedAway ?? before.endedAway : null,
    );
    if (endedAway != null) {
      ref.read(partyHintProvider.notifier).say(endedAway);
    }
    // The host hears who has come, by the party's button, which counts them.
    if (was != null && hosting && was.id == party.id) {
      for (final person in party.people) {
        if (!was.people.any((old) => old.accountId == person.accountId)) {
          ref
              .read(partyHintProvider.notifier)
              .say('${person.username} is listening along');
        }
      }
    }
    return hosting && !before.hosting;
  }

  /// Takes in what a party's host now plays, [frame], heard at [now].
  void heardHost(Json frame, DateTime now, {Duration? serverAhead}) {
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
      serverAhead,
    );
    state = state.copyWith(party: () => party.copyWith(host: host));
  }

  /// The party with [id] ended, for [reason].
  void ended(String id, Object? reason) {
    final before = state;
    final party = before.party?.id == id ? before.party : null;
    final hosting = before.hosting;
    state = PartyState(
      party: party == null ? before.party : null,
      hosting: party == null && hosting,
      sittingOut: party == null && before.sittingOut,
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

  /// The server would not do what was asked of the party, for [reason].
  void refused(Object? reason) {
    _say(switch (reason) {
      'ended' => 'That listen party has ended.',
      'no_party' => 'No listen party has that code.',
      'hosting' => 'End your own listen party first.',
      'full' => 'That party is full.',
      _ => "That can't be done in the listen party.",
    });
  }

  /// Whether this device, listening, sits out: paused here, it follows
  /// again once played.
  void sitOut(bool sittingOut) =>
      state = state.copyWith(sittingOut: sittingOut);

  /// Sends [frame], or says why it can't be.
  bool _send(Json frame) {
    final channel = ref.read(devicesChannelProvider);
    if (channel.current == null || !ref.read(devicesProvider).connected) {
      _say("The server can't be reached just now.");
      return false;
    }
    channel.send(jsonEncode(frame));
    return true;
  }

  /// Starts a listen party, hosted by this device, in which [mode] says
  /// what those listening may do.
  void start([PartyMode mode = PartyMode.host]) =>
      _send({'type': 'party_start', 'mode': mode.name});

  /// Changes what those listening to this device's party may do.
  void setMode(PartyMode mode) =>
      _send({'type': 'party_mode', 'mode': mode.name});

  /// Ends this device's party.
  void end() => _send({'type': 'party_end'});

  /// Gives this device's party a link anyone may listen in by, without an
  /// account; the party then says what it is.
  void share() => _send({'type': 'party_share'});

  /// Takes this device's party's link back: it opens nothing from now on.
  void unshare() => _send({'type': 'party_unshare'});

  /// Listens on this device to the party whose code is [code], as typed.
  void join(String code) => _send({'type': 'party_join', 'code': code});

  /// Stops listening to the party. What plays here plays on.
  ///
  /// Out of touch, it is left here at once, and the server is told once
  /// this device is back in touch.
  void leave() {
    final before = state;
    final party = before.party;
    if (party != null && before.following && before.outOfTouch) {
      _outOfTouch?.cancel();
      _leaveOwed = party.id;
      state = const PartyState();
      return;
    }
    _send({'type': 'party_leave'});
  }
}

/// Filled in by the devices channel.
final partyProvider = NotifierProvider<PartyNotifier, PartyState>(
  PartyNotifier.new,
);

/// Whether the player's own controls are the host's to use, this device
/// listening to a party in which those listening may not change what
/// plays, or out of touch with it: they look it, and say so when pressed.
/// Play and pause, and the volume, stay this device's.
final heldByHostProvider = Provider<bool>((ref) {
  final state = ref.watch(partyProvider);
  return state.following &&
      (state.outOfTouch || state.party!.mode != PartyMode.everyone);
});

/// What a listen party's controls say while this device is out of touch
/// with it, as [state] is.
String partyOutOfTouch(PartyState state) =>
    state.cantReach ? "Can't reach the party" : 'Reconnecting to the party';

/// A few words on the listen party, for a moment: what those listening
/// can't do, as they try it, and who has come to listen. Spoken where the
/// platform speaks such things, and said by the party's button, which
/// lights up while they are.
class PartyHintNotifier extends Notifier<String?> {
  Timer? _timer;

  @override
  String? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void say(String hint) {
    _timer?.cancel();
    state = hint;
    _timer = Timer(const Duration(seconds: 4), () => state = null);
  }
}

final partyHintProvider = NotifierProvider<PartyHintNotifier, String?>(
  PartyHintNotifier.new,
);
