import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/server/server_api.dart';

import 'support/fakes.dart';

final _base = Uri.parse('http://server.test:4650');

ServerApi _apiWith(http.Client client, {Uri? baseUrl}) =>
    ServerApi(baseUrl: baseUrl ?? _base, client: client);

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
        throwsA(_serverError('The server refused the request: no such thing')),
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

  test('explains an address that is not a Modulo server', () async {
    final api = _apiWith(
      MockClient((_) async => http.Response('<html>router login</html>', 200)),
    );

    await expectLater(
      api.health(),
      throwsA(_serverError(contains('not like a Modulo server'))),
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
