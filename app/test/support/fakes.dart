import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/system/background_presence.dart';
import 'package:modulo/system/system_media_session.dart';

/// A response the real server gave, saved under `test/fixtures`.
String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

/// IDs of the albums in `albums.json`.
const fixturesAlbumId = '01a1e33e-1a8a-70e4-b070-701cf85b665c';
const okComputerAlbumId = '01a1e33e-1a88-7148-9dac-88eb92c7c10a';

/// "Pablo Honey": in `search_albums.json` as an album not yet in the
/// library, and in `album_imported.json` as what adding it returns.
const pabloHoneyMusicbrainzId = 'cd76f76b-ff15-3784-a71d-4da3078a6851';
const pabloHoneyAlbumId = '01a1e5dd-f659-7075-8751-477d42a53b66';

/// Radiohead, in MusicBrainz and in the catalog; and the catalog's artist
/// of "Fixtures", whom MusicBrainz does not know.
const radioheadMusicbrainzId = 'a74b1b7f-71a5-4011-9441-d0b5e4122711';
const radioheadArtistId = '01a1e33e-1a88-7148-9dac-88ea9fe7ae78';
const placeholdersArtistId = '01a1e33e-1a8a-70e4-b070-701bc08324a5';

/// Tracks of "OK Computer". The server has audio for "Paranoid Android"
/// only; "Airbag" and "Karma Police" are two of the eleven without.
const airbagTrackId = '01a1e33e-2c28-7561-8f7f-b91484930982';
const paranoidAndroidTrackId = '01a1e33e-1a88-7148-9dac-88ec77e87e56';
const karmaPoliceTrackId = '01a1e33e-2c29-73f1-82f4-2b48087cbd57';

/// The one track of "Fixtures", which the server has audio for.
const nightDriveTrackId = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';

/// A picture: a 1×1 PNG.
final coverPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0xF0,
  0x1F,
  0x00,
  0x05,
  0x00,
  0x01,
  0xFF,
  0x89,
  0x99,
  0x3D,
  0x1D,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

/// A collection of albums and playlists as the fake server keeps one.
class FakeCollection {
  FakeCollection(this.id, this.owner, this.name);

  final String id;

  /// The owner's lower-cased username.
  final String owner;
  String name;

  /// What everyone else may do: `none`, `listen` or `change`.
  String everyone = 'none';

  /// Levels of their own, by lower-cased username.
  final people = <String, String>{};

  /// What is in it, in its order: each item's ID, an album's or a
  /// playlist's ID, and who put it in, by lower-cased username.
  final items = <({String id, String? album, String? playlist, String by})>[];
}

/// A playlist as the fake server keeps one.
class FakePlaylist {
  FakePlaylist(this.id, this.name);

  final String id;
  String name;

  /// Its places in order, each as the entry's ID and the track's.
  final entries = <(String, String)>[];

  List<String> get trackIds => [for (final (_, trackId) in entries) trackId];

  Map<String, Object?> toJson({
    String owner = 'admin',
    bool isOwner = true,
    bool canEdit = true,
  }) => {
    'id': id,
    'name': name,
    'track_count': entries.length,
    'owner': owner,
    'is_owner': isOwner,
    'can_edit': canEdit,
  };
}

/// A service the fake server asks for metadata, as its administrator sees
/// it: MusicBrainz, always on, with an address and a rate; or one that can
/// be turned off, with an address or none.
class FakeMetadataService {
  FakeMetadataService(
    this.key,
    this.name,
    this.purpose, {
    this.fallback,
    this.optional = true,
  });

  final String key;
  final String name;
  final String purpose;

  /// Where it answers while no address is set; `null` for one with none.
  final String? fallback;
  final bool optional;
  bool enabled = true;
  final values = <String, String>{};

  Map<String, Object?> toJson() => {
    'key': key,
    'name': name,
    'purpose': purpose,
    'about': 'About $name.',
    'optional': optional,
    'enabled': enabled,
    'address': fallback == null ? null : values['url'] ?? fallback,
    'fields': [
      if (fallback != null)
        {
          'key': 'url',
          'label': 'Address',
          'help': 'Or a mirror of it.',
          'kind': 'url',
          'secret': false,
          'required': false,
          'is_set': values.containsKey('url'),
          'value': values['url'],
          'fallback': fallback,
        },
      if (!optional)
        {
          'key': 'per_second',
          'label': 'Requests a second',
          'help': 'As many as a mirror can take.',
          'kind': 'count',
          'secret': false,
          'required': false,
          'is_set': values.containsKey('per_second'),
          'value': values['per_second'],
          'fallback': '1',
        },
    ],
  };
}

/// A source of audio as the fake server's administrator sees it: YouTube,
/// ready, and Soulseek, which needs an address and a secret API key, and
/// may be told how many files to ask slskd for at once.
class FakeSource {
  FakeSource(this.key, this.name, {this.lane = 'fill', this.fields = const []});

  /// The one field that is a choice, and not required.
  static const _choice = 'queue_at_once';

  final String key;
  final String name;
  final String lane;
  final List<String> fields;
  bool enabled = true;
  final values = <String, String>{};

  bool get available =>
      fields.where((field) => field != _choice).every(values.containsKey);

  Map<String, Object?> toJson() => {
    'key': key,
    'name': name,
    'about': 'About $name.',
    'lane': lane,
    'enabled': enabled,
    'position': 0,
    'available': available,
    'unavailable_reason': available ? null : 'API key is not set.',
    'fields': [
      for (final field in fields)
        {
          'key': field,
          'label': switch (field) {
            'url' => 'Address',
            _choice => 'Files asked for at once',
            _ => 'API key',
          },
          'help': field == _choice ? '1 if left empty.' : '',
          'kind': switch (field) {
            'url' => 'url',
            _choice => 'choice',
            _ => 'text',
          },
          'choices': field == _choice ? ['1', '2'] : <String>[],
          'secret': field == 'api_key',
          'required': field != _choice,
          'is_set': values.containsKey(field),
          'value': field == 'api_key' ? null : values[field],
        },
    ],
  };
}

class FakeAccount {
  FakeAccount({
    required this.id,
    required this.username,
    required this.password,
    required this.isAdmin,
  });

  final String id;
  String username;
  String password;
  bool isAdmin;
  bool disabled = false;

  Map<String, Object?> toJson() => {
    'id': id,
    'username': username,
    'is_admin': isAdmin,
  };

  /// As administrators see it, signed in on [devices] devices.
  Map<String, Object?> toManagedJson({required int devices}) => {
    ...toJson(),
    'disabled': disabled,
    'devices': devices,
    // 3 November 2026, at noon UTC.
    'created_at': 1793707200,
    'last_seen_at': devices == 0
        ? null
        : DateTime.now()
                  .subtract(const Duration(minutes: 5, seconds: 5))
                  .millisecondsSinceEpoch ~/
              1000,
  };
}

/// Stands in for the Modulo server. Its catalog answers are recordings of
/// the real server's; its accounts and sign-in are a small working model
/// that follows the same rules and gives the same errors.
class FakeServer {
  /// A server with one administrator who is already signed in on one
  /// device, under [adminToken].
  FakeServer() {
    addAccount('admin', adminPassword, isAdmin: true);
    sessions[adminToken] = 'admin';
  }

  /// A server as first started, with no accounts.
  FakeServer.fresh();

  static const adminToken = 'fake-admin-token';
  static const adminPassword = 'admin-password';

  /// When set, every request fails as if the server were unreachable.
  bool unreachable = false;

  /// When set, asking how the server is fails, saying this.
  String? statusFailure;

  /// How long the server takes to say how it is.
  Duration? statusDelay;

  /// Set to act as a server from before Administration.
  bool beforeAdministration = false;

  /// Set to act as a server from before metadata could be set up there.
  bool beforeMetadataServices = false;

  /// Where metadata comes from, in order.
  final metadataServices = [
    FakeMetadataService(
      'musicbrainz',
      'MusicBrainz',
      'Albums, songs and artists',
      fallback: 'https://musicbrainz.org',
      optional: false,
    ),
    FakeMetadataService(
      'cover_art_archive',
      'Cover Art Archive',
      'Album covers',
      fallback: 'https://coverartarchive.org/',
    ),
    FakeMetadataService('wikimedia', 'Wikimedia', 'Artist photos'),
    FakeMetadataService(
      'lrclib',
      'LRCLIB',
      'Lyrics',
      fallback: 'https://lrclib.net/',
    ),
  ];

  /// Every change to a metadata service's settings, as `key=value`.
  final metadataChanges = <String>[];

  /// How the server is, as Administration is told: well, unless a test
  /// changes it.
  final Map<String, dynamic> status = <String, dynamic>{
    'server_version': '0.1.0',
    'core_version': '0.1.0',
    'uptime_seconds': 3 * 24 * 3600 + 4 * 3600,
    'library': <String, dynamic>{
      'albums': 1234,
      'tracks': 15678,
      'tracks_with_audio': 12001,
    },
    'scan': <String, dynamic>{
      'running': false,
      'last_error': null,
      'last_scan': <String, dynamic>{
        'started_at': 1793707100,
        'finished_at': 1793707200,
        'files': 12001,
        'added': 12,
        'updated': 0,
        'unchanged': 11989,
        'removed': 0,
        'failed': 0,
        'failures': <Object>[],
      },
    },
    'loudness': <String, dynamic>{
      'running': false,
      'measured': 12001,
      'waiting': 0,
      'failed': 0,
      'levels': <String, dynamic>{
        'measured': 9000,
        'waiting': 3000,
        'failed': 1,
      },
    },
    'queues': <String, dynamic>{
      'fill': <String, dynamic>{'waiting': 0, 'running': 0},
      'upgrade': <String, dynamic>{'waiting': 0, 'running': 0},
    },
    'youtube_music': <String, dynamic>{
      'enabled': true,
      'streams': <String, dynamic>{
        'state': 'answering',
        'resting_seconds': null,
      },
      'searches': <String, dynamic>{
        'state': 'answering',
        'resting_seconds': null,
      },
    },
  };

  /// The programs the server runs.
  final Map<String, dynamic> tools = <String, dynamic>{
    'ytdlp': <String, dynamic>{'state': 'ready', 'version': '2026.10.22'},
    'ffmpeg': <String, dynamic>{'state': 'ready', 'version': '7.1'},
    'checked_at': 1793707200,
  };

  /// How much room what the server keeps takes.
  final Map<String, dynamic> storage = <String, dynamic>{
    'database_bytes': 52 * 1024 * 1024,
    'fetched_bytes': 12 * 1024 * 1024 * 1024,
    'cached_audio_bytes': 3 * 1024 * 1024 * 1024,
    'pictures_bytes': 340 * 1024 * 1024,
    'streaming_bytes': 0,
    'music_bytes': 800 * 1024 * 1024 * 1024,
    'disks': <Map<String, dynamic>>[
      <String, dynamic>{
        'holds': 'data',
        'free_bytes': 100 * 1024 * 1024 * 1024,
        'total_bytes': 400 * 1024 * 1024 * 1024,
        'low': false,
      },
    ],
  };

  /// What failed lately, as Administration is told.
  final fetchFailures = <Map<String, dynamic>>[];

  /// The contact set in Administration, if any.
  String? contact;

  /// How much room what the server caches may take, and for how long.
  Map<String, dynamic> limits = {
    'stream_keep_hours': 6,
    'popular_keep_days': 30,
    'stream_budget_gb': 20,
    'picture_budget_gb': 2,
  };

  /// Each set of limits an administrator sent, in turn.
  final limitChanges = <Map<String, dynamic>>[];

  /// What MODULO_CONTACT says on the server, if anything: something, so
  /// that nothing needs attention unless a test says otherwise.
  String? contactEnvironment = 'https://music.example.org/about';

  /// Every contact Administration set, `null` for clearing it, in order.
  final contactChanges = <String?>[];

  Map<String, dynamic> get _contact {
    final inUse = contact ?? contactEnvironment;
    return {
      'value': contact,
      'environment': contactEnvironment,
      'in_use': inUse,
      'from': contact != null
          ? 'administration'
          : inUse != null
          ? 'environment'
          : null,
      'user_agent': inUse == null
          ? 'modulo-server/0.1.0'
          : 'modulo-server/0.1.0 ( $inUse )',
    };
  }

  /// How many scans of the music folder were asked for.
  int scansStarted = 0;

  /// Share links made, oldest first, as the server keeps them: with their
  /// owner's name, which the server says only in everyone's list.
  final shareLinks = <Map<String, dynamic>>[];

  /// What a share link to an ID is named, as the catalog would say.
  final shareTitles = <String, String>{};

  /// The public address set in Administration, if any, and what
  /// MODULO_PUBLIC_URL says.
  String? publicAddress;
  String? publicAddressEnvironment;

  /// Seconds since 1970, as the server's clock says it is.
  int Function() serverSeconds = () =>
      DateTime.now().millisecondsSinceEpoch ~/ 1000;

  static const _shareDays = {'1d': 1, '7d': 7, '30d': 30};

  Map<String, dynamic> get _publicAddress => {
    'value': publicAddress,
    'environment': publicAddressEnvironment,
    'in_use': publicAddress ?? publicAddressEnvironment,
  };

  http.Response? _shares(
    http.Request request,
    Map<String, dynamic> body,
    FakeAccount me,
  ) {
    final path = request.url.pathSegments;
    final notAllowed = _error(
      403,
      'not_allowed',
      'only an administrator can make a link that does not end',
    );
    int? expiry(String lasts) => switch (_shareDays[lasts]) {
      final days? => serverSeconds() + days * 86400,
      _ => null,
    };
    Map<String, dynamic> view(
      Map<String, dynamic> link, {
      bool owner = false,
    }) => {...link}
      ..remove('owner_name')
      ..addAll({if (owner) 'owner': link['owner_name']});
    switch ((request.method, path)) {
      case ('POST', ['api', 'v1', 'share-links']):
        final lasts = body['lasts'] as String? ?? '7d';
        if (lasts == 'forever' && !me.isAdmin) return notAllowed;
        final id = body['id'] as String;
        final link = <String, dynamic>{
          'id': 'link-${++_serial}',
          'kind': body['kind'],
          'item_id': id,
          'title': shareTitles[id] ?? id,
          'artist': null,
          'created_at': serverSeconds(),
          'expires_at': expiry(lasts),
          'opened_count': 0,
          'last_opened_at': null,
          'owner_name': me.username,
        };
        shareLinks.add(link);
        return _json({
          ...view(link),
          'url': 'https://music.example.org/s/token$_serial',
        });
      case ('GET', ['api', 'v1', 'share-links']):
        final everyone = request.url.queryParameters['everyone'] == 'true';
        if (everyone && !me.isAdmin) {
          return _error(403, 'forbidden', 'only an administrator can do this');
        }
        return _json({
          'items': [
            for (final link in shareLinks.reversed)
              if (everyone || link['owner_name'] == me.username)
                view(link, owner: everyone),
          ],
        });
      case ('PATCH', ['api', 'v1', 'share-links', final id]):
      case ('DELETE', ['api', 'v1', 'share-links', final id]):
        final link = shareLinks
            .where(
              (link) =>
                  link['id'] == id &&
                  (me.isAdmin || link['owner_name'] == me.username),
            )
            .firstOrNull;
        if (link == null) return _error(404, 'not_found', 'no such link');
        if (request.method == 'DELETE') {
          shareLinks.remove(link);
          return http.Response('', 204);
        }
        final lasts = body['lasts'] as String;
        if (lasts == 'forever' && !me.isAdmin) return notAllowed;
        link['expires_at'] = expiry(lasts);
        return _json(view(link));
      case ('GET', ['api', 'v1', 'admin', 'public-address']):
        if (!me.isAdmin) {
          return _error(403, 'forbidden', 'only an administrator can do this');
        }
        return _json(_publicAddress);
      case ('PUT', ['api', 'v1', 'admin', 'public-address']):
        if (!me.isAdmin) {
          return _error(403, 'forbidden', 'only an administrator can do this');
        }
        final text = (body['address'] as String? ?? '').trim();
        if (text.isNotEmpty && !RegExp(r'^https?://[^/]+/?$').hasMatch(text)) {
          return _error(
            400,
            'bad_request',
            'the public address does not start with https:// or http://',
          );
        }
        publicAddress = text.isEmpty
            ? null
            : text.toLowerCase().replaceAll(RegExp(r'/$'), '');
        return _json(_publicAddress);
    }
    return null;
  }

  int _devicesOf(String username) =>
      sessions.values.where((owner) => owner == username.toLowerCase()).length;

  /// The devices channel, and the account's other devices.
  late final devices = FakeDeviceHub(this);

  /// Every URL requested, in order.
  final requests = <Uri>[];

  /// Accounts by lower-cased username.
  final accounts = <String, FakeAccount>{};

  /// Signed-in tokens, and the lower-cased username each belongs to.
  final sessions = <String, String>{};

  /// The device name given with each sign-in, in order.
  final deviceNames = <String?>[];

  /// The session cookie a web browser holds, once the server has signed it
  /// in with one. Sent with every request, as a browser sends it.
  String? browserCookie;

  static String? _clientOf(http.BaseRequest request) =>
      request.headers['X-Modulo-Client'];

  static http.Response get _noClientHeader => _error(
    403,
    'client_header_required',
    'this request must come from the Modulo web app',
  );

  /// What the server suggests, as it would send it.
  Map<String, dynamic> recommendations = {'sections': <Object>[]};

  /// Whether the server has anywhere to look for better audio.
  bool upgradesAvailable = true;

  /// The latest upgrade request for each track: its `state`, `error`,
  /// `offers`, and where it has got to (`stage`, `tried`, `replaced`,
  /// `finished_at`), as the server describes them.
  final upgrades = <String, Map<String, dynamic>>{};

  /// Every offer chosen by hand, as `track: offer`.
  final upgradeChoices = <String>[];

  /// Every track whose upgrade was stopped.
  final upgradeStops = <String>[];

  /// Whether asking about someone's own upgrades fails, as when the server
  /// is older than that.
  bool upgradesListBroken = false;

  /// How many times someone's own upgrades were asked about.
  int upgradesListed = 0;

  /// Has [trackId]'s upgrade under way say it is downloading: [fraction] of
  /// it there, through Soulseek.
  void upgradeDownloads(String trackId, double fraction, {int? place}) {
    final upgrade = upgrades.putIfAbsent(
      trackId,
      () => {'error': null, 'offers': <Object>[]},
    );
    upgrade['state'] = 'running';
    upgrade['stage'] = {
      'step': 'fetching',
      'since': 1700000000,
      'attempt': 1,
      'attempts': 2,
      'gives_up_at': 1700003600,
      'copy': {
        'source': 'soulseek',
        'source_name': 'Soulseek',
        'title': 'Night Drive.flac',
        'quality': {
          'codec': 'flac',
          'lossless': true,
          'bit_depth': 24,
          'sample_rate_hz': 96000,
        },
        'size_bytes': 42000000,
        'detail': 'someone, a free slot',
      },
      'transfer': place != null
          ? {'state': 'queued', 'place': place, 'remote': true}
          : {
              'state': 'downloading',
              'done_bytes': (42000000 * fraction).round(),
              'total_bytes': 42000000,
              'bytes_per_second': 1258291,
            },
    };
  }

