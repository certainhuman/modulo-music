import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/collection_models.dart';
import 'package:modulo/server/models.dart';

/// A failure talking to the server, with a message fit to show to a person.
class ServerException implements Exception {
  const ServerException(this.message, {this.code, this.status});

  final String message;

  /// The server's code for the failure, such as `invalid_credentials`, when
  /// it gave one.
  final String? code;

  /// The HTTP status of the answer, when there was one.
  final int? status;

  /// Whether the same request may well be taken if made again later: the
  /// server, or a proxy in front of it, failed or was busy, or something
  /// other than the server answered, rather than the server refusing it.
  bool get temporary => switch (status) {
    null => false,
    final status =>
      status >= 500 || status == 408 || status == 429 || code == null,
  };

  @override
  String toString() => message;
}

/// The server no longer accepts this app's sign-in, for instance because the
/// account was deleted or its password changed on another device.
class SignedOutException extends ServerException {
  const SignedOutException()
    : super('You have been signed out. Sign in again to continue.');
}

/// The server could not be reached at all, as opposed to answering with an
/// error. This is what being offline looks like, and the one failure the
/// app can work around with what it has saved.
///
/// Something other than the server answering for it counts too: a proxy's
/// page in place of the server's, such as Cloudflare's when the server
/// behind it is down, or a network's sign-in page.
class ServerUnreachableException extends ServerException {
  const ServerUnreachableException(
    super.message, {
    super.status,
    this.timedOut = false,
  });

  /// Whether the server only took too long, which a server that is up
  /// does now and then, rather than plainly not being there.
  final bool timedOut;
}

/// A request the app called off before the server answered, as a search
/// no longer wanted. The server was reached, and stops on being dropped.
class RequestCalledOffException extends ServerException {
  const RequestCalledOffException() : super('The request was called off.');
}

/// Whether an answer with [status], [contentType] and [body] is something
/// other than the Modulo server speaking: a failure without the server's
/// own words (502, 503, 504 and Cloudflare's 520 to 530 among them), or a
/// web page, which the server never sends where the app asks it something.
/// The server's own errors, a 500 among them, carry a code and a message.
bool isStandIn(int status, String? contentType, List<int> body) {
  if (_isPage(contentType, body)) return true;
  if (status < 500) return false;
  try {
    final error = (jsonDecode(utf8.decode(body)) as Json)['error'];
    return !(error is Json && error['code'] is String);
  } on FormatException {
    return true;
  } on TypeError {
    // JSON, but not shaped like the server's errors.
    return true;
  }
}

/// Whether [body] is a web page, as its type says or, without one, as it
/// starts.
bool _isPage(String? contentType, List<int> body) {
  if (contentType != null) return contentType.startsWith('text/html');
  for (final byte in body.take(64)) {
    // Space, tab, carriage return, line feed.
    if (byte == 0x20 || byte == 0x09 || byte == 0x0d || byte == 0x0a) {
      continue;
    }
    return byte == 0x3c; // "<"
  }
  return false;
}

/// The server is still working out how loud a track's audio is from moment
/// to moment: asked again in a few seconds, it may know.
class LevelsPendingException extends ServerException {
  const LevelsPendingException(super.message, {this.soFar})
    : super(code: 'levels_pending');

  /// Meanwhile, as `Levels.fromBytes` reads them, those of what has arrived
  /// of a song still downloading, if they were asked for and there are any.
  final Uint8List? soFar;
}

/// A picture, and whom its license asks to be credited, if anyone.
typedef Picture = ({Uint8List bytes, String? credit});

/// Client for the Modulo server's HTTP API.
class ServerApi {
  ServerApi({
    required this.baseUrl,
    required this._client,
    this._token,
    this._onSignedOut,
    this._onUnreachable,
    this._onWrite,
  });

  /// The server's address, e.g. `http://192.168.1.10:4650`. It may include a
  /// path when the server sits behind a reverse proxy.
  final Uri baseUrl;
  final http.Client _client;

  /// Proof of being signed in. `null` for the few calls made before that.
  final String? _token;

  /// Called when the server rejects [_token].
  final void Function()? _onSignedOut;

  /// Called when the server cannot be reached, with what is thrown.
  final void Function(ServerUnreachableException error)? _onUnreachable;

  /// Called as the server is asked to change something, and again once it
  /// has answered or failed to: what is read from it between the two may
  /// be from before the change, or after.
  final void Function()? _onWrite;

  /// Tells [_onUnreachable] of [error], and returns it to be thrown.
  ServerUnreachableException _unreachable(ServerUnreachableException error) {
    _onUnreachable?.call(error);
    return error;
  }

  ServerUnreachableException _tooSlow() => _unreachable(
    ServerUnreachableException(
      'The server at $baseUrl did not answer in time.',
      timedOut: true,
    ),
  );

  ServerUnreachableException _notThere() => _unreachable(
    ServerUnreachableException('Could not reach the server at $baseUrl.'),
  );

  /// What a stand-in's answer with [status] (see [isStandIn]) is taken
  /// for.
  ServerUnreachableException _standIn(int status) => _unreachable(
    status >= 500
        ? ServerUnreachableException(
            // Cloudflare, say, which puts its own page in place of a 502 or
            // 504, or says the server could not be reached.
            'The server, or a proxy in front of it, failed without saying '
            'why (HTTP $status).',
            status: status,
          )
        : ServerUnreachableException(
            '$baseUrl answered, but not like a Modulo server (HTTP $status).',
            status: status,
          ),
  );

  static const _timeout = Duration(seconds: 10);

  /// The header that names the app as the sender of a request.
  static const clientHeader = 'X-Modulo-Client';

  /// For requests the server answers only after asking MusicBrainz, which
  /// allows one question a second and on a busy day has to be asked several
  /// times.
  static const _musicBrainzTimeout = Duration(seconds: 45);

  /// The server runs yt-dlp and ffmpeg to say which they are, and gives
  /// each 15 seconds.
  static const _toolsTimeout = Duration(seconds: 40);

  /// The server counts what is in its folders, which on a busy disk takes
  /// a while. Giving up sooner would look like being offline.
  static const _storageTimeout = Duration(seconds: 90);

  /// Reading a link's page takes the server a few seconds, a long playlist
  /// longer.
  static const _linkTimeout = Duration(seconds: 100);

  /// How long the server is given to take a piece of an import: a thousand
  /// rows written at once, on a server that may be busy with the rest.
  static const _importTimeout = Duration(seconds: 60);

  /// To say what YouTube Music has of an artist's, the server may search it
  /// a few times, read the artist's page there, and ask MusicBrainz.
  static const _youtubeMusicTimeout = Duration(seconds: 60);

  /// The most albums the server returns for one request.
  static const _pageSize = 500;

