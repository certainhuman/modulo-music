import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/server/models.dart';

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
  /// server's clock, where that is said and the clocks compared.
  static RemoteDevice withHostsWord(
    RemoteDevice device,
    Object? state,
    Duration? serverAhead,
  ) {
    final at = state is Json ? state['position_at'] : null;
    final snapshot = device.state;
    if (at is! num || serverAhead == null || snapshot == null) return device;
    return device.withState(
      snapshot,
      heardAt: DateTime.fromMillisecondsSinceEpoch(at.round())
          .subtract(serverAhead),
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

class PartyNotifier extends Notifier<PartyState> {
  @override
  PartyState build() => const PartyState();

  // ignore: use_setters_to_change_properties
  void set(PartyState state) => this.state = state;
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
