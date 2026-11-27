// Administration: who is offered it, what it shows of the server, how it
// keeps up to date, and what it lets administrators change.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/admin/accounts_section.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/admin/admin_page.dart';
import 'package:modulo/features/admin/library_card.dart';
import 'package:modulo/features/admin/server_card.dart';
import 'package:modulo/features/admin/storage_card.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/page_stack.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// What only administrators may ask.
Iterable<Uri> _adminRequests(FakeServer server) => server.requests.where(
  (url) =>
      url.path.contains('/admin/') ||
      url.path.startsWith('/api/v1/users') ||
      url.path == '/api/v1/library/scan',
);

int _asked(FakeServer server, String what) =>
    server.requests.where((url) => url.path == '/api/v1/admin/$what').length;

Map<String, dynamic> _part(Map<String, dynamic> json, String key) =>
    json[key] as Map<String, dynamic>;

/// Lets [seconds] pass as they would, a frame each second.
Future<void> _pass(WidgetTester tester, int seconds) async {
  for (var i = 0; i < seconds; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(FilledButton, label));
  await tester.pumpAndSettle();
}

Future<void> _openAccountMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account').first);
  await tester.pumpAndSettle();
}

Future<void> _closeMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(5, 300));
  await tester.pumpAndSettle();
}

void main() {
  group('is for administrators', () {
    for (final (name, size) in [('a phone', phone), ('a window', desktop)]) {
      testWidgets('offered to them in the account menu, on $name', (
        tester,
      ) async {
        await pumpApp(tester, size, start: Destination.home);
        await openAdministration(tester);

        expect(find.byType(AdminPage), findsOneWidget);
        expect(find.text('Modulo 0.1.0'), findsOneWidget);
      });

      testWidgets('not offered to anyone else, nor asked for, on $name', (
        tester,
      ) async {
        final server = FakeServer()..addAccount('sam', 'long enough');
        final token = server.startSession('sam');
        await pumpApp(
          tester,
          size,
          server: server,
          token: token,
          start: Destination.home,
        );

        await _openAccountMenu(tester);
        expect(find.text('Settings'), findsOneWidget);
        expect(find.text('Administration'), findsNothing);

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Administration'), findsNothing);
        expect(_adminRequests(server), isEmpty);
      });
    }

    testWidgets('someone else who gets to the page is shown none of it', (
      tester,
    ) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      final token = server.startSession('sam');
      await pumpApp(tester, desktop, server: server, token: token);

      ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
          .read(pageStacksProvider.notifier)
          .push(Destination.library, const AdminPlace());
      await tester.pumpAndSettle();

      expect(find.text('For administrators'), findsOneWidget);
      expect(find.byType(ServerCard), findsNothing);
      expect(_adminRequests(server), isEmpty);
    });

    testWidgets('it goes away from someone demoted while looking at it', (
      tester,
    ) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      app.server.accounts['admin']!.isAdmin = false;
      await _pass(tester, 6);

      expect(find.text('For administrators'), findsOneWidget);
      expect(find.byType(ServerCard), findsNothing);
      await _openAccountMenu(tester);
      expect(find.text('Administration'), findsNothing);
      await _closeMenu(tester);
    });

    testWidgets('someone made an administrator is soon offered it', (
      tester,
    ) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      final token = server.startSession('sam');
      await pumpApp(tester, desktop, server: server, token: token);

      server.accounts['sam']!.isAdmin = true;
      // Opening the menu asks again who this is.
      await _openAccountMenu(tester);
      await _closeMenu(tester);
      await _openAccountMenu(tester);

      expect(find.text('Administration'), findsOneWidget);
      await _closeMenu(tester);
    });

    testWidgets('someone disabled is signed out when next asked after', (
      tester,
    ) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      final token = server.startSession('sam');
      await pumpApp(tester, desktop, server: server, token: token);

      server.accounts['sam']!.disabled = true;
      await _openAccountMenu(tester);

      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('someone disabled is told so when signing in', (tester) async {
      final server = FakeServer();
      server.addAccount('sam', 'long enough').disabled = true;
      await pumpApp(tester, desktop, server: server, token: null);

      await tester.enterText(field('Username'), 'sam');
      await tester.enterText(field('Password'), 'long enough');
      await _press(tester, 'Sign in');

      expect(
        find.text(
          'This account is disabled; ask an administrator to enable it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the web app has it, and changes things by cookie', (
      tester,
    ) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      await pumpApp(tester, desktop, server: server, browser: true);
      await openAdministration(tester);

      await changeAccount(tester, 'sam', 'Make administrator');
      await _press(tester, 'Make administrator');

      expect(server.accounts['sam']!.isAdmin, isTrue);
    });
  });

  group('is laid out', () {
    testWidgets('in one column on a phone', (tester) async {
      await pumpApp(tester, phone);
      await openAdministration(tester);

      Offset at(Type card) =>
          tester.getTopLeft(find.byType(card, skipOffstage: false));
      expect(at(AccountsSection).dx, at(ServerCard).dx);
      expect(at(LibraryCard).dy, greaterThan(at(ServerCard).dy));
      expect(at(AccountsSection).dy, greaterThan(at(StorageCard).dy));
    });

    testWidgets('in two in a wide window', (tester) async {
      await pumpApp(tester, desktop);
      await openAdministration(tester);

      Offset at(Type card) =>
          tester.getTopLeft(find.byType(card, skipOffstage: false));
      expect(at(AccountsSection).dy, at(ServerCard).dy);
      expect(at(AccountsSection).dx, greaterThan(at(ServerCard).dx + 200));
    });
  });

  group('shows', () {
    testWidgets('a server that is well, with nothing needing attention', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      await openAdministration(tester);

      expect(find.text('Needs attention'), findsNothing);
      for (final shown in [
        'Modulo 0.1.0',
        'Running for 3 days 4 hours · core 0.1.0',
        'Version 2026.10.22',
        'Version 7.1',
        '1,234',
        '15,678',
        '12,001',
        '12,001 of 12,001 done',
        '9,001 of 12,001 done',
        '3,000 waiting · 1 could not be measured',
        '800 GB',
        '12 GB',
        '340 MB',
        '100 GB free of 400 GB',
      ]) {
        expect(find.text(shown, skipOffstage: false), findsOneWidget);
      }
      expect(find.text('Working', skipOffstage: false), findsNWidgets(2));
    });

    testWidgets('what needs attention, above everything else', (tester) async {
      final server = FakeServer();
      final youtube = _part(server.status, 'youtube_music');
      youtube['streams'] = {'state': 'resting', 'resting_seconds': 600};
      youtube['searches'] = {'state': 'resting', 'resting_seconds': 60};
      _part(server.status, 'scan')['last_error'] = 'The folder is gone.';
      server.tools['ytdlp'] = {'state': 'not_found', 'version': null};
      server.tools['ffmpeg'] = {'state': 'failed', 'version': null};
      (server.storage['disks'] as List<Map<String, dynamic>>).first['low'] =
          true;
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      expect(find.text('Needs attention'), findsOneWidget);
      for (final title in [
        'yt-dlp is missing',
        'ffmpeg cannot be run',
        'YouTube Music is resting for streams',
        'YouTube Music is resting for searches',
        'The music folder scan stopped early',
        "The server's data disk is nearly full",
      ]) {
        expect(find.text(title, skipOffstage: false), findsOneWidget);
      }
      expect(
        tester.getTopLeft(find.text('Needs attention')).dy,
        lessThan(
          tester.getTopLeft(find.byType(ServerCard, skipOffstage: false)).dy,
        ),
      );
      // Each of the two says until when it rests.
      expect(
        find.textContaining(RegExp('^Resting until '), skipOffstage: false),
        findsNWidgets(2),
      );
    });

    testWidgets('no need of yt-dlp with YouTube Music turned off', (
      tester,
    ) async {
      final server = FakeServer();
      _part(server.status, 'youtube_music')
        ..['enabled'] = false
        ..['streams'] = null
        ..['searches'] = null;
      server.tools['ytdlp'] = {'state': 'not_set', 'version': null};
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      expect(find.text('Needs attention'), findsNothing);
      expect(find.text('Turned off as a source of audio'), findsOneWidget);
      expect(find.text('Not searched'), findsOneWidget);
    });

    testWidgets('the queues as counts', (tester) async {
      final server = FakeServer();
      final queues = _part(server.status, 'queues');
      queues['fill'] = {'waiting': 4, 'running': 1};
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await scrollTo(tester, find.text('Missing audio'));
      expect(find.text('1 under way · 4 waiting'), findsOneWidget);
      expect(find.text('Nothing waiting'), findsOneWidget);
    });

    testWidgets('failures, each by its song, artist and reason', (
      tester,
    ) async {
      final server = FakeServer();
      final failed = DateTime.now().subtract(
        const Duration(hours: 2, minutes: 1),
      );
      final at = failed.millisecondsSinceEpoch ~/ 1000;
      server.fetchFailures.addAll([
        {
          'kind': 'upgrade',
          'title': 'Airbag',
          'artist': 'Radiohead',
          'error': 'Nobody shares it.',
          'failed_at': at,
        },
        {
          'kind': 'fill',
          'title': 'A song someone streamed',
          'artist': null,
          'error': 'Video unavailable',
          'failed_at': at,
        },
        for (var i = 0; i < 4; i++)
          {
            'kind': 'fill',
            'title': 'Older $i',
            'artist': null,
            'error': 'Not found.',
            'failed_at': at,
          },
      ]);
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await scrollTo(tester, find.text('Recent failures'));
      expect(find.text('Radiohead · Upgrade · 2 hr ago'), findsOneWidget);
      expect(find.text('Airbag', skipOffstage: false), findsOneWidget);
      expect(
        find.text('Nobody shares it.', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.text('A song someone streamed', skipOffstage: false),
        findsOneWidget,
      );
      expect(find.text('Fetch · 2 hr ago', skipOffstage: false), findsWidgets);
      expect(
        find.text('Video unavailable', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.textContaining('can be one someone streamed or favorited'),
        findsOneWidget,
      );
      expect(find.text('Older 3', skipOffstage: false), findsNothing);

      await scrollTo(tester, find.text('Show all 6'));
      await tester.tap(find.text('Show all 6'));
      await tester.pumpAndSettle();
      expect(find.text('Older 3', skipOffstage: false), findsOneWidget);
    });

    testWidgets('the files a scan could not read', (tester) async {
      final server = FakeServer();
      _part(_part(server.status, 'scan'), 'last_scan')
        ..['failed'] = 3
        ..['failures'] = [
          {'path': 'Someone/broken.flac', 'error': 'not a FLAC file'},
        ];
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await scrollTo(tester, find.text('3 files could not be read'));
      await tester.tap(find.text('3 files could not be read'));
      await tester.pumpAndSettle();

      expect(find.text('Someone/broken.flac'), findsOneWidget);
      expect(find.text('not a FLAC file'), findsOneWidget);
      expect(find.text('And 2 more.'), findsOneWidget);
    });

    testWidgets('a disk with both the data and the music once', (tester) async {
      final server = FakeServer();
      final disks = server.storage['disks'] as List<Map<String, dynamic>>;
      disks.first['low'] = true;
      disks.add({
        ...disks.first,
        'holds': 'music',
        // A little written between the server's asking of each.
        'free_bytes': (disks.first['free_bytes'] as int) - 4096,
      });
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      expect(
        find.text('The disk with the data and music', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.text('The disk with the data and music is nearly full'),
        findsOneWidget,
      );
      expect(find.textContaining("music folder's disk"), findsNothing);
    });

    testWidgets('two disks as two', (tester) async {
      final server = FakeServer();
      (server.storage['disks'] as List<Map<String, dynamic>>).add({
        'holds': 'music',
        'free_bytes': 900 * 1024 * 1024 * 1024,
        'total_bytes': 4000 * 1024 * 1024 * 1024,
        'low': false,
      });
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      for (final disk in [
        "The server's data disk",
        "The music folder's disk",
      ]) {
        expect(find.text(disk, skipOffstage: false), findsOneWidget);
      }
    });

    testWidgets('no way to scan where there is no music folder', (
      tester,
    ) async {
      final server = FakeServer();
      server.status['scan'] = null;
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      expect(find.text('Scan now', skipOffstage: false), findsNothing);
      expect(
        find.text('None set up (MODULO_MUSIC_DIR)', skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('what it can of a server from before it', (tester) async {
      final server = FakeServer()..beforeAdministration = true;
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      expect(
        find.text('This server is older than the app. Update it to see this.'),
        findsWidgets,
      );
      // Those it already had.
      expect(find.text('Accounts'), findsOneWidget);
      expect(find.text('Where audio comes from'), findsOneWidget);
      expect(find.text('Administrator · You'), findsOneWidget);
    });

    testWidgets('why, and a way to try again, when it cannot load', (
      tester,
    ) async {
      final server = FakeServer()..statusFailure = 'the database is busy';
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);
      expect(find.text('The database is busy.'), findsWidgets);

      server.statusFailure = null;
      await tester.tap(find.byTooltip('Try again').first);
      await tester.pumpAndSettle();

      expect(find.text('Modulo 0.1.0'), findsOneWidget);
    });
  });

  group('keeps up to date', () {
    testWidgets('every few seconds while it can be seen', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      expect(_asked(app.server, 'status'), 1);

      _part(app.server.status, 'library')['albums'] = 4321;
      await _pass(tester, 6);

      expect(_asked(app.server, 'status'), 2);
      expect(find.text('4,321', skipOffstage: false), findsOneWidget);
      // What takes the server more work waits longer.
      expect(_asked(app.server, 'storage'), 1);
      await _pass(tester, 60);
      expect(_asked(app.server, 'storage'), 2);
    });

    testWidgets('not while another page is over it', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      await openSettings(tester);

      final before = _adminRequests(app.server).length;
      await _pass(tester, 70);
      expect(_adminRequests(app.server), hasLength(before));

      // Back on it, all of it is asked for again at once.
      final status = _asked(app.server, 'status');
      final storage = _asked(app.server, 'storage');
      await tester.tap(find.byTooltip('Back').last);
      await tester.pumpAndSettle();
      expect(_asked(app.server, 'status'), status + 1);
      expect(_asked(app.server, 'storage'), storage + 1);
    });

    testWidgets('not while another section shows', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      await tester.tap(inNavigation('Home'));
      await tester.pumpAndSettle();

      final before = _adminRequests(app.server).length;
      await _pass(tester, 70);

      expect(_adminRequests(app.server), hasLength(before));
    });

    testWidgets('not under the full player', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      final navigator = Navigator.of(tester.element(find.byType(AdminPage)));
      navigator.push(FullPlayerRoute());
      await tester.pumpAndSettle();

      final before = _adminRequests(app.server).length;
      await _pass(tester, 70);
      expect(_adminRequests(app.server), hasLength(before));

      navigator.pop();
      await tester.pumpAndSettle();
      expect(_adminRequests(app.server).length, greaterThan(before));
    });

    testWidgets('again at once when the server is found again', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      app.server.unreachable = true;
      await _pass(tester, 6);
      final storage = _asked(app.server, 'storage');
      app.server.unreachable = false;
      await _pass(tester, 12);

      expect(_asked(app.server, 'storage'), greaterThan(storage));
      expect(find.textContaining('Not up to date.'), findsNothing);
    });

    testWidgets('without blinking while what failed is asked for again', (
      tester,
    ) async {
      final server = FakeServer()..statusFailure = 'the database is busy';
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      server.statusDelay = const Duration(seconds: 2);
      // Into the wait for the next answer, frame by frame.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('The database is busy.'), findsWidgets);
      }

      server.statusDelay = null;
      await _pass(tester, 8);
    });

    testWidgets('not while the app is out of sight', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      void become(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);

      become(AppLifecycleState.inactive);
      become(AppLifecycleState.hidden);
      final before = _adminRequests(app.server).length;
      await tester.pump(const Duration(seconds: 70));
      expect(_adminRequests(app.server), hasLength(before));

      become(AppLifecycleState.inactive);
      become(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_adminRequests(app.server).length, greaterThan(before));
    });

    testWidgets('keeping what it had when an update fails', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      app.server.statusFailure = 'the database is busy';
      await _pass(tester, 6);
      expect(find.text('Modulo 0.1.0'), findsOneWidget);
      expect(
        find.text('Not up to date. The database is busy.'),
        findsOneWidget,
      );

      app.server.statusFailure = null;
      await _pass(tester, 6);
      expect(find.textContaining('Not up to date.'), findsNothing);
    });

    testWidgets('failures too, when a queue has moved', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);
      final before = _asked(app.server, 'failures');

      _part(app.server.status, 'queues')['fill'] = {'waiting': 2, 'running': 0};
      await _pass(tester, 6);

      expect(_asked(app.server, 'failures'), before + 1);
    });

    testWidgets('at once when asked to', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      _part(app.server.status, 'library')['albums'] = 7;
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      expect(find.text('7', skipOffstage: false), findsOneWidget);
    });
  });

  group('lets administrators', () {
    testWidgets('start a scan, once at a time', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      await scrollTo(tester, find.text('Scan now'));
      await tester.tap(find.text('Scan now'));
      await tester.pumpAndSettle();

      expect(app.server.scansStarted, 1);
      expect(find.text('Being scanned now'), findsOneWidget);
      final button = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Scan now'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('have the programs checked again', (tester) async {
      final app = await pumpApp(tester, desktop);
      await openAdministration(tester);

      app.server.tools['ytdlp'] = {'state': 'ready', 'version': '2026.11.20'};
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();

      expect(
        app.server.requests.where(
          (url) =>
              url.path == '/api/v1/admin/tools' &&
              url.queryParameters['refresh'] == 'true',
        ),
        hasLength(1),
      );
      expect(find.text('Version 2026.11.20'), findsOneWidget);
    });

    testWidgets(
      'see who is who, and change nothing of their own but its name',
      (tester) async {
        final server = FakeServer()..addAccount('sam', 'long enough');
        server.startSession('sam');
        await pumpApp(tester, desktop, server: server);
        await openAdministration(tester);

        expect(find.text('Administrator · You'), findsOneWidget);
        expect(
          find.textContaining('1 device · Seen 5 min ago · Created '),
          findsNWidgets(2),
        );
        expect(find.byTooltip('Change sam'), findsOneWidget);

        await tester.tap(find.byTooltip('Change admin'));
        await tester.pumpAndSettle();
        expect(find.text('Rename'), findsOneWidget);
        for (final other in ['Remove as administrator', 'Disable', 'Delete']) {
          expect(find.text(other), findsNothing, reason: other);
        }
      },
    );

    testWidgets('rename an account in place, and it stays signed in', (
      tester,
    ) async {
      final server = FakeServer()
        ..addAccount('sam', 'long enough')
        ..addAccount('kim', 'long enough');
      server.startSession('sam');
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);
      final name = find.descendant(
        of: find.byType(AccountsSection),
        matching: find.byType(TextField),
      );

      await changeAccount(tester, 'sam', 'Rename');
      expect(tester.widget<TextField>(name).controller!.text, 'sam');

      // Another's, whatever its case: said in place.
      await tester.enterText(name, 'KIM');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('That username is already taken.'), findsOneWidget);
      expect(server.accounts, contains('sam'));
      // Still there to type into.
      final typing = find.descendant(
        of: find.byType(AccountsSection),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(typing).focusNode.hasFocus, isTrue);

      await tester.enterText(name, ' samuel ');
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(name, findsNothing);
      expect(find.text('samuel'), findsOneWidget);
      expect(find.text('sam'), findsNothing);
      expect(server.accounts['samuel']?.username, 'samuel');
      expect(server.sessions.values, contains('samuel'));

      // Escape leaves it as it was.
      await changeAccount(tester, 'samuel', 'Rename');
      await tester.enterText(name, 'someone');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(name, findsNothing);
      expect(find.text('samuel'), findsOneWidget);
      expect(server.accounts, isNot(contains('someone')));
    });

    testWidgets('rename oneself, and be called it at once', (tester) async {
      final server = FakeServer();
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await changeAccount(tester, 'admin', 'Rename');
      await tester.enterText(
        find.descendant(
          of: find.byType(AccountsSection),
          matching: find.byType(TextField),
        ),
        'boss',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(AccountsSection),
          matching: find.text('boss'),
        ),
        findsOneWidget,
      );
      expect(find.text('Administrator · You'), findsOneWidget);
      final session = ProviderScope.containerOf(
        tester.element(find.byType(AccountsSection)),
      ).read(sessionProvider);
      expect(session.value!.user.username, 'boss');
    });

    testWidgets('make and unmake an administrator, asking first', (
      tester,
    ) async {
      final server = FakeServer();
      final sam = server.addAccount('sam', 'long enough');
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await changeAccount(tester, 'sam', 'Make administrator');
      expect(find.text('Make sam an administrator?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sam.isAdmin, isFalse);

      await changeAccount(tester, 'sam', 'Make administrator');
      await _press(tester, 'Make administrator');
      expect(sam.isAdmin, isTrue);
      expect(find.text('Administrator'), findsOneWidget);

      await changeAccount(tester, 'sam', 'Remove as administrator');
      await _press(tester, 'Remove');
      expect(sam.isAdmin, isFalse);
      expect(find.text('Administrator'), findsNothing);
    });

    testWidgets('disable an account, asking first, and enable it', (
      tester,
    ) async {
      final server = FakeServer();
      final sam = server.addAccount('sam', 'long enough');
      server.startSession('sam');
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await changeAccount(tester, 'sam', 'Disable');
      expect(find.text('Disable sam?'), findsOneWidget);
      await _press(tester, 'Disable');
      expect(sam.disabled, isTrue);
      expect(server.sessions.values, isNot(contains('sam')));
      expect(find.text('Disabled'), findsOneWidget);
      expect(find.textContaining('Not signed in'), findsOneWidget);

      await changeAccount(tester, 'sam', 'Enable');
      expect(sam.disabled, isFalse);
      expect(find.text('Disabled'), findsNothing);
    });

    testWidgets('reset a password, knowing what that allows', (tester) async {
      final server = FakeServer();
      final sam = server.addAccount('sam', 'long enough');
      server.startSession('sam');
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await changeAccount(tester, 'sam', 'Reset password');
      expect(find.text("Reset sam's password"), findsOneWidget);
      expect(
        find.textContaining(
          'you included, can sign in as them and see their private library, '
          'favorites, playlists and plays.',
        ),
        findsOneWidget,
      );

      await tester.enterText(field('New password'), 'short');
      await _press(tester, 'Reset');
      expect(
        find.text('The new password needs at least 8 characters.'),
        findsOneWidget,
      );

      await tester.enterText(field('New password'), 'another password');
      await tester.enterText(field('New password again'), 'another passwork');
      await _press(tester, 'Reset');
      expect(find.text('The two passwords are not the same.'), findsOneWidget);
      expect(sam.password, 'long enough');

      await tester.enterText(field('New password again'), 'another password');
      await _press(tester, 'Reset');
      expect(sam.password, 'another password');
      expect(server.sessions.values, isNot(contains('sam')));
      expect(
        find.text('Password reset. sam has to sign in again.'),
        findsOneWidget,
      );
    });

    testWidgets('hear why a change was refused', (tester) async {
      final server = FakeServer()..addAccount('sam', 'long enough');
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      await changeAccount(tester, 'sam', 'Delete');
      // Someone else deleted it first.
      server.accounts.remove('sam');
      await _press(tester, 'Delete');

      expect(find.text('No such user.'), findsOneWidget);
      expect(find.text('sam'), findsNothing);
    });

    // Tooltips and menus are overlays, which is where desktop engines have
    // refused semantics updates: the contract is checked after each test.
    testWidgets('do all that with a mouse', (tester) async {
      final server = FakeServer();
      final sam = server.addAccount('sam', 'long enough')..disabled = true;
      await pumpApp(tester, desktop, server: server);
      await openAdministration(tester);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byTooltip('Refresh')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      final menu = find.byTooltip('Change sam');
      await mouse.moveTo(tester.getCenter(menu));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await mouse.down(tester.getCenter(menu));
      await mouse.up();
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('Enable')));
      await tester.pump(const Duration(seconds: 1));
      await mouse.down(tester.getCenter(find.text('Enable')));
      await mouse.up();
      await tester.pumpAndSettle();

      expect(sam.disabled, isFalse);

      // Renaming, by way of its buttons' tooltips, and not after all.
      Future<void> click(Finder target) async {
        await mouse.moveTo(tester.getCenter(target));
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        await mouse.down(tester.getCenter(target));
        await mouse.up();
        await tester.pumpAndSettle();
      }

      await click(menu);
      await click(find.text('Rename'));
      await mouse.moveTo(tester.getCenter(find.byTooltip('Save')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await click(find.byTooltip('Cancel'));

      expect(find.text('sam'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AccountsSection),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
    });
  });

  group('says', () {
    test('sizes as file managers do', () {
      expect(formatBytes(0), '0 bytes');
      expect(formatBytes(512), '512 bytes');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(1024 * 1024 - 1), '1.0 MB');
      expect(formatBytes(340 * 1024 * 1024), '340 MB');
      expect(formatBytes(5 * 1024 * 1024 * 1024), '5.0 GB');
    });

    test('numbers with their thousands marked', () {
      expect(formatCount(0), '0');
      expect(formatCount(999), '999');
      expect(formatCount(1000), '1,000');
      expect(formatCount(1234567), '1,234,567');
      expect(countOf(1, 'file'), '1 file');
      expect(countOf(0, 'file'), '0 files');
    });

    test('how long, and how long ago', () {
      expect(formatSpan(const Duration(seconds: 20)), 'less than a minute');
      expect(formatSpan(const Duration(minutes: 61)), '1 hour 1 minute');
      expect(formatSpan(const Duration(days: 2)), '2 days');

      final now = DateTime(2026, 11, 22, 12);
      String ago(Duration since) => formatAgo(now.subtract(since), now);
      expect(ago(const Duration(seconds: -40)), 'just now');
      expect(ago(const Duration(minutes: 5)), '5 min ago');
      expect(ago(const Duration(hours: 3)), '3 hr ago');
      expect(ago(const Duration(days: 1)), '1 day ago');
      expect(ago(const Duration(days: 40)), '13 Oct 2026');
    });
  });
}
