// Playback on the real audio engine when the server goes part way through
// a song: what libmpv has of it plays out, then the next song on the device
// plays, or with none, playback waits where it stopped and goes on from
// there once the server is back. A moment without the server costs
// nothing. Songs kept ahead take the place of what is up next without
// stopping what plays, and autoplay picks up once the server is back.
//
// A server on the loopback sends songs of silence, slowly, as a far server
// would, and can go, as a server whose connection drops does, and come
// back. It plays into nothing, for a computer where someone may be
// listening:
//
//   flutter test integration_test/without_the_server_test.dart -d windows \
//     --dart-define=MODULO_SILENT=true
//
// Each test prints what happened when, for reading what libmpv did.
//
// One more is of a computer whose sound has nowhere to go, as in a Remote
// Desktop session that was disconnected: there it plays into the
// computer's own audio output, on Windows, at no volume.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/file_offline_store.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/media_kit_engine.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/playback_engine.dart';
import 'package:modulo/playback/stream_quality.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How many bytes a second of the songs is: 8 kHz, one channel, 16 bits.
const _second = 16000;

/// [seconds] of silence, as a WAV file.
Uint8List _silence(int seconds) {
  final size = _second * seconds;
  final bytes = Uint8List(44 + size);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0x52494646) // RIFF
    ..setUint32(4, 36 + size, Endian.little)
    ..setUint32(8, 0x57415645) // WAVE
    ..setUint32(12, 0x666d7420) // fmt
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 8000, Endian.little)
    ..setUint32(28, _second, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461) // data
    ..setUint32(40, size, Endian.little);
  return bytes;
}

Track _track(String id, int seconds) => Track(
  id: id,
  title: 'Song $id',
  duration: Duration(seconds: seconds),
  artists: const [],
  renditions: [Rendition(id: 'r-$id', codec: 'wav', lossless: true)],
);

enum _Reach { up, gone }

/// Stands in for the server: its health, its songs, and radio. A part of a
/// song asked for is sent [pace] bytes a second; a whole song, as the songs
/// kept ahead are fetched, at once, unless held in [holds].
class _Server {
  _Server._(this._server);

  static Future<_Server> start() async {
    final server = _Server._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._server.listen(
      (request) => unawaited(
        // A request cut off as the server closes, at the end of a test, as
        // one autoplay makes may be.
        server._answer(request).onError<IOException>((_, _) {}),
      ),
    );
    return server;
  }

  final HttpServer _server;
  final songs = <String, Uint8List>{};
  var pace = 2 * _second;
  var reach = _Reach.up;
  final _sending = <Socket>{};

  /// Each song asked for, and its range or "whole".
  final asked = <String>[];

  /// Whole songs held back until completed.
  final holds = <String, Completer<void>>{};