  /// Ends [trackId]'s upgrade: with better audio, or failing with [error].
  /// With [audio], a rendition, the track has that audio from now on, best
  /// of all it has.
  void upgradeEnds(
    String trackId, {
    String? error,
    Map<String, dynamic>? audio,
  }) {
    if (audio != null) upgradedAudio[trackId] = audio;
    final upgrade = upgrades[trackId]!;
    upgrade
      ..['state'] = error == null ? 'done' : 'failed'
      ..['error'] = error
      ..['stage'] = null
      ..['finished_at'] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (error == null) {
      upgrade['replaced'] = {
        'codec': 'mp3',
        'lossless': false,
        'bitrate_kbps': 320,
      };
    }
  }

  /// Has the server found [offers] for [trackId], the first of them being
  /// fetched.
  void upgradeFinds(String trackId, List<Map<String, dynamic>> offers) {
    upgrades[trackId] = {
      'state': 'running',
      'error': null,
      'offers': [
        for (final (index, offer) in offers.indexed)
          {...offer, 'chosen': index == 0},
      ],
    };
  }

  /// How a track's upgrade stands, as every view of it has it.
  Map<String, dynamic> _upgradeStatus(String trackId) {
    final upgrade = upgrades[trackId];
    final state = upgrade?['state'];
    return {
      'state': state,
      'error': upgrade?['error'],
      'stage': upgrade?['stage'],
      'tried': upgrade?['tried'] ?? const [],
      'replaced': upgrade?['replaced'],
      'requested_at': upgrade == null ? null : 1700000000,
      'finished_at': upgrade?['finished_at'],
      'can_stop': state == 'queued' || state == 'running',
    };
  }

  Map<String, dynamic> _trackUpgrade(String trackId) {
    final track = _trackById(trackId);
    final upgrade = upgrades[trackId];
    return {
      'available': upgradesAvailable,
      'current': (track?['renditions'] as List<dynamic>?)?.firstOrNull,
      'offers': upgrade?['offers'] ?? const [],
      ..._upgradeStatus(trackId),
    };
  }

  /// Someone's own upgrades, newest first: here, every one there is.
  Map<String, dynamic> _myUpgrades() => {
    'available': upgradesAvailable,
    'items': [
      for (final id in upgrades.keys.toList().reversed)
        if (_listed(id) case final listed?)
          {...listed, 'upgrade': _upgradeStatus(id)},
    ],
  };

  Map<String, dynamic> _albumUpgrade(String albumId) {
    final album = _album(albumId);
    final ids = [
      for (final track in album?['tracks'] as List<dynamic>? ?? const [])
        (track as Map<String, dynamic>)['id'] as String,
    ];
    return {
      'available': upgradesAvailable,
      'tracks': [
        for (final id in ids)
          if (upgrades[id] case {'state': final String state}
              when state != 'done')
            {
              'track_id': id,
              'state': state,
              'error': upgrades[id]!['error'],
              'stage': upgrades[id]!['stage'],
              'finished_at': upgrades[id]!['finished_at'],
            },
      ],
    };
  }

  http.Response get _noUpgrades => _error(
    409,
    'upgrades_disabled',
    'no source of better audio is set up on the server',
  );

  /// The sources of audio, in order.
  final sources = [
    FakeSource('youtube', 'YouTube Music'),
    FakeSource(
      'soulseek',
      'Soulseek',
      lane: 'upgrade',
      fields: ['url', 'api_key', 'queue_at_once'],
    )..enabled = false,
  ];

  /// Every change to a source's settings, as `key=value`.
  final sourceChanges = <String>[];

  /// Plays reported, as sent.
  final plays = <Map<String, dynamic>>[];

  /// Songs left early reported, as sent.
  final skips = <Map<String, dynamic>>[];

  /// When set, sign-ins and password changes are refused as too many
  /// attempts, to be tried again after this many seconds.
  int? tooManyAttempts;

  http.Response get _slowDown => _error(
    429,
    'too_many_attempts',
    'too many attempts; try again in $tooManyAttempts seconds',
  );

  /// When set, asking for a track's audio fails with this HTTP status.
  int? audioFailure;

  /// When set, recording plays fails with this HTTP status.
  int? playsFailure;

  /// Whether the server brings in other services' exports.
  bool importsAvailable = true;

  /// Whether the server says how often things were played, and what was
  /// listened to lately. Older ones do not.
  bool listeningAvailable = true;

  /// What the Listening page is answered with, by window, `4w` or `6m`. A
  /// window nothing was given for is one in which nothing was played.
  final listeningWindows = <String, Map<String, dynamic>>{};

  /// What one bar of it holds, by its first day and how many days it is
  /// of, as `2027-08-13/1`. A bar nothing was given for holds what the
  /// window says of it, and the album played most in it.
  final listeningSpans = <String, Map<String, dynamic>>{};

  /// What was asked of the Listening page, in order: its windows and its
  /// bars, each with the clock's offset it gave.
  final listeningAsked = <Uri>[];

  /// Whether the server looks back at each year once it is over. Older
  /// ones do not.
  bool yearsAvailable = true;

  /// The years that can be looked back at, each as its summary is
  /// answered. None until a test gives one.
  final years = <int, Map<String, dynamic>>{};

  /// The years whose look back has been opened.
  final yearsSeen = <int>{};

  /// The tracks of each year's playlist, in order, for when it is made.
  final yearSongs = <int, List<String>>{};

  /// The playlist made of each year, once it has been.
  final yearPlaylists = <int, FakePlaylist>{};

  /// What was asked about years, in order, each with the clock's offset
  /// it gave.
  final yearsAsked = <(String, Uri)>[];

  /// How often the tracks [ids] were played together, and when first and
  /// last, from the [plays] reported.
  Map<String, dynamic> _heard(Iterable<String> ids) {
    final wanted = ids.toSet();
    final times = [
      for (final play in plays)
        if (wanted.contains(play['track_id'])) play['played_at'] as int,
    ]..sort();
    return {
      'plays': times.length,
      'first_played': times.firstOrNull,
      'last_played': times.lastOrNull,
    };
  }

