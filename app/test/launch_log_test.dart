import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/logging/launch_log.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/logging/start_logging_io.dart';

void main() {
  group('the command line', () {
    test('asks for no log unless told to', () {
      expect(LaunchOptions.parse([]).log, isFalse);
      expect(LaunchOptions.parse(['--logs', '-log', 'log']).log, isFalse);
    });

    test('--log keeps one in the app\'s own file', () {
      final options = LaunchOptions.parse(['--log']);
      expect(options.log, isTrue);
      expect(options.logFile, isNull);
      expect(LaunchOptions.parse(['--log=']).logFile, isNull);
    });

    test('--log=<file> keeps one in that file', () {
      final options = LaunchOptions.parse(['--log=/home/me/modulo.log']);
      expect(options.log, isTrue);
      expect(options.logFile, '/home/me/modulo.log');
    });

    test('ignores what it does not know, and the last --log wins', () {
      final options = LaunchOptions.parse([
        '--log=first.log',
        '--something-else',
        '--log=second.log',
      ]);
      expect(options.logFile, 'second.log');
      expect(LaunchOptions.parse(['--log=first.log', '--log']).logFile, isNull);
    });
  });

  group('an entry', () {
    late List<String> written;
    late LaunchLog log;

    setUp(() {
      written = [];
      log = LaunchLog(
        written.add,
        clock: () => DateTime.utc(2026, 11, 22, 23, 4, 32, 123),
      );
    });

    test('is a line with its time, level and who said it', () {
      log.write('Could not save it', name: 'modulo.auth', level: 900);
      log.write('Nothing to say about it');
      expect(written, [
        '2026-11-22T23:04:32.123Z WARN modulo.auth: Could not save it\n',
        '2026-11-22T23:04:32.123Z: Nothing to say about it\n',
      ]);
    });

    test('carries its error and stack trace indented, in one write', () {
      log.write(
        'Failed',
        name: 'modulo',
        error: 'line one\r\nline two',
        stackTrace: StackTrace.fromString('#0 a (a.dart:1)\n#1 b (b.dart:2)\n'),
        level: 1000,
      );
      expect(written, [
        '2026-11-22T23:04:32.123Z ERROR modulo: Failed\n'
            '  line one\n'
            '  line two\n'
            '  #0 a (a.dart:1)\n'
            '  #1 b (b.dart:2)\n',
      ]);
    });

    test('hides tokens, passwords and keys', () {
      log.write(
        'GET /stream?token=abc123&format=opus Authorization: Bearer eyJhbGc.x',
        error: '{"token": "s3cret", "name": "Home-Rig"} password=hunter2',
      );
      final entry = written.single;
      for (final secret in ['abc123', 'eyJhbGc', 's3cret', 'hunter2']) {
        expect(entry, isNot(contains(secret)));
      }
      expect(entry, contains('token=<hidden>&format=opus'));
      expect(entry, contains('Bearer <hidden>'));
      expect(entry, contains('"token": "<hidden>", "name": "Home-Rig"'));
      expect(entry, contains('password=<hidden>'));
    });

    test('leaves words that only name a secret alone', () {
      const text =
          'Could not save the sign-in token; the password is unchanged';
      expect(hideSecrets(text), text);
    });

    test('that cannot be written does not stop the app', () {
      final broken = LaunchLog((_) => throw const FileSystemException('full'));
      expect(() => broken.write('anything'), returnsNormally);
    });

    test("libmpv's levels become the log's", () {
      expect(levelName(levelOfMpv('fatal')), 'ERROR');
      expect(levelName(levelOfMpv('error')), 'ERROR');
      expect(levelName(levelOfMpv('warn')), 'WARN');
      expect(levelName(levelOfMpv('info')), 'INFO');
      expect(levelName(levelOfMpv('v')), isNull);
    });
  });

  test('log() writes to the log only when there is one', () {
    final written = <String>[];
    log('before there is one');
    LaunchLog.current = LaunchLog(written.add);
    try {
      log('Could not save the sign-in token', name: 'modulo.auth');
    } finally {
      LaunchLog.current = null;
    }
    log('after');
    expect(
      written.single,
      contains('modulo.auth: Could not save the sign-in token'),
    );
  });

  test('errors nothing caught are logged, and still handled as before', () {
    final flutterBefore = FlutterError.onError;
    final platformBefore = PlatformDispatcher.instance.onError;
    try {
      final presented = <FlutterErrorDetails>[];
      FlutterError.onError = presented.add;
      PlatformDispatcher.instance.onError = (error, stackTrace) => true;
      final written = <String>[];
      logUncaughtErrors(LaunchLog(written.add));

      FlutterError.reportError(
        FlutterErrorDetails(
          exception: StateError('boom'),
          stack: StackTrace.fromString('#0 build (shell.dart:9)'),
          context: ErrorDescription('while building the shell'),
        ),
      );
      expect(presented, hasLength(1));
      expect(
        written.single,
        allOf(
          contains(
            'ERROR flutter: Flutter caught an error thrown while building the shell',
          ),
          contains('Bad state: boom'),
          contains('#0 build (shell.dart:9)'),
        ),
      );

      final handled = PlatformDispatcher.instance.onError!(
        StateError('lost'),
        StackTrace.empty,
      );
      expect(handled, isTrue);
      expect(
        written.last,
        allOf(contains('Uncaught error'), contains('Bad state: lost')),
      );
    } finally {
      FlutterError.onError = flutterBefore;
      PlatformDispatcher.instance.onError = platformBefore;
    }
  });

  group('the log file', () {
    late Directory folder;

    setUp(() => folder = Directory.systemTemp.createTempSync('modulo-log-'));
    tearDown(() => folder.deleteSync(recursive: true));

    String read(File file) => file.readAsStringSync();
    int starts(File file) => 'Modulo started on '.allMatches(read(file)).length;

    test('is made with its folder, and says how the app started', () {
      final file = File('${folder.path}/logs/modulo.log');
      final log = openLaunchLog(file, ['--log=${file.path}'])!..close();
      expect(log, isNotNull);
      expect(
        read(file),
        allOf(
          contains(
            'INFO modulo: Modulo started on ${Platform.operatingSystem}',
          ),
          contains('arguments: --log=${file.path}'),
        ),
      );
    });

    test('keeps earlier runs', () {
      final file = File('${folder.path}/modulo.log');
      openLaunchLog(file, [])!
        ..write('from the run that crashed')
        ..close();
      openLaunchLog(file, [])!.close();
      expect(starts(file), 2);
      expect(read(file), contains('from the run that crashed'));
    });

    test('starts over once it has grown too big', () {
      final file = File('${folder.path}/modulo.log');
      openLaunchLog(file, [])!
        ..write('an old run')
        ..close();
      openLaunchLog(file, [], maxBytes: 10)!.close();
      expect(starts(file), 1);
      expect(read(file), isNot(contains('an old run')));
    });

    test('that cannot be written means no log, not a failed start', () {
      expect(openLaunchLog(File(folder.path), []), isNull);
    });
  });

  test('without --log, starting logs nothing', () async {
    final flutterBefore = FlutterError.onError;
    await startLogging(['--something-else']);
    expect(LaunchLog.current, isNull);
    expect(FlutterError.onError, same(flutterBefore));
  });
}
