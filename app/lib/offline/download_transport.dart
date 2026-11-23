import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// One track's audio to fetch: a particular rendition of it, so that a
/// download continued later continues the same file.
class DownloadJob {
  const DownloadJob({
    required this.trackId,
    required this.renditionId,
    required this.codec,
  });

  /// The track's best rendition, or `null` if the server has no audio for
  /// it.
  static DownloadJob? best(Track track) => switch (track.renditions) {
    [final best, ...] => DownloadJob(
      trackId: track.id,
      renditionId: best.id,
      codec: best.codec,
    ),
    _ => null,
  };

  factory DownloadJob.fromJson(Json json) => DownloadJob(
    trackId: json['track_id'] as String,
    renditionId: json['rendition_id'] as String,
    codec: json['codec'] as String,
  );

  final String trackId;
  final String renditionId;
  final String codec;

  Json toJson() => {
    'track_id': trackId,
    'rendition_id': renditionId,
    'codec': codec,
  };

  /// What the saved file is called after, by what is in it. The player looks
  /// inside the file regardless; this is for people.
  String get extension => switch (codec) {
    'flac' => 'flac',
    'mp3' => 'mp3',
    'aac' || 'alac' => 'm4a',
    'opus' => 'opus',
    'vorbis' => 'ogg',
    'wav' => 'wav',
    'aiff' => 'aiff',
    'ape' => 'ape',
    'wavpack' => 'wv',
    'musepack' => 'mpc',
    _ => 'audio',
  };
}

/// A download finished while the app was not watching it.
class FinishedDownload {
  const FinishedDownload({required this.job, required this.location});

  final DownloadJob job;
  final Uri location;
}

/// The rendition being downloaded is no longer on the server, typically
/// because a better one replaced it. Ask for the track's best again.
class RenditionGoneException implements Exception {
  const RenditionGoneException();
}

/// The download was stopped because it is no longer wanted.
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

/// How audio gets from the server into the [OfflineStore].
abstract interface class DownloadTransport {
  /// Fetches [job] into the store, continuing whatever part of it arrived
  /// before, and returns where it can be played from.
  ///
  /// Throws [ServerUnreachableException] when the server cannot be reached
  /// or the connection drops, keeping what arrived; [RenditionGoneException]
  /// when the rendition is gone; [DownloadCancelled] once [isCancelled]
  /// says so; and [ServerException] for anything else the server refuses.
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCancelled,
  });

  /// Says what will be asked for after the current job, so a transport that
  /// works in the background can carry on with it while the app is closed.
  Future<void> prepare(List<DownloadJob> upcoming);

  /// Stops fetching [trackId], if it is.
  Future<void> cancel(String trackId);

  /// Downloads that finished while the app was closed, already moved into
  /// the store.
  Future<List<FinishedDownload>> collectFinished();

  /// Stops and forgets every download, as when signing out: what a
  /// different account asked for is not to arrive in the next one's store.
  Future<void> reset();

  /// Whether this transport can have downloads wait for Wi-Fi itself, by
  /// [onlyOnWiFi], even while the app is closed. Where it cannot, the app
  /// holds them back instead, while it runs.
  bool get waitsForWiFi;

  /// Has downloads run only on Wi-Fi from now on, those already under way
  /// included, or on any network again. Does nothing where [waitsForWiFi]
  /// is false.
  Future<void> onlyOnWiFi(bool on);
}

/// Fetches audio over the app's own HTTP client, while the app runs.
///
/// A download that is cut short keeps what arrived, and the next attempt
/// asks the server for the rest with a `Range` request.
class HttpTransport implements DownloadTransport {
  HttpTransport({
    required this._api,
    required this._client,
    required this._store,
  });

  final ServerApi Function() _api;
  final http.Client Function() _client;
  final OfflineStore Function() _store;

  static const _connectTimeout = Duration(seconds: 15);

  @override
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final api = _api();
    final store = _store();
    final have = await store.partSize(job.trackId, job.renditionId);
    final request =
        http.Request(
            'GET',
            api.streamUrl(job.trackId, rendition: job.renditionId),
          )
          ..headers.addAll(api.authHeaders)
          ..headers.addAll({if (have > 0) 'Range': 'bytes=$have-'});

    final http.StreamedResponse response;
    try {
      response = await _client().send(request).timeout(_connectTimeout);
    } on TimeoutException {
      throw const ServerUnreachableException(
        'The server did not answer in time.',
      );
    } on http.ClientException {
      throw const ServerUnreachableException('Could not reach the server.');
    }

    final bool append;
    final int? total;
    switch (response.statusCode) {
      case 206:
        append = true;
        total = switch (response.contentLength) {
          final length? => have + length,
          null => null,
        };
      case 200:
        // The whole file, from the start: whatever was kept is replaced.
        append = false;
        total = response.contentLength;
      case 416 when have > 0:
        // Everything had arrived already.
        await response.stream.drain<void>();
        return store.completePart(
          job.trackId,
          job.renditionId,
          extension: job.extension,
        );
      case 404:
        await response.stream.drain<void>();
        throw const RenditionGoneException();
      default:
        await response.stream.drain<void>();
        throw ServerException(
          'The server answered with HTTP ${response.statusCode}.',
        );
    }

    var received = append ? have : 0;
    var shownPercent = -1;
    final counted = response.stream.map((chunk) {
      if (isCancelled()) throw const DownloadCancelled();
      received += chunk.length;
      if (total != null && total > 0) {
        // Only announce whole percentage points, or every chunk of a large
        // file would redraw the screen.
        final percent = received * 100 ~/ total;
        if (percent != shownPercent) {
          shownPercent = percent;
          onProgress(received / total);
        }
      }
      return chunk;
    });

    try {
      await store.writePart(
        job.trackId,
        job.renditionId,
        counted,
        append: append,
      );
    } on http.ClientException {
      throw const ServerUnreachableException(
        'The connection was lost during the download.',
      );
    }
    if (total != null && received != total) {
      throw const ServerUnreachableException(
        'The connection was lost during the download.',
      );
    }
    return store.completePart(
      job.trackId,
      job.renditionId,
      extension: job.extension,
    );
  }

  @override
  Future<void> prepare(List<DownloadJob> upcoming) async {}

  @override
  Future<void> cancel(String trackId) async {}

  @override
  Future<List<FinishedDownload>> collectFinished() async => const [];

  @override
  Future<void> reset() async {}

  /// It only fetches what it is asked for, when it is asked.
  @override
  bool get waitsForWiFi => false;

  @override
  Future<void> onlyOnWiFi(bool on) async {}
}

/// How the app downloads audio. `main` replaces it on platforms where
/// downloads can go on in the background.
final downloadTransportProvider = Provider<DownloadTransport>(
  (ref) => HttpTransport(
    api: () => ref.read(serverApiProvider),
    client: () => ref.read(httpClientProvider),
    store: () => ref.read(offlineStoreProvider),
  ),
);