  /// How often each track was played, from the [plays] reported.
  Map<String, int> get _playsByTrack {
    final counts = <String, int>{};
    for (final play in plays) {
      final id = play['track_id'] as String;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    return counts;
  }

  /// The exports brought in, oldest first, each with what was sent of it.
  final broughtIn = <FakeImport>[];

  /// How many of the next pieces of an import are refused, with
  /// [importPieceFailure], before one is taken again.
  int importPiecesToFail = 0;

  /// The HTTP status a refused piece of an import is answered with.
  int importPieceFailure = 503;

  /// The tracks whose audio was asked for, in order.
  final audioRequests = <String>[];

  /// Where each request for part of a track's audio started, in order.
  final ranges = <int>[];

  /// Renditions that are no longer on the server.
  final goneRenditions = <String>{};

  /// The better audio an upgrade put in place, by track: the best each of
  /// them has now.
  final upgradedAudio = <String, Map<String, dynamic>>{};

  /// How loud renditions were measured to be, by rendition ID, as the
  /// server says of them once it has: the others are not measured yet.
  final loudnessOf = <String, ({double lufs, double peak})>{};

  /// Every search made, in order, as `albums: words` or `tracks: words`.
  /// Whatever the words, the answer is the recorded one: Radiohead's albums,
  /// or recordings of "Karma Police".
  final searches = <String>[];

  /// When set, searching and adding fail the way they do when MusicBrainz
  /// turns the server away.
  bool musicBrainzBusy = false;

  /// When set, searches are not answered until this completes.
  Completer<void>? holdSearches;

  /// The requests the app called off before they were answered, in order.
  final calledOff = <Uri>[];

  /// When set, adding a recording as a song as it plays fails as it would
  /// with MusicBrainz busy, and nothing else does.
  bool listenBusy = false;

  /// When set, searches find nothing.
  bool nothingFound = false;

  /// When set, searches say that more matched than could be looked at.
  bool searchesArePartial = false;

  /// When set, adding an album does not answer until this completes.
  Completer<void>? holdImports;

  /// When set, an album's page does not answer until this completes.
  Completer<void>? holdAlbums;

  /// When set, how often a track, an album or an artist was played is not
  /// answered until this completes.
  Completer<void>? holdHeard;

  /// The MusicBrainz IDs of the albums added, in order. Only "Pablo Honey"
  /// can be added.
  final imports = <String>[];

  /// Whether the server has somewhere to fetch audio from.
  bool fetchAvailable = false;

  /// The albums audio was asked for, in order.
  final fetchRequests = <String>[];

  /// The playlists audio was asked for, in order.
  final playlistFetchRequests = <String>[];

  /// By track ID, what the server reports about the tracks it has been
  /// asked to fetch audio for and has not got yet. Asking queues them; the
  /// methods below move them along as the server's worker would.
  final fetching = <String, Map<String, Object?>>{};

  /// The tracks the server has fetched audio for since the recordings in
  /// `test/fixtures` were made.
  final fetched = <String>{};

  void fetchStarts(String trackId) =>
      fetching[trackId] = {'state': 'running', 'error': null};

  /// Has [trackId]'s fetch fail with [reason], [at] when, in Unix seconds,
  /// if the server says: servers up to 0.8.1 do not.
  void fetchFails(String trackId, String reason, {int? at}) =>
      fetching[trackId] = {
        'state': 'failed',
        'error': reason,
        'finished_at': ?at,
      };

  void fetchSucceeds(String trackId) {
    fetching.remove(trackId);
    fetched.add(trackId);
  }

  /// An album as recorded, with audio added for the tracks fetched since.
  Map<String, dynamic>? _album(String id) {
    final recording = switch (id) {
      fixturesAlbumId => 'album_fixtures.json',
      okComputerAlbumId => 'album_ok_computer.json',
      pabloHoneyAlbumId when imports.isNotEmpty => 'album_imported.json',
      _ => null,
    };
    final madeUp = madeUpAlbums[id];
    if (recording == null && madeUp == null) return null;
    final album = jsonDecode(
      madeUp != null ? jsonEncode(madeUp) : fixture(recording!),
    ) as Map<String, dynamic>;
    for (final item in album['tracks'] as List<dynamic>) {
      final track = item as Map<String, dynamic>;
      (track['renditions'] as List<dynamic>).removeWhere(
        (rendition) => goneRenditions.contains((rendition as Map)['id']),
      );
      if (upgradedAudio[track['id']] case final better?) {
        (track['renditions'] as List<dynamic>).insert(0, better);
      }
      for (final rendition
          in (track['renditions'] as List<dynamic>)
              .cast<Map<String, dynamic>>()) {
        if (loudnessOf[rendition['id']] case final measured?) {
          rendition['loudness_lufs'] = measured.lufs;
          rendition['true_peak_dbtp'] = measured.peak;
        }
      }
      if (fetched.contains(track['id'])) {
        (track['renditions'] as List<dynamic>).add({
          'id': 'fetched-${track['id']}',
          'provider': 'youtube',
          'codec': 'opus',
          'lossless': false,
          'bitrate_kbps': 152,
          'sample_rate_hz': 48000,
          'bit_depth': null,
          'channels': 2,
          'duration_ms': track['duration_ms'],
          'size_bytes': 4000000,
        });
      }
    }
    return album;
  }

  /// A track from any of the albums, as the server describes it alone.
  Map<String, dynamic>? _trackById(String id) {
    for (final albumId in [fixturesAlbumId, okComputerAlbumId]) {
      final tracks = _album(albumId)?['tracks'] as List<dynamic>? ?? const [];
      for (final track in tracks.cast<Map<String, dynamic>>()) {
        if (track['id'] == id) return track;
      }
    }
    return listened.values.where((track) => track['id'] == id).firstOrNull;
  }

  /// The tracks of an album that still have no audio, in album order.
  Iterable<String> _tracksWithoutAudio(Map<String, dynamic> album) sync* {
    for (final item in album['tracks'] as List<dynamic>) {
      final track = item as Map<String, dynamic>;
      if ((track['renditions'] as List<dynamic>).isEmpty) {
        yield track['id'] as String;
      }
    }
  }

  http.Response _fetchStatus(Map<String, dynamic> album) => _json({
    'available': fetchAvailable,
    'tracks': [
      for (final trackId in _tracksWithoutAudio(album))
        if (fetching[trackId] case final status?)
          {'track_id': trackId, ...status},
    ],
  });

  /// The playlist's tracks that have no audio, each once.
  Iterable<String> _playlistTracksWithoutAudio(FakePlaylist playlist) sync* {
    final seen = <String>{};
    for (final (_, trackId) in playlist.entries) {
      final track = _listed(trackId);
      if (track != null &&
          (track['renditions'] as List<dynamic>).isEmpty &&
          seen.add(trackId)) {
        yield trackId;
      }
    }
  }

  http.Response _playlistFetchStatus(FakePlaylist playlist) => _json({
    'available': fetchAvailable,
    'tracks': [
      for (final trackId in _playlistTracksWithoutAudio(playlist))
        if (fetching[trackId] case final status?)
          {'track_id': trackId, ...status},
    ],
  });

  /// Whether the server can stream tracks it has no audio for.
  bool streamingAvailable = false;

  /// Whether the server sends the library's songs a page at a time, as
  /// servers since 0.1.13 do. Older ones send them all at once only.
  bool songPagesAvailable = true;

  /// Whether those pages can be ordered by plays, most first.
  bool topSongsAvailable = true;

  /// Whether the server keeps more of a play than that it happened, and
  /// says so in its answer. Older ones keep the play alone.
  bool playDetailsAvailable = true;

  /// The recordings asked for to listen to, in order.
  final listens = <String>[];

  /// Songs added by listening to them, by MusicBrainz recording ID.
  final listened = <String, Map<String, dynamic>>{};

  /// The recordings what comes after was asked for, in order.
  final upNextRequests = <String>[];

  /// The albums looked at without adding them, in order.
  final previews = <String>[];

  /// Pictures the server has, by what they are of: `album:<catalog ID>`,
  /// `release-group:<MBID>` or `artist:<MBID>`. Nothing else has one. With
  /// `@<size>` after it, the picture given when it is asked for that wide,
  /// where the server's copies differ.
  final pictures = <String, Uint8List>{};

  /// Whom to credit for pictures in [pictures], by the same key.
  final pictureCredits = <String, String>{};

  /// The pictures asked for, in order, as `<what>@<size>`.
  final pictureRequests = <String>[];

  /// Until it completes, a picture asked for wider than a list's cover is
  /// not answered: the app has only the small copy meanwhile, as while the
  /// full player's cover is fetched.
  Completer<void>? holdLargePictures;

  /// Until it completes, no picture is answered, nor so whom to credit for
  /// it.
  Completer<void>? holdPictures;

  Future<http.Response> _picture(String what, Uri url) async {
    pictureRequests.add('$what@${url.queryParameters['size']}');
    await holdPictures?.future;
    if ((int.tryParse(url.queryParameters['size'] ?? '') ?? 0) > 250) {
      await holdLargePictures?.future;
    }
    final bytes =
        pictures['$what@${url.queryParameters['size']}'] ?? pictures[what];
    return bytes == null
        ? _error(404, 'no_art', 'no picture of this was found')
        : http.Response.bytes(
            bytes,
            200,
            headers: {
              'content-type': 'image/png',
              if (pictureCredits[what] case final credit?)
                'x-modulo-credit': Uri.encodeComponent(credit),
            },
          );
  }

  /// The albums in each person's library, by lower-cased username, most
  /// recently added first, each with when it was added. Everyone starts
  /// with the two recorded albums, "Fixtures" the more recent.
  final librariesOf = <String, List<(String, int)>>{};

  List<(String, int)> libraryOf(String username) => librariesOf.putIfAbsent(
    username.toLowerCase(),
    () => [(fixturesAlbumId, 2000), (okComputerAlbumId, 1000)],
  );

  /// The administrator's library, by album ID, most recently added first.
  List<String> get library => [for (final (id, _) in libraryOf('admin')) id];

  /// The catalog IDs of the artists each person follows, by lower-cased
  /// username.
  final _followed = <String, Set<String>>{};

  Set<String> followingOf(String username) =>
      _followed.putIfAbsent(username.toLowerCase(), () => {});

  /// What each person has pinned to the sidebar, by lower-cased username,
  /// as the server sends it; the favorite songs until they choose.
  final _pins = <String, List<Map<String, dynamic>>>{};

  List<Map<String, dynamic>> pinsOf(String username) => _pins.putIfAbsent(
    username.toLowerCase(),
    () => [
      {'kind': 'favorites'},
    ],
  );

  /// When set, changing pins fails as the server's database would.
  bool pinsBroken = false;

  /// When set, everyone's sidebar starts with all of their library pinned:
  /// favorites, then playlists, albums newest first, and artists followed,
  /// for tests of the sidebar itself rather than of pins.
  bool pinEverything = false;

  /// Changes made to libraries, in order: `save <album>`, `remove <album>`,
  /// `follow <artist>` and `unfollow <artist>`.
  final libraryChanges = <String>[];

  int _clock = 3000;

  void _save(FakeAccount me, String albumId) {
    final library = libraryOf(me.username);
    if (library.any((saved) => saved.$1 == albumId)) return;
    library.insert(0, (albumId, ++_clock));
  }

  /// An album as the catalog lists one, without its tracks.
  Map<String, dynamic>? _albumSummary(String id) {
    final album = _album(id);
    if (album == null) return null;
    return {...album}
      ..remove('tracks')
      ..remove('musicbrainz_release_id');
  }

  /// Each person's library. Returns `null` for a request about something
  /// else.
  /// How many tracks an album has, and how many of them have audio, as the
  /// library lists it.
  Map<String, int> _audioCounts(String albumId) {
    final tracks = (_album(albumId)?['tracks'] as List<dynamic>?) ?? const [];
    return {
      'track_count': tracks.length,
      'tracks_with_audio': tracks
          .where(
            (track) =>
                ((track as Map<String, dynamic>)['renditions']
                        as List<dynamic>?)
                    ?.isNotEmpty ??
                false,
          )
          .length,
    };
  }

  /// Bringing in another service's export.
  http.Response? _imports(http.Request request, Map<String, dynamic> body) {
    FakeImport? of(String id) =>
        broughtIn.where((one) => one.id == id).firstOrNull;
    final missing = _error(404, 'not_found', 'no such import');
    http.Response? piece(FakeImport? import) {
      if (import == null) return missing;
      if (import.state != 'receiving') {
        return _error(409, 'import_finished', 'that import was finished');
      }
      import.requests++;
      if (importPiecesToFail > 0) {
        importPiecesToFail--;
        return _error(importPieceFailure, 'unavailable', 'restarting');
      }
      return null;
    }

    switch ((request.method, request.url.pathSegments)) {
      case ('POST', ['api', 'v1', 'me', 'imports']):
        final service = body['service'];
        if (!const {
          'spotify',
          'apple_music',
          'youtube_music',
        }.contains(service)) {
          return _error(400, 'bad_request', 'no such service');
        }
        final import = FakeImport('import-${++_serial}', service as String);
        broughtIn.add(import);
        return _json({'id': import.id});
      case ('POST', ['api', 'v1', 'me', 'imports', final id, 'plays']):
        final import = of(id);
        if (piece(import) case final refused?) return refused;
        final plays = (body['plays'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        if (plays.length > 1000) {
          return _error(400, 'bad_request', 'too many at once');
        }
        return _json({'taken': import!.takePlays(plays)});
      case ('POST', ['api', 'v1', 'me', 'imports', final id, 'lists']):
        final import = of(id);
        if (piece(import) case final refused?) return refused;
        var taken = 0;
        for (final list in body['lists'] as List<dynamic>) {
          taken += import!.takePiece(list as Map<String, dynamic>);
        }
        return _json({'taken': taken});
      case ('POST', ['api', 'v1', 'me', 'imports', final id, 'finish']):
        final import = of(id);
        if (import == null) return missing;
        import.state = 'matching';
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'me', 'imports']):
        return _json({
          'items': [for (final import in broughtIn.reversed) import.toJson()],
        });
      case ('GET', ['api', 'v1', 'me', 'imports', final id, 'missing']):
        final import = of(id);
        if (import == null) return missing;
        final list = request.url.queryParameters['list'];
        return _json({
          'items': [
            for (final item in import.missing)
              if (list == null || item['list'] == list)
                {
                  'title': item['title'],
                  'artist': item['artist'],
                  'album': item['album'],
                },
          ],
        });
      case ('DELETE', ['api', 'v1', 'me', 'imports', final id]):
        final import = of(id);
        if (import == null) return missing;
        broughtIn.remove(import);
        return http.Response('', 204);
    }
    return null;
  }

  http.Response? _library(
    http.Request request,
    Map<String, dynamic> body,
    FakeAccount me,
  ) {
    final library = libraryOf(me.username);
    final following = followingOf(me.username);
    switch ((request.method, request.url.pathSegments)) {
      case ('GET', ['api', 'v1', 'me', 'albums']):
        return _json({
          'items': [
            for (final (id, addedAt) in library)
              if (_albumSummary(id) case final album?)
                {...album, 'added_at': addedAt, ..._audioCounts(id)},
          ],
        });
      case ('PUT', ['api', 'v1', 'me', 'albums', final id]):
        if (collectionsBroken) return _busy;
        if (_albumSummary(id) == null) {
          return _error(404, 'not_found', 'no such album');
        }
        libraryChanges.add('save $id');
        _save(me, id);
        return http.Response('', 204);
      case ('DELETE', ['api', 'v1', 'me', 'albums', final id]):
        if (collectionsBroken) return _busy;
        libraryChanges.add('remove $id');
        library.removeWhere((saved) => saved.$1 == id);
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'me', 'songs']):
        final songs = _songs(library);
        return _json({'items': songs, 'version': _songsVersion(songs)});
      case ('GET', ['api', 'v1', 'me', 'songs', 'page'])
          when songPagesAvailable:
        final query = request.url.queryParameters;
        final all = _songs(library);
        final words = (query['q'] ?? '').toLowerCase().split(RegExp(r'\s+'))
          ..removeWhere((word) => word.isEmpty);
        String text(Map<String, dynamic> song, String part) => switch (part) {
          'title' => song['title'] as String,
          'artist' => [
            for (final credit in song['artists'] as List<dynamic>)
              '${(credit as Map)['name']}${credit['join_phrase'] ?? ''}',
          ].join(),
          _ => ((song['album'] as Map?)?['title'] as String?) ?? '',
        };
        final found = [
          for (final song in all)
            if (words.every(
              [
                text(song, 'title'),
                text(song, 'artist'),
                text(song, 'album'),
              ].join(' ').toLowerCase().contains,
            ))
              song,
        ];
        final order = query['order'] ?? 'added';
        if (order == 'plays') {
          if (!topSongsAvailable) {
            return _error(400, 'bad_request', 'no such order');
          }
          // Most played first, then the one played last; ordered alike, as
          // added, as the server does.
          final heard = <String, (int, int)>{};
          for (final play in plays) {
            final (count, last) = heard[play['track_id']] ?? (0, 0);
            heard[play['track_id'] as String] = (
              count + 1,
              math.max(last, play['played_at'] as int),
            );
          }
          (int, int) of(Map<String, dynamic> song) =>
              heard[song['id']] ?? (0, 0);
          final added = {for (final (at, song) in found.indexed) song: at};
          found.sort((a, b) {
            final (aCount, aLast) = of(a);
            final (bCount, bLast) = of(b);
            if (aCount != bCount) return bCount.compareTo(aCount);
            if (aLast != bLast) return bLast.compareTo(aLast);
            return added[a]!.compareTo(added[b]!);
          });
        } else if (order != 'added') {
          String key(Map<String, dynamic> song) {
            final lower = text(song, order).toLowerCase();
            return lower.startsWith('the ') ? lower.substring(4) : lower;
          }

          // Ordered alike, in the order they were added, as the server does.
          final added = {for (final (at, song) in found.indexed) song: at};
          found.sort(
            (a, b) => switch (key(a).compareTo(key(b))) {
              0 => added[a]!.compareTo(added[b]!),
              final order => order,
            },
          );
        }
        final offset = int.parse(query['offset'] ?? '0');
        final limit = int.parse(query['limit'] ?? '100').clamp(1, 500);
        songPagesAsked.add(request.url);
        // Ordered by plays, each says how many, where the server counts.
        final counts = order == 'plays' && listeningAvailable
            ? _playsByTrack
            : null;
        return _json({
          'items': [
            for (final song in found.skip(offset).take(limit))
              counts == null
                  ? song
                  : {...song, 'plays': counts[song['id']] ?? 0},
          ],
          'offset': offset,
          'total': found.length,
          'library_total': all.length,
          'version': _songsVersion(all),
        });
      case ('GET', ['api', 'v1', 'me', 'artists']):
        final artists = <String, Map<String, dynamic>>{};
        for (final (id, _) in library) {
          for (final credit
              in (_albumSummary(id)?['artists'] as List<dynamic>?) ??
                  const []) {
            final map = credit as Map<String, dynamic>;
            final artist = artists.putIfAbsent(
              map['artist_id'] as String,
              () => _artistSummary(map),
            );
            artist['albums'] = (artist['albums'] as int) + 1;
          }
        }
        for (final id in following) {
          artists.putIfAbsent(
            id,
            () => _artistSummary({
              'artist_id': id,
              'musicbrainz_id': id == radioheadArtistId
                  ? radioheadMusicbrainzId
                  : null,
              'name': id == radioheadArtistId ? 'Radiohead' : id,
            }),
          );
        }
        for (final artist in artists.values) {
          artist['following'] = following.contains(artist['id']);
        }
        final sorted = artists.values.toList()
          ..sort(
            (a, b) => (a['sort_name'] as String).toLowerCase().compareTo(
              (b['sort_name'] as String).toLowerCase(),
            ),
          );
        return _json({'items': sorted});
      case ('PUT', ['api', 'v1', 'me', 'artists', final id]):
        libraryChanges.add('follow $id');
        following.add(id);
        return http.Response('', 204);
      case ('POST', ['api', 'v1', 'me', 'artists']):
        final musicbrainzId = body['musicbrainz_id'] as String;
        final id = musicbrainzId == radioheadMusicbrainzId
            ? radioheadArtistId
            : 'artist-$musicbrainzId';
        libraryChanges.add('follow $id');
        following.add(id);
        return _json({'id': id});
      case ('DELETE', ['api', 'v1', 'me', 'artists', final id]):
        libraryChanges.add('unfollow $id');
        following.remove(id);
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'me', 'pins'])
          when pinEverything && !_pins.containsKey(me.username.toLowerCase()):
        return _json({
          'items': [
            {'kind': 'favorites'},
            for (final playlist in playlists)
              {'kind': 'playlist', 'id': playlist.id},
            for (final (id, _) in library)
              if (_albumSummary(id) != null) {'kind': 'album', 'id': id},
            for (final id in following) {'kind': 'artist', 'id': id},
          ],
        });
      case ('GET', ['api', 'v1', 'me', 'pins']):
        return _json({'items': pinsOf(me.username)});
      case ('PUT', ['api', 'v1', 'me', 'pins']):
        if (pinsBroken) return _error(500, 'internal', 'internal error');
        final pins = pinsOf(me.username)..clear();
        for (final item in body['items'] as List<dynamic>) {
          final pin = Map<String, dynamic>.from(item as Map);
          if (!pins.any(
            (pinned) =>
                pinned['kind'] == pin['kind'] && pinned['id'] == pin['id'],
          )) {
            pins.add(pin);
          }
        }
        return http.Response('', 204);
    }
    return null;
  }

  static Map<String, dynamic> _artistSummary(Map<String, dynamic> credit) => {
    'id': credit['artist_id'],
    'musicbrainz_id': credit['musicbrainz_id'],
    'name': credit['name'],
    'sort_name': credit['name'],
    'disambiguation': null,
    'albums': 0,
    'following': false,
  };

  /// Lyrics the server has, by track ID, as it sends them. Other tracks
  /// have none.
  final lyricsOf = <String, Map<String, dynamic>>{};

  /// When set, lyrics cannot be looked up, as when the service the server
  /// asks is down.
  bool lyricsUnavailable = false;

  /// The tracks whose lyrics were asked for, in order.
  final lyricsRequests = <String>[];

  /// The levels the server has worked out, by track ID, as it sends them
  /// (see [levelsBytes]), whichever rendition is asked for. Other tracks
  /// have none.
  final levelsOf = <String, Uint8List>{};

  /// Tracks whose levels the server is still working out.
  final levelsPending = <String>{};

  /// Meanwhile, the levels of what has arrived of a track still
  /// downloading, by track ID, sent to a player that asks for them.
  final levelsSoFar = <String, Uint8List>{};

  /// Whether each levels request asked for those of what has arrived.
  final levelsAskedSoFar = <bool>[];

  /// The levels asked for, in order: which track's, and which rendition's
  /// if one was named.
  final levelsRequests = <({String track, String? rendition})>[];

  /// The format each of those was asked for in, if any was said.
  final levelsFormats = <String?>[];

  /// The artists' pages asked for, in order, by MusicBrainz ID.
  final artistPages = <String>[];

  /// By catalog artist, their page on YouTube Music: `page`, `picture`
  /// and `releases`; none for any other.
  final onYoutubeMusic = <String, Map<String, dynamic>>{};

  /// The catalog artists whose releases on YouTube Music were asked for,
  /// in order.
  final youtubeMusicArtists = <String>[];

  /// When set, MusicBrainz lists nothing of Radiohead's, as it lists
  /// nothing of some artists'.
  bool musicBrainzListsNothing = false;

  /// By catalog track ID, how often each has been played here, for the
  /// "Popular here" of its artists' pages.
  final playCounts = <String, int>{};

  /// Radiohead's page, as the server builds it: only Radiohead's is known.
  Map<String, dynamic>? _artistPage(String musicbrainzId, FakeAccount me) {
    if (musicbrainzId != radioheadMusicbrainzId) return null;
    final page =
        jsonDecode(fixture('artist_radiohead.json')) as Map<String, dynamic>;
    page['following'] = followingOf(me.username).contains(radioheadArtistId);
    if (musicBrainzListsNothing) page['releases'] = <dynamic>[];
    for (final item in page['releases'] as List<dynamic>) {
      final release = item as Map<String, dynamic>;
      if (imports.contains(release['musicbrainz_id'])) {
        release['catalog_id'] = pabloHoneyAlbumId;
      }
    }
    final played = playCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    page['popular'] = [for (final MapEntry(:key) in played) ?_listed(key)];
    return page;
  }

  /// The songs credited to the catalog artist [artistId], played most
  /// first, as the "Popular here" of their page from YouTube Music.
  List<Map<String, dynamic>> _popularOf(String artistId) {
    final played = playCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [
      for (final MapEntry(:key) in played)
        if (_listed(key) case final listed?)
          if ((listed['artists'] as List<dynamic>).any(
            (credit) =>
                (credit as Map<String, dynamic>)['artist_id'] == artistId,
          ))
            listed,
    ];
  }

  /// The recordings the server was asked to make sure can play, in order.
  final readyChecks = <String>[];

  /// By recording or track ID, why the server cannot stream it: as when
  /// nothing on YouTube Music matches it.
  final unstreamable = <String, String>{};

  /// An album as adding it would bring it in: only "Pablo Honey" and "OK
  /// Computer" are known, from their recordings.
  Map<String, dynamic>? _preview(String musicbrainzId) {
    final (recording, catalogId) = switch (musicbrainzId) {
      pabloHoneyMusicbrainzId => (
        'album_imported.json',
        imports.isEmpty ? null : pabloHoneyAlbumId,
      ),
      _okComputerMusicbrainzId => ('album_ok_computer.json', okComputerAlbumId),
      _ => (null, null),
    };
    if (recording == null) return null;
    final album = jsonDecode(fixture(recording)) as Map<String, dynamic>;
    String credit(Map<String, dynamic> item) => [
      for (final credit in item['artists'] as List<dynamic>)
        '${(credit as Map<String, dynamic>)['name']}${credit['join_phrase']}',
    ].join();
    List<Map<String, dynamic>> credits(Map<String, dynamic> item) => [
      for (final credit in item['artists'] as List<dynamic>)
        {
          'musicbrainz_id': (credit as Map<String, dynamic>)['musicbrainz_id'],
          'name': credit['name'],
          'join_phrase': credit['join_phrase'],
        },
    ];
    return {
      'musicbrainz_id': album['musicbrainz_id'],
      'title': album['title'],
      'artist': credit(album),
      'artists': credits(album),
      'kind': album['kind'],
      'first_release_date': album['first_release_date'],
      'catalog_id': catalogId,
      'tracks': [
        for (final item in album['tracks'] as List<dynamic>)
          {
            'musicbrainz_id': (item as Map<String, dynamic>)['musicbrainz_id'],
            'title': item['title'],
            'artist': credit(item),
            'artists': credits(item),
            'duration_ms': item['duration_ms'],
            'disc': item['disc'],
            'position': item['position'],
          },
      ],
    };
  }

  /// When set, asking what comes after a song fails.
  bool upNextBroken = false;

  /// What each request for radio asked: its seed, what to leave out, and
  /// how many songs.
  final radioRequests = <Map<String, dynamic>>[];

  /// Songs YouTube Music offers with every song search.
  List<Map<String, dynamic>> youtubeMusic = [];

  /// Albums YouTube Music offers with every album search.
  List<Map<String, dynamic>> youtubeMusicAlbums = [];

  /// Playlists YouTube Music offers for every search of them.
  List<Map<String, dynamic>> youtubeMusicPlaylists = [];

  /// When set, playlists are not searched, as on a server without yt-dlp.
  bool youtubeMusicOff = false;

  /// What each `POST /links/playlist` asked: the link, and whether to save.
  final playlistLinks = <Map<String, dynamic>>[];

  /// What each `POST /links` asked: the link, and whether for the library.
  final linksAdded = <Map<String, dynamic>>[];

  /// What each `POST /listen/link` asked: the page and the song's source.
  final linksListened = <Map<String, dynamic>>[];

  /// The albums refreshed, in turn.
  final refreshes = <String>[];

  /// What a refresh says it added, and what it could not read.
  int refreshAdded = 0;
  List<Map<String, dynamic>> refreshProblems = [];

  /// The songs `POST /links` brings in for a song's link, each with the
  /// page it came from: here, ones the catalog has, with audio, so they
  /// play.
  List<(String, String)> linkSongs = [(paranoidAndroidTrackId, 'qj9kRCH6VY0')];

  /// The same for a YouTube Music album's link: the song a search found
  /// second.
  List<(String, String)> linkAlbumSongs = [
    (airbagTrackId, 'RaZnFWM-C60'),
    (paranoidAndroidTrackId, 'qj9kRCH6VY0'),
  ];

  /// When set, `POST /links/preview` answers with this error: status,
  /// code and message.
  (int, String, String)? linkRefusal;

  /// What a link's page has on it, as `POST /links/preview` says.
  Map<String, dynamic> linkPreview = {
    'url': 'https://www.youtube.com/watch?v=qj9kRCH6VY0',
    'title': 'A New Beginning',
    'artist': 'bookworm',
    'kind': 'Album',
    'year': '2026',
    'picture': null,
    'tracks': [
      {
        'position': 1,
        'title': 'DEMISE',
        'artist': 'bookworm',
        'duration_ms': 124000,
        'source': 'qj9kRCH6VY0',
      },
    ],
  };

  /// When set, radio fails as it would with ListenBrainz unreachable and
  /// nothing in the library like the seed.
  bool radioBroken = false;

  /// When set, radio does not answer until this completes.
  Completer<void>? holdRadio;

  /// What radio answers with, unless set: the songs of Fixtures, then two
  /// songs from the recorded search, not yet added.
  List<Map<String, dynamic>>? radioItems;

  List<Map<String, dynamic>> get _defaultRadio {
    final search =
        jsonDecode(fixture('search_tracks.json')) as Map<String, dynamic>;
    final songs = (search['items'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .where((song) => song['artist'] != 'Radiohead')
        .take(2);
    final fixtures = _album(fixturesAlbumId)!;
    return [
      for (final item in fixtures['tracks'] as List<dynamic>)
        {'kind': 'track', 'track': _listed((item as Map)['id'] as String)},
      for (final song in songs)
        {
          'kind': 'upcoming',
          'musicbrainz_id': song['musicbrainz_id'],
          'title': song['title'],
          'artist': song['artist'],
          'artists': song['artists'],
          'duration_ms': song['duration_ms'],
          'album': song['album'],
        },
    ];
  }

  /// What a radio item is known by: its track, its recording.
  static Set<String?> _idsOfRadioItem(Map<String, dynamic> item) =>
      item['kind'] == 'track'
      ? {
          (item['track'] as Map)['id'] as String?,
          (item['track'] as Map)['musicbrainz_id'] as String?,
        }
      : {item['musicbrainz_id'] as String?};

  /// The track for a MusicBrainz recording, from an album or listened to.
  Map<String, dynamic>? _trackByRecording(String musicbrainzId) {
    for (final albumId in [fixturesAlbumId, okComputerAlbumId]) {
      final tracks = _album(albumId)?['tracks'] as List<dynamic>? ?? const [];
      for (final track in tracks.cast<Map<String, dynamic>>()) {
        if (track['musicbrainz_id'] == musicbrainzId) return track;
      }
    }
    return listened[musicbrainzId];
  }

  /// The track for a recording, adding it as a song on its own if it is
  /// not in the catalog: only the songs of the recorded search can be.
  Map<String, dynamic>? _listen(String musicbrainzId) {
    if (_trackByRecording(musicbrainzId) case final track?) return track;
    final search =
        jsonDecode(fixture('search_tracks.json')) as Map<String, dynamic>;
    // A song found, or a track of an album looked at without adding it.
    final known = [
      ...(search['items'] as List<dynamic>).cast<Map<String, dynamic>>(),
      ...(_preview(pabloHoneyMusicbrainzId)!['tracks'] as List<dynamic>)
          .cast<Map<String, dynamic>>(),
    ];
    final found = known
        .where((item) => item['musicbrainz_id'] == musicbrainzId)
        .firstOrNull;
    if (found == null) return null;
    return listened[musicbrainzId] = {
      'id': 'listened-$musicbrainzId',
      'musicbrainz_id': musicbrainzId,
      'title': found['title'],
      'duration_ms': found['duration_ms'],
      'artists': [
        for (final credit in found['artists'] as List<dynamic>)
          {'artist_id': 'artist-${(credit as Map)['name']}', ...credit},
      ],
      'renditions': <Object>[],
    };
  }

  /// The songs after a recording on an album: only OK Computer's are known.
  List<Map<String, dynamic>> _upNext(String musicbrainzId, String? album) {
    if (album != _okComputerMusicbrainzId) return const [];
    final tracks = (_album(okComputerAlbumId)!['tracks'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final at = tracks.indexWhere(
      (track) => track['musicbrainz_id'] == musicbrainzId,
    );
    return [
      for (final track in tracks.skip(at + 1))
        {
          'musicbrainz_id': track['musicbrainz_id'],
          'title': track['title'],
          'artist': 'Radiohead',
          'artists': [
            {
              'musicbrainz_id': radioheadMusicbrainzId,
              'name': 'Radiohead',
              'join_phrase': '',
            },
          ],
          'duration_ms': track['duration_ms'],
        },
    ];
  }

  static const _okComputerMusicbrainzId =
      'b1392450-e666-3926-a536-22c65f834433';

  /// When set, changes to favorites and playlists fail as they would if
  /// the server's database were in trouble.
  bool collectionsBroken = false;

  /// Favorite tracks by lower-cased username, newest first.
  final favoritesOf = <String, List<String>>{};

  /// Playlists by lower-cased username.
  final playlistsOf = <String, List<FakePlaylist>>{};

  /// The administrator's favorite tracks, newest first.
  List<String> get favorites => favoritesOf.putIfAbsent('admin', () => []);

  /// The administrator's playlists.
  List<FakePlaylist> get playlists =>
      playlistsOf.putIfAbsent('admin', () => []);

  /// Makes a playlist for the administrator holding [trackIds] in order.
  /// Who each playlist is shared with, by lower-cased username, and
  /// whether they can change it.
  final shares = <String, Map<String, bool>>{};

  /// Has [owner] make a playlist and share it with the administrator.
  FakePlaylist sharedWithAdmin(
    String owner,
    String name, {
    List<String> trackIds = const [],
    bool canEdit = false,
  }) {
    if (!accounts.containsKey(owner)) addAccount(owner, '$owner-password');
    final playlist = FakePlaylist('playlist-${++_serial}', name);
    for (final trackId in trackIds) {
      playlist.entries.add(('entry-${++_serial}', trackId));
    }
    playlistsOf.putIfAbsent(owner, () => []).add(playlist);
    shares[playlist.id] = {'admin': canEdit};
    return playlist;
  }

  FakePlaylist addPlaylist(String name, [List<String> trackIds = const []]) {
    final playlist = FakePlaylist('playlist-${++_serial}', name);
    for (final trackId in trackIds) {
      playlist.entries.add(('entry-${++_serial}', trackId));
    }
    playlists.add(playlist);
    return playlist;
  }

  /// Albums made up by a test, by ID, as the catalog has them.
  final madeUpAlbums = <String, Map<String, dynamic>>{};

  /// Makes up an album of [count] songs by The Long Band, titled "Song 001"
  /// on, and puts it in [username]'s library, added last. Returns its ID.
  String addLongAlbum({
    String title = 'Long Player',
    int count = 250,
    String username = 'admin',
  }) {
    final id = 'long-album-${madeUpAlbums.length + 1}';
    const credit = {
      'artist_id': 'long-band',
      'musicbrainz_id': null,
      'name': 'The Long Band',
      'join_phrase': '',
    };
    madeUpAlbums[id] = {
      'id': id,
      'musicbrainz_id': null,
      'title': title,
      'kind': 'Album',
      'first_release_date': '2020',
      'artists': [credit],
      'musicbrainz_release_id': null,
      'tracks': [
        for (var n = 1; n <= count; n++)
          {
            'disc': 1,
            'position': n,
            'id': '$id-song-$n',
            'musicbrainz_id': null,
            'title': 'Song ${'$n'.padLeft(3, '0')}',
            'duration_ms': 180000,
            'artists': [credit],
            'renditions': [
              {
                'id': '$id-audio-$n',
                'provider': 'local',
                'codec': 'flac',
                'lossless': true,
                'bitrate_kbps': 900,
                'sample_rate_hz': 44100,
                'bit_depth': 16,
                'channels': 2,
                'duration_ms': 180000,
                'size_bytes': 20000000,
              },
            ],
          },
      ],
    };
    libraryOf(username).insert(0, (id, ++_clock));
    return id;
  }

  /// The songs of the albums in a library, as `GET /me/songs` lists them.
  List<Map<String, dynamic>> _songs(List<(String, int)> library) {
    final seen = <String>{};
    return [
      for (final (id, addedAt) in library)
        for (final track
            in (_album(id)?['tracks'] as List<dynamic>?) ?? const [])
          if (seen.add((track as Map<String, dynamic>)['id'] as String))
            if (_listed(track['id'] as String) case final listed?)
              {...listed, 'added_at': addedAt},
    ];
  }

  /// Which songs a library has, in its order, as a version.
  static String _songsVersion(List<Map<String, dynamic>> songs) =>
      Object.hashAll([
        for (final song in songs) ...[song['id'], song['added_at']],
      ]).toUnsigned(64).toRadixString(16);

  /// The pages of songs asked for, in order.
  final songPagesAsked = <Uri>[];

  /// The catalog track a song of a page comes in as, by where it streams
  /// from: as `POST /links` would bring it.
  Map<String, dynamic>? _listedFromLink(String source) {
    for (final (id, from) in [...linkSongs, ...linkAlbumSongs]) {
      if (from == source) return _listed(id);
    }
    return null;
  }

  /// A track as favorites and playlists list one: as on its album, with
  /// audio added if it was fetched since, and with the album it is from.
  /// The playlist [linkPreview] is to, where it is one shared from this
  /// server.
  String? get _sharedPlaylistId => switch (linkPreview['shared']) {
    {'kind': 'playlist', 'id': final String id} => id,
    _ => null,
  };

  /// A catalog track as lists show it, as the server would say it.
  Map<String, dynamic>? listedJson(String trackId) => _listed(trackId);

  Map<String, dynamic>? _listed(String trackId) {
    for (final albumId in [
      fixturesAlbumId,
      okComputerAlbumId,
      pabloHoneyAlbumId,
      ...madeUpAlbums.keys,
    ]) {
      final album = _album(albumId);
      if (album == null) continue;
      for (final item in album['tracks'] as List<dynamic>) {
        final track = item as Map<String, dynamic>;
        if (track['id'] != trackId) continue;
        return {
            ...track,
            'album': {'id': album['id'], 'title': album['title']},
          }
          ..remove('disc')
          ..remove('position');
      }
    }
    for (final track in listened.values) {
      if (track['id'] == trackId) return {...track, 'album': null};
    }
    return null;
  }

  /// A playlist as the server lists one: with the covers of its first four
  /// albums, each once.
  Map<String, Object?> playlistJson(
    FakePlaylist playlist, {
    String owner = 'admin',
    bool isOwner = true,
    bool canEdit = true,
  }) {
    final covers = <Map<String, String>>[];
    for (final trackId in playlist.trackIds) {
      final listed = _listed(trackId);
      final cover = switch (listed) {
        {'album': {'id': final String id}} => {'album': id},
        {'release_group': {'musicbrainz_id': final String id}} => {
          'release_group': id,
        },
        _ => null,
      };
      if (cover == null ||
          covers.any((known) => known.values.first == cover.values.first)) {
        continue;
      }
      covers.add(cover);
      if (covers.length == 4) break;
    }
    return {
      ...playlist.toJson(owner: owner, isOwner: isOwner, canEdit: canEdit),
      'covers': covers,
    };
  }

  /// Collections of albums and playlists, by when they were made.
  final collections = <FakeCollection>[];

  /// Makes a collection for [owner] holding [albums], then [playlists],
  /// put in by their owners.
  FakeCollection addCollection(
    String name, {
    String owner = 'admin',
    List<String> albums = const [],
    List<String> playlists = const [],
    String everyone = 'none',
  }) {
    if (!accounts.containsKey(owner)) addAccount(owner, '$owner-password');
    final collection = FakeCollection('collection-${++_serial}', owner, name)
      ..everyone = everyone;
    for (final album in albums) {
      collection.items.add((
        id: 'item-${++_serial}',
        album: album,
        playlist: null,
        by: owner,
      ));
    }
    for (final playlist in playlists) {
      collection.items.add((
        id: 'item-${++_serial}',
        album: null,
        playlist: playlist,
        by: _playlistOwner(playlist) ?? owner,
      ));
    }
    collections.add(collection);
    return collection;
  }

  /// Whose the playlist is, by lower-cased username.
  String? _playlistOwner(String id) {
    for (final MapEntry(key: owner, value: lists) in playlistsOf.entries) {
      if (lists.any((playlist) => playlist.id == id)) return owner;
    }
    return null;
  }

  FakePlaylist? _playlistAnywhere(String id) {
    for (final lists in playlistsOf.values) {
      final found = lists.where((playlist) => playlist.id == id).firstOrNull;
      if (found != null) return found;
    }
    return null;
  }

  /// What [who] may do with [collection].
  String _levelOf(FakeCollection collection, String who) =>
      collection.owner == who
      ? 'change'
      : collection.people[who] ?? collection.everyone;

  /// Whether [who] may hear the playlist through a collection: one its
  /// owner put in, that both of them can see.
  bool _reached(String who, String playlistId) {
    final owner = _playlistOwner(playlistId);
    return collections.any(
      (collection) =>
          _levelOf(collection, who) != 'none' &&
          _levelOf(collection, owner ?? '') != 'none' &&
          collection.items.any(
            (item) => item.playlist == playlistId && item.by == owner,
          ),
    );
  }

  /// Whether [who] may hear the playlist at all.
  bool _hears(String who, String playlistId) =>
      _playlistOwner(playlistId) == who ||
      shares[playlistId]?[who] != null ||
      _reached(who, playlistId);

  /// What of [collection] [who] may see, in its order.
  List<({String id, String? album, String? playlist, String by})> _seenOf(
    FakeCollection collection,
    String who,
  ) => [
    for (final item in collection.items)
      if (item.album != null || _hears(who, item.playlist!)) item,
  ];

  /// A playlist as [who] sees it in a collection.
  Map<String, Object?> _playlistAs(String who, String id) {
    final playlist = _playlistAnywhere(id)!;
    final owner = _playlistOwner(id)!;
    final canEdit = shares[id]?[who];
    return {
      ...playlistJson(
        playlist,
        owner: accounts[owner]?.username ?? owner,
        isOwner: owner == who,
        canEdit: owner == who || (canEdit ?? false),
      ),
      if (owner != who && canEdit == null) 'through_collection': true,
    };
  }

  Map<String, Object?> collectionJson(FakeCollection collection, String who) {
    final seen = _seenOf(collection, who);
    final covers = <Map<String, String>>[];
    for (final item in seen) {
      final cover = switch (item) {
        (album: final String album, playlist: _, id: _, by: _) => {
          'album': album,
        },
        (album: null, playlist: final String playlist, id: _, by: _) =>
          switch ((_playlistAs(who, playlist)['covers'] as List).firstOrNull) {
            final Map<String, String> cover => cover,
            _ => null,
          },
        _ => null,
      };
      if (cover == null ||
          covers.any((known) => known.values.first == cover.values.first)) {
        continue;
      }
      covers.add(cover);
      if (covers.length == 4) break;
    }
    final level = _levelOf(collection, who);
    return {
      'id': collection.id,
      'name': collection.name,
      'owner': accounts[collection.owner]?.username ?? collection.owner,
      'is_owner': collection.owner == who,
      'can_edit': level == 'change',
      'everyone': collection.everyone,
      'people': collection.people.values.where((l) => l != 'none').length,
      'album_count': seen.where((item) => item.album != null).length,
      'playlist_count': seen.where((item) => item.playlist != null).length,
      'album_ids': [for (final item in seen) ?item.album],
      'playlist_ids': [for (final item in seen) ?item.playlist],
      'covers': covers,
    };
  }

  /// Collections, for the account that is asking. Returns `null` for a
  /// request about anything else.
  http.Response? _groups(
    http.Request request,
    Map<String, dynamic> body,
    FakeAccount me,
  ) {
    final path = request.url.pathSegments;
    if (path.length < 3 ||
        path[0] != 'api' ||
        path[1] != 'v1' ||
        path[2] != 'collections') {
      return null;
    }
    if (request.method != 'GET' && collectionsBroken) {
      return _error(500, 'internal', 'internal error');
    }
    final who = me.username.toLowerCase();
    final noContent = http.Response('', 204);
    final noCollection = _error(404, 'not_found', 'no such collection');
    final ownerOnly = _error(
      403,
      'not_allowed',
      "only the collection's owner can do that",
    );
    final listenOnly = _error(
      403,
      'not_allowed',
      'this collection is shared with you to listen to, not to change',
    );
    FakeCollection? seen(String id) => collections
        .where((c) => c.id == id && _levelOf(c, who) != 'none')
        .firstOrNull;
    Object named(Object? given, {FakeCollection? renaming}) {
      final name = (given as String).trim();
      if (name.isEmpty) {
        return _error(400, 'bad_request', 'a collection needs a name');
      }
      final taken = collections.any(
        (other) =>
            other.owner == who &&
            other != renaming &&
            other.name.toLowerCase() == name.toLowerCase(),
      );
      return taken
          ? _error(
              409,
              'collection_exists',
              'you already have a collection with that name',
            )
          : name;
    }

    switch ((request.method, path.sublist(3))) {
      case ('GET', []):
        final mine = [
          for (final c in collections)
            if (c.owner == who) c,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        final others = [
          for (final c in collections)
            if (c.owner != who && _levelOf(c, who) != 'none') c,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return _json({
          'items': [
            for (final c in [...mine, ...others]) collectionJson(c, who),
          ],
        });
      case ('POST', []):
        final name = named(body['name']);
        if (name is! String) return name as http.Response;
        final made = FakeCollection('collection-${++_serial}', who, name);
        collections.add(made);
        return _json(collectionJson(made, who));
      case ('GET', [final id]):
        final found = seen(id);
        if (found == null) return noCollection;
        return _json({
          ...collectionJson(found, who),
          'items': [
            for (final item in _seenOf(found, who))
              {
                'id': item.id,
                'added_at': 1,
                if (item.album case final album?)
                  'album': {...?_albumSummary(album), ..._audioCounts(album)},
                if (item.playlist case final playlist?)
                  'playlist': _playlistAs(who, playlist),
              },
          ],
        });
      case ('PATCH', [final id]):
        final found = seen(id);
        if (found == null) return noCollection;
        if (found.owner != who) return ownerOnly;
        if (body['name'] != null) {
          final name = named(body['name'], renaming: found);
          if (name is! String) return name as http.Response;
          found.name = name;
        }
        if (body['everyone'] case final String level) found.everyone = level;
        return _json(collectionJson(found, who));
      case ('DELETE', [final id]):
        final found = seen(id);
        if (found == null) return noCollection;
        if (found.owner != who) return ownerOnly;
        collections.remove(found);
        return noContent;
      case ('POST', [final id, 'items']):
        final found = seen(id);
        if (found == null) return noCollection;
        if (_levelOf(found, who) != 'change') return listenOnly;
        final album = body['album_id'] as String?;
        final playlist = body['playlist_id'] as String?;
        if (album != null && _albumSummary(album) == null) {
          return _error(404, 'not_found', 'no such album');
        }
        if (playlist != null && !_hears(who, playlist)) {
          return _error(404, 'not_found', 'no such playlist');
        }
        final already = found.items.indexWhere(
          (item) =>
              (album != null && item.album == album) ||
              (playlist != null && item.playlist == playlist),
        );
        if (already >= 0) return _json({'id': found.items[already].id});
        final item = (
          id: 'item-${++_serial}',
          album: album,
          playlist: playlist,
          by: who,
        );
        found.items.add(item);
        return _json({'id': item.id});
      case ('DELETE', [final id, 'items', final itemId]):
        final found = seen(id);
        if (found == null) return noCollection;
        if (_levelOf(found, who) != 'change') return listenOnly;
        final before = found.items.length;
        found.items.removeWhere((item) => item.id == itemId);
        return found.items.length < before
            ? noContent
            : _error(404, 'not_found', 'no such item');
      case ('POST', [final id, 'items', final itemId, 'move']):
        final found = seen(id);
        if (found == null) return noCollection;
        if (_levelOf(found, who) != 'change') return listenOnly;
        final from = found.items.indexWhere((item) => item.id == itemId);
        if (from < 0) return _error(404, 'not_found', 'no such item');
        final item = found.items.removeAt(from);
        found.items.insert(
          (body['index'] as int).clamp(0, found.items.length),
          item,
        );
        return noContent;
      case ('GET', [final id, 'shares']):
        final found = seen(id);
        if (found == null) return noCollection;
        if (found.owner != who) return ownerOnly;
        return _json({
          'everyone': found.everyone,
          'people': [
            for (final MapEntry(key: name, value: level)
                in found.people.entries)
              {
                'account_id': accounts[name]!.id,
                'username': accounts[name]!.username,
                'level': level,
              },
          ],
        });
      case ('PUT', [final id, 'shares', final accountId]):
        final found = seen(id);
        if (found == null) return noCollection;
        final name = accounts.keys
            .where((name) => accounts[name]!.id == accountId)
            .firstOrNull;
        if (name == null) return _error(404, 'not_found', 'no such account');
        final level = body['level'] as String;
        if (found.owner != who && !(name == who && level == 'none')) {
          return ownerOnly;
        }
        found.people[name] = level;
        return noContent;
      case ('DELETE', [final id, 'shares', final accountId]):
        final found = seen(id);
        if (found == null) return noCollection;
        if (found.owner != who) return ownerOnly;
        found.people.removeWhere((name, _) => accounts[name]?.id == accountId);
        return noContent;
      default:
        return _error(404, 'not_found', 'no such thing');
    }
  }

  /// Favorites and playlists, for the account that is asking. Returns
  /// `null` for a request that is about neither.
  http.Response? _collections(
    http.Request request,
    Map<String, dynamic> body,
    FakeAccount me,
  ) {
    final path = request.url.pathSegments;
    if (path case ['api', 'v1', 'accounts'] when request.method == 'GET') {
      return _json({
        'items': [
          for (final account in accounts.values)
            if (account.id != me.id)
              {'id': account.id, 'username': account.username},
        ],
      });
    }
    if (path.length < 3 ||
        path[0] != 'api' ||
        path[1] != 'v1' ||
        (path[2] != 'favorites' && path[2] != 'playlists')) {
      return null;
    }
    final owner = me.username.toLowerCase();
    final favorites = favoritesOf.putIfAbsent(owner, () => []);
    final playlists = playlistsOf.putIfAbsent(owner, () => []);
    if (request.method != 'GET' && collectionsBroken) {
      return _error(500, 'internal', 'internal error');
    }
    final noContent = http.Response('', 204);
    final noPlaylist = _error(404, 'not_found', 'no such playlist');
    final noTrack = _error(404, 'not_found', 'no such track');
    final noEntry = _error(404, 'not_found', 'no such playlist entry');
    FakePlaylist? playlist(String id) =>
        playlists.where((playlist) => playlist.id == id).firstOrNull;
    // Shared with me: its owner, and whether I can change it.
    (FakePlaylist, String, bool)? shared(String id) {
      final canEdit = shares[id]?[owner];
      if (canEdit == null) return null;
      for (final MapEntry(key: theirs, value: lists) in playlistsOf.entries) {
        final found = lists.where((playlist) => playlist.id == id).firstOrNull;
        if (found != null) return (found, theirs, canEdit);
      }
      return null;
    }

    final ownerOnly = _error(
      403,
      'not_allowed',
      "only the playlist's owner can do that",
    );
    final listenOnly = _error(
      403,
      'not_allowed',
      'this playlist is shared with you to listen to, not to change',
    );
    // Changes to its tracks: allowed on my own, and on those shared with
    // me to change.
    FakePlaylist? changeable(String id) =>
        playlist(id) ?? ((shared(id)?.$3 ?? false) ? shared(id)!.$1 : null);

    /// A name as it would be stored, or the refusal to store it.
    Object named(Object? given, {FakePlaylist? renaming}) {
      final name = (given as String).trim();
      if (name.isEmpty) {
        return _error(400, 'bad_request', 'a playlist needs a name');
      }
      final taken = playlists.any(
        (other) =>
            other != renaming && other.name.toLowerCase() == name.toLowerCase(),
      );
      return taken
          ? _error(
              409,
              'playlist_exists',
              'you already have a playlist with that name',
            )
          : name;
    }

    switch ((request.method, path.sublist(2))) {
      case ('GET', ['favorites']):
        return _json({
          'items': [for (final id in favorites) ?_listed(id)],
        });
      case ('PUT', ['favorites', final trackId]):
        if (_listed(trackId) == null) return noTrack;
        if (!favorites.contains(trackId)) favorites.insert(0, trackId);
        return noContent;
      case ('DELETE', ['favorites', final trackId]):
        favorites.remove(trackId);
        return noContent;
      case ('GET', ['playlists']):
        final sorted = [
          ...playlists,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return _json({
          'items': [
            for (final playlist in sorted)
              playlistJson(playlist, owner: me.username),
            for (final id in shares.keys)
              if (shared(id) case (final theirs, final from, final canEdit))
                playlistJson(
                  theirs,
                  owner: from,
                  isOwner: false,
                  canEdit: canEdit,
                ),
          ],
        });
      case ('POST', ['playlists']):
        final name = named(body['name']);
        if (name is! String) return name as http.Response;
        final made = FakePlaylist('playlist-${++_serial}', name);
        playlists.add(made);
        return _json(playlistJson(made));
      case ('GET', ['playlists', final id, 'shares']):
        if (playlist(id) == null) {
          return shared(id) == null ? noPlaylist : ownerOnly;
        }
        return _json({
          'items': [
            for (final MapEntry(key: name, value: canEdit)
                in (shares[id] ?? const <String, bool>{}).entries)
              {
                'account_id': accounts[name]!.id,
                'username': accounts[name]!.username,
                'can_edit': canEdit,
              },
          ],
        });
      case ('PUT', ['playlists', final id, 'shares', final accountId]):
        if (playlist(id) == null) {
          return shared(id) == null ? noPlaylist : ownerOnly;
        }
        final name = accounts.keys
            .where((name) => accounts[name]!.id == accountId)
            .firstOrNull;
        if (name == null) return _error(404, 'not_found', 'no such account');
        shares.putIfAbsent(id, () => {})[name] = body['can_edit'] as bool;
        return noContent;
      case ('DELETE', ['playlists', final id, 'shares', final accountId]):
        final leaving = accountId == me.id && shared(id) != null;
        if (playlist(id) == null && !leaving) {
          return shared(id) == null ? noPlaylist : ownerOnly;
        }
        shares[id]?.removeWhere((name, _) => accounts[name]?.id == accountId);
        return noContent;
      case ('POST', ['playlists', final id, 'copy']):
        final original = playlist(id) ?? shared(id)?.$1;
        if (original == null) return noPlaylist;
        final name = named(body['name'] ?? original.name);
        if (name is! String) return name as http.Response;
        final copy = FakePlaylist('playlist-${++_serial}', name)
          ..entries.addAll(original.entries);
        playlists.add(copy);
        return _json(playlistJson(copy, owner: me.username));
      case ('GET', ['playlists', final id, 'fetch']):
        final found = playlist(id) ?? shared(id)?.$1;
        if (found == null) return noPlaylist;
        return _playlistFetchStatus(found);
      case ('POST', ['playlists', final id, 'fetch']):
        final found = playlist(id) ?? shared(id)?.$1;
        if (found == null) return noPlaylist;
        playlistFetchRequests.add(id);
        if (!fetchAvailable) {
          return _error(
            409,
            'fetch_disabled',
            'no source of audio is set up on the server; an administrator can turn one on in Administration',
          );
        }
        for (final trackId in _playlistTracksWithoutAudio(found)) {
          if (fetching[trackId]?['state'] case 'queued' || 'running') continue;
          fetching[trackId] = {'state': 'queued', 'error': null};
        }
        return _playlistFetchStatus(found);
      case ('GET', ['playlists', final id])
          when playlist(id) == null &&
              shared(id) == null &&
              _reached(owner, id):
        return _json({
          ..._playlistAs(owner, id),
          'tracks': [
            for (final (entryId, trackId) in _playlistAnywhere(id)!.entries)
              if (_listed(trackId) case final track?)
                {'entry_id': entryId, ...track},
          ],
        });
      case ('GET', ['playlists', final id]):
        final mine = playlist(id);
        final theirs = shared(id);
        final found = mine ?? theirs?.$1;
        if (found == null) return noPlaylist;
        return _json({
          ...(mine != null
              ? playlistJson(found, owner: me.username)
              : playlistJson(
                  found,
                  owner: theirs!.$2,
                  isOwner: false,
                  canEdit: theirs.$3,
                )),
          'tracks': [
            for (final (entryId, trackId) in found.entries)
              if (_listed(trackId) case final track?)
                {'entry_id': entryId, ...track},
          ],
        });
      case ('PATCH', ['playlists', final id]):
        final found = playlist(id);
        if (found == null) return shared(id) == null ? noPlaylist : ownerOnly;
        final name = named(body['name'], renaming: found);
        if (name is! String) return name as http.Response;
        found.name = name;
        return _json(playlistJson(found));
      case ('DELETE', ['playlists', final id]):
        final found = playlist(id);
        if (found == null) return shared(id) == null ? noPlaylist : ownerOnly;
        playlists.remove(found);
        return noContent;
      case ('POST', ['playlists', final id, 'tracks']):
        final found = changeable(id);
        if (found == null) return shared(id) == null ? noPlaylist : listenOnly;
        final trackId = body['track_id'] as String;
        if (_listed(trackId) == null) return noTrack;
        found.entries.add(('entry-${++_serial}', trackId));
        return _json(playlistJson(found));
      case ('DELETE', ['playlists', final id, 'tracks', final entryId]):
        final found = changeable(id);
        if (found == null) return shared(id) == null ? noEntry : listenOnly;
        final before = found.entries.length;
        found.entries.removeWhere((entry) => entry.$1 == entryId);
        return found.entries.length < before ? noContent : noEntry;
      case ('POST', ['playlists', final id, 'tracks', final entryId, 'move']):
        final found = changeable(id);
        final from = found?.entries.indexWhere((entry) => entry.$1 == entryId);
        if (found == null || from == null || from < 0) return noEntry;
        final entry = found.entries.removeAt(from);
        final to = (body['position'] as int).clamp(0, found.entries.length);
        found.entries.insert(to, entry);
        return noContent;
      default:
        return _error(404, 'not_found', 'no such thing');
    }
  }

  http.Response get _busy => _error(
    503,
    'musicbrainz_busy',
    'MusicBrainz is busy or rate-limiting requests',
  );

  http.Response _search(String kind, Uri url, String recording) {
    searches.add('$kind: ${url.queryParameters['q']}');
    if (musicBrainzBusy) return _busy;
    final results = jsonDecode(fixture(recording)) as Map<String, dynamic>;
    if (nothingFound) results['items'] = <Object?>[];
    results['partial'] = searchesArePartial;
    if (kind == 'tracks') results['youtube_music'] = youtubeMusic;
    if (kind == 'albums') results['youtube_music_albums'] = youtubeMusicAlbums;
    // As on the real server, an album added since shows as in the library.
    for (final item in results['items'] as List<dynamic>) {
      final album = item as Map<String, dynamic>;
      if (imports.contains(album['musicbrainz_id'])) {
        album['catalog_id'] = pabloHoneyAlbumId;
      }
    }
    return _json(results);
  }

  /// The album list: the recorded one, plus "Pablo Honey" once it is added.
  http.Response _albums() {
    final albums = jsonDecode(fixture('albums.json')) as Map<String, dynamic>;
    if (imports.isNotEmpty) {
      final added =
          jsonDecode(fixture('album_imported.json')) as Map<String, dynamic>
            ..remove('tracks')
            ..remove('musicbrainz_release_id');
      (albums['items'] as List<dynamic>).add(added);
    }
    return _json(albums);
  }

  /// The audio the server has for a track: a short run of bytes that
  /// differs from track to track, so mix-ups show.
  static List<int> audioOf(String trackId) =>
      List.generate(2000, (index) => (trackId.hashCode + index) % 256);

  int _serial = 0;

  FakeAccount addAccount(
    String username,
    String password, {
    bool isAdmin = false,
  }) {
    final account = FakeAccount(
      id: 'user-${++_serial}',
      username: username,
      password: password,
      isAdmin: isAdmin,
    );
    return accounts[username.toLowerCase()] = account;
  }

  /// Signs [username] in on another device and returns the token it gets.
  String startSession(String username) {
    final token = 'token-${++_serial}';
    sessions[token] = username.toLowerCase();
    return token;
  }

  static const _jsonHeaders = {
    'content-type': 'application/json; charset=utf-8',
  };

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    body is String ? body : jsonEncode(body),
    status,
    headers: _jsonHeaders,
  );

  static http.Response _error(int status, String code, String message) =>
      _json({
        'error': {'code': code, 'message': message},
      }, status);

  http.Response _signIn(FakeAccount account, Map<String, dynamic> body) {
    final token = 'token-${++_serial}';
    sessions[token] = account.username.toLowerCase();
    deviceNames.add(body['device_name'] as String?);
    // A browser is given the token in a cookie its pages cannot read.
    if (body['cookie'] == true) {
      browserCookie = token;
      return _json({'user': account.toJson()});
    }
    return _json({'token': token, 'user': account.toJson()});
  }

  late final http.Client client = _CallingOff(_answering, calledOff);

  late final http.Client _answering = MockClient((request) async {
    requests.add(request.url);
    if (unreachable) throw http.ClientException('Connection refused');

    final path = request.url.pathSegments;
    final body = request.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;

    // Only the web app itself may have a browser signed in by cookie.
    if (body['cookie'] == true && _clientOf(request) == null) {
      return _noClientHeader;
    }

    // What needs no sign-in.
    switch ((request.method, path)) {
      case ('GET', ['health']):
        return _json(fixture('health.json'));
      case ('GET', ['api', 'v1', 'setup']):
        return _json({'needs_setup': accounts.isEmpty});
      case ('POST', ['api', 'v1', 'setup']):
        if (accounts.isNotEmpty) {
          return _error(
            409,
            'already_set_up',
            'this server already has an account; sign in instead',
          );
        }
        final password = body['password'] as String;
        if (password.length < 8) {
          return _error(
            400,
            'bad_request',
            'the password must be at least 8 characters',
          );
        }
        final username = (body['username'] as String).trim();
        return _signIn(addAccount(username, password, isAdmin: true), body);
      case ('POST', ['api', 'v1', 'auth', 'sign-in']):
        if (tooManyAttempts != null) return _slowDown;
        final username = (body['username'] as String).trim().toLowerCase();
        final account = accounts[username];
        if (account == null || account.password != body['password']) {
          return _error(
            401,
            'invalid_credentials',
            'the username or password is wrong',
          );
        }
        if (account.disabled) {
          return _error(
            403,
            'account_disabled',
            'this account is disabled; ask an administrator to enable it',
          );
        }
        return _signIn(account, body);
    }

    // Everything else does.
    final authorization = request.headers['Authorization'] ?? '';
    final bearer = authorization.startsWith('Bearer ')
        ? authorization.substring('Bearer '.length)
        : null;
    final token = bearer ?? browserCookie;
    final byCookie = bearer == null && browserCookie != null;
    if (byCookie && request.method != 'GET' && _clientOf(request) == null) {
      return _noClientHeader;
    }
    final me = accounts[sessions[token]];
    if (me == null || me.disabled) {
      return _error(401, 'unauthorized', 'sign in to use this server');
    }
    final groups = _groups(request, body, me);
    if (groups != null) return groups;
    final collections = _collections(request, body, me);
    if (collections != null) return collections;
    final library = _library(request, body, me);
    if (library != null) return library;
    final brought = _imports(request, body);
    if (brought != null) return brought;
    final shares = _shares(request, body, me);
    if (shares != null) return shares;

    final forbidden = _error(
      403,
      'forbidden',
      'only an administrator can do this',
    );

    switch ((request.method, path)) {
      case ('GET', ['api', 'v1', 'auth', 'me']):
        return _json(me.toJson());
      case ('POST', ['api', 'v1', 'auth', 'sign-out']):
        sessions.remove(token);
        // The browser is told to forget its cookie.
        if (byCookie) browserCookie = null;
        return http.Response('', 204);
      case ('PUT', ['api', 'v1', 'devices', 'this']):
        final name = (body['name'] as String? ?? '').trim();
        if (name.isEmpty) {
          return _error(
            400,
            'bad_request',
            "the device's name must not be empty",
          );
        }
        devices.thisName = name;
        return _json({'id': FakeDeviceHub.thisDevice, 'name': name});
      case ('DELETE', ['api', 'v1', 'devices', final id]) when devices.removes:
        final device = devices.others[id];
        if (device == null) {
          return _error(404, 'not_found', 'no such device');
        }
        if (device['online'] == true || id == FakeDeviceHub.thisDevice) {
          return _error(
            409,
            'device_online',
            'the device is online, so it would come straight back',
          );
        }
        devices.removed.add(id);
        devices.others.remove(id);
        devices.channel?.receive({
          'type': 'device_removed',
          'id': id,
          'reason': 'removed',
        });
        return http.Response('', 204);
      case ('POST', ['api', 'v1', 'plays']):
        if (playsFailure case final status?) {
          return _error(status, 'unavailable', 'restarting');
        }
        final sent = (body['plays'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        plays.addAll(sent);
        skips.addAll(
          (body['skips'] as List<dynamic>? ?? const [])
              .cast<Map<String, dynamic>>(),
        );
        return _json({
          'recorded': sent.length,
          if (playDetailsAvailable) ...{'updated': 0, 'skips': 0},
        });
      case ('POST', ['api', 'v1', 'auth', 'password']):
        final replacement = body['new_password'] as String;
        if (replacement.length < 8) {
          return _error(
            400,
            'bad_request',
            'the password must be at least 8 characters',
          );
        }
        if (tooManyAttempts != null) return _slowDown;
        if (body['current_password'] != me.password) {
          return _error(
            401,
            'invalid_credentials',
            'the username or password is wrong',
          );
        }
        me.password = replacement;
        // Signed out everywhere else.
        sessions.removeWhere(
          (other, username) =>
              other != token && username == me.username.toLowerCase(),
        );
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'admin', 'sources']):
        if (!me.isAdmin) return forbidden;
        return _json({
          'items': [for (final source in sources) source.toJson()],
        });
      case ('PUT', ['api', 'v1', 'admin', 'sources', 'order']):
        if (!me.isAdmin) return forbidden;
        final keys = (body['keys'] as List<dynamic>).cast<String>();
        sources.sort((a, b) => keys.indexOf(a.key) - keys.indexOf(b.key));
        return _json({
          'items': [for (final source in sources) source.toJson()],
        });
      case ('PUT', ['api', 'v1', 'admin', 'sources', final key]):
        if (!me.isAdmin) return forbidden;
        final source = sources.where((source) => source.key == key).firstOrNull;
        if (source == null) return _error(404, 'not_found', 'no such source');
        if (body['enabled'] case final bool enabled) source.enabled = enabled;
        if (body['settings'] case final Map<String, dynamic> changes) {
          for (final MapEntry(:key, :value) in changes.entries) {
            sourceChanges.add('$key=${value ?? 'null'}');
            if (value == null) {
              source.values.remove(key);
            } else {
              source.values[key] = value as String;
            }
          }
        }
        return _json(source.toJson());
      case ('GET', ['api', 'v1', 'admin', 'metadata'])
          when beforeMetadataServices || beforeAdministration:
        return _error(404, 'not_found', 'no such address');
      case ('GET', ['api', 'v1', 'admin', 'metadata']):
        if (!me.isAdmin) return forbidden;
        return _json({
          'items': [for (final service in metadataServices) service.toJson()],
        });
      case ('PUT', ['api', 'v1', 'admin', 'metadata', final key]):
        if (!me.isAdmin) return forbidden;
        final service = metadataServices
            .where((service) => service.key == key)
            .firstOrNull;
        if (service == null) return _error(404, 'not_found', 'no such source');
        if (body['enabled'] case final bool enabled) {
          if (!service.optional && !enabled) {
            return _error(
              400,
              'bad_request',
              '${service.name} cannot be turned off',
            );
          }
          service.enabled = enabled;
        }
        if (body['settings'] case final Map<String, dynamic> changes) {
          for (final MapEntry(:key, :value) in changes.entries) {
            metadataChanges.add('$key=${value ?? 'null'}');
            if (value == null) {
              service.values.remove(key);
            } else {
              service.values[key] = value as String;
            }
          }
        }
        return _json(service.toJson());
      case ('POST', ['api', 'v1', 'admin', 'metadata', final key, 'check']):
        if (!me.isAdmin) return forbidden;
        final service = metadataServices
            .where((service) => service.key == key)
            .firstOrNull;
        if (service == null) return _error(404, 'not_found', 'no such source');
        return _json({'ok': true, 'message': '${service.name} answered.'});
      case ('POST', ['api', 'v1', 'admin', 'sources', final key, 'check']):
        if (!me.isAdmin) return forbidden;
        final source = sources.where((source) => source.key == key).firstOrNull;
        if (source == null) return _error(404, 'not_found', 'no such source');
        return _json(
          source.available
              ? {'ok': true, 'message': '${source.name} answered.'}
              : {'ok': false, 'message': 'API key is not set.'},
        );
      case (
            'GET',
            [
              'api',
              'v1',
              'admin',
              'status' || 'tools' || 'storage' || 'failures' || 'contact',
            ],
          )
          when beforeAdministration:
        return _error(404, 'not_found', 'no such address');
      case ('GET', ['api', 'v1', 'admin', 'status']):
        if (statusDelay case final delay?) await Future<void>.delayed(delay);
        if (!me.isAdmin) return forbidden;
        if (statusFailure case final why?) return _error(500, 'internal', why);
        return _json(status);
      case ('GET', ['api', 'v1', 'admin', 'tools']):
        if (!me.isAdmin) return forbidden;
        return _json(tools);
      case ('GET', ['api', 'v1', 'admin', 'storage']):
        if (!me.isAdmin) return forbidden;
        return _json(storage);
      case ('GET', ['api', 'v1', 'admin', 'failures']):
        if (!me.isAdmin) return forbidden;
        return _json({'items': fetchFailures});
      case ('GET', ['api', 'v1', 'admin', 'contact']):
        if (!me.isAdmin) return forbidden;
        return _json(_contact);
      case ('GET', ['api', 'v1', 'admin', 'limits']):
        if (!me.isAdmin) return forbidden;
        return _json(limits);
      case ('PUT', ['api', 'v1', 'admin', 'limits']):
        if (!me.isAdmin) return forbidden;
        limits = {...body};
        limitChanges.add(limits);
        return _json(limits);
      case ('PUT', ['api', 'v1', 'admin', 'contact']):
        if (!me.isAdmin) return forbidden;
        final text = (body['contact'] as String? ?? '').trim();
        if (text.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
          return _error(
            400,
            'bad_request',
            'the contact cannot hold control characters',
          );
        }
        contact = text.isEmpty ? null : text;
        contactChanges.add(contact);
        return _json(_contact);
      case ('POST', ['api', 'v1', 'library', 'scan']):
        if (!me.isAdmin) return forbidden;
        final scan = status['scan'] as Map<String, dynamic>?;
        if (scan == null) {
          return _error(
            409,
            'local_files_disabled',
            'no music folder is configured (set MODULO_MUSIC_DIR)',
          );
        }
        scansStarted++;
        scan['running'] = true;
        return _json(scan, 202);
      case ('GET', ['api', 'v1', 'users']):
        if (!me.isAdmin) return forbidden;
        final users = accounts.values.toList()
          ..sort((a, b) => a.username.compareTo(b.username));
        return _json({
          'items': [
            for (final user in users)
              user.toManagedJson(devices: _devicesOf(user.username)),
          ],
        });
      case ('PATCH', ['api', 'v1', 'users', final id]):
        if (!me.isAdmin) return forbidden;
        if (id == me.id) {
          return _error(
            409,
            'cannot_change_self',
            'you cannot change the role of, or disable, '
                'the account you are signed in with',
          );
        }
        final user = accounts.values.where((user) => user.id == id).firstOrNull;
        if (user == null) return _error(404, 'not_found', 'no such user');
        if (body['is_admin'] case final bool isAdmin) user.isAdmin = isAdmin;
        if (body['disabled'] case final bool disabled) {
          user.disabled = disabled;
          if (disabled) {
            sessions.removeWhere(
              (_, owner) => owner == user.username.toLowerCase(),
            );
          }
        }
        return _json(user.toManagedJson(devices: _devicesOf(user.username)));
      case ('PUT', ['api', 'v1', 'users', final id, 'username']):
        if (!me.isAdmin) return forbidden;
        final username = (body['username'] as String).trim();
        if (username.isEmpty) {
          return _error(400, 'bad_request', 'the username must not be empty');
        }
        final old = accounts.keys
            .where((name) => accounts[name]!.id == id)
            .firstOrNull;
        if (old == null) return _error(404, 'not_found', 'no such user');
        final key = username.toLowerCase();
        if (key != old && accounts.containsKey(key)) {
          return _error(
            409,
            'username_taken',
            'that username is already taken',
          );
        }
        final user = accounts.remove(old)!..username = username;
        accounts[key] = user;
        sessions.updateAll((_, owner) => owner == old ? key : owner);
        return _json(user.toManagedJson(devices: _devicesOf(username)));
      case ('POST', ['api', 'v1', 'users', final id, 'password']):
        if (!me.isAdmin) return forbidden;
        if (id == me.id) {
          return _error(
            409,
            'cannot_reset_self',
            'change your own password in Settings, with your current one',
          );
        }
        final replacement = body['new_password'] as String;
        if (replacement.length < 8) {
          return _error(
            400,
            'bad_request',
            'the password must be at least 8 characters',
          );
        }
        final user = accounts.values.where((user) => user.id == id).firstOrNull;
        if (user == null) return _error(404, 'not_found', 'no such user');
        user.password = replacement;
        sessions.removeWhere(
          (_, owner) => owner == user.username.toLowerCase(),
        );
        return http.Response('', 204);
      case ('POST', ['api', 'v1', 'users']):
        if (!me.isAdmin) return forbidden;
        final username = (body['username'] as String).trim();
        final password = body['password'] as String;
        if (username.isEmpty) {
          return _error(400, 'bad_request', 'the username must not be empty');
        }
        if (password.length < 8) {
          return _error(
            400,
            'bad_request',
            'the password must be at least 8 characters',
          );
        }
        if (accounts.containsKey(username.toLowerCase())) {
          return _error(
            409,
            'username_taken',
            'that username is already taken',
          );
        }
        final isAdmin = body['is_admin'] as bool? ?? false;
        return _json(addAccount(username, password, isAdmin: isAdmin).toJson());
      case ('DELETE', ['api', 'v1', 'users', final id]):
        if (!me.isAdmin) return forbidden;
        if (id == me.id) {
          return _error(
            409,
            'cannot_delete_self',
            'you cannot delete the account you are signed in with',
          );
        }
        final username = accounts.keys
            .where((name) => accounts[name]!.id == id)
            .firstOrNull;
        if (username == null) return _error(404, 'not_found', 'no such user');
        accounts.remove(username);
        sessions.removeWhere((_, owner) => owner == username);
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'catalog', 'tracks', final trackId, 'stream']):
        audioRequests.add(trackId);
        final failure = audioFailure;
        if (failure != null) return _error(failure, 'internal', 'broken');
        if (unstreamable[trackId] case final reason?) {
          return _error(502, 'stream_failed', reason);
        }
        final rendition = request.url.queryParameters['rendition'];
        if (rendition != null && goneRenditions.contains(rendition)) {
          return _error(404, 'not_found', 'no such rendition');
        }
        final audio = audioOf(trackId);
        final headers = {
          'content-type': 'audio/flac',
          'x-modulo-rendition': ?rendition,
        };
        final range = RegExp(r'^bytes=(\d+)-$')
            .firstMatch(request.headers['Range'] ?? '');
        if (range != null) {
          final from = int.parse(range.group(1)!);
          if (from >= audio.length) {
            return http.Response('', 416, headers: headers);
          }
          ranges.add(from);
          return http.Response.bytes(
            audio.sublist(from),
            206,
            headers: {
              ...headers,
              'content-range':
                  'bytes $from-${audio.length - 1}/${audio.length}',
            },
          );
        }
        return http.Response.bytes(audio, 200, headers: headers);
      case ('GET', ['api', 'v1', 'recommendations']):
        return _json(recommendations);
      case ('GET', ['api', 'v1', 'art', 'release-groups', final id]):
        return _picture('release-group:$id', request.url);
      case ('GET', ['api', 'v1', 'art', 'artists', final id]):
        return _picture('artist:$id', request.url);
      case ('GET', ['api', 'v1', 'catalog', 'albums', final id, 'art']):
        return _picture('album:$id', request.url);
      case ('GET', ['api', 'v1', 'capabilities']):
        return _json({
          'streaming': streamingAvailable,
          'upgrades': upgradesAvailable,
          if (songPagesAvailable) 'song_pages': true,
          if (topSongsAvailable) 'top_songs': true,
          if (importsAvailable) 'imports': true,
          if (listeningAvailable) 'listening': true,
          if (listeningAvailable && yearsAvailable) 'years': true,
          if (devices.tellsOfChanges) 'changes': true,
        });
      case ('GET', ['api', 'v1', 'me', 'years']) when yearsAvailable:
        yearsAsked.add(('GET', request.url));
        return _json({
          'items': [
            for (final year in years.keys.toList()..sort((a, b) => b - a))
              {'year': year, 'seen': yearsSeen.contains(year)},
          ],
        });
      case ('GET', ['api', 'v1', 'me', 'years', final year])
          when yearsAvailable:
        yearsAsked.add(('GET', request.url));
        final summary = years[int.tryParse(year)];
        if (summary == null) return _error(404, 'year', 'no such year');
        return _json({
          ...summary,
          'playlist': {
            ...summary['playlist'] as Map<String, dynamic>,
            'playlist_id': switch (yearPlaylists[int.parse(year)]) {
              final made? when playlists.contains(made) => made.id,
              _ => null,
            },
          },
        });
      case ('PUT', ['api', 'v1', 'me', 'years', final year, 'seen'])
          when yearsAvailable:
        yearsAsked.add(('PUT', request.url));
        yearsSeen.add(int.parse(year));
        return http.Response('', 204);
      case ('POST', ['api', 'v1', 'me', 'years', final year, 'playlist'])
          when yearsAvailable:
        yearsAsked.add(('POST', request.url));
        final of = int.tryParse(year);
        if (!years.containsKey(of)) return _error(404, 'year', 'no such year');
        // The one made already, while it still exists.
        var made = yearPlaylists[of];
        if (made == null || !playlists.contains(made)) {
          final taken = playlists.any((one) => one.name == 'Your $of');
          made = addPlaylist(
            taken ? 'Your $of (2)' : 'Your $of',
            yearSongs[of] ?? const [],
          );
          yearPlaylists[of!] = made;
        }
        return _json({'playlist': _playlistAs('admin', made.id)});
      case ('GET', ['api', 'v1', 'catalog', 'tracks', final id, 'heard'])
          when listeningAvailable:
        await holdHeard?.future;
        return _listed(id) == null
            ? _error(404, 'not_found', 'no such track')
            : _json(_heard([id]));
      case ('GET', ['api', 'v1', 'catalog', 'albums', final id, 'heard'])
          when listeningAvailable:
        await holdHeard?.future;
        final album = _album(id);
        if (album == null) return _error(404, 'not_found', 'no such album');
        final ids = [
          for (final track in album['tracks'] as List<dynamic>)
            (track as Map<String, dynamic>)['id'] as String,
        ];
        final counts = _playsByTrack;
        return _json({
          ..._heard(ids),
          'tracks': [
            for (final id in ids)
              if (counts[id] case final count?)
                {'track_id': id, 'plays': count},
          ],
        });
      case ('GET', ['api', 'v1', 'catalog', 'artists', final id, 'heard'])
          when listeningAvailable:
        await holdHeard?.future;
        // Their songs among those played, most played first, then as
        // they were first played.
        final theirs = <(Map<String, dynamic>, int)>[
          for (final MapEntry(:key, :value) in _playsByTrack.entries)
            if (_listed(key) case final listed?)
              if ((listed['artists'] as List<dynamic>).any(
                (credit) => (credit as Map<String, dynamic>)['artist_id'] == id,
              ))
                (listed, value),
        ]..sort((a, b) => b.$2.compareTo(a.$2));
        return _json({
          ..._heard([for (final (listed, _) in theirs) listed['id'] as String]),
          // None until five different songs of theirs were played.
          'top': [
            if (theirs.length >= 5)
              for (final (listed, count) in theirs.take(5))
                {...listed, 'plays': count},
          ],
        });
      case ('GET', ['api', 'v1', 'me', 'listening']) when listeningAvailable:
        listeningAsked.add(request.url);
        final window = request.url.queryParameters['window'] ?? '4w';
        return _json(
          listeningWindows[window] ??
              {
                'window': window,
                'listened_ms': 0,
                'estimated': false,
                'songs': 0,
                'artists': 0,
                'bars': <dynamic>[],
                'songs_top': <dynamic>[],
                'artists_top': <dynamic>[],
                'albums_top': <dynamic>[],
              },
        );
      case ('GET', ['api', 'v1', 'me', 'listening', 'days', final day])
          when listeningAvailable:
        listeningAsked.add(request.url);
        final days = request.url.queryParameters['days'] ?? '1';
        // Where nothing more was given of it, what its bar says.
        final bar = [
          for (final window in listeningWindows.values)
            for (final bar in window['bars'] as List<dynamic>)
              if (bar case {'from': final String from, 'days': final int of}
                  when from == day && '$of' == days)
                bar as Map<String, dynamic>,
        ].firstOrNull;
        return _json(
          listeningSpans['$day/$days'] ??
              {
                'from': day,
                'days': int.parse(days),
                'listened_ms': bar?['listened_ms'] ?? 0,
                'estimated': false,
                'plays': bar?['plays'] ?? 0,
                'albums': [?bar?['album']],
              },
        );
      case ('GET', ['api', 'v1', 'plays', 'recent']):
        final limit =
            int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 50;
        // Newest first; of two at once, the one reported later.
        final newest = [...plays.reversed]
          ..sort(
            (a, b) => (b['played_at'] as int).compareTo(a['played_at'] as int),
          );
        return _json({
          'items': [
            for (final play in newest)
              if (_listed(play['track_id'] as String) case final listed?)
                {...listed, 'played_at': play['played_at']},
          ].take(limit).toList(),
        });
      case ('POST', ['api', 'v1', 'listen', 'link']):
        linksListened.add(body);
        final listed = _listedFromLink(body['source'] as String);
        return listed == null
            ? _error(400, 'bad_request', 'That song is not on the page.')
            : _json(listed);
      case ('GET', ['api', 'v1', 'listen', 'link', 'stream']):
        final source = request.url.queryParameters['source'] ?? '';
        audioRequests.add('link:$source');
        if (!streamingAvailable) {
          return _error(404, 'not_found', 'this track has no audio');
        }
        final listed = _listedFromLink(source);
        if (listed == null) {
          return _error(400, 'bad_request', 'That song is not on the page.');
        }
        return http.Response.bytes(
          audioOf(listed['id'] as String),
          200,
          headers: {'content-type': 'audio/webm', 'x-modulo-streamed': 'true'},
        );
      case ('POST', ['api', 'v1', 'listen']):
        final musicbrainzId = body['musicbrainz_id'] as String;
        listens.add(musicbrainzId);
        if (musicBrainzBusy || listenBusy) return _busy;
        final track = _listen(musicbrainzId);
        return track == null
            ? _error(404, 'not_found', 'MusicBrainz has no such recording')
            : _json(track);
      case ('GET', ['api', 'v1', 'listen', final musicbrainzId, 'ready']):
        readyChecks.add(musicbrainzId);
        if (musicBrainzBusy) return _busy;
        if (!streamingAvailable) {
          return _error(404, 'no_audio', 'this track has no audio');
        }
        if (unstreamable[musicbrainzId] case final reason?) {
          return _error(502, 'stream_failed', reason);
        }
        return http.Response('', 204);
      case ('GET', ['api', 'v1', 'listen', final musicbrainzId, 'stream']):
        audioRequests.add('recording:$musicbrainzId');
        if (!streamingAvailable) {
          return _error(404, 'not_found', 'this track has no audio');
        }
        if (unstreamable[musicbrainzId] case final reason?) {
          return _error(502, 'stream_failed', reason);
        }
        _listen(musicbrainzId);
        return http.Response.bytes(
          audioOf(musicbrainzId),
          200,
          headers: {'content-type': 'audio/webm', 'x-modulo-streamed': 'true'},
        );
      case ('POST', ['api', 'v1', 'links', 'preview']):
        if (linkRefusal case (final status, final code, final message)?) {
          return _error(status, code, message);
        }
        return _json(linkPreview);
      case ('POST', ['api', 'v1', 'links', 'playlist'])
          when _sharedPlaylistId != null:
        // A playlist shared from this server: followed, not copied.
        playlistLinks.add(body);
        final id = _sharedPlaylistId!;
        final follower = me.username.toLowerCase();
        for (final MapEntry(key: theirs, value: lists) in playlistsOf.entries) {
          final found = lists.where((playlist) => playlist.id == id);
          if (found.isEmpty) continue;
          final followers = this.shares.putIfAbsent(id, () => {});
          if (body['save'] != false) {
            followers.putIfAbsent(follower, () => false);
          }
          return _json({
            'playlist': body['save'] == false
                ? null
                : playlistJson(
                    found.first,
                    owner: theirs,
                    isOwner: false,
                    canEdit: followers[follower]!,
                  ),
            'tracks': [
              for (final trackId in found.first.trackIds)
                if (_listed(trackId) case final listed?)
                  {...listed, 'source': ''},
            ],
          });
        }
        return _error(409, 'share_link_ended', 'This link has ended.');
      case ('POST', ['api', 'v1', 'links', 'playlist']):
        playlistLinks.add(body);
        final songs = [
          for (final (id, source) in linkAlbumSongs)
            if (_listed(id) case final listed?) {...listed, 'source': source},
        ];
        FakePlaylist? saved;
        if (body['save'] != false) {
          saved = FakePlaylist(
            'playlist-${++_serial}',
            linkPreview['title'] as String,
          );
          for (final song in songs) {
            saved.entries.add(('entry-${++_serial}', song['id'] as String));
          }
          playlistsOf
              .putIfAbsent(me.username.toLowerCase(), () => [])
              .add(saved);
        }
        return _json({
          'playlist': saved == null
              ? null
              : playlistJson(saved, owner: me.username),
          'tracks': songs,
        });
      case ('POST', ['api', 'v1', 'links']):
        linksAdded.add(body);
        final songs = (body['url'] as String).contains('/browse/')
            ? linkAlbumSongs
            : linkSongs;
        if (body['library'] != false) _save(me, okComputerAlbumId);
        return _json({
          'album_id': okComputerAlbumId,
          'tracks': [
            for (final (id, source) in songs)
              if (_listed(id) case final listed?) {...listed, 'source': source},
          ],
        });
      case ('POST', ['api', 'v1', 'radio']):
        radioRequests.add(body);
        await holdRadio?.future;
        if (radioBroken) {
          return _error(
            502,
            'radio_unavailable',
            'ListenBrainz, which radio asks for songs, could not be reached just now',
          );
        }
        final exclude = {...(body['exclude'] as List<dynamic>? ?? const [])};
        final count = body['count'] as int? ?? 25;
        return _json({
          'items': [
            for (final item in radioItems ?? _defaultRadio)
              if (!_idsOfRadioItem(item).any(exclude.contains)) item,
          ].take(count).toList(),
        });
      case ('GET', ['api', 'v1', 'listen', final musicbrainzId, 'next']):
        upNextRequests.add(musicbrainzId);
        if (upNextBroken) return _busy;
        return _json({
          'items': _upNext(musicbrainzId, request.url.queryParameters['album']),
        });
      case (
        'GET',
        ['api', 'v1', 'catalog', 'tracks', final trackId, 'upgrade'],
      ):
        return _json(_trackUpgrade(trackId));
      case (
        'POST',
        ['api', 'v1', 'catalog', 'tracks', final trackId, 'upgrade'],
      ):
        if (!upgradesAvailable) return _noUpgrades;
        upgrades.remove(trackId);
        upgrades[trackId] = {
          'state': 'queued',
          'error': null,
          'offers': <Object>[],
          'stage': {'step': 'waiting', 'ahead': 0},
        };
        return _json(_trackUpgrade(trackId));
      case (
        'POST',
        ['api', 'v1', 'catalog', 'tracks', final trackId, 'upgrade', 'stop'],
      ):
        final upgrade = upgrades[trackId];
        if (upgrade != null &&
            (upgrade['state'] == 'queued' || upgrade['state'] == 'running')) {
          upgradeStops.add(trackId);
          upgrade
            ..['state'] = 'stopped'
            ..['error'] = 'Stopped.'
            ..['stage'] = null
            ..['finished_at'] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        }
        return _json(_trackUpgrade(trackId));
      case ('GET', ['api', 'v1', 'upgrades']):
        upgradesListed++;
        if (upgradesListBroken) {
          return _error(404, 'not_found', 'no such route');
        }
        return _json(_myUpgrades());
      case (
        'POST',
        ['api', 'v1', 'catalog', 'tracks', final trackId, 'upgrade', 'choose'],
      ):
        final upgrade = upgrades[trackId];
        if (upgrade == null) return _error(404, 'not_found', 'no such offer');
        if (upgrade['state'] == 'queued' || upgrade['state'] == 'running') {
          return _error(409, 'upgrade_in_progress', 'still busy');
        }
        upgradeChoices.add('$trackId: ${body['id']}');
        upgrade['state'] = 'queued';
        for (final offer in upgrade['offers'] as List<dynamic>) {
          final map = offer as Map<String, dynamic>;
          map['chosen'] = map['id'] == body['id'];
        }
        return _json(_trackUpgrade(trackId));
      case (
        'GET',
        ['api', 'v1', 'catalog', 'albums', final albumId, 'upgrade'],
      ):
        return _json(_albumUpgrade(albumId));
      case (
        'POST',
        ['api', 'v1', 'catalog', 'albums', final albumId, 'upgrade'],
      ):
        if (!upgradesAvailable) return _noUpgrades;
        for (final (place, track)
            in (_album(albumId)?['tracks'] as List<dynamic>? ?? []).indexed) {
          final id = (track as Map<String, dynamic>)['id'] as String;
          upgrades[id] = {
            'state': 'queued',
            'error': null,
            'offers': <Object>[],
            'stage': {'step': 'waiting', 'ahead': place},
          };
        }
        return _json(_albumUpgrade(albumId));
      case ('GET', ['api', 'v1', 'catalog', 'tracks', final trackId, 'levels']):
        final rendition = request.url.queryParameters['rendition'];
        levelsRequests.add((track: trackId, rendition: rendition));
        levelsFormats.add(request.url.queryParameters['format']);
        final asksSoFar = request.url.queryParameters['partial'] == 'true';
        levelsAskedSoFar.add(asksSoFar);
        if (levelsSoFar[trackId] case final soFar? when asksSoFar) {
          return http.Response.bytes(
            soFar,
            200,
            headers: {
              'content-type': 'application/octet-stream',
              'cache-control': 'no-store',
              'x-modulo-levels-partial': 'true',
            },
          );
        }
        if (levelsPending.contains(trackId) ||
            levelsSoFar.containsKey(trackId)) {
          return _error(
            404,
            'levels_pending',
            'the levels of this audio are being worked out',
          );
        }
        if (levelsOf[trackId] case final levels?) {
          return http.Response.bytes(
            levels,
            200,
            headers: {
              'content-type': 'application/octet-stream',
              'cache-control': 'private, no-cache',
              'x-modulo-rendition': ?rendition,
            },
          );
        }
        if (_trackById(trackId) == null) {
          return _error(404, 'not_found', 'no such track');
        }
        return _error(
          404,
          'no_levels',
          'no levels can be worked out for this audio',
        );
      case ('GET', ['api', 'v1', 'catalog', 'tracks', final trackId, 'lyrics']):
        lyricsRequests.add(trackId);
        if (_trackById(trackId) == null) {
          return _error(404, 'not_found', 'no such track');
        }
        if (lyricsUnavailable) {
          return _error(
            503,
            'lyrics_unavailable',
            'lyrics cannot be looked up just now',
          );
        }
        return switch (lyricsOf[trackId]) {
          final lyrics? => _json(lyrics),
          null => _error(
            404,
            'no_lyrics',
            'no lyrics were found for this track',
          ),
        };
      case ('GET', ['api', 'v1', 'catalog', 'tracks', final trackId]):
        final track = _trackById(trackId);
        if (track == null) return _error(404, 'not_found', 'no such track');
        return _json(track);
      case ('GET', ['api', 'v1', 'metadata', 'albums']):
        await holdSearches?.future;
        return _search('albums', request.url, 'search_albums.json');
      case ('GET', ['api', 'v1', 'metadata', 'tracks']):
        await holdSearches?.future;
        return _search('tracks', request.url, 'search_tracks.json');
      case ('GET', ['api', 'v1', 'metadata', 'artists']):
        await holdSearches?.future;
        return _search('artists', request.url, 'search_artists.json');
      case ('GET', ['api', 'v1', 'metadata', 'playlists']):
        searches.add('playlists: ${request.url.queryParameters['q']}');
        if (youtubeMusicOff) {
          return _error(
            409,
            'youtube_music_off',
            'Playlists come from YouTube Music, which this server does not search.',
          );
        }
        return _json({'items': youtubeMusicPlaylists, 'partial': false});
      case (
        'GET',
        ['api', 'v1', 'catalog', 'artists', final artistId, 'youtube-music'],
      ):
        youtubeMusicArtists.add(artistId);
        if (youtubeMusicOff) {
          return _error(
            503,
            'youtube_music_unavailable',
            'YouTube Music cannot be asked just now',
          );
        }
        final found = onYoutubeMusic[artistId] ?? const {};
        return _json({
          'catalog_id': artistId,
          'name': found['name'] ?? artistId,
          'page': found['page'],
          'picture': found['picture'],
          'following': followingOf(me.username).contains(artistId),
          'releases': found['releases'] ?? <dynamic>[],
          'popular': _popularOf(artistId),
        });
      case ('GET', ['api', 'v1', 'metadata', 'artists', final musicbrainzId]):
        artistPages.add(musicbrainzId);
        if (musicBrainzBusy) return _busy;
        final page = _artistPage(musicbrainzId, me);
        return page == null
            ? _error(
                404,
                'musicbrainz_not_found',
                'MusicBrainz has no such artist',
              )
            : _json(page);
      case ('GET', ['api', 'v1', 'metadata', 'albums', final musicbrainzId]):
        previews.add(musicbrainzId);
        if (musicBrainzBusy) return _busy;
        final preview = _preview(musicbrainzId);
        return preview == null
            ? _error(
                404,
                'musicbrainz_not_found',
                'MusicBrainz has no such album',
              )
            : _json(preview);
      case ('POST', ['api', 'v1', 'catalog', 'albums']):
        await holdImports?.future;
        if (musicBrainzBusy) return _busy;
        if (body['musicbrainz_id'] != pabloHoneyMusicbrainzId) {
          return _error(404, 'not_found', 'MusicBrainz has no such album');
        }
        imports.add(pabloHoneyMusicbrainzId);
        _save(me, pabloHoneyAlbumId);
        return _json(fixture('album_imported.json'));
      case ('GET', ['api', 'v1', 'catalog', 'albums']):
        return _albums();
      case ('GET', ['api', 'v1', 'catalog', 'albums', final id]):
        await holdAlbums?.future;
        final album = _album(id);
        return album == null
            ? _error(404, 'not_found', 'no such album')
            : _json(album);
      case ('POST', ['api', 'v1', 'catalog', 'albums', final id, 'refresh']):
        refreshes.add(id);
        final album = _album(id);
        if (album == null) return _error(404, 'not_found', 'no such album');
        return _json({
          'album': album,
          'refreshed': ['musicbrainz'],
          'problems': refreshProblems,
          'added': refreshAdded,
        });
      case ('GET', ['api', 'v1', 'catalog', 'albums', final id, 'fetch']):
        final album = _album(id);
        return album == null
            ? _error(404, 'not_found', 'no such album')
            : _fetchStatus(album);
      case ('POST', ['api', 'v1', 'catalog', 'albums', final id, 'fetch']):
        fetchRequests.add(id);
        if (!fetchAvailable) {
          return _error(
            409,
            'fetch_disabled',
            'no source of audio is set up on the server; an administrator can turn one on in Administration',
          );
        }
        final album = _album(id);
        if (album == null) return _error(404, 'not_found', 'no such album');
        for (final trackId in _tracksWithoutAudio(album)) {
          // Tracks already waiting keep their place; failed ones go again.
          if (fetching[trackId]?['state'] case 'queued' || 'running') continue;
          fetching[trackId] = {'state': 'queued', 'error': null};
        }
        return _fetchStatus(album);
      default:
        return _error(404, 'not_found', 'no such thing');
    }
  });
}

/// An export brought in to the [FakeServer]: what was sent of it, and how
/// far the server says it has got.
class FakeImport {
  FakeImport(this.id, this.service);

  final String id;
  final String service;

  /// `receiving` until finished, then `matching`; a test sets `done`.
  String state = 'receiving';

  /// When set, what the server says of it, whatever was sent: for how an
  /// import part way through finding its songs looks.
  Map<String, dynamic>? says;

  /// When it was begun, in Unix milliseconds.
  int createdAt = 1767225600000;

  /// The requests made with pieces of it, refused ones included.
  int requests = 0;

  /// The listens taken, one for each song and moment.
  final plays = <Map<String, dynamic>>[];

  /// The lists taken, by key, each as its kind, its name and its items by
  /// their place.
  final lists = <String, FakeImportedList>{};

  /// What the server says it could not find: each a map with `title`,
  /// `artist`, `album`, and `list` for the ID of the list it is in.
  final missing = <Map<String, dynamic>>[];

  /// Keeps the plays not kept already, and says how many those were.
  int takePlays(List<Map<String, dynamic>> sent) {
    var taken = 0;
    for (final play in sent) {
      final known = plays.any(
        (other) =>
            other['at'] == play['at'] &&
            other['title'] == play['title'] &&
            other['artist'] == play['artist'],
      );
      if (known) continue;
      plays.add(play);
      taken++;
    }
    return taken;
  }

  /// Keeps a piece of a list at its place, and says how many of its items
  /// were new.
  int takePiece(Map<String, dynamic> piece) {
    final list = lists.putIfAbsent(
      piece['key'] as String,
      () => FakeImportedList(
        'list-${lists.length + 1}',
        piece['kind'] as String,
        piece['name'] as String?,
      ),
    );
    var taken = 0;
    final from = piece['from'] as int;
    final items = (piece['items'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    for (final (index, item) in items.indexed) {
      if (list.items.containsKey(from + index)) continue;
      list.items[from + index] = item;
      taken++;
    }
    return taken;
  }

  Map<String, dynamic> toJson() {
    final songs = {
      for (final play in plays) '${play['title']}\n${play['artist']}',
      for (final list in lists.values)
        for (final item in list.items.values)
          '${item['title']}\n${item['artist']}\n${item['ext_id']}',
    }.length;
    if (says case final says?) return {'id': id, 'service': service, ...says};
    final settled = state == 'done';
    final times = [for (final play in plays) play['at'] as int]..sort();
    return {
      'id': id,
      'service': service,
      'state': state,
      'created_at': createdAt,
      'plays': plays.length,
      'first_play': times.firstOrNull,
      'last_play': times.lastOrNull,
      'songs': {
        'found': settled ? songs - missing.length : 0,
        'waiting': settled ? 0 : songs,
        'missing': settled ? missing.length : 0,
      },
      'lists': [
        for (final list in lists.values)
          () {
            final lost = missing.where((m) => m['list'] == list.id).length;
            return {
              'id': list.id,
              'kind': list.kind,
              'name': list.name,
              'items': list.items.length,
              'found': settled ? list.items.length - lost : 0,
              'waiting': settled ? 0 : list.items.length,
              'missing': settled ? lost : 0,
              'playlist_id': settled && list.kind == 'playlist'
                  ? 'playlist-of-${list.id}'
                  : null,
              'made': settled,
            };
          }(),
      ],
    };
  }
}

/// A list of a [FakeImport].
class FakeImportedList {
  FakeImportedList(this.id, this.kind, this.name);

  final String id;
  final String kind;
  final String? name;

  /// Its items, by their place in it.
  final items = <int, Map<String, dynamic>>{};

  /// The items in their order.
  List<Map<String, dynamic>> get inOrder => [
    for (final place in items.keys.toList()..sort()) items[place]!,
  ];
}

/// An audio engine that plays nothing, records what it was asked to do, and
/// reports state changes the way a real one would.
class FakeEngine implements PlaybackEngine {
  final _playing = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _index = StreamController<int>.broadcast();
  final _errors = StreamController<String>.broadcast();

  /// Whether sound is held back, as a web browser does until its page has
  /// been clicked: what would start it throws [PlaybackBlocked].
  bool blocked = false;

  /// Whether the sound has nowhere to go, as with no audio output to open:
  /// what would start it throws [NoAudioOutput], and it stays where it is.
  bool noOutput = false;

  void _letOut() {
    if (blocked) throw const PlaybackBlocked();
    if (noOutput) throw const NoAudioOutput();
  }

  /// The sound loses its way out as it plays, and no output opens again:
  /// it pauses where it is and says so, as the real engine does.
  void loseOutput() {
    noOutput = true;
    _playing.add(false);
    _errors.add(NoAudioOutput.message);
  }

  /// Everything asked of the engine after [open], e.g. `pause`, `seek 1500`.
  final calls = <String>[];
  List<Uri> queue = const [];

  /// The headers the queue is to be fetched with.
  Map<String, String> headers = const {};

  /// The items of the queue said to be files the server keeps.
  Set<Uri> stored = const {};
  int _current = 0;

  void reportPosition(Duration position) => _position.add(position);

  /// Says it plays, or not, by itself, as libmpv does for a moment between
  /// one song and the next.
  void reportPlaying(bool playing) => _playing.add(playing);

  void reportDuration(Duration duration) => _duration.add(duration);

  void reportError(String message) => _errors.add(message);

  final _buffering = StreamController<bool>.broadcast();

  /// Says that what plays stopped to wait for more of it, or goes on.
  void reportBuffering(bool buffering) => _buffering.add(buffering);

  @override
  Stream<bool> get buffering => _buffering.stream;

  @override
  Stream<bool> get playing => _playing.stream;

  @override
  Stream<Duration> get position => _position.stream;

  @override
  Stream<Duration> get duration => _duration.stream;

  @override
  Stream<int> get index => _index.stream;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> open(
    List<Uri> queue, {
    required int startAt,
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
    Duration at = Duration.zero,
    bool play = true,
  }) async {
    this.queue = queue;
    this.headers = headers;
    this.stored = stored;
    _current = startAt;
    _ended = false;
    openedAt = at;
    _index.add(startAt);
    if (at > Duration.zero) _position.add(at);
    _playing.add(play && !blocked && !noOutput);
    _soundAt(at, playing: play && !blocked && !noOutput);
    if (play) _letOut();
  }

  /// How far into its first track the queue was last opened.
  Duration openedAt = Duration.zero;

  @override
  Future<void> append(
    List<Uri> queue, {
    Map<String, String> headers = const {},
    Set<Uri> stored = const {},
  }) async {
    calls.add('append ${queue.length}');
    this.queue = [...this.queue, ...queue];
    this.stored = {...this.stored, ...stored};
  }

  @override
  Future<void> insert(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {
    calls.add('insert $index');
    if (stored) this.stored = {...this.stored, url};
    queue = [...queue]..insert(index, url);
    if (index <= _current) _index.add(++_current);
  }

  @override
  Future<void> replace(
    int index,
    Uri url, {
    Map<String, String> headers = const {},
    bool stored = false,
  }) async {
    calls.add('replace $index');
    if (index >= queue.length) return;
    this.stored = {...this.stored, if (stored) url};
    queue = [...queue]..[index] = url;
  }

  @override
  Future<void> move(int from, int to) async {
    calls.add('move $from $to');
    final moved = [...queue];
    moved.insert(to, moved.removeAt(from));
    queue = moved;
    // Where what is playing is now, as mpv says.
    final current = switch (_current) {
      final at when at == from => to,
      final at when from < at && to >= at => at - 1,
      final at when from > at && to <= at => at + 1,
      final at => at,
    };
    if (current != _current) _index.add(_current = current);
  }

  @override
  Future<void> remove(int index) async {
    calls.add('remove $index');
    queue = [...queue]..removeAt(index);
    if (index < _current) _index.add(--_current);
  }

  @override
  Future<void> jump(int index) async {
    _letOut();
    calls.add('jump $index');
    _ended = false;
    _index.add(_current = index);
    _playing.add(true);
    _soundAt(Duration.zero, playing: true);
  }

  Repeat repeat = Repeat.off;

  @override
  Future<void> setRepeat(Repeat mode) async {
    calls.add('repeat ${mode.name}');
    repeat = mode;
  }

  @override
  Future<void> play() async {
    _letOut();
    calls.add('play');
    if (_ended) {
      _ended = false;
      _index.add(_current = 0);
      _position.add(Duration.zero);
      _soundAt(Duration.zero, playing: false);
    }
    _playing.add(true);
    _soundAt(_soundNow() ?? _soundFrom, playing: true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing.add(false);
    _soundAt(_soundNow() ?? _soundFrom, playing: false);
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek ${position.inMilliseconds}');
    _ended = false;
    _position.add(position);
    _soundAt(position, playing: _soundSince != null);
  }

  /// Says where the engine's sound is, exactly: `null`, as a web
  /// browser's engine says, unless given, or [soundClock] is.
  Future<Duration?> Function()? hearing;

  /// With a clock, its sound goes on by itself while it plays, as time
  /// passes by that clock, at [rate], from where it was opened, sought or
  /// jumped to, and [sounding] says where it is.
  DateTime Function()? soundClock;
  Duration _soundFrom = Duration.zero;
  DateTime? _soundSince;

  void _soundAt(Duration at, {required bool playing}) {
    final clock = soundClock;
    if (clock == null) return;
    _soundFrom = at;
    _soundSince = playing ? clock() : null;
  }

  Duration? _soundNow() {
    final clock = soundClock;
    final since = _soundSince;
    if (clock == null || since == null) return null;
    final micros = clock().difference(since).inMicroseconds * rate;
    return _soundFrom + Duration(microseconds: micros.round());
  }

  @override
  Future<Duration?> sounding() async => hearing?.call() ?? _soundNow();

  /// The rate it plays at, as last set, and each set in turn.
  double rate = 1;
  final rates = <double>[];

  @override
  Future<void> setRate(double rate) async {
    _soundAt(_soundNow() ?? _soundFrom, playing: _soundSince != null);
    this.rate = rate;
    rates.add(rate);
  }

  @override
  Future<void> next() async {
    _letOut();
    calls.add('next');
    _ended = false;
    // From the last back to the first, when repeating them all.
    _current = repeat == Repeat.all && _current == queue.length - 1
        ? 0
        : _current + 1;
    _index.add(_current);
    _soundAt(Duration.zero, playing: _soundSince != null);
  }

  /// Where the engine is in [queue].
  int get current => _current;

  /// The track playing comes to its end, and the one after it starts.
  void finishTrack() {
    _index.add(++_current);
    _soundAt(Duration.zero, playing: _soundSince != null);
  }

  /// Whether the last track played to its end, and nothing has moved since.
  bool _ended = false;

  /// The last track comes to its end: as libmpv does, the engine stops
  /// there and says it no longer plays. Played again, it starts again from
  /// the first track, as media_kit does.
  void finishQueue() {
    _ended = true;
    _playing.add(false);
    _soundAt(_soundNow() ?? _soundFrom, playing: false);
  }

  @override
  Future<void> previous() async {
    _letOut();
    calls.add('previous');
    _ended = false;
    _index.add(--_current);
  }

  /// The gain set last, in dB.
  double gain = 0;

  @override
  Future<void> setGain(double decibels) async {
    gain = decibels;
  }

  /// The volume set last, from 0 to 1.
  double volume = 1;

  @override
  Future<void> setVolume(double level) async {
    volume = level;
  }

  /// The streaming quality set last.
  StreamQuality? quality;

  @override
  Future<void> setQuality(StreamQuality quality) async {
    this.quality = quality;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    _ended = false;
    queue = const [];
    _playing.add(false);
  }

  @override
  Future<void> dispose() async {}
}

/// Stands in for the operating system's media controls: records what it was
/// told is playing and lets a test press its buttons.
class FakeSystemMediaSession implements SystemMediaSession {
  final _commands = StreamController<MediaCommand>.broadcast();

  /// Everything published, in order. `null` means "nothing is playing".
  final published = <NowPlayingInfo?>[];

  /// When set, publishing fails, as it would if the system were unreachable.
  bool broken = false;

  /// Simulates the system asking for something, such as a media key press.
  void send(MediaCommand command) => _commands.add(command);

  @override
  Stream<MediaCommand> get commands => _commands.stream;

  @override
  Future<void> publish(NowPlayingInfo? nowPlaying) async {
    if (broken) throw StateError('the system media controls are gone');
    published.add(nowPlaying);
  }
}

/// Stands in for the server's devices channel, with the account's other
/// devices as a test sets them up.
class FakeDeviceHub {
  FakeDeviceHub(this._server);

  final FakeServer _server;

  /// What the server calls the device the app runs on.
  static const thisDevice = 'this-device';

  /// That device's name, as the server has it.
  String thisName = 'test device';

  /// The account's other devices, as the server describes them, by ID.
  final others = <String, Map<String, dynamic>>{};

  /// Every frame the app sent, decoded, in order.
  final sent = <Map<String, dynamic>>[];

  /// The channel the app has open, if any.
  FakeSyncChannel? channel;

  /// How many times the app has connected or tried to.
  int connects = 0;

  /// When set, connecting is refused with this HTTP status.
  int? refuse;

  /// How long the welcome takes to arrive, as over a slow connection: the
  /// time it says is that much behind by the time it is read.
  Duration welcomeTakes = Duration.zero;

  /// Whether the server says its time only to the millisecond, as one from
  /// before devices lined up their sound did.
  bool clockInMilliseconds = false;

  /// The server's clock, told in the welcome, which commands are dated by.
  /// Without one it is a server from before commands were dated.
  DateTime Function()? clock;

  /// Whether the server tells of changes made elsewhere to the library, as
  /// servers from before did not.
  bool tellsOfChanges = true;

  /// Tells this run of the server from others, as where the changes are up
  /// to does: a server started again can't say what was missed.
  String run = 'first';

  /// The changes made elsewhere, in order, as `changed` frames name them.
  final _changes = <Map<String, dynamic>>[];

  /// Where the changes are up to, as the server says it.
  String get changesAt => '$run.${_changes.length}';

  /// Something changed elsewhere: [what], with the [id] of a playlist or
  /// collection. The app is told at once if it is connected, and as it
  /// connects again otherwise, if it says where it was up to.
  void changed(String what, [String? id]) {
    if (!tellsOfChanges) return;
    _changes.add({'what': what, 'id': ?id});
    channel?.receive({
      'type': 'changed',
      'what': what,
      'id': ?id,
      'at': changesAt,
    });
  }

  /// The welcome's `changes`, for an app that says it was up to [since].
  Map<String, dynamic> _caught(Object? since) {
    final caught = <String, dynamic>{'at': changesAt};
    if (since is! String) return caught;
    final from = switch (since.split('.')) {
      [final sinceRun, final number] when sinceRun == run => int.tryParse(
        number,
      ),
      _ => null,
    };
    if (from == null || from > _changes.length) {
      return caught..['everything'] = true;
    }
    final missed = <Map<String, dynamic>>[];
    for (final change in _changes.skip(from)) {
      if (!missed.any(
        (other) =>
            other['what'] == change['what'] && other['id'] == change['id'],
      )) {
        missed.add(change);
      }
    }
    return caught..['missed'] = missed;
  }

  /// What the app said it plays, latest last.
  List<Map<String, dynamic>> get states => [
    for (final frame in sent)
      if (frame['type'] == 'state') frame['state'] as Map<String, dynamic>,
  ];

  /// Whether the server refuses [state], answering with an error and
  /// telling no other device. By default, what servers refused before they
  /// read a time below zero as zero: a negative count of any kind.
  bool Function(Map<String, dynamic> state) refuseState = (state) => [
    'index',
    'position_ms',
    'duration_ms',
    'queue_version',
  ].any((key) => (state[key] as num? ?? 0) < 0);

  /// The states the server refused.
  final refused = <Map<String, dynamic>>[];

  /// The states the server took, which the others heard of, latest last.
  List<Map<String, dynamic>> get taken => [
    for (final state in states)
      if (!refused.any((refused) => identical(refused, state))) state,
  ];

  /// The commands the app sent other devices.
  List<Map<String, dynamic>> get commands => [
    for (final frame in sent)
      if (frame['type'] == 'command' && frame['action'] != 'answer') frame,
  ];

  /// What the app answered to other devices' commands.
  List<Map<String, dynamic>> get answers => [
    for (final frame in sent)
      if (frame['type'] == 'command' && frame['action'] == 'answer') frame,
  ];

  /// The answer of the device asked to [command], one the app sent: that it
  /// came, or [problem].
  void answer(Map<String, dynamic> command, {String? problem}) {
    channel?.receive({
      'type': 'command',
      'action': 'answer',
      'id': 'answer-${command['id']}',
      'from': command['to'],
      're': command['id'],
      'problem': ?problem,
    });
  }

  Future<SyncChannel> connect(Uri url, Map<String, String> headers) async {
    connects++;
    if (_server.unreachable) {
      throw const SyncRefused('Could not reach the server.');
    }
    if (refuse case final status?) {
      throw SyncRefused('Refused', status: status);
    }
    return channel = FakeSyncChannel(this);
  }

  /// Another device of the account, online or gone, playing [state] (as
  /// [fakePlayerState] makes one) as of [updatedAgo]. Tells the app, if it
  /// is connected.
  void setDevice(
    String id, {
    String name = 'studio-pc',
    String platform = 'windows',
    bool online = true,
    bool asleep = false,
    Map<String, dynamic>? state,
    Duration updatedAgo = Duration.zero,
    Duration seenAgo = Duration.zero,
  }) {
    final device = {
      'id': id,
      'name': name,
      'platform': platform,
      'online': online,
      if (asleep) 'asleep': true,
      'state': state,
      'updated_ms_ago': state == null ? null : updatedAgo.inMilliseconds,
      'seen_ms_ago': online ? 0 : seenAgo.inMilliseconds,
    };
    others[id] = device;
    channel?.receive({'type': 'device', 'device': device});
  }

  /// Whether the server takes devices off the list, as servers before
  /// 0.10 did not: they say there is no such address.
  bool removes = true;

  /// The devices the app took off the list, in order.
  final removed = <String>[];

  /// The device was signed out.
  void remove(String id) {
    others.remove(id);
    channel?.receive({'type': 'device_removed', 'id': id});
  }

  /// The party the app's device is in, as the server would say it, if
  /// any; and those others host, which it may join with their codes.
  Map<String, dynamic>? party;
  final hosted = <Map<String, dynamic>>[];

  /// A party as the server says it: hosted by [hostName] on [hostDevice]
  /// (this device if that is [thisDevice]), with [code], and [people]
  /// listening.
  static Map<String, dynamic> partyView({
    String id = 'party-1',
    String code = 'K7Q4MD',
    String hostName = 'sam',
    String hostDevice = 'sam-laptop',
    bool hostOnline = true,
    String mode = 'host',
    List<Map<String, dynamic>> people = const [],
    Map<String, dynamic>? state,
  }) => {
    'id': id,
    'code': code,
    'host': {
      'account_id': 'account-$hostName',
      'username': hostName,
      'device_id': hostDevice,
      'online': hostOnline,
    },
    'mode': mode,
    'people': people,
    'state': ?state,
    if (state != null) 'updated_ms_ago': 0,
  };

  /// Someone listening to a party, as [partyView] lists them.
  static Map<String, dynamic> partyPerson(
    String username, {
    bool online = true,
  }) => {
    'account_id': 'account-$username',
    'username': username,
    'online': online,
  };

  /// Someone else hosts [view] (see [partyView]), which the app joins with
  /// its code as it asks to. Nothing is said of it to the app.
  void host(Map<String, dynamic> view) {
    hosted
      ..removeWhere((party) => party['id'] == view['id'])
      ..add(view);
  }

  /// Tells the app of the party it is in, as it is now.
  void tellParty(Map<String, dynamic> view) {
    party = view;
    channel?.receive({'type': 'party', 'party': view});
  }

  /// What the host of the party the app listens to plays now, as of
  /// [positionAt] by the server's clock, if said.
  void hostState(Map<String, dynamic> state, {int? positionAt}) {
    final view = party;
    if (view == null) return;
    party = {...view, 'state': state};
    channel?.receive({
      'type': 'party_state',
      'party': view['id'],
      'state': {...state, 'position_at': ?positionAt},
      'updated_ms_ago': 0,
    });
  }

  /// The party ends, for [reason].
  void endParty(String id, String reason) {
    if (party?['id'] == id) party = null;
    hosted.removeWhere((party) => party['id'] == id);
    channel?.receive({'type': 'party_ended', 'party': id, 'reason': reason});
  }

  /// A command from another device, as the server passes it on.
  void command(String from, String action, [Map<String, dynamic>? args]) {
    channel?.receive({
      ...?args,
      'type': 'command',
      'action': action,
      // As the server passes it on: still saying which device it is for,
      // and saying which it is from.
      'to': thisDevice,
      'from': from,
      'from_name': others[from]?['name'] ?? 'A device',
      'id': 'from-$from',
    });
  }
}

/// What the device the app runs on can do out of sight, as a test sets it.
class FakePresence implements BackgroundPresence {
  /// Whether music sent here out of sight can start: as on a desktop.
  bool playsHidden = true;

  /// Says when the screen goes on and off, as on Android, given before the
  /// app starts; without it, as on a desktop, the device is never at rest.
  StreamController<bool>? screen;

  @override
  Future<bool> canPlayHidden() async => playsHidden;

  @override
  Stream<bool>? screenOn() => screen?.stream;
}

/// A track as devices tell each other of it, for [fakePlayerState].
Map<String, dynamic> fakeQueueEntry(
  String id,
  String title, {
  String artist = 'Radiohead',
  String album = 'OK Computer',
  int durationMs = 240000,
}) => {
  'track': {
    'id': id,
    'title': title,
    'duration_ms': durationMs,
    'artists': [
      {'name': artist},
    ],
    'renditions': [
      {'id': 'rendition-$id', 'codec': 'flac', 'lossless': true},
    ],
  },
  'album_title': album,
};

/// What a device plays, as the server sends it.
Map<String, dynamic> fakePlayerState({
  List<Map<String, dynamic>>? queue,
  int index = 0,
  int positionMs = 0,
  bool playing = true,
  int queueVersion = 1,
  double? volume,
}) => {
  'queue':
      queue ??
      [
        fakeQueueEntry('remote-1', 'Lucky'),
        fakeQueueEntry('remote-2', 'The Tourist'),
      ],
  'queue_version': queueVersion,
  'index': index,
  'position_ms': positionMs,
  'duration_ms': 240000,
  'playing': playing,
  'repeat': 'off',
  'shuffled': false,
  'volume': ?volume,
  'radio': null,
};

/// The app's end of the devices channel, as [FakeDeviceHub] answers it.
class FakeSyncChannel implements SyncChannel {
  FakeSyncChannel(this._hub);

  final FakeDeviceHub _hub;
  final _frames = StreamController<String>();
  int? _closeCode;
  bool _closed = false;

  /// A frame from the server.
  void receive(Map<String, dynamic> frame) {
    if (!_closed) _frames.add(jsonEncode(frame));
  }

  @override
  Stream<String> get messages => _frames.stream;

  @override
  void send(String frame) {
    if (_closed) return;
    final decoded = jsonDecode(frame) as Map<String, dynamic>;
    _hub.sent.add(decoded);
    switch (decoded['type']) {
      case 'hello':
        receive({
          'type': 'welcome',
          'now': ?_hub.clock
              ?.call()
              .subtract(_hub.welcomeTakes)
              .millisecondsSinceEpoch,
          'device_id': FakeDeviceHub.thisDevice,
          'devices': [
            {
              'id': FakeDeviceHub.thisDevice,
              'name': _hub.thisName,
              'platform': decoded['platform'],
              'online': true,
              'state': null,
              'updated_ms_ago': null,
              'seen_ms_ago': 0,
            },
            ..._hub.others.values,
          ],
          'party': _hub.party,
          if (_hub.tellsOfChanges)
            'changes': _hub._caught(decoded['changes_since']),
        });
      case 'state':
        final state = decoded['state'] as Map<String, dynamic>;
        if (_hub.refuseState(state)) {
          _hub.refused.add(state);
          receive({'type': 'error', 'message': 'bad state'});
        }
      case 'command':
        final party = _hub.party;
        final host = (party?['host'] as Map<String, dynamic>?)?['device_id'];
        if (decoded['to'] == host) return;
        final target = _hub.others[decoded['to']];
        if (target == null || target['online'] != true) {
          receive({
            'type': 'command_failed',
            'id': decoded['id'],
            'reason': target == null ? 'unknown_device' : 'offline',
          });
        }
      case 'clock':
        // A server from before dated commands has no clock to compare.
        if (_hub.clock case final clock?) {
          final now = clock();
          receive({
            'type': 'clock',
            't': decoded['t'],
            'now': now.millisecondsSinceEpoch,
            // A server from before says it only to the millisecond.
            if (!_hub.clockInMilliseconds) 'now_us': now.microsecondsSinceEpoch,
          });
        }
      case 'party_start':
        _hub.tellParty(
          FakeDeviceHub.partyView(
            id: 'party-mine',
            code: 'ABC234',
            hostName: 'admin',
            hostDevice: FakeDeviceHub.thisDevice,
            mode: decoded['mode'] as String,
          ),
        );
      case 'party_mode':
        if (_hub.party case final party?) {
          _hub.tellParty({...party, 'mode': decoded['mode']});
        }
      case 'party_end':
        if (_hub.party case final party?) {
          _hub.endParty(party['id'] as String, 'ended');
        }
      case 'party_share':
        // Only the host's device, which this is when it hosts.
        if (_hub.party case final party?
            when (party['host'] as Map)['device_id'] ==
                FakeDeviceHub.thisDevice) {
          _hub.tellParty({
            ...party,
            'link':
                party['link'] ??
                {
                  'url': 'https://music.example.org/s/partylinktoken0000000',
                  'guests': 0,
                },
          });
        } else {
          receive({'type': 'party_refused', 'reason': 'not_host'});
        }
      case 'party_unshare':
        if (_hub.party case final party?) {
          _hub.tellParty({...party, 'link': null});
        }
      case 'party_join':
        final code = '${decoded['code']}'
            .replaceAll(RegExp('[^A-Za-z0-9]'), '')
            .toUpperCase();
        final found = _hub.hosted
            .where((party) => party['code'] == code)
            .firstOrNull;
        if (found == null) {
          receive({'type': 'party_refused', 'reason': 'no_party'});
          return;
        }
        _hub.tellParty({
          ...found,
          'people': [
            ...found['people'] as List<dynamic>,
            {
              ...FakeDeviceHub.partyPerson('admin'),
              'account_id': _hub._server.accounts['admin']!.id,
            },
          ],
        });
      case 'party_leave':
        // The party goes on without it.
        if (_hub.party case final party?) {
          _hub.party = null;
          receive({
            'type': 'party_ended',
            'party': party['id'],
            'reason': 'left',
          });
        }
    }
  }

  @override
  int? get closeCode => _closeCode;

  /// The server ends the connection, with [code] if given.
  void drop({int? code}) {
    if (_closed) return;
    _closeCode = code;
    _closed = true;
    unawaited(_frames.close());
    if (identical(_hub.channel, this)) _hub.channel = null;
  }

  @override
  Future<void> close() async => drop();
}

/// Levels as the server sends them: [frames] frames of [bands] bands, each
/// [frameMs] long, every value [value] of its frame and band (0 to 255).
Uint8List levelsBytes({
  required int frames,
  int bands = 16,
  int frameMs = 50,
  int Function(int frame, int band)? value,
}) {
  final bytes = Uint8List(12 + frames * bands);
  bytes.setAll(0, ascii.encode('MLVL'));
  bytes[4] = 1;
  bytes[5] = bands;
  ByteData.sublistView(bytes)
    ..setUint16(6, frameMs, Endian.little)
    ..setUint32(8, frames, Endian.little);
  for (var frame = 0; frame < frames; frame++) {
    for (var band = 0; band < bands; band++) {
      bytes[12 + frame * bands + band] = value?.call(frame, band) ?? 200;
    }
  }
  return bytes;
}

/// Levels of the richer kind as the server sends them: [frames] frames of
/// [bands] bands, each [frameMs] long, every value [value] of its frame and
/// band (255 for full scale, each step down 0.375 dB quieter), each sent as
/// its difference from the frame before.
Uint8List richLevelsBytes({
  required int frames,
  int bands = 32,
  int frameMs = 20,
  int Function(int frame, int band)? value,
}) {
  final bytes = Uint8List(12 + frames * bands);
  bytes.setAll(0, ascii.encode('MLVL'));
  bytes[4] = 2;
  bytes[5] = bands;
  ByteData.sublistView(bytes)
    ..setUint16(6, frameMs, Endian.little)
    ..setUint32(8, frames, Endian.little);
  for (var frame = 0; frame < frames; frame++) {
    for (var band = 0; band < bands; band++) {
      final now = value?.call(frame, band) ?? 200;
      final before = frame == 0 ? 0 : value?.call(frame - 1, band) ?? 200;
      bytes[12 + frame * bands + band] = (now - before) & 0xFF;
    }
  }
  return bytes;
}

/// Stands in for what tells the app that the device's network changed:
/// [change] says it did. Listened to only while the app is offline.
class FakeNetwork {
  final _changes = StreamController<void>.broadcast();

  /// How many are listening now.
  int listeners = 0;

  /// Says that the device's network changed.
  void change() => _changes.add(null);

  Stream<void> changes() {
    late final StreamController<void> one;
    StreamSubscription<void>? relay;
    one = StreamController<void>(
      onListen: () {
        listeners++;
        relay = _changes.stream.listen(one.add);
      },
      onCancel: () {
        listeners--;
        return relay?.cancel();
      },
    );
    return one.stream;
  }
}

/// Lets the app call off a request as a real client does, noting each one
/// called off before it was answered in [calledOff]: a [MockClient] alone
/// answers it all the same.
class _CallingOff extends http.BaseClient {
  _CallingOff(this._client, this.calledOff);

  final http.Client _client;
  final List<Uri> calledOff;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final answer = _client.send(request);
    if (request case http.Abortable(:final abortTrigger?)) {
      return _either(request.url, answer, abortTrigger);
    }
    return answer;
  }

  Future<http.StreamedResponse> _either(
    Uri url,
    Future<http.StreamedResponse> answer,
    Future<void> trigger,
  ) {
    final done = Completer<http.StreamedResponse>();
    answer.then(
      (response) {
        if (!done.isCompleted) done.complete(response);
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    trigger.then((_) {
      if (done.isCompleted) return;
      calledOff.add(url);
      done.completeError(http.RequestAbortedException(url));
    });
    return done.future;
  }
}
