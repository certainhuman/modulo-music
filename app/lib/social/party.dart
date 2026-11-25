import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/server/models.dart';

/// Who may change what a listen party plays, besides its host.
enum PartyMode {
  host('Only me'),
  add('Add songs'),
  everyone('Everyone');

  const PartyMode(this.label);

  /// As the host chooses it.
  final String label;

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

/// Someone invited to a party.
class PartyPerson {
  const PartyPerson({
    required this.accountId,
    required this.username,
    this.listening = false,
    this.online = false,
  });

  factory PartyPerson.fromJson(Json json) => PartyPerson(
    accountId: json['account_id'] as String,
    username: json['username'] as String? ?? '',
    listening: json['listening'] as bool? ?? false,
    online: json['online'] as bool? ?? false,
  );

  final String accountId;
  final String username;

  /// Whether they have joined.
  final bool listening;

  /// Whether the device they listen on is connected.
  final bool online;
}

/// A listen party: one device's music, heard by others on the server in
/// step.
class Party {
  const Party({
    required this.id,
    required this.hostAccount,
    required this.host,
    required this.mode,
    this.people = const [],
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
      people: [
        for (final person in json['people'] as List<dynamic>? ?? const [])
          if (person case final Json person) PartyPerson.fromJson(person),
      ],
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

  /// The host's device, as the party is told of it: what it plays.
  final RemoteDevice host;

  String get hostName => host.name;
  final PartyMode mode;

  /// Those invited, and whether each listens.
  final List<PartyPerson> people;

  List<PartyPerson> get listening => [
    for (final person in people)
      if (person.listening) person,
  ];

  Party copyWith({RemoteDevice? host}) => Party(
    id: id,
    hostAccount: hostAccount,
    host: host ?? this.host,
    mode: mode,
    people: people,
  );
}

/// The party this device is in, if any, and those its account is invited
/// to.
class PartyState {
  const PartyState({
    this.party,
    this.hosting = false,
    this.invites = const [],
    this.sittingOut = false,
  });

  final Party? party;

  /// Whether this device is the party's host, rather than listening.
  final bool hosting;

  /// Parties its account is invited to and not in.
  final List<Party> invites;

  /// Whether this device, listening, has paused itself: it follows again
  /// once played.
  final bool sittingOut;

  /// Whether this device listens to a party.
  bool get following => party != null && !hosting;

  PartyState copyWith({
    Party? Function()? party,
    bool? hosting,
    List<Party>? invites,
    bool? sittingOut,
  }) => PartyState(
    party: party == null ? this.party : party(),
    hosting: hosting ?? this.hosting,
    invites: invites ?? this.invites,
    sittingOut: sittingOut ?? this.sittingOut,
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
