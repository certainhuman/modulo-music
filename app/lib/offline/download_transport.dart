import 'dart:async';
import 'dart:convert';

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
class DownloadCanceled implements Exception {
  const DownloadCanceled();
}

/// What a download the server answered with HTTP [status] instead of the
/// audio throws. Something other than the server answering for it, such as
/// a proxy's page with the server behind it down (see [isStandIn]), means
/// the server could not be reached: the download waits for it. Otherwise it
/// is the server's refusal, in its words where [body] has them.
///
/// Without [body], as a transport that is not given it has it, the
/// statuses proxies answer with for a server they cannot reach (502, 503,
/// 504, and Cloudflare's 520 to 530) are taken to mean that.
ServerException downloadRefusal(
  int status, {
  String? contentType,
  List<int>? body,
}) {
  final standIn = body == null
      ? status == 502 ||
            status == 503 ||
            status == 504 ||
            (status >= 520 && status <= 530)
      : isStandIn(status, contentType, body);
  if (standIn) {
    return ServerUnreachableException(
      status >= 500
          ? 'The server, or a proxy in front of it, failed without saying '
                'why (HTTP $status).'
          : 'Something other than the server answered (HTTP $status).',
      status: status,
    );
  }
  String? code;
  String? message;
  if (body != null) {
    try {
      final error = (jsonDecode(utf8.decode(body)) as Json)['error'];
      if (error is Json) {
        code = error['code'] as String?;
        message = error['message'] as String?;
      }
    } on FormatException {
      // Not in the server's words.
    } on TypeError {
      // JSON, but not shaped like the server's errors.
    }
  }
  return ServerException(
    switch (message) {
      final message? when message.isNotEmpty =>
        '${message[0].toUpperCase()}${message.substring(1)}'
            '${message.endsWith('.') ? '' : '.'}',
      _ => 'The server answered with HTTP $status.',
    },
    code: code,
    status: status,
  );
}

/// Why what a download saved cannot be the audio asked for, or `null` if
/// it may well be: it is empty, it is shorter than the [expected] bytes the
/// server said it would send, or it begins as a web page or a document
/// does, as a network's sign-in page or a proxy's error sent as though it
/// were the file. [head] is its first bytes, and [size] how many it has.
///
/// No audio file begins with `<`, `{` or `[`: the formats there are start
/// with their own marks (`fLaC`, `ID3`, `OggS`, `RIFF`, a frame's sync
/// bits, a box's length).
///
/// Said as the server being out of reach, as a lost connection is: the
/// download waits for it, and is fetched again from the start.
ServerUnreachableException? notAudio(
  List<int> head, {
  required int size,
  int? expected,
}) {
  if (size == 0 || (expected != null && expected > 0 && size < expected)) {
    return const ServerUnreachableException(
      'The connection was lost during the download.',
    );
  }
  for (final byte in head) {
    // Whitespace, or the mark some text starts with.
    if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) continue;
    if (byte == 0xEF || byte == 0xBB || byte == 0xBF) continue;
    if (byte == 0x3C || byte == 0x7B || byte == 0x5B) {
      return const ServerUnreachableException(
        'Something other than the server answered, in place of the audio.',
      );
    }
    return null;
  }
  return null;
}

/// How many bytes of [head] [notAudio] looks at.
const notAudioHead = 64;

/// How audio gets from the server into the [OfflineStore].
abstract interface class DownloadTransport {
  /// Fetches [job] into the store, continuing whatever part of it arrived
  /// before, and returns where it can be played from.
  ///
  /// Throws [ServerUnreachableException] when the server cannot be reached,
  /// something else answers for it (see [downloadRefusal]) or the
  /// connection drops, keeping what arrived; [RenditionGoneException]
  /// when the rendition is gone; [DownloadCanceled] once [isCanceled]
  /// says so; and [ServerException] for anything else the server refuses.
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCanceled,
  });

  /// Says what will be asked for: the job about to be fetched, then those
  /// after it, in order, so a transport that works in the background can
  /// carry on with them while the app is closed.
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
    required bool Function() isCanceled,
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
        timedOut: true,
      );
    } on http.ClientException {
      throw const ServerUnreachableException('Could not reach the server.');
    }

    // A network's sign-in page, say, in place of the audio.
    if (response.statusCode < 300 &&
        (response.headers['content-type']?.startsWith('text/html') ?? false)) {
      unawaited(response.stream.listen(null).cancel());
      throw downloadRefusal(
        response.statusCode,
        contentType: response.headers['content-type'],
        body: const [],
      );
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
        throw downloadRefusal(
          response.statusCode,
          contentType: response.headers['content-type'],
          body: await _body(response),
        );
    }

    var received = append ? have : 0;
    var shownPercent = -1;
    // How it begins, unless it continues what came before.
    final head = <int>[];
    final counted = response.stream.map((chunk) {
      if (isCanceled()) throw const DownloadCanceled();
      if (!append && head.length < notAudioHead) {
        head.addAll(chunk.take(notAudioHead - head.length));
      }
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
    if (notAudio(head, size: received) case final problem? when !append) {
      // Not kept to be continued: fetched again from the start.
      await store.writePart(
        job.trackId,
        job.renditionId,
        const Stream.empty(),
        append: false,
      );
      throw problem;
    }
    return store.completePart(
      job.trackId,
      job.renditionId,
      extension: job.extension,
    );
  }

  /// The most of a refusal's words read: the server's are short, and a
  /// proxy's page need not be read to the end.
  static const _bodyLimit = 64 * 1024;

  static Future<List<int>> _body(http.StreamedResponse response) async {
    final body = <int>[];
    try {
      await for (final chunk in response.stream) {
        body.addAll(chunk);
        if (body.length >= _bodyLimit) break;
      }
    } on http.ClientException {
      // Cut off: what arrived says enough, or nothing.
    }
    return body;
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