  /// What radio answers with, and how many times it was asked.
  final radio = <Json>[];
  var radioAsked = 0;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}');

  /// Gone: what is being sent is cut off, and every request after is too.
  void goes() {
    reach = _Reach.gone;
    for (final socket in _sending) {
      socket.destroy();
    }
    _sending.clear();
  }

  void comesBack() => reach = _Reach.up;

  Future<void> close() async {
    goes();
    await _server.close(force: true);
  }

  Future<void> _answer(HttpRequest request) async {
    if (reach == _Reach.gone) {
      (await request.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    switch (request.uri.pathSegments) {
      case ['health']:
        return _json(request, {
          'status': 'ok',
          'server_version': '0.12.0',
          'core_version': '0.12.0',
        });
      case ['api', 'v1', 'catalog', 'tracks', final id, 'stream']:
        return _song(request, id);
      case ['api', 'v1', 'radio'] when request.method == 'POST':
        radioAsked++;
        return _json(request, {'items': radio});
      default:
        return _json(request, {
          'error': {'code': 'not_found', 'message': 'no such thing'},
        }, status: 404);
    }
  }

  Future<void> _json(HttpRequest request, Json body, {int status = 200}) async {
    await request.drain<void>();
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }

  Future<void> _song(HttpRequest request, String id) async {
    final file = songs[id];
    if (file == null) {
      return _json(request, {
        'error': {'code': 'not_found', 'message': 'no such track'},
      }, status: 404);
    }
    final range = request.headers.value(HttpHeaders.rangeHeader);
    asked.add('$id ${range ?? 'whole'}');
    var start = 0;
    var end = file.length - 1;
    if (RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range ?? '') case final m?) {
      if (m[1]!.isEmpty) {
        start = (file.length - int.parse(m[2]!)).clamp(0, file.length);
      } else {
        start = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) end = int.parse(m[2]!);
      }
      end = end.clamp(0, file.length - 1);
      if (start >= file.length) {
        request.response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set('content-range', 'bytes */${file.length}');
        await request.response.close();
        return;
      }
    } else {
      await holds[id]?.future;
    }
    final socket = await request.response.detachSocket(writeHeaders: false);
    _sending.add(socket);
    var left = false;
    socket.listen(
      (_) {},
      onDone: () => left = true,
      onError: (_) => left = true,
    );
    try {
      socket.write(
        [
          if (range == null)
            'HTTP/1.1 200 OK'
          else
            'HTTP/1.1 206 Partial Content',
          'Content-Type: audio/wav',
          'Content-Length: ${end - start + 1}',
          if (range != null) 'Content-Range: bytes $start-$end/${file.length}',
          'Accept-Ranges: bytes',
          'X-Modulo-Rendition: r-$id',
        ].join('\r\n'),
      );
      socket.write('\r\n\r\n');
      if (range == null) {
        socket.add(Uint8List.sublistView(file, start, end + 1));
      } else {
        var sent = start;
        while (sent <= end && !left && reach == _Reach.up) {
          final next = (sent + pace ~/ 10).clamp(0, end + 1);
          socket.add(Uint8List.sublistView(file, sent, next));
          sent = next;
          if (sent <= end) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }
      if (!left && reach == _Reach.up) {
        await socket.flush();
        await socket.close();
      }
    } on Object {
      // Gone meanwhile.
    } finally {
      _sending.remove(socket);
      socket.destroy();
    }
  }
}

class _SignedIn extends SessionController {
  @override
  Future<Session?> build() async => const Session(
    user: User(id: 'user-1', username: 'tester', isAdmin: false),
    token: 'secret',
  );
}

/// The app's playback, on the real engine, against [server].
class _App {
  _App._(this.server, this.folder, this.container, this.engine, this.mpv);

