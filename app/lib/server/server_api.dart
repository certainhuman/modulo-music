import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:modulo/server/models.dart';

/// A failure talking to the server, with a message fit to show to a person.
class ServerException implements Exception {
  const ServerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Client for the Modulo server's HTTP API.
class ServerApi {
  ServerApi({required this.baseUrl, required this._client});

  /// The server's address, e.g. `http://192.168.1.10:4650`. It may include a
  /// path when the server sits behind a reverse proxy.
  final Uri baseUrl;
  final http.Client _client;

  static const _timeout = Duration(seconds: 10);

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

  Future<ServerHealth> health() async =>
      ServerHealth.fromJson(await _get(['health']));

  /// Every album in the catalog, ordered by title.
  Future<List<Album>> albums() async {
    final albums = <Album>[];
    while (true) {
      final page = await _get(
        ['api', 'v1', 'catalog', 'albums'],
        query: {'limit': '$_pageSize', 'offset': '${albums.length}'},
      );
      final items = page['items'] as List<dynamic>;
      albums.addAll(items.map((item) => Album.fromJson(item as Json)));
      if (items.length < _pageSize) return albums;
    }
  }

  Future<AlbumDetail> album(String id) async =>
      AlbumDetail.fromJson(await _get(['api', 'v1', 'catalog', 'albums', id]));

  /// Where the audio of a track's best rendition can be streamed from.
  Uri streamUrl(String trackId) =>
      _url(['api', 'v1', 'catalog', 'tracks', trackId, 'stream']);

  Uri _url(List<String> path, {Map<String, String>? query}) => baseUrl.replace(
    pathSegments: [
      ...baseUrl.pathSegments.where((segment) => segment.isNotEmpty),
      ...path,
    ],
    queryParameters: query,
  );

  Future<Json> _get(List<String> path, {Map<String, String>? query}) async {
    final http.Response response;
    try {
      response = await _client.get(_url(path, query: query)).timeout(_timeout);
    } on TimeoutException {
      throw ServerException('The server at $baseUrl did not answer in time.');
    } on http.ClientException {
      throw ServerException('Could not reach the server at $baseUrl.');
    }

    final Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw ServerException(
        '$baseUrl answered, but not like a Modulo server '
        '(HTTP ${response.statusCode}).',
      );
    }
    if (response.statusCode != 200) {
      final error = body is Json ? body['error'] : null;
      final message = error is Json ? error['message'] : null;
      throw ServerException(
        message is String
            ? 'The server refused the request: $message'
            : 'The server answered with HTTP ${response.statusCode}.',
      );
    }
    if (body is! Json) {
      throw ServerException('$baseUrl answered, but not like a Modulo server.');
    }
    return body;
  }
}