  /// Parses what a person typed as a server address. Returns `null` unless
  /// it is an http or https URL with a host.
  static Uri? parseBaseUrl(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    // Rebuilt rather than copied, to drop any query or fragment.
    return Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo.isEmpty ? null : uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    );
  }

  /// Headers that prove the app is signed in, for requests made outside this
  /// class, such as the audio player fetching a stream. Empty in a web
  /// browser, which sends its cookie by itself.
  Map<String, String> get authHeaders => {
    if (_token case final token?) 'Authorization': 'Bearer $token',
  };

  /// How the server is. Given [timeout] when it is asked only to learn
  /// whether it is there.
  Future<ServerHealth> health({Duration timeout = _timeout}) async =>
      ServerHealth.fromJson(await _get(['health'], timeout: timeout));

  // --- Signing in ----------------------------------------------------------

  /// Whether the server still has no accounts and wants its first one made.
  Future<bool> needsSetup() async =>
      (await _get(['api', 'v1', 'setup']))['needs_setup'] as bool;

  /// Creates the server's first account, an administrator, and signs in.
  ///
  /// With [cookie], as in a web browser, the server signs the browser in
  /// with a cookie of its own and keeps the token out of the answer.
  Future<SignedIn> setUp({
    required String username,
    required String password,
    required String deviceName,
    bool cookie = false,
  }) async => SignedIn.fromJson(
    await _post(
      ['api', 'v1', 'setup'],
      {
        'username': username,
        'password': password,
        'device_name': deviceName,
        if (cookie) 'cookie': true,
      },
    ),
  );

  /// With [cookie], as in a web browser, the server signs the browser in
  /// with a cookie of its own and keeps the token out of the answer.
  Future<SignedIn> signIn({
    required String username,
    required String password,
    required String deviceName,
    bool cookie = false,
  }) async => SignedIn.fromJson(
    await _post(
      ['api', 'v1', 'auth', 'sign-in'],
      {
        'username': username,
        'password': password,
        'device_name': deviceName,
        if (cookie) 'cookie': true,
      },
    ),
  );

  /// The account this app is signed in as.
  Future<User> me() async =>
      User.fromJson(await _get(['api', 'v1', 'auth', 'me']));

  Future<void> signOut() => _post(['api', 'v1', 'auth', 'sign-out'], null);

  /// Tells the server about plays, and songs left before they counted as
  /// one ([skips]), possibly made a while ago. A play sent again is the
  /// same play: the server keeps the most it was told of it.
  ///
  /// Says whether the server keeps more of a play than that it happened.
  /// One that does not takes the plays, once each, and ignores the rest.
  Future<bool> recordPlays(
    List<Json> plays, {
    List<Json> skips = const [],
  }) async {
    final answer = await _post(
      ['api', 'v1', 'plays'],
      {'plays': plays, if (skips.isNotEmpty) 'skips': skips},
    );
    // Only a server that keeps skips says how many it took.
    return answer.containsKey('skips');
  }

  // --- Bringing in another service's export --------------------------------

  /// Begins an import of [service]'s export (`spotify`, `apple_music` or
  /// `youtube_music`), and answers its ID.
  Future<String> startImport(String service) async {
    final answer = await _post(
      ['api', 'v1', 'me', 'imports'],
      {'service': service},
    );
    return answer['id'] as String;
  }

  /// Sends some of an import's listens, at most 1,000 at a time. Answers
  /// how many were new: one sent twice is kept once.
  Future<int> sendImportPlays(String id, List<Json> plays) async {
    final answer = await _post(
      ['api', 'v1', 'me', 'imports', id, 'plays'],
      {'plays': plays},
      timeout: _importTimeout,
    );
    return (answer['taken'] as num?)?.toInt() ?? 0;
  }

  /// Sends pieces of an import's lists: each names its list by `key` and
  /// says where in it the piece begins. A piece sent twice changes nothing.
  Future<int> sendImportLists(String id, List<Json> pieces) async {
    final answer = await _post(
      ['api', 'v1', 'me', 'imports', id, 'lists'],
      {'lists': pieces},
      timeout: _importTimeout,
    );
    return (answer['taken'] as num?)?.toInt() ?? 0;
  }

  /// Says everything of an import has been sent. The server finds its
  /// songs in the background from then on.
  Future<void> finishImport(String id) =>
      _post(['api', 'v1', 'me', 'imports', id, 'finish'], null);

  /// What the signed-in person has brought in, newest first.
  Future<List<Import>> imports() async {
    final answer = await _get(['api', 'v1', 'me', 'imports']);
    return [
      for (final item in answer['items'] as List<dynamic>? ?? const [])
        Import.fromJson(item as Json),
    ];
  }

  /// What the server could not find of an import: of one of its lists, or
  /// of all the songs it names.
  Future<List<MissingImport>> missingOfImport(
    String id, {
    String? list,
    int limit = 200,
  }) async {
    final answer = await _get(
      ['api', 'v1', 'me', 'imports', id, 'missing'],
      query: {'list': ?list, 'limit': '$limit'},
    );
    return [
      for (final item in answer['items'] as List<dynamic>? ?? const [])
        MissingImport.fromJson(item as Json),
    ];
  }

  /// Removes an import and the listens it brought. The playlists,
  /// favorites, albums and follows it made stay: they are the person's own.
  Future<void> removeImport(String id) =>
      _send('DELETE', ['api', 'v1', 'me', 'imports', id]);

  /// How often the signed-in person played a track, and when first and
  /// last.
  Future<Plays> trackHeard(String trackId) async => Plays.fromJson(
    await _get(['api', 'v1', 'catalog', 'tracks', trackId, 'heard']),
  );

  /// The same of an album's songs, together and each.
  Future<AlbumPlays> albumHeard(String albumId) async => AlbumPlays.fromJson(
    await _get(['api', 'v1', 'catalog', 'albums', albumId, 'heard']),
  );

  /// The same of an artist's songs, with the person's most played of them.
  Future<ArtistPlays> artistHeard(String artistId) async =>
      ArtistPlays.fromJson(
        await _get(['api', 'v1', 'catalog', 'artists', artistId, 'heard']),
      );

  /// What the signed-in person listened to over [window], `4w` or `6m`,
  /// by their own days: [utcOffset] is how far this device's clock is from
  /// UTC, for plays that do not say theirs.
  Future<Listening> listening(
    String window, {
    required Duration utcOffset,
  }) async => Listening.fromJson(
    await _get(
      ['api', 'v1', 'me', 'listening'],
      query: {'window': window, 'utc_offset_min': '${utcOffset.inMinutes}'},
    ),
  );

  /// What one bar of that holds: the [days] from [from], given as
  /// `YYYY-MM-DD`. `null` where the server's answer names no day.
  Future<ListeningSpan?> listeningSpan(
    String from, {
    int days = 1,
    required Duration utcOffset,
  }) async => ListeningSpan.fromJson(
    await _get(
      ['api', 'v1', 'me', 'listening', 'days', from],
      query: {'days': '$days', 'utc_offset_min': '${utcOffset.inMinutes}'},
    ),
  );

  /// The years the signed-in person can look back at, newest first: each
  /// that is over, by a clock [utcOffset] from UTC, and has plays enough.
  Future<List<YearOf>> years({required Duration utcOffset}) async {
    final answer = await _get(
      ['api', 'v1', 'me', 'years'],
      query: {'utc_offset_min': '${utcOffset.inMinutes}'},
    );
    return [
      for (final item in answer['items'] as List<dynamic>? ?? const [])
        if (item is Json) ?YearOf.fromJson(item),
    ];
  }

  /// The look back at one of those years. `null` for a year that is not
  /// over, or has too little in it.
  Future<YearSummary?> year(int year, {required Duration utcOffset}) async {
    try {
      return YearSummary.fromJson(
        await _get(
          ['api', 'v1', 'me', 'years', '$year'],
          query: {'utc_offset_min': '${utcOffset.inMinutes}'},
        ),
      );
    } on ServerException catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
  }

  /// Notes that the year's look back has been opened.
  Future<void> markYearSeen(int year, {required Duration utcOffset}) => _send(
    'PUT',
    ['api', 'v1', 'me', 'years', '$year', 'seen'],
    query: {'utc_offset_min': '${utcOffset.inMinutes}'},
  );

  /// Makes the year's playlist, or answers the one made of it already.
  Future<Playlist> makeYearPlaylist(
    int year, {
    required Duration utcOffset,
  }) async {
    final answer = await _send(
      'POST',
      ['api', 'v1', 'me', 'years', '$year', 'playlist'],
      query: {'utc_offset_min': '${utcOffset.inMinutes}'},
    );
    return Playlist.fromJson(answer['playlist'] as Json);
  }

  /// What the signed-in person played most lately, newest first.
  Future<List<RecentPlay>> recentPlays({int limit = 50}) async {
    final answer = await _get(
      ['api', 'v1', 'plays', 'recent'],
      query: {'limit': '$limit'},
    );
    return [
      for (final item in answer['items'] as List<dynamic>? ?? const [])
        RecentPlay.fromJson(item as Json),
    ];
  }

  /// Changes the signed-in account's password. The server signs it out on
  /// every other device.
  Future<void> changePassword({
    required String current,
    required String replacement,
  }) => _post(
    ['api', 'v1', 'auth', 'password'],
    {'current_password': current, 'new_password': replacement},
  );

  /// Renames this device, as the account's other devices see it. Returns
  /// the name as the server tidied it.
  Future<String> renameDevice(String name) async {
    final renamed = await _send(
      'PUT',
      ['api', 'v1', 'devices', 'this'],
      body: {'name': name},
    );
    return renamed['name'] as String? ?? name;
  }

  /// Takes another of the account's devices, one that is offline, off its
  /// list until it connects again. It stays signed in.
  Future<void> removeDevice(String id) =>
      _send('DELETE', ['api', 'v1', 'devices', id]);

  // --- Accounts (administrators only) --------------------------------------

  Future<List<ManagedAccount>> accounts() async {
    final body = await _get(['api', 'v1', 'users']);
    return [
      for (final item in body['items'] as List<dynamic>)
        ManagedAccount.fromJson(item as Json),
    ];
  }

  /// Makes an account an administrator or no longer one, and disables or
  /// enables it; what is left out stays as it is.
  Future<ManagedAccount> changeAccount(
    String id, {
    bool? isAdmin,
    bool? disabled,
  }) async => ManagedAccount.fromJson(
    await _send(
      'PATCH',
      ['api', 'v1', 'users', id],
      body: {'is_admin': ?isAdmin, 'disabled': ?disabled},
    ),
  );

  /// Gives an account another username, one's own among them. It stays
  /// signed in everywhere.
  Future<ManagedAccount> renameAccount(String id, String username) async =>
      ManagedAccount.fromJson(
        await _send(
          'PUT',
          ['api', 'v1', 'users', id, 'username'],
          body: {'username': username},
        ),
      );

  /// Gives someone else's account a new password. The server signs it out
  /// everywhere.
  Future<void> resetPassword(String id, String password) =>
      _post(['api', 'v1', 'users', id, 'password'], {'new_password': password});

  Future<User> createUser({
    required String username,
    required String password,
    required bool isAdmin,
  }) async => User.fromJson(
    await _post(
      ['api', 'v1', 'users'],
      {'username': username, 'password': password, 'is_admin': isAdmin},
    ),
  );

  Future<void> deleteUser(String id) =>
      _send('DELETE', ['api', 'v1', 'users', id]);

  // --- The server itself (administrators only) -----------------------------

  Future<ServerStatus> adminStatus() async =>
      ServerStatus.fromJson(await _getAdmin('status'));

  /// The programs the server runs. With [refresh] it runs them now to find
  /// out, rather than saying what it found lately.
  Future<ServerTools> adminTools({bool refresh = false}) async =>
      ServerTools.fromJson(
        await _getAdmin(
          'tools',
          query: refresh ? {'refresh': 'true'} : null,
          timeout: _toolsTimeout,
        ),
      );

  Future<ServerStorage> adminStorage() async => ServerStorage.fromJson(
    await _getAdmin('storage', timeout: _storageTimeout),
  );

  Future<List<FetchFailure>> adminFailures() async {
    final body = await _getAdmin('failures');
    return [
      for (final item in body['items'] as List<dynamic>)
        FetchFailure.fromJson(item as Json),
    ];
  }

  /// Asks what Administration shows as [what]. A server from before it
  /// says there is no such address, which would not tell anyone what to do.
  Future<Json> _getAdmin(
    String what, {
    Map<String, String>? query,
    Duration timeout = _timeout,
  }) async {
    try {
      return await _get(
        ['api', 'v1', 'admin', what],
        query: query,
        timeout: timeout,
      );
    } on ServerException catch (error) {
      if (error.code != 'not_found') rethrow;
      throw const ServerException(
        'This server is older than the app. Update it to see this.',
        code: 'not_found',
      );
    }
  }

  /// Who outside services are told to contact about the server.
  Future<ServerContact> contact() async =>
      ServerContact.fromJson(await _getAdmin('contact'));

  /// Sets the contact: `null` or empty text clears it, and MODULO_CONTACT
  /// is sent again where it is set.
  Future<ServerContact> setContact(String? contact) async =>
      ServerContact.fromJson(
        await _send(
          'PUT',
          ['api', 'v1', 'admin', 'contact'],
          body: {'contact': contact},
        ),
      );

  /// How much room what the server caches may take, and for how long.
  Future<ServerLimits> limits() async =>
      ServerLimits.fromJson(await _getAdmin('limits'));

  /// Sets all four limits at once.
  Future<ServerLimits> setLimits(ServerLimits limits) async =>
      ServerLimits.fromJson(
        await _send('PUT', [
          'api',
          'v1',
          'admin',
          'limits',
        ], body: limits.toJson()),
      );

  /// Starts a scan of the music folder, unless one is running.
  Future<void> startScan() => _post(['api', 'v1', 'library', 'scan'], null);

  // --- Sources of audio (administrators only) ------------------------------

  Future<List<SourceInfo>> sources() async {
    final body = await _get(['api', 'v1', 'admin', 'sources']);
    return [
      for (final item in body['items'] as List<dynamic>)
        SourceInfo.fromJson(item as Json),
    ];
  }

  /// Turns a source on or off, or changes its settings: a string sets one,
  /// `null` clears it, and settings left out stay as they are.
  Future<void> updateSource(
    String key, {
    bool? enabled,
    Map<String, Object?>? settings,
  }) => _send(
    'PUT',
    ['api', 'v1', 'admin', 'sources', key],
    body: {'enabled': ?enabled, 'settings': ?settings},
  );

  Future<void> reorderSources(List<String> keys) => _send(
    'PUT',
    ['api', 'v1', 'admin', 'sources', 'order'],
    body: {'keys': keys},
  );

  Future<SourceCheck> checkSource(String key) async => SourceCheck.fromJson(
    await _post(['api', 'v1', 'admin', 'sources', key, 'check'], null),
  );

  // --- Where metadata comes from (administrators only) ---------------------

  Future<List<MetadataService>> metadataServices() async {
    final body = await _getAdmin('metadata');
    return [
      for (final item in body['items'] as List<dynamic>)
        MetadataService.fromJson(item as Json),
    ];
  }

  /// Turns a service on or off, or changes its settings: a string sets one,
  /// `null` clears it, and settings left out stay as they are.
  Future<void> updateMetadataService(
    String key, {
    bool? enabled,
    Map<String, Object?>? settings,
  }) => _send(
    'PUT',
    ['api', 'v1', 'admin', 'metadata', key],
    body: {'enabled': ?enabled, 'settings': ?settings},
  );

  Future<SourceCheck> checkMetadataService(String key) async =>
      SourceCheck.fromJson(
        await _post(['api', 'v1', 'admin', 'metadata', key, 'check'], null),
      );

  // --- Your library --------------------------------------------------------

  /// The signed-in person's albums, most recently added first, as the
  /// server sent them, to be read back with [parseAlbums].
  Future<Json> myAlbumsDocument() => _get(['api', 'v1', 'me', 'albums']);

  /// The songs on the signed-in person's albums, as the server sent them.
  Future<Json> mySongsDocument() => _get(['api', 'v1', 'me', 'songs']);

  /// Some of the songs on the signed-in person's albums, as the server sent
  /// them: those with every one of [words] in their title, artist or album,
  /// ordered by [order] (`added`, `title`, `artist`, `album`, or `plays`
  /// where [Capabilities.topSongs]), from
  /// [offset] on.
  Future<Json> songPageDocument({
    String words = '',
    String order = 'added',
    int offset = 0,
    int limit = 100,
  }) => _get(
    ['api', 'v1', 'me', 'songs', 'page'],
    query: {
      if (words.isNotEmpty) 'q': words,
      'order': order,
      'offset': '$offset',
      'limit': '$limit',
    },
  );

  /// The artists in the signed-in person's library, as the server sent them.
  Future<Json> myArtistsDocument() => _get(['api', 'v1', 'me', 'artists']);

  static List<SavedSong> parseSongs(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      SavedSong.fromJson(item as Json),
  ];

  static List<LibraryArtist> parseArtists(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      LibraryArtist.fromJson(item as Json),
  ];

  /// Puts an album the catalog has into the library. Doing so twice is the
  /// same as once.
  Future<void> saveAlbum(String albumId) =>
      _send('PUT', ['api', 'v1', 'me', 'albums', albumId]);

  /// Takes an album out of the library. The catalog keeps it.
  Future<void> removeAlbum(String albumId) =>
      _send('DELETE', ['api', 'v1', 'me', 'albums', albumId]);

  /// Follows an artist the catalog has.
  Future<void> follow(String artistId) =>
      _send('PUT', ['api', 'v1', 'me', 'artists', artistId]);

  /// Follows an artist by their MusicBrainz ID, whether or not the catalog
  /// has them yet. Returns their ID in the catalog.
  Future<String> followMusicBrainz(String musicbrainzId) async =>
      (await _send(
            'POST',
            ['api', 'v1', 'me', 'artists'],
            body: {'musicbrainz_id': musicbrainzId},
            timeout: _musicBrainzTimeout,
          ))['id']
          as String;

  Future<void> unfollow(String artistId) =>
      _send('DELETE', ['api', 'v1', 'me', 'artists', artistId]);

  /// What the signed-in person has pinned to the sidebar, in order, as the
  /// server sent it.
  Future<Json> pinsDocument() => _get(['api', 'v1', 'me', 'pins']);

  /// Pins [pins], in their order, in place of what was pinned.
  Future<void> setPins(List<Json> pins) =>
      _send('PUT', ['api', 'v1', 'me', 'pins'], body: {'items': pins});

  // --- Catalog -------------------------------------------------------------

  /// Every album in the catalog, ordered by title.
  Future<List<Album>> albums() async => parseAlbums(await albumsDocument());

  Future<AlbumDetail> album(String id) async =>
      AlbumDetail.fromJson(await albumDocument(id));

  /// The album list as the server sent it, with every page merged into one
  /// `{"items": [...]}` document. Kept in this form so it can be saved for
  /// offline use and read back with [parseAlbums].
  Future<Json> albumsDocument() async {
    final items = <dynamic>[];
    while (true) {
      final page = await _get(
        ['api', 'v1', 'catalog', 'albums'],
        query: {'limit': '$_pageSize', 'offset': '${items.length}'},
      );
      final pageItems = page['items'] as List<dynamic>;
      items.addAll(pageItems);
      if (pageItems.length < _pageSize) return {'items': items};
    }
  }

  /// One album with its tracks, as the server sent it.
  Future<Json> albumDocument(String id) =>
      _get(['api', 'v1', 'catalog', 'albums', id]);

  static List<Album> parseAlbums(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      Album.fromJson(item as Json),
  ];

  /// Where the cover of a catalog album is, [size] pixels wide or more.
  Uri albumArtUrl(String albumId, int size) => _url(
    ['api', 'v1', 'catalog', 'albums', albumId, 'art'],
    query: {'size': '$size'},
  );

  /// Where the cover of a MusicBrainz release group is.
  Uri releaseGroupArtUrl(String musicbrainzId, int size) => _url(
    ['api', 'v1', 'art', 'release-groups', musicbrainzId],
    query: {'size': '$size'},
  );

  /// Where a picture on one of the music sites links lead to is, through
  /// the server: a YouTube Music song's in search results.
  Uri remoteArtUrl(String address) =>
      _url(['api', 'v1', 'art', 'remote'], query: {'url': address});

  /// Where a photo of a MusicBrainz artist is.
  Uri artistArtUrl(String musicbrainzId, int size) => _url(
    ['api', 'v1', 'art', 'artists', musicbrainzId],
    query: {'size': '$size'},
  );

  /// The picture at [url], with whom to credit for it, or `null` if the
  /// server has none. Throws if the server cannot be reached, or could not
  /// get it just now.
  Future<Picture?> picture(Uri url) async {
    final http.Response response;
    try {
      response = await _client
          .get(url, headers: authHeaders)
          .timeout(_pictureTimeout);
    } on TimeoutException {
      throw _unreachable(
        const ServerUnreachableException(
          'The picture took too long.',
          timedOut: true,
        ),
      );
    } on http.ClientException {
      throw _notThere();
    }
    // A picture is never a web page, and the server says why it has none
    // in JSON.
    if (response.statusCode != 404 &&
        isStandIn(
          response.statusCode,
          response.headers['content-type'],
          response.bodyBytes,
        )) {
      throw _standIn(response.statusCode);
    }
    return switch (response.statusCode) {
      200 => (
        bytes: response.bodyBytes,
        credit: switch (response.headers['x-modulo-credit']) {
          final credit? when credit.isNotEmpty => Uri.decodeComponent(credit),
          _ => null,
        },
      ),
      404 => null,
      final status => throw ServerException(
        'The server could not send the picture (HTTP $status).',
      ),
    };
  }

  /// The server may have to fetch a picture before it can send it.
  static const _pictureTimeout = Duration(seconds: 30);

  /// Where a track's audio streams from: its best rendition, or the one
  /// named. The request must carry [authHeaders].
  ///
  /// Played by [radio], the server keeps no copy of a track it streams from
  /// a source unless someone wants it.
  Uri streamUrl(String trackId, {String? rendition, bool radio = false}) {
    final query = {'rendition': ?rendition, if (radio) 'radio': 'true'};
    return _url(
      ['api', 'v1', 'catalog', 'tracks', trackId, 'stream'],
      // No query at all without one: an empty one still adds a "?".
      query: query.isEmpty ? null : query,
    );
  }

  /// A track's lyrics as the server sent them, or `null` if it found none.
  Future<Json?> lyricsDocument(String trackId) async {
    try {
      return await _get([
        'api',
        'v1',
        'catalog',
        'tracks',
        trackId,
        'lyrics',
      ], timeout: _lyricsTimeout);
    } on ServerException catch (error) {
      if (error.code == 'no_lyrics') return null;
      rethrow;
    }
  }

  /// The server may look lyrics up online before it answers.
  static const _lyricsTimeout = Duration(seconds: 45);

  /// How loud each band of a track's audio is from moment to moment, as the
  /// server sends it (see `Levels.fromBytes`): of [rendition], or of the
  /// audio the track streams from when none is named. `null` when there can
  /// be none. Throws [LevelsPendingException] while the server works them
  /// out, which for a song streamed from a source takes a few seconds: with
  /// [soFar], it holds those of what has arrived of the song meanwhile, if
  /// there are any.
  ///
  /// Asked for in the richer format; a server made before it sends the one
  /// it has, which is read as well.
  Future<Uint8List?> levels(
    String trackId, {
    String? rendition,
    bool soFar = false,
  }) async {
    final url = _url(
      ['api', 'v1', 'catalog', 'tracks', trackId, 'levels'],
      // `Levels.richFormat`.
      query: {
        'rendition': ?rendition,
        'format': '2',
        if (soFar) 'partial': 'true',
      },
    );
    final http.Response response;
    try {
      response = await _client
          .get(
            url,
            headers: {...authHeaders, clientHeader: kIsWeb ? 'web' : 'app'},
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw _tooSlow();
    } on http.ClientException {
      throw _notThere();
    }
    if (isStandIn(
      response.statusCode,
      response.headers['content-type'],
      response.bodyBytes,
    )) {
      throw _standIn(response.statusCode);
    }
    if (response.statusCode == 200) {
      if (response.headers['x-modulo-levels-partial'] == 'true') {
        throw LevelsPendingException(
          'Only some of the song has arrived yet.',
          soFar: response.bodyBytes,
        );
      }
      return response.bodyBytes;
    }

    String? code;
    String? message;
    try {
      final error =
          (jsonDecode(utf8.decode(response.bodyBytes)) as Json)['error'];
      if (error is Json) {
        code = error['code'] as String?;
        message = error['message'] as String?;
      }
    } on FormatException {
      // Not the server's words: a proxy's page, say.
    } on TypeError {
      // JSON, but not shaped like the server's errors.
    }
    if (response.statusCode == 401 && code == 'unauthorized') {
      _onSignedOut?.call();
      throw const SignedOutException();
    }
    final said = message == null
        ? 'The server could not send the levels (HTTP ${response.statusCode}).'
        : _sentence(message);
    return switch (code) {
      'no_levels' => null,
      'levels_pending' => throw LevelsPendingException(said),
      _ => throw ServerException(said, code: code),
    };
  }

  /// One track, with its renditions.
  Future<Track> track(String id) async =>
      Track.fromJson(await _get(['api', 'v1', 'catalog', 'tracks', id]));

  // --- Finding music to add ------------------------------------------------

  /// Searches MusicBrainz for albums. [text] can be a title, an artist, or
  /// both in any order.
  ///
  /// Each search can be called off by completing [callOff], which ends it
  /// with a [RequestCalledOffException] and stops the server asking for it.
  Future<SearchResults<AlbumSearchResult>> searchAlbums(
    String text, {
    Future<void>? callOff,
  }) async => SearchResults.fromJson(
    await _get(
      ['api', 'v1', 'metadata', 'albums'],
      query: {'q': text},
      timeout: _musicBrainzTimeout,
      callOff: callOff,
    ),
    AlbumSearchResult.fromJson,
  );

  /// Searches YouTube Music for playlists: MusicBrainz has none.
  Future<SearchResults<YoutubeMusicPlaylist>> searchPlaylists(
    String text, {
    Future<void>? callOff,
  }) async => SearchResults.fromJson(
    await _get(
      ['api', 'v1', 'metadata', 'playlists'],
      query: {'q': text},
      timeout: _musicBrainzTimeout,
      callOff: callOff,
    ),
    YoutubeMusicPlaylist.fromJson,
  );

  /// Searches MusicBrainz for artists by name.
  Future<SearchResults<ArtistSearchResult>> searchArtists(
    String text, {
    Future<void>? callOff,
  }) async => SearchResults.fromJson(
    await _get(
      ['api', 'v1', 'metadata', 'artists'],
      query: {'q': text},
      timeout: _musicBrainzTimeout,
      callOff: callOff,
    ),
    ArtistSearchResult.fromJson,
  );

  /// An artist's page, from MusicBrainz, with what the library has marked.
  Future<ArtistPage> artistPage(String musicbrainzId) async =>
      ArtistPage.fromJson(
        await _get([
          'api',
          'v1',
          'metadata',
          'artists',
          musicbrainzId,
        ], timeout: _musicBrainzTimeout),
      );

  /// The catalog artist [artistId]'s page from their page on YouTube Music.
  Future<ArtistOnYoutubeMusic> artistOnYoutubeMusic(String artistId) async =>
      ArtistOnYoutubeMusic.fromJson(
        await _get([
          'api',
          'v1',
          'catalog',
          'artists',
          artistId,
          'youtube-music',
        ], timeout: _youtubeMusicTimeout),
      );

  /// Searches MusicBrainz for songs. [text] and [callOff] are as for
  /// [searchAlbums].
  Future<SearchResults<TrackSearchResult>> searchTracks(
    String text, {
    Future<void>? callOff,
  }) async => SearchResults.fromJson(
    await _get(
      ['api', 'v1', 'metadata', 'tracks'],
      query: {'q': text},
      timeout: _musicBrainzTimeout,
      callOff: callOff,
    ),
    TrackSearchResult.fromJson,
  );

  /// What the page at a link to YouTube, YouTube Music, Bandcamp or
  /// SoundCloud has on it, as adding it would bring it in. The server reads
  /// the page, which takes a few seconds.
  Future<LinkPreview> previewLink(String url) async => LinkPreview.fromJson(
    await _post(
      ['api', 'v1', 'links', 'preview'],
      {'url': url},
      timeout: _linkTimeout,
    ),
  );

  /// Reads a catalog album again from wherever it came from: MusicBrainz,
  /// the music folder, or the page it was added from.
  Future<RefreshedAlbum> refreshAlbum(String albumId) async =>
      RefreshedAlbum.fromJson(
        await _post(
          ['api', 'v1', 'catalog', 'albums', albumId, 'refresh'],
          const {},
          timeout: _linkTimeout,
        ),
      );

  /// Adds what the page at a link has on it: to the library, with its
  /// audio fetched from the page, or with [library] false only to the
  /// catalog, to play it.
  Future<AddedFromLink> addLink(String url, {bool library = true}) async =>
      AddedFromLink.fromJson(
        await _post(
          ['api', 'v1', 'links'],
          {'url': url, 'library': library},
          timeout: _linkTimeout,
        ),
      );

  /// Brings the songs of a playlist at a link into the catalog, each as
  /// itself rather than as an album, and, unless [save] is false, saves
  /// them as a new playlist of the person's, named as the page names it.
  Future<AddedPlaylist> addPlaylistLink(String url, {bool save = true}) async =>
      AddedPlaylist.fromJson(
        await _post(
          ['api', 'v1', 'links', 'playlist'],
          {'url': url, 'save': save},
          timeout: _linkTimeout,
        ),
      );

  /// Adds an album to the library, with its artists and tracks, from a
  /// search result's `musicbrainzId`. Adding one that is already there
  /// refreshes it. This adds what the album is, not its audio.
  Future<Album> importAlbum(String musicbrainzId) async => Album.fromJson(
    await _send(
      'POST',
      ['api', 'v1', 'catalog', 'albums'],
      body: {'musicbrainz_id': musicbrainzId},
      timeout: _musicBrainzTimeout,
    ),
  );

  // --- Getting audio -------------------------------------------------------

  static List<String> _fetchPath(String albumId) => [
    'api',
    'v1',
    'catalog',
    'albums',
    albumId,
    'fetch',
  ];

  /// How the server's fetching of audio stands for an album.
  Future<AlbumFetch> albumFetch(String albumId) async =>
      AlbumFetch.fromJson(await _get(_fetchPath(albumId)));

  /// Asks the server to fetch audio for every track of the album that has
  /// none. It does so in the background; [albumFetch] says how it is going.
  /// Asking again while it is at it changes nothing.
  Future<AlbumFetch> requestAlbumFetch(String albumId) async =>
      AlbumFetch.fromJson(await _post(_fetchPath(albumId), null));

  static List<String> _playlistFetchPath(String playlistId) => [
    'api',
    'v1',
    'playlists',
    playlistId,
    'fetch',
  ];

  /// How the server's fetching of audio stands for a playlist's tracks, as
  /// [albumFetch] for an album's.
  Future<AlbumFetch> playlistFetch(String playlistId) async =>
      AlbumFetch.fromJson(await _get(_playlistFetchPath(playlistId)));

  /// Asks the server to fetch audio for every track of the playlist that
  /// has none, as [requestAlbumFetch] for an album's.
  Future<AlbumFetch> requestPlaylistFetch(String playlistId) async =>
      AlbumFetch.fromJson(await _post(_playlistFetchPath(playlistId), null));

  // --- Playing straight from a search ----------------------------------------

  /// Makes sure a recording can be played now, streaming it if the server
  /// has no audio for it. Throws, saying why, if it cannot. Nothing is
  /// added to the library.
  Future<void> ready(String musicbrainzId) async {
    await _get([
      'api',
      'v1',
      'listen',
      musicbrainzId,
      'ready',
    ], timeout: _musicBrainzTimeout);
  }

  /// Why the server would not send the audio at [url], as it says, or
  /// `null` if it sends it now or cannot be asked. That it cannot be asked
  /// is reported as any request's failure to reach it is.
  Future<String?> whyNotSent(Uri url) async {
    final http.Response response;
    try {
      response = await _client
          .get(url, headers: {...authHeaders, 'Range': 'bytes=0-0'})
          .timeout(_timeout);
    } on TimeoutException {
      _tooSlow();
      return null;
    } on http.ClientException {
      _notThere();
      return null;
    }
    if (response.statusCode < 400) return null;
    if (isStandIn(
      response.statusCode,
      response.headers['content-type'],
      response.bodyBytes,
    )) {
      _standIn(response.statusCode);
      return null;
    }
    try {
      final error =
          (jsonDecode(utf8.decode(response.bodyBytes)) as Json)['error'];
      final message = error is Json ? error['message'] : null;
      return message is String ? _sentence(message) : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// An album as adding it would bring it in, looked at without adding it.
  Future<AlbumPreview> albumPreview(String musicbrainzId) async =>
      AlbumPreview.fromJson(
        await _get([
          'api',
          'v1',
          'metadata',
          'albums',
          musicbrainzId,
        ], timeout: _musicBrainzTimeout),
      );

  /// What the server can do, as it sent it.
  Future<Json> capabilitiesDocument() => _get(['api', 'v1', 'capabilities']);

  /// The catalog track for a MusicBrainz recording, which the server adds as
  /// a song on its own if it has not got it.
  Future<Track> listen(String musicbrainzId) async => Track.fromJson(
    // As long as the rest that waits on MusicBrainz: the server asks it of
    // the recording, which can take a while when it is busy.
    await _post(
      ['api', 'v1', 'listen'],
      {'musicbrainz_id': musicbrainzId},
      timeout: _musicBrainzTimeout,
    ),
  );

  /// The catalog track for a song of a page at a link (a YouTube Music album,
  /// a playlist), the server adding it as a song on its own if it has none
  /// from where the song streams.
  Future<Track> listenLink(String page, String source) async => Track.fromJson(
    await _post(
      ['api', 'v1', 'listen', 'link'],
      {'page': page, 'source': source},
      timeout: _linkTimeout,
    ),
  );

  /// Where a song of a page at a link streams from. The server adds it as a
  /// song when it is asked for, and none of the page's others.
  Uri listenLinkUrl(String page, String source, {bool radio = false}) => _url(
    ['api', 'v1', 'listen', 'link', 'stream'],
    query: {'page': page, 'source': source, if (radio) 'radio': 'true'},
  );

  /// Where a recording streams from. The server adds it as a song when it
  /// is asked for. Played by [radio], the server keeps no copy of it unless
  /// someone wants it.
  Uri listenUrl(String musicbrainzId, {bool radio = false}) => _url([
    'api',
    'v1',
    'listen',
    musicbrainzId,
    'stream',
  ], query: radio ? const {'radio': 'true'} : null);

  /// The next [count] songs of a radio station built around [seed],
  /// leaving out [exclude]: catalog tracks or recordings already queued or
  /// played. Nothing is added to anyone's library.
  Future<List<RadioItem>> radio(
    Json seed, {
    List<String> exclude = const [],
    int count = 25,
  }) async {
    final body = await _send(
      'POST',
      ['api', 'v1', 'radio'],
      body: {'seed': seed, 'exclude': exclude, 'count': count},
      // ListenBrainz is asked, and can be slow.
      timeout: _musicBrainzTimeout,
    );
    return [
      for (final item in body['items'] as List<dynamic>)
        RadioItem.fromJson(item as Json),
    ];
  }

  /// The songs after a recording on the album [albumMusicbrainzId].
  Future<List<Upcoming>> upNext(
    String musicbrainzId,
    String albumMusicbrainzId,
  ) async {
    final body = await _get(
      ['api', 'v1', 'listen', musicbrainzId, 'next'],
      query: {'album': albumMusicbrainzId},
      timeout: _musicBrainzTimeout,
    );
    return [
      for (final item in body['items'] as List<dynamic>)
        Upcoming.fromJson(item as Json),
    ];
  }

  // --- Sharing playlists ----------------------------------------------------

  /// Everyone else on the server, to share playlists with.
  Future<List<Person>> people() async {
    final body = await _get(['api', 'v1', 'accounts']);
    return [
      for (final item in body['items'] as List<dynamic>)
        Person.fromJson(item as Json),
    ];
  }

  Future<List<PlaylistShare>> playlistShares(String playlistId) async {
    final body = await _get(['api', 'v1', 'playlists', playlistId, 'shares']);
    return [
      for (final item in body['items'] as List<dynamic>)
        PlaylistShare.fromJson(item as Json),
    ];
  }

  Future<void> sharePlaylist(
    String playlistId,
    String accountId, {
    required bool canEdit,
  }) => _send(
    'PUT',
    ['api', 'v1', 'playlists', playlistId, 'shares', accountId],
    body: {'can_edit': canEdit},
  );

  /// Stops sharing a playlist with someone, or, for the signed-in person's
  /// own account, stops seeing a playlist shared with them.
  Future<void> unsharePlaylist(String playlistId, String accountId) => _send(
    'DELETE',
    ['api', 'v1', 'playlists', playlistId, 'shares', accountId],
  );

  /// Makes a link anyone may open to [kind] [id], lasting [length]. Its
  /// [ShareLink.url] is given only now.
  Future<ShareLink> createShareLink(
    ShareKind kind,
    String id, {
    ShareLength length = ShareLength.week,
  }) async => ShareLink.fromJson(
    await _post(
      ['api', 'v1', 'share-links'],
      {'kind': kind.name, 'id': id, 'lasts': length.json},
    ),
  );

  /// The signed-in person's links that work, newest first; with
  /// [everyone], everyone's, for an administrator.
  Future<List<ShareLink>> shareLinks({bool everyone = false}) async {
    final body = await _get([
      'api',
      'v1',
      'share-links',
    ], query: everyone ? const {'everyone': 'true'} : null);
    return [
      for (final item in body['items'] as List<dynamic>)
        ShareLink.fromJson(item as Json),
    ];
  }

  /// Makes a link last [length] from now.
  Future<ShareLink> changeShareLink(String id, ShareLength length) async =>
      ShareLink.fromJson(
        await _send(
          'PATCH',
          ['api', 'v1', 'share-links', id],
          body: {'lasts': length.json},
        ),
      );

  /// Takes a link back: it stops working at once.
  Future<void> revokeShareLink(String id) =>
      _send('DELETE', ['api', 'v1', 'share-links', id]);

  /// The address share links are made with. For administrators.
  Future<PublicAddress> publicAddress() async =>
      PublicAddress.fromJson(await _getAdmin('public-address'));

  /// Sets the address share links are made with: `null` or empty text
  /// clears it.
  Future<PublicAddress> setPublicAddress(String? address) async =>
      PublicAddress.fromJson(
        await _send(
          'PUT',
          ['api', 'v1', 'admin', 'public-address'],
          body: {'address': address},
        ),
      );

  /// Makes the signed-in person's own copy of a playlist.
  Future<Playlist> copyPlaylist(String playlistId, {String? name}) async =>
      Playlist.fromJson(
        await _post(
          ['api', 'v1', 'playlists', playlistId, 'copy'],
          {'name': ?name},
        ),
      );

  // --- Better audio ---------------------------------------------------------

  List<String> _upgradePath(String kind, String id) => [
    'api',
    'v1',
    'catalog',
    kind,
    id,
    'upgrade',
  ];

  Future<TrackUpgrade> trackUpgrade(String trackId) async =>
      TrackUpgrade.fromJson(await _get(_upgradePath('tracks', trackId)));

  /// Asks the server to look for better audio for a track, in the
  /// background. Asking while it is at it changes nothing.
  Future<TrackUpgrade> requestTrackUpgrade(String trackId) async =>
      TrackUpgrade.fromJson(await _post(_upgradePath('tracks', trackId), null));

  /// Has the server fetch one of the offers it found, and keep it as the
  /// track's audio whatever it thinks of it.
  Future<TrackUpgrade> chooseUpgrade(
    String trackId, {
    required String source,
    required String offerId,
  }) async => TrackUpgrade.fromJson(
    await _post(
      [..._upgradePath('tracks', trackId), 'choose'],
      {'source': source, 'id': offerId},
    ),
  );

  /// Stops looking for better audio for a track: a request still waiting
  /// is dropped, and a download under way is canceled at its source.
  Future<TrackUpgrade> stopUpgrade(String trackId) async =>
      TrackUpgrade.fromJson(
        await _post([..._upgradePath('tracks', trackId), 'stop'], null),
      );

  /// Which of an album's tracks are waiting for better audio, being
  /// upgraded, or were last tried without success, and where each is.
  Future<AlbumUpgrade> albumUpgrade(String albumId) async =>
      AlbumUpgrade.fromJson(await _get(_upgradePath('albums', albumId)));

  Future<AlbumUpgrade> requestAlbumUpgrade(String albumId) async =>
      AlbumUpgrade.fromJson(await _post(_upgradePath('albums', albumId), null));

  /// The upgrades the signed-in person asked for that wait or are under
  /// way, and those that ended in the last week, newest first.
  Future<Upgrades> upgrades() async =>
      Upgrades.fromJson(await _get(['api', 'v1', 'upgrades']));

  // --- Favorites and playlists --------------------------------------------

  /// The signed-in person's favorite tracks, newest first, as the server
  /// sent them. Kept in this form so it can be saved for offline use and
  /// read back with [parseFavorites].
  Future<Json> favoritesDocument() => _get(['api', 'v1', 'favorites']);

  /// Home recommendations for the signed-in person, as the server sent them.
  Future<Json> recommendationsDocument() =>
      _get(['api', 'v1', 'recommendations']);

  static List<RecommendationSection> parseRecommendations(Json document) => [
    for (final item in document['sections'] as List<dynamic>)
      RecommendationSection.fromJson(item as Json),
  ];

  static List<ListedTrack> parseFavorites(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      ListedTrack.fromJson(item as Json),
  ];

  /// Makes a track a favorite. Doing so twice is the same as once.
  Future<void> addFavorite(String trackId) =>
      _send('PUT', ['api', 'v1', 'favorites', trackId]);

  /// Makes a track no longer a favorite, whether or not it was one.
  Future<void> removeFavorite(String trackId) =>
      _send('DELETE', ['api', 'v1', 'favorites', trackId]);

  /// The signed-in person's playlists, by name, as the server sent them.
  Future<Json> playlistsDocument() => _get(['api', 'v1', 'playlists']);

  static List<Playlist> parsePlaylists(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      Playlist.fromJson(item as Json),
  ];

  /// One playlist with its tracks, as the server sent it.
  Future<Json> playlistDocument(String id) =>
      _get(['api', 'v1', 'playlists', id]);

  Future<Playlist> createPlaylist(String name) async => Playlist.fromJson(
    await _post(['api', 'v1', 'playlists'], {'name': name}),
  );

  Future<Playlist> renamePlaylist(String id, String name) async =>
      Playlist.fromJson(
        await _send(
          'PATCH',
          ['api', 'v1', 'playlists', id],
          body: {'name': name},
        ),
      );

  Future<void> deletePlaylist(String id) =>
      _send('DELETE', ['api', 'v1', 'playlists', id]);

  /// Puts a track at the end of a playlist, and returns the playlist as it
  /// then stands. A track already in the playlist is added again.
  Future<Playlist> addToPlaylist(String id, String trackId) async =>
      Playlist.fromJson(
        await _post(
          ['api', 'v1', 'playlists', id, 'tracks'],
          {'track_id': trackId},
        ),
      );

  /// Takes one place out of a playlist. See [PlaylistEntry.entryId].
  Future<void> removeFromPlaylist(String id, String entryId) =>
      _send('DELETE', ['api', 'v1', 'playlists', id, 'tracks', entryId]);

  /// Moves one entry of a playlist to [position], counted from zero.
  Future<void> moveInPlaylist(String id, String entryId, int position) => _post(
    ['api', 'v1', 'playlists', id, 'tracks', entryId, 'move'],
    {'position': position},
  );

  // --- Collections ---------------------------------------------------------

  /// The collections the signed-in person may see, as the server sent them:
  /// their own by name, then those shared with them.
  Future<Json> collectionsDocument() => _get(['api', 'v1', 'collections']);

  static List<Collection> parseCollections(Json document) => [
    for (final item in document['items'] as List<dynamic>)
      Collection.fromJson(item as Json),
  ];

  /// One collection with what is in it, as the server sent it.
  Future<Json> collectionDocument(String id) =>
      _get(['api', 'v1', 'collections', id]);

  Future<Collection> createCollection(String name) async => Collection.fromJson(
    await _post(['api', 'v1', 'collections'], {'name': name}),
  );

  /// Renames one of the signed-in person's collections, or changes what
  /// everyone may do with it.
  Future<Collection> changeCollection(
    String id, {
    String? name,
    CollectionLevel? everyone,
  }) async => Collection.fromJson(
    await _send(
      'PATCH',
      ['api', 'v1', 'collections', id],
      body: {'name': ?name, 'everyone': ?everyone?.name},
    ),
  );

  Future<void> deleteCollection(String id) =>
      _send('DELETE', ['api', 'v1', 'collections', id]);

  /// Puts an album or a playlist at the end of a collection, where it is
  /// not in it already. Returns its item's ID.
  Future<String> addToCollection(
    String id, {
    String? albumId,
    String? playlistId,
  }) async =>
      (await _post(
            ['api', 'v1', 'collections', id, 'items'],
            {'album_id': ?albumId, 'playlist_id': ?playlistId},
          ))['id']
          as String;

  Future<void> removeFromCollection(String id, String itemId) =>
      _send('DELETE', ['api', 'v1', 'collections', id, 'items', itemId]);

  /// Moves one item of a collection to [index], counted from zero.
  Future<void> moveInCollection(String id, String itemId, int index) => _post(
    ['api', 'v1', 'collections', id, 'items', itemId, 'move'],
    {'index': index},
  );

  Future<CollectionShares> collectionShares(String id) async =>
      CollectionShares.fromJson(
        await _get(['api', 'v1', 'collections', id, 'shares']),
      );

  /// Gives someone a level of their own; for the signed-in person,
  /// [CollectionLevel.none] stops their seeing it.
  Future<void> shareCollection(
    String id,
    String accountId,
    CollectionLevel level,
  ) => _send(
    'PUT',
    ['api', 'v1', 'collections', id, 'shares', accountId],
    body: {'level': level.name},
  );

  /// Takes away someone's own level, leaving them everyone's.
  Future<void> unshareCollection(String id, String accountId) =>
      _send('DELETE', ['api', 'v1', 'collections', id, 'shares', accountId]);

  // --- Plumbing ------------------------------------------------------------

  Uri _url(List<String> path, {Map<String, String>? query}) => baseUrl.replace(
    pathSegments: [
      ...baseUrl.pathSegments.where((segment) => segment.isNotEmpty),
      ...path,
    ],
    queryParameters: query,
  );

  Future<Json> _get(
    List<String> path, {
    Map<String, String>? query,
    Duration timeout = _timeout,
    Future<void>? callOff,
  }) => _send('GET', path, query: query, timeout: timeout, callOff: callOff);

  Future<Json> _post(
    List<String> path,
    Json? body, {
    Duration timeout = _timeout,
  }) => _send('POST', path, body: body, timeout: timeout);

  /// Sends a request and returns the JSON object in the answer, or an empty
  /// one when the server answers with no content.
  Future<Json> _send(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Json? body,
    Duration timeout = _timeout,
    Future<void>? callOff,
  }) async {
    if (method == 'GET') {
      return _ask(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
        callOff: callOff,
      );
    }
    _onWrite?.call();
    try {
      return await _ask(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
      );
    } finally {
      // Failed or not: it may have reached the server all the same.
      _onWrite?.call();
    }
  }

  /// Makes the request [_send] is asked for. Completing [callOff] drops
  /// it, which the server takes as being told to stop.
  Future<Json> _ask(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Json? body,
    Duration timeout = _timeout,
    Future<void>? callOff,
  }) async {
    final url = _url(path, query: query);
    final request = http.AbortableRequest(method, url, abortTrigger: callOff)
      ..headers.addAll(authHeaders)
      // Says the request comes from the app itself, which a page on another
      // site could not say. The server insists on it before a browser's
      // cookie may change anything.
      ..headers[clientHeader] = kIsWeb ? 'web' : 'app';
    if (body != null) {
      request
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
    }

    final http.Response response;
    try {
      // The limit covers waiting for the answer to start as well as reading
      // it: a server that accepts the request and then says nothing must
      // not hang the app.
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on TimeoutException {
      throw _tooSlow();
    } on http.RequestAbortedException {
      // Not the server's doing: it was reached.
      throw const RequestCalledOffException();
    } on http.ClientException {
      throw _notThere();
    }
    if (response.statusCode == 204) return const {};

    // Whatever answered in place of the server, the server was not reached.
    if (isStandIn(
      response.statusCode,
      response.headers['content-type'],
      response.bodyBytes,
    )) {
      throw _standIn(response.statusCode);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      // Not JSON where the request was taken: whatever answered is not the
      // server. A refusal in plain words can be the server's own, from
      // before its handlers have a say, so it is only shown.
      if (response.statusCode < 400) throw _standIn(response.statusCode);
      throw ServerException(
        '$baseUrl answered, but not like a Modulo server '
        '(HTTP ${response.statusCode}).',
        status: response.statusCode,
      );
    }
    // 202 is something started, such as a scan.
    if (response.statusCode != 200 && response.statusCode != 202) {
      final error = decoded is Json ? decoded['error'] : null;
      final code = error is Json ? error['code'] : null;
      final message = error is Json ? error['message'] : null;
      if (response.statusCode == 401 && code == 'unauthorized') {
        _onSignedOut?.call();
        throw const SignedOutException();
      }
      throw ServerException(
        message is String
            ? _sentence(message)
            : 'The server answered with HTTP ${response.statusCode}.',
        code: code is String ? code : null,
        status: response.statusCode,
      );
    }
    if (decoded is! Json) {
      throw ServerException(
        '$baseUrl answered, but not like a Modulo server.',
        status: response.statusCode,
      );
    }
    return decoded;
  }

  /// The server words its messages as lower-case fragments; shown on their
  /// own in the app they read better as sentences.
  static String _sentence(String message) {
    if (message.isEmpty) return message;
    final capitalized = message[0].toUpperCase() + message.substring(1);
    return capitalized.endsWith('.') ? capitalized : '$capitalized.';
  }
}