  static Future<_App> start({
    bool keepAhead = false,
    Map<String, Uint8List> onDevice = const {},
    StreamQuality quality = StreamQuality.auto,
    bool silent = true,
  }) async {
    final server = await _Server.start();
    final folder = await Directory.systemTemp.createTemp('modulo-without');
    final store = FileOfflineStore(folder);
    for (final MapEntry(key: id, value: bytes) in onDevice.entries) {
      await store.saveAudio(id, Stream.value(bytes), extension: 'wav');
    }
    if (onDevice.isNotEmpty) {
      await store.writeDocument('downloads', {
        'albums': {'album': onDevice.keys.toList()},
      });
    }
    SharedPreferences.setMockInitialValues({
      SongCacheLimit.preference: keepAhead ? 1 : 0,
      'stream_quality': quality.name,
      // Into the computer's own output, someone may be listening.
      if (!silent) 'volume': 0.0,
    });
    final preferences = await SharedPreferences.getInstance();
    final mpv = <String>[];
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        serverUrlProvider.overrideWithBuild((ref, notifier) => server.url),
        sessionProvider.overrideWith(_SignedIn.new),
        offlineStoreProvider.overrideWithValue(store),
        // As the app makes it, with what libmpv says kept to read.
        playbackEngineProvider.overrideWith((ref) {
          final engine = MediaKitEngine(
            quality: ref.read(qualityPolicyProvider),
            onUnreachable: (error) {
              if (ref.mounted) {
                unawaited(ref.read(onlineProvider.notifier).unreachable(error));
              }
            },
            onLog: mpv.add,
            silent: silent,
          );
          if (!silent) unawaited(engine.setVolume(0));
          ref.onDispose(engine.dispose);
          return engine;
        }),
      ],
    );
    final engine = container.read(playbackEngineProvider) as MediaKitEngine;
    final app = _App._(server, folder, container, engine, mpv);
    await container.read(sessionProvider.future);
    container
      ..read(connectionMonitorProvider)
      ..listen(playbackProvider, (_, state) => app._note(state))
      ..listen(onlineProvider, (_, online) => app.say('online $online'))
      ..listen(
        playbackPositionProvider,
        (_, position) => app._heard(position.value ?? Duration.zero),
      );
    await container.read(downloadsProvider.notifier).ready;
    await container.read(songCacheProvider.notifier).ready;
    return app;
  }

  final _Server server;
  final Directory folder;
  final ProviderContainer container;
  final MediaKitEngine engine;

  /// What libmpv said.
  final List<String> mpv;

  final _clock = Stopwatch()..start();

  /// What happened, and when.
  final timeline = <String>[];

  /// Every position heard, in order.
  final positions = <(int, Duration)>[];

  /// Every place in the queue that played.
  final indexes = <int>{};

  PlaybackState get playback => container.read(playbackProvider);
  PlaybackController get controller =>
      container.read(playbackProvider.notifier);
  Duration get position =>
      container.read(playbackPositionProvider).value ?? Duration.zero;

  void say(String what) => timeline.add(
    '${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s: $what',
  );

  String? _said;
  void _note(PlaybackState state) {
    final now =
        'index ${state.index}, playing ${state.playing}, '
        'waiting ${state.waiting}, error ${state.error}';
    if (now == _said) return;
    _said = now;
    say(now);
    if (state.playing) indexes.add(state.index);
  }

  void _heard(Duration position) => positions.add((playback.index, position));

  /// What libmpv opened to play, in order: a song's address, through the
  /// proxy, or a file.
  List<String> opened() => [
    for (final line in mpv)
      if (line.startsWith('cplayer: Playing: '))
        line.substring('cplayer: Playing: '.length),
  ];

  /// The furthest [index] was heard to get.
  Duration furthest(int index) => positions
      .where((heard) => heard.$1 == index)
      .fold(Duration.zero, (most, heard) => heard.$2 > most ? heard.$2 : most);

  /// Whether [index] was ever heard further back than before, by more than
  /// [slack], twice running: a restart, or a jump back. (A position said
  /// once, as libmpv says the one it had as it plays on, is no jump.)
  bool wentBack(int index, {Duration slack = const Duration(seconds: 1)}) {
    var most = Duration.zero;
    for (final (place, (at, position)) in positions.indexed) {
      if (at != index) continue;
      final next = positions.skip(place + 1).where((heard) => heard.$1 == at);
      if (position < most - slack &&
          (next.isEmpty || next.first.$2 < most - slack)) {
        final then = positions.skip(place).take(8).map((heard) => heard.$2);
        say('heard $position after $most, then ${then.join(', ')}');
        return true;
      }
      if (position > most) most = position;
    }
    return false;
  }

  Future<void> until(
    String what,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        report();
        fail('Timed out waiting for $what');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    say(what);
  }

  Future<void> wait(Duration time) => Future<void>.delayed(time);

  /// Prints what happened, for reading.
  void report() {
    // ignore: avoid_print
    print(
      [
        '--- timeline',
        ...timeline,
        '--- libmpv',
        ...mpv.where((line) => !line.startsWith('statusline')),
        '--- asked of the server',
        ...server.asked,
      ].join('\n'),
    );
  }

  Future<void> close() async {
    report();
    await controller.stop();
    container.dispose();
    await server.close();
    await wait(const Duration(milliseconds: 500));
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Still held by libmpv: the system clears its temporary folder.
    }
  }

  Future<void> play(List<Track> tracks) async {
    await controller.playList([
      for (final track in tracks) QueueItem(track: track, albumTitle: ''),
    ], startAt: 0);
    say('asked to play ${tracks.map((track) => track.id).join(', ')}');
  }

  /// The server gone, as the app finds when a request fails.
  Future<void> serverGone() async {
    server.goes();
    say('server gone');
    await container
        .read(onlineProvider.notifier)
        .unreachable(const ServerUnreachableException('Could not reach it.'));
  }

  Future<void> serverBack() async {
    server.comesBack();
    say('server back');
    // As "Try again" does, rather than wait for the next look.
    await container.read(connectionMonitorProvider).checkNow(manual: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Someone may be listening on this computer.
    expect(
      MediaKitEngine.silent,
      isTrue,
      reason: 'run with --dart-define=MODULO_SILENT=true',
    );
    MediaKit.ensureInitialized();
  });

  testWidgets('cut off with nothing later on the device, it waits where it '
      'was cut, and plays on from there once the server is back', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final app = await _App.start();
      try {
        app.server.songs
          ..['a'] = _silence(60)
          ..['b'] = _silence(60);
        await app.play([_track('a', 60), _track('b', 60)]);
        await app.until(
          'six seconds in',
          () => app.position > const Duration(seconds: 6),
        );
        expect(await app.engine.audioOutput(), 'null');
        app.server.goes();
        app.say('server gone at ${app.position}');

        await app.until(
          'playback to wait for the server',
          () => app.playback.waiting,
          timeout: const Duration(seconds: 90),
        );
        final played = app.furthest(0);
        final held = app.controller.localPosition;
        app.say('waits at $held of a, which played to $played');
        expect(app.playback.index, 0);
        expect(app.playback.error, isNull);
        expect(app.indexes, {0});
        expect(held, greaterThan(const Duration(seconds: 6)));
        expect((held - played).abs(), lessThan(const Duration(seconds: 3)));
        // Still so a while later.
        await app.wait(const Duration(seconds: 5));
        expect(app.playback.waiting, isTrue);
        expect(app.playback.error, isNull);

        await app.serverBack();
        await app.until(
          'a to play on from where it waited',
          () =>
              app.playback.playing &&
              app.playback.index == 0 &&
              app.position > held + const Duration(seconds: 2),
        );
        expect(app.playback.error, isNull);
        expect(app.playback.waiting, isFalse);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('cut off with a later song on the device, that song plays '
      'once what libmpv has runs out', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(onDevice: {'b': _silence(20)});
      try {
        app.server.songs['a'] = _silence(60);
        await app.play([_track('a', 60), _track('b', 20)]);
        await app.until(
          'six seconds in',
          () => app.position > const Duration(seconds: 6),
        );
        app.server.goes();
        app.say('server gone at ${app.position}');

        await app.until(
          'the song on the device to play',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 1),
          timeout: const Duration(seconds: 90),
        );
        app.say('a played to ${app.furthest(0)}');
        expect(app.engine.playingUrl, isNot(startsWith('http')));
        expect(app.playback.error, isNull);
        expect(app.playback.waiting, isFalse);
        // What libmpv had of a played out first.
        expect(app.furthest(0), greaterThan(const Duration(seconds: 9)));
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a moment without the server, while libmpv has enough, costs '
      'nothing', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start();
      try {
        app.server
          ..songs['a'] = _silence(40)
          ..pace = 3 * _second;
        await app.play([_track('a', 40)]);
        await app.until(
          'five seconds in',
          () => app.position > const Duration(seconds: 5),
        );
        app.server.goes();
        app.say('server gone at ${app.position}');
        await app.wait(const Duration(seconds: 4));
        app.server.comesBack();
        app.say('server back at ${app.position}');
        await app.until(
          'twenty seconds in',
          () => app.position > const Duration(seconds: 20),
        );

        expect(app.indexes, {0});
        expect(app.wentBack(0), isFalse);
        expect(app.playback.error, isNull);
        expect(app.playback.waiting, isFalse);
        expect(app.playback.playing, isTrue);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a moment without the server longer than what libmpv has '
      'pauses the song, which goes on from there, not from its start', (
    tester,
  ) async {
    await tester.runAsync(() async {
      // As it is: sent this slowly, Auto would open it again at fewer kbps
      // as it starts, which is another matter.
      final app = await _App.start(quality: StreamQuality.original);
      try {
        app.server
          ..songs['a'] = _silence(60)
          ..pace = (1.25 * _second).round();
        await app.play([_track('a', 60)]);
        await app.until(
          'eight seconds in',
          () => app.position > const Duration(seconds: 8),
        );
        app.server.goes();
        app.say('server gone at ${app.position}');
        // Longer than what libmpv has, shorter than the proxy keeps trying.
        await app.wait(const Duration(seconds: 25));
        app.server.comesBack();
        app.say('server back at ${app.position}');
        await app.until(
          'playback to go on past where it stopped',
          () =>
              app.playback.index == 0 &&
              app.playback.playing &&
              app.position > app.furthest(0) - const Duration(seconds: 1) &&
              app.position > const Duration(seconds: 16),
          timeout: const Duration(seconds: 60),
        );
        final resumed = app.position;
        await app.until(
          'it to play on a while',
          () => app.position > resumed + const Duration(seconds: 3),
        );

        expect(app.indexes, {0});
        // It waited for the server meanwhile, rather than fail.
        expect(app.timeline, contains(contains('waiting true')));
        expect(app.wentBack(0, slack: const Duration(seconds: 2)), isFalse);
        expect(app.playback.error, isNull);
        expect(app.playback.waiting, isFalse);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('songs kept as they come take the place of what is up next, '
      'and what plays carries on', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(keepAhead: true);
      try {
        app.server.songs
          ..['a'] = _silence(16)
          ..['b'] = _silence(16)
          ..['c'] = _silence(16);
        await app.play([_track('a', 16), _track('b', 16), _track('c', 16)]);
        await app.until('b and c to be kept', () {
          final kept = app.container.read(songCacheProvider);
          return kept.contains('b') && kept.contains('c');
        });
        await app.wait(const Duration(seconds: 1));
        app.say('swapped in at ${app.position} of a');
        await app.until(
          'b to play',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
          timeout: const Duration(seconds: 40),
        );
        app.say('a played to ${app.furthest(0)}');
        expect(app.engine.playingUrl, isNot(startsWith('http')));
        expect(app.opened(), [startsWith('http'), contains('b.wav')]);
        expect(app.wentBack(0), isFalse);
        expect(app.furthest(0), greaterThan(const Duration(seconds: 14)));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a song kept just as libmpv opens it ahead takes its place, '
      'and what plays carries on', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(keepAhead: true);
      try {
        app.server.songs
          ..['a'] = _silence(20)
          ..['b'] = _silence(20)
          ..['c'] = _silence(20);
        // b is kept first; held, nothing more is until it is.
        final b = app.server.holds['b'] = Completer<void>();
        await app.play([_track('a', 20), _track('b', 20), _track('c', 20)]);
        await app.until(
          'libmpv to open b ahead',
          () => app.server.asked.any((asked) => asked.startsWith('b bytes=')),
          timeout: const Duration(seconds: 40),
        );
        await app.until(
          'a near its end',
          () => app.position > const Duration(seconds: 15),
        );
        b.complete();
        await app.until(
          'b to be kept',
          () => app.container.read(songCacheProvider).contains('b'),
        );
        await app.wait(const Duration(milliseconds: 500));
        app.say('swapped in at ${app.position} of a');
        await app.until(
          'b to play',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
        );
        app.say('a played to ${app.furthest(0)}');
        expect(app.engine.playingUrl, isNot(startsWith('http')));
        expect(app.opened(), [startsWith('http'), contains('b.wav')]);
        expect(app.wentBack(0), isFalse);
        expect(app.furthest(0), greaterThan(const Duration(seconds: 18)));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a song that cannot be opened for want of the server is passed '
      'over for the next on the device, with no failure shown', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(onDevice: {'c': _silence(20)});
      try {
        app.server.songs
          ..['a'] = _silence(20)
          ..['b'] = _silence(20);
        // Gone before the app has heard of it.
        app.server.goes();
        await app.play([_track('a', 20), _track('b', 20), _track('c', 20)]);
        await app.until(
          'the song on the device to play',
          () =>
              app.playback.index == 2 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 1),
        );
        expect(app.playback.error, isNull);
        expect(app.playback.waiting, isFalse);
        expect(app.opened().last, contains('c.wav'));
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a song kept while it streamed plays from the device when '
      'chosen again without the server', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(keepAhead: true);
      try {
        app.server.songs
          ..['a'] = _silence(12)
          ..['b'] = _silence(30);
        await app.play([_track('a', 12), _track('b', 30)]);
        await app.until('a and b to be kept', () {
          final kept = app.container.read(songCacheProvider);
          return kept.contains('a') && kept.contains('b');
        });
        await app.until(
          'b to play',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 1),
          timeout: const Duration(seconds: 40),
        );
        await app.serverGone();
        await app.until(
          'the app to find the server gone',
          () => !app.container.read(onlineProvider),
        );
        app.say('chose a again');
        final before = app.opened().length;
        await app.controller.jumpTo(0);
        await app.until(
          'a to play from the device',
          () =>
              app.playback.index == 0 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
          timeout: const Duration(seconds: 15),
        );
        expect(app.engine.playingUrl, isNot(startsWith('http')));
        // Opened from the device at once, not from the server first.
        expect(app.opened().skip(before).first, isNot(startsWith('http')));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a song downloaded after it was queued plays from the device '
      'when chosen without the server', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start();
      try {
        app.server.songs
          ..['a'] = _silence(30)
          ..['b'] = _silence(30);
        await app.play([_track('a', 30), _track('b', 30)]);
        await app.until(
          'a to play',
          () =>
              app.playback.playing && app.position > const Duration(seconds: 1),
        );
        // b's download completes while a plays.
        final store = app.container.read(offlineStoreProvider);
        await store.saveAudio(
          'b',
          Stream.value(_silence(30)),
          extension: 'wav',
        );
        await store.writeDocument('downloads', {
          'albums': {
            'album': ['b'],
          },
        });
        app.container.invalidate(downloadsProvider);
        await app.container.read(downloadsProvider.notifier).ready;
        expect(app.container.read(audioOnDeviceProvider).has('b'), isTrue);

        await app.serverGone();
        await app.until(
          'the app to find the server gone',
          () => !app.container.read(onlineProvider),
        );
        app.say('chose b');
        final before = app.opened().length;
        await app.controller.jumpTo(1);
        await app.until(
          'b to play from the device',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
          timeout: const Duration(seconds: 15),
        );
        expect(app.engine.playingUrl, isNot(startsWith('http')));
        // Opened from the device at once, not from the server first.
        expect(app.opened().skip(before).first, isNot(startsWith('http')));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a song kept to play next, chosen in another list without the '
      'server, plays from the device, and so do the kept songs after it', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final app = await _App.start(keepAhead: true);
      try {
        final songs = [
          for (final id in ['a', 'b', 'c', 'd']) _track(id, 30),
        ];
        for (final song in songs) {
          app.server.songs[song.id] = _silence(30);
        }
        app.server.songs['x'] = _silence(30);
        await app.play(songs);
        await app.until('b, c and d to be kept', () {
          final kept = app.container.read(songCacheProvider);
          return ['b', 'c', 'd'].every(kept.contains);
        });
        await app.serverGone();
        await app.until(
          'the app to find the server gone',
          () => !app.container.read(onlineProvider),
        );

        // A list from here and there: c chosen, d after it, both kept.
        final list = [_track('x', 30), songs[2], _track('x', 30), songs[3]];
        app.say('chose c');
        await app.controller.playList([
          for (final track in list) QueueItem(track: track, albumTitle: ''),
        ], startAt: 1);
        await app.until(
          'c to play from the device',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
          timeout: const Duration(seconds: 15),
        );
        expect(app.engine.playingUrl, contains('c.wav'));
        expect(app.engine.queued, hasLength(list.length));
        expect(app.engine.queued[3], contains('d.wav'));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('a downloaded song chosen from a long list without the server '
      'plays at once, whatever libmpv still does with the list before', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final app = await _App.start(onDevice: {'d': _silence(20)});
      try {
        final before = [for (var n = 0; n < 300; n++) _track('x$n', 60)];
        final list = [
          for (var n = 0; n < 300; n++) n == 150 ? _track('d', 20) : before[n],
        ];
        await app.serverGone();
        // As the queue kept from before comes back as the app opens: where
        // it was, waiting for the server, while libmpv tries each of its
        // songs from the server in turn.
        await app.controller.playList(
          [for (final track in before) QueueItem(track: track, albumTitle: '')],
          startAt: 0,
          play: false,
        );
        expect(app.playback.waiting, isTrue);
        await app.wait(const Duration(milliseconds: 300));
        app.say('chose d');
        await app.controller.playList([
          for (final track in list) QueueItem(track: track, albumTitle: ''),
        ], startAt: 150);
        await app.until(
          'd to play',
          () =>
              app.playback.index == 150 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 2),
          timeout: const Duration(seconds: 15),
        );
        expect(app.playback.current?.track.id, 'd');
        expect(app.playback.waiting, isFalse);
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });

  testWidgets('the queue run out without the server, autoplay plays on once '
      'it is back', (tester) async {
    await tester.runAsync(() async {
      final app = await _App.start(onDevice: {'a': _silence(10)});
      try {
        app.server.songs['b'] = _silence(30);
        app.server.radio.add({
          'kind': 'track',
          'track': ListedTrack(track: _track('b', 30)).toJson(),
        });
        app.server.goes();
        await app.play([_track('a', 10)]);
        await app.until(
          'the app to find the server gone',
          () => !app.container.read(onlineProvider),
        );
        await app.until(
          'a to end',
          () =>
              !app.playback.playing &&
              app.furthest(0) > const Duration(seconds: 9),
          timeout: const Duration(seconds: 30),
        );
        app.say(
          'ended: position now ${app.position}, played to ${app.furthest(0)}',
        );
        expect(app.playback.queue, hasLength(1));

        await app.serverBack();
        await app.until(
          'autoplay to play on',
          () =>
              app.playback.index == 1 &&
              app.playback.playing &&
              app.position > const Duration(seconds: 1),
        );
        expect(app.server.radioAsked, greaterThan(0));
        expect(app.playback.error, isNull);
      } finally {
        await app.close();
      }
    });
  });
  testWidgets(
    'with no audio output, it waits paused at the song it was on and says '
    'so, rather than pass over the queue; Play plays on once there is one',
    (tester) async {
      await tester.runAsync(() async {
        final app = await _App.start(silent: false);
        try {
          for (final id in ['a', 'b', 'c']) {
            app.server.songs[id] = _silence(30);
          }
          await app.play([_track('a', 30), _track('b', 30), _track('c', 30)]);
          await app.until(
            'three seconds in',
            () => app.position > const Duration(seconds: 3),
          );
          expect(await app.engine.audioOutput(), isNot('null'));

          // As the computer's output goes, as a disconnected Remote Desktop
          // session's does.
          await app.engine.useAudioDevice(
            'wasapi/{00000000-0000-0000-0000-000000000000}',
          );
          app.say('output gone at ${app.position}');
          await app.until(
            'it to say so',
            () => app.playback.error == NoAudioOutput.message,
          );
          final at = app.position;
          await app.wait(const Duration(seconds: 3));
          expect(app.playback.playing, isFalse);
          expect(app.playback.index, 0);
          expect(app.playback.error, NoAudioOutput.message);
          expect(app.indexes, {0});
          expect(app.position - at, lessThan(const Duration(seconds: 1)));

          // Still none: Play leaves it there.
          await app.controller.resume();
          await app.wait(const Duration(seconds: 1));
          expect(app.playback.playing, isFalse);
          expect(app.playback.index, 0);
          expect(app.playback.error, NoAudioOutput.message);

          await app.engine.useAudioDevice('auto');
          await app.wait(const Duration(milliseconds: 500));
          await app.controller.resume();
          await app.until(
            'a to play on from where it paused',
            () =>
                app.playback.playing &&
                app.position > at + const Duration(seconds: 1),
          );
          expect(app.playback.index, 0);
          expect(app.playback.error, isNull);
          expect(app.wentBack(0), isFalse);
        } finally {
          await app.close();
        }
      });
    },
    skip: !Platform.isWindows,
  );
}
