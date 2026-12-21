import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';

import 'support/fakes.dart';

final _base = Uri.parse('http://server.test:4650');

/// A client signed in as the fake server's administrator, unless [token]
/// says otherwise.
ServerApi _apiWith(
  http.Client client, {
  Uri? baseUrl,
  String? token = FakeServer.adminToken,
  void Function()? onSignedOut,
}) => ServerApi(
  baseUrl: baseUrl ?? _base,
  client: client,
  token: token,
  onSignedOut: onSignedOut,
);

Matcher _serverError(Object message) =>
    isA<ServerException>().having((e) => e.message, 'message', message);

void main() {
  group('against recorded server responses', () {
    late FakeServer server;
    late ServerApi api;

    setUp(() {
      server = FakeServer();
      api = _apiWith(server.client);
    });

    test('lists albums with their artists and years', () async {
      final albums = await api.albums();

      expect(albums.map((album) => album.title), ['Fixtures', 'OK Computer']);
      expect(albums[0].artist, 'The Placeholders');
      expect(albums[0].year, isNull);
      expect(albums[0].kind, isNull);
      expect(albums[1].artist, 'Radiohead');
      expect(albums[1].year, '1997');
      expect(albums[1].kind, 'Album');
    });

    test('reads an album with playable and unplayable tracks', () async {
      final album = await api.album(okComputerAlbumId);

      expect(album.album.title, 'OK Computer');
      expect(album.tracks, hasLength(12));

      final airbag = album.tracks[0];
      expect(airbag.track.title, 'Airbag');
      expect(airbag.track.isPlayable, isFalse);

      final paranoid = album.tracks[1];
      expect((paranoid.disc, paranoid.position), (1, 2));
      expect(paranoid.track.title, 'Paranoid Android');
      expect(paranoid.track.artist, 'Radiohead');
      expect(paranoid.track.duration, const Duration(milliseconds: 384000));
      expect(paranoid.track.isPlayable, isTrue);
      expect(paranoid.track.renditions.single.codec, 'flac');
      expect(paranoid.track.renditions.single.lossless, isTrue);
    });

    test('lists renditions best first', () async {
      final album = await api.album(fixturesAlbumId);

      final codecs = album.tracks.single.track.renditions.map((r) => r.codec);
      expect(codecs, ['alac', 'mp3']);
    });

    test('reads the server version', () async {
      expect((await api.health()).serverVersion, '0.1.0');
    });

    test('turns a refusal into the message the server gave', () async {
      await expectLater(
        api.album('missing'),
        throwsA(_serverError('No such album.')),
      );
    });
  });

  group('signing in', () {
    test('a new server asks to be set up, and setup signs in', () async {
      final server = FakeServer.fresh();
      final api = _apiWith(server.client, token: null);
      expect(await api.needsSetup(), isTrue);

      final signedIn = await api.setUp(
        username: 'Sam',
        password: 'a good password',
        deviceName: 'test device',
      );

      expect(signedIn.user.username, 'Sam');
      expect(signedIn.user.isAdmin, isTrue);
      expect(server.deviceNames, ['test device']);
      expect(await api.needsSetup(), isFalse);
      // The token it was given is accepted from then on.
      final me = await _apiWith(server.client, token: signedIn.token).me();
      expect(me.username, 'Sam');
    });

    test('signs in with the right password only', () async {
      final server = FakeServer();
      final api = _apiWith(server.client, token: null);

      final signedIn = await api.signIn(
        username: 'admin',
        password: FakeServer.adminPassword,
        deviceName: 'test device',
      );
      expect(signedIn.user.isAdmin, isTrue);
      expect(server.sessions, contains(signedIn.token));

      await expectLater(
        api.signIn(username: 'admin', password: 'wrong', deviceName: 'x'),
        throwsA(
          isA<ServerException>()
              .having((e) => e, 'type', isNot(isA<SignedOutException>()))
              .having(
                (e) => e.message,
                'message',
                'The username or password is wrong.',
              ),
        ),
      );
    });

    test('sends its token with every request', () async {
      final headers = <String?>[];
      final api = _apiWith(
        MockClient((request) async {
          headers.add(request.headers['Authorization']);
          return http.Response('{"items":[]}', 200);
        }),
        token: 'abc123',
      );

      await api.albums();
      await api.accounts();

      expect(headers, ['Bearer abc123', 'Bearer abc123']);
      expect(api.authHeaders, {'Authorization': 'Bearer abc123'});
      expect(_apiWith(FakeServer().client, token: null).authHeaders, isEmpty);
    });

    test('never puts the token in an address', () {
      final api = _apiWith(FakeServer().client, token: 'abc123');

      expect(api.streamUrl('track').toString(), isNot(contains('abc123')));
    });

    test('reports being signed out when the token is refused', () async {
      final server = FakeServer();
      var signedOut = 0;
      final api = _apiWith(
        server.client,
        token: 'revoked-token',
        onSignedOut: () => signedOut++,
      );

      await expectLater(api.albums(), throwsA(isA<SignedOutException>()));

      expect(signedOut, 1);
    });

    test('signing out makes the server forget the token', () async {
      final server = FakeServer();
      final api = _apiWith(server.client);

      await api.signOut();

      expect(server.sessions, isEmpty);
      await expectLater(api.me(), throwsA(isA<SignedOutException>()));
    });
  });

  group('managing accounts', () {
    test('an administrator can list, add and delete accounts', () async {
      final server = FakeServer();
      final api = _apiWith(server.client);

      final sam = await api.createUser(
        username: 'sam',
        password: 'a good password',
        isAdmin: false,
      );
      expect(sam.isAdmin, isFalse);
      expect((await api.accounts()).map((it) => it.user.username), [
        'admin',
        'sam',
      ]);

      await api.deleteUser(sam.id);
      expect((await api.accounts()).map((it) => it.user.username), ['admin']);
    });

    test('an administrator can change an account and reset it', () async {
      final server = FakeServer();
      final api = _apiWith(server.client);
      final sam = server.addAccount('sam', 'a good password');

      final promoted = await api.changeAccount(sam.id, isAdmin: true);
      expect(promoted.user.isAdmin, isTrue);
      expect(promoted.disabled, isFalse);

      final disabled = await api.changeAccount(sam.id, disabled: true);
      expect(disabled.disabled, isTrue);
      // What was left out stayed as it was.
      expect(disabled.user.isAdmin, isTrue);

      await api.resetPassword(sam.id, 'another password');
      expect(sam.password, 'another password');
    });

    test('a scan being started is an answer, not a failure', () async {
      final server = FakeServer();

      await _apiWith(server.client).startScan();

      expect(server.scansStarted, 1);
    });

    test('explains why an account could not be added', () async {
      final api = _apiWith(FakeServer().client);

      await expectLater(
        api.createUser(
          username: 'ADMIN',
          password: 'long enough',
          isAdmin: false,
        ),
        throwsA(_serverError('That username is already taken.')),
      );
      await expectLater(
        api.createUser(username: 'sam', password: 'short', isAdmin: false),
        throwsA(_serverError('The password must be at least 8 characters.')),
      );
    });
  });

  test('keeps asking until it has every album', () async {
    Map<String, Object?> album(int n) => {
      'id': 'album-$n',
      'title': 'Album $n',
      'kind': null,
      'first_release_date': null,
      'artists': <Object?>[],
    };
    final offsets = <String?>[];
    final api = _apiWith(
      MockClient((request) async {
        final offset = int.parse(request.url.queryParameters['offset']!);
        offsets.add(request.url.queryParameters['offset']);
        expect(request.url.queryParameters['limit'], '500');
        final count = offset == 0 ? 500 : 3;
        return http.Response(
          jsonEncode({
            'items': [for (var n = 0; n < count; n++) album(offset + n)],
          }),
          200,
        );
      }),
    );

    final albums = await api.albums();

    expect(albums, hasLength(503));
    expect(albums.last.title, 'Album 502');
    expect(offsets, ['0', '500']);
  });

  test('builds stream addresses under the server address', () {
    final direct = _apiWith(FakeServer().client);
    expect(
      direct.streamUrl('abc').toString(),
      'http://server.test:4650/api/v1/catalog/tracks/abc/stream',
    );

    final proxied = _apiWith(
      FakeServer().client,
      baseUrl: Uri.parse('https://home.test/modulo/'),
    );
    expect(
      proxied.streamUrl('abc').toString(),
      'https://home.test/modulo/api/v1/catalog/tracks/abc/stream',
    );
  });

  test('explains an unreachable server', () async {
    final server = FakeServer()..unreachable = true;

    await expectLater(
      _apiWith(server.client).albums(),
      throwsA(
        _serverError('Could not reach the server at http://server.test:4650.'),
      ),
    );
  });

  test('a search called off is not taken for the server being away', () async {
    final server = FakeServer()..holdSearches = Completer<void>();
    var unreachable = false;
    final api = ServerApi(
      baseUrl: _base,
      client: server.client,
      token: FakeServer.adminToken,
      onUnreachable: (_) => unreachable = true,
    );
    final callOff = Completer<void>();

    final searching = api.searchTracks('karma police', callOff: callOff.future);
    callOff.complete();

    await expectLater(searching, throwsA(isA<RequestCalledOffException>()));
    expect(unreachable, isFalse);
    expect(server.calledOff.single.queryParameters['q'], 'karma police');
  });

  group('finding music to add', () {
    late FakeServer server;
    late ServerApi api;

    setUp(() {
      server = FakeServer();
      api = _apiWith(server.client);
    });

    test('finds albums and says which are in the library', () async {
      final found = await api.searchAlbums('radio head');

      expect(server.searches, ['albums: radio head']);
      expect(found.isPartial, isFalse);
      expect(found.items.map((album) => album.title), [
        'OK Computer',
        'Pablo Honey',
        'The Bends',
        'Kid A',
      ]);
      final inLibrary = found.items[0];
      expect(inLibrary.artist, 'Radiohead');
      expect(inLibrary.year, '1997');
      expect(inLibrary.kind, 'Album');
      expect(inLibrary.catalogId, okComputerAlbumId);
      expect(found.items[1].musicbrainzId, pabloHoneyMusicbrainzId);
      expect(found.items[1].catalogId, isNull);
    });

    test('finds songs with the album to add for each', () async {
      final found = await api.searchTracks('karma police');

      expect(server.searches, ['tracks: karma police']);
      final song = found.items[0];
      expect(song.title, 'Karma Police');
      expect(song.artist, 'Radiohead');
      expect(song.duration, const Duration(milliseconds: 262426));
      expect(song.album!.title, 'OK Computer');
      expect(song.album!.catalogId, okComputerAlbumId);
      expect(found.items[1].album!.title, 'The Jaws of Life');
      expect(found.items[1].album!.catalogId, isNull);
    });

    test('passes on that a search could not look at everything', () async {
      server.searchesArePartial = true;

      expect((await api.searchAlbums('love')).isPartial, isTrue);
      expect((await api.searchTracks('love')).isPartial, isTrue);
    });

    test('adds an album and returns it as the library has it', () async {
      final album = await api.importAlbum(pabloHoneyMusicbrainzId);

      expect(server.imports, [pabloHoneyMusicbrainzId]);
      expect(album.id, pabloHoneyAlbumId);
      expect(album.title, 'Pablo Honey');
      expect(album.artist, 'Radiohead');
      // From then on a search shows it as in the library.
      final found = await api.searchAlbums('radiohead');
      expect(found.items[1].catalogId, pabloHoneyAlbumId);
    });

    test('says so when MusicBrainz turns the server away', () async {
      server.musicBrainzBusy = true;
      final busy = throwsA(
        _serverError('MusicBrainz is busy or rate-limiting requests.'),
      );

      await expectLater(api.searchAlbums('radiohead'), busy);
      await expectLater(api.importAlbum(pabloHoneyMusicbrainzId), busy);
    });
  });

  group('getting audio', () {
    late FakeServer server;
    late ServerApi api;

    setUp(() {
      server = FakeServer()..fetchAvailable = true;
      api = _apiWith(server.client);
    });

    test('reports nothing under way for an album nobody asked about', () async {
      final fetch = await api.albumFetch(okComputerAlbumId);

      expect(fetch.isAvailable, isTrue);
      expect(fetch.tracks, isEmpty);
      expect(fetch.waiting, 0);
    });

    test('says when the server has nowhere to fetch from', () async {
      server.fetchAvailable = false;

      expect((await api.albumFetch(okComputerAlbumId)).isAvailable, isFalse);
      await expectLater(
        api.requestAlbumFetch(okComputerAlbumId),
        throwsA(
          _serverError(
            'No source of audio is set up on the server; an administrator can turn one on in Administration.',
          ),
        ),
      );
    });

    test('asking queues the tracks without audio and reports each', () async {
      final asked = await api.requestAlbumFetch(okComputerAlbumId);

      expect(server.fetchRequests, [okComputerAlbumId]);
      expect(asked.waiting, 11);
      expect(asked.tracks[airbagTrackId]!.state, FetchState.queued);
      // The one track with audio is not part of it.
      expect(asked.tracks.containsKey(paranoidAndroidTrackId), isFalse);

      server
        ..fetchStarts(airbagTrackId)
        ..fetchFails(karmaPoliceTrackId, 'Nothing matches this track.');
      final later = await api.albumFetch(okComputerAlbumId);

      expect(later.tracks[airbagTrackId]!.state, FetchState.running);
      expect(later.tracks[airbagTrackId]!.isWaiting, isTrue);
      final failed = later.tracks[karmaPoliceTrackId]!;
      expect(failed.state, FetchState.failed);
      expect(failed.error, 'Nothing matches this track.');
      expect(failed.isWaiting, isFalse);
      expect(later.waiting, 10);
    });

    test('a track that got its audio drops out and becomes playable', () async {
      await api.requestAlbumFetch(okComputerAlbumId);

      server.fetchSucceeds(airbagTrackId);

      final fetch = await api.albumFetch(okComputerAlbumId);
      expect(fetch.tracks.containsKey(airbagTrackId), isFalse);
      expect(fetch.waiting, 10);
      final album = await api.album(okComputerAlbumId);
      expect(album.tracks[0].track.isPlayable, isTrue);
      expect(album.tracks[0].track.renditions.single.codec, 'opus');
    });

    test('a state this version does not know is left out', () {
      final fetch = AlbumFetch.fromJson({
        'available': true,
        'tracks': [
          {'track_id': 'a', 'state': 'queued', 'error': null},
          {'track_id': 'b', 'state': 'paused', 'error': null},
        ],
      });

      expect(fetch.tracks.keys, ['a']);
    });
  });

  group('streaming', () {
    late FakeServer server;
    late ServerApi api;

    setUp(() {
      server = FakeServer()..streamingAvailable = true;
      api = _apiWith(server.client);
    });

    test('says what the server can do', () async {
      final capabilities = Capabilities.fromJson(
        await api.capabilitiesDocument(),
      );

      expect(capabilities.streaming, isTrue);
      expect(capabilities.upgrades, isTrue);
      // An older server says nothing of either.
      expect(Capabilities.fromJson(const {}).streaming, isFalse);
    });

    test('a song from a search becomes a track to play', () async {
      const cover = '06b3d902-e913-4ba5-bc65-d1f77c43ed3e';
      final track = await api.listen(cover);

      expect(track.id, 'listened-$cover');
      expect(track.artist, 'Pierce the Veil');
      expect(track.isPlayable, isFalse);
      expect(
        api.listenUrl(cover).toString(),
        'http://server.test:4650/api/v1/listen/$cover/stream',
      );
    });

    test('lists the songs after one on its album', () async {
      final rest = await api.upNext(
        '9e2ad5bc-c6f9-40d2-a36f-3122ee2072a3',
        'b1392450-e666-3926-a536-22c65f834433',
      );

      expect(rest.map((song) => song.title), [
        'Fitter Happier',
        'Electioneering',
        'Climbing Up the Walls',
        'No Surprises',
        'Lucky',
        'The Tourist',
      ]);
      expect(rest.first.artist, 'Radiohead');
      expect(rest.first.duration, const Duration(milliseconds: 117333));
    });
  });

  group('favorites and playlists', () {
    late FakeServer server;
    late ServerApi api;

    setUp(() {
      server = FakeServer();
      api = _apiWith(server.client);
    });

    Future<List<ListedTrack>> favorites() async =>
        ServerApi.parseFavorites(await api.favoritesDocument());

    Future<PlaylistDetail> playlist(String id) async =>
        PlaylistDetail.fromJson(await api.playlistDocument(id));

    test('favorites come newest first, each with its album', () async {
      expect(await favorites(), isEmpty);

      await api.addFavorite(paranoidAndroidTrackId);
      await api.addFavorite(nightDriveTrackId);
      // Again changes nothing.
      await api.addFavorite(paranoidAndroidTrackId);

      final listed = await favorites();
      expect(listed.map((listed) => listed.track.title), [
        'Night Drive',
        'Paranoid Android',
      ]);
      expect(listed[1].track.artist, 'Radiohead');
      expect(listed[1].track.isPlayable, isTrue);
      expect(listed[1].album!.id, okComputerAlbumId);
      expect(listed[1].album!.title, 'OK Computer');

      await api.removeFavorite(nightDriveTrackId);
      await api.removeFavorite(nightDriveTrackId);
      expect((await favorites()).single.track.id, paranoidAndroidTrackId);
    });

    test('a track the server does not know cannot be a favorite', () async {
      await expectLater(
        api.addFavorite('missing'),
        throwsA(_serverError('No such track.')),
      );
    });

    test('playlists are made, filled, reordered and emptied', () async {
      final made = await api.createPlaylist('Mix');
      expect(made.name, 'Mix');
      expect(made.trackCount, 0);

      await api.addToPlaylist(made.id, nightDriveTrackId);
      await api.addToPlaylist(made.id, paranoidAndroidTrackId);
      final after = await api.addToPlaylist(made.id, nightDriveTrackId);
      expect(after.trackCount, 3);

      var detail = await playlist(made.id);
      expect(detail.playlist.trackCount, 3);
      expect(detail.entries.map((entry) => entry.listed.track.title), [
        'Night Drive',
        'Paranoid Android',
        'Night Drive',
      ]);
      // The same track at two places of their own.
      expect(detail.entries[0].entryId, isNot(detail.entries[2].entryId));
      expect(detail.entries[1].listed.album!.title, 'OK Computer');

      final places = [for (final entry in detail.entries) entry.entryId];
      await api.moveInPlaylist(made.id, places[1], 0);
      await api.removeFromPlaylist(made.id, places[0]);
      detail = await playlist(made.id);
      expect(detail.entries.map((entry) => entry.listed.track.title), [
        'Paranoid Android',
        'Night Drive',
      ]);
      // The first "Night Drive" went; the second kept its place.
      expect(detail.entries.map((entry) => entry.entryId), [
        places[1],
        places[2],
      ]);

      final listed = ServerApi.parsePlaylists(await api.playlistsDocument());
      expect(listed.single.trackCount, 2);
    });

    test('playlists are renamed and deleted', () async {
      final mix = await api.createPlaylist('Mix');
      await api.createPlaylist('Dinner');

      final renamed = await api.renamePlaylist(mix.id, 'Morning');
      expect(renamed.name, 'Morning');
      await expectLater(
        api.renamePlaylist(mix.id, 'dinner'),
        throwsA(_serverError('You already have a playlist with that name.')),
      );

      await api.deletePlaylist(mix.id);
      final left = ServerApi.parsePlaylists(await api.playlistsDocument());
      expect(left.map((playlist) => playlist.name), ['Dinner']);
      await expectLater(
        api.playlistDocument(mix.id),
        throwsA(_serverError('No such playlist.')),
      );
    });

    test('each account has its own', () async {
      server.addAccount('sam', 'sams-password');
      final sam = _apiWith(server.client, token: server.startSession('sam'));
      await api.addFavorite(nightDriveTrackId);
      final mine = await api.createPlaylist('Mine');

      expect(ServerApi.parseFavorites(await sam.favoritesDocument()), isEmpty);
      expect(ServerApi.parsePlaylists(await sam.playlistsDocument()), isEmpty);
      await expectLater(
        sam.playlistDocument(mine.id),
        throwsA(_serverError('No such playlist.')),
      );
    });
  });

  group('a server that takes a request and then says nothing', () {
    /// What became of a request: nothing yet, or the failure it ended in.
    Object? outcome;
    late ServerApi api;

    setUp(() {
      outcome = null;
      api = _apiWith(MockClient((_) => Completer<http.Response>().future));
    });

    void watch(Future<Object?> request) {
      unawaited(
        request.then<void>(
          (_) => fail('the server never answered'),
          onError: (Object error) => outcome = error,
        ),
      );
    }

    final gaveUp = isA<ServerUnreachableException>().having(
      (error) => error.message,
      'message',
      'The server at http://server.test:4650 did not answer in time.',
    );

    // testWidgets for its clock, which only moves when told to.
    testWidgets('is given up on after ten seconds', (tester) async {
      watch(api.albums());

      await tester.pump(const Duration(seconds: 9));
      expect(outcome, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(outcome, gaveUp);
    });

    testWidgets('is given longer when it has MusicBrainz to ask', (
      tester,
    ) async {
      watch(api.searchAlbums('radiohead'));

      // MusicBrainz allows one question a second and often needs asking
      // again, so half a minute of silence is not yet a failure.
      await tester.pump(const Duration(seconds: 30));
      expect(outcome, isNull);
      await tester.pump(const Duration(seconds: 16));
      expect(outcome, gaveUp);
    });
  });

  test('explains an address that is not a Modulo server', () async {
    final api = _apiWith(
      MockClient((_) async => http.Response('<html>router login</html>', 200)),
    );

    await expectLater(
      api.health(),
      throwsA(_serverError(contains('not like a Modulo server'))),
    );
  });

  test('a proxy\'s error page in front of the server is not called a '
      'stranger', () async {
    final api = _apiWith(
      MockClient(
        (_) async =>
            http.Response('<html>Bad gateway · Cloudflare</html>', 502),
      ),
    );

    await expectLater(
      api.health(),
      throwsA(
        _serverError(
          'The server, or a proxy in front of it, failed without saying why '
          '(HTTP 502).',
        ),
      ),
    );
  });

  test('accepts only http and https addresses with a host', () {
    Uri? parse(String text) => ServerApi.parseBaseUrl(text);

    expect(
      parse(' http://192.168.1.10:4650 ').toString(),
      'http://192.168.1.10:4650',
    );
    expect(
      parse('https://music.example.org/modulo').toString(),
      'https://music.example.org/modulo',
    );
    expect(parse('http://host:1/?x=1#y').toString(), 'http://host:1/');
    expect(parse('192.168.1.10:4650'), isNull);
    expect(parse('ftp://host'), isNull);
    expect(parse('http://'), isNull);
    expect(parse(''), isNull);
  });
}
