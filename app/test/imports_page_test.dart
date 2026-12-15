import 'dart:convert';
import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/imports/export_reader.dart';
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/widgets/format.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, Object?> _stream(String ts, String title, String artist) => {
  'ts': ts,
  'platform': 'Android OS',
  'ms_played': 200000,
  'master_metadata_track_name': title,
  'master_metadata_album_artist_name': artist,
  'master_metadata_album_album_name': 'An Album',
  'spotify_track_uri': 'spotify:track:$title',
  'reason_end': 'trackdone',
};

Map<String, Object?> _entry(String title, String artist) => {
  'track': {
    'trackName': title,
    'artistName': artist,
    'albumName': 'An Album',
    'trackUri': 'spotify:track:$title',
  },
  'addedDate': '2026-10-01',
};

ChosenFile _file(String name, Object json) =>
    ChosenFile.bytes(name, utf8.encode(jsonEncode(json)));

/// A small Spotify export: six plays over two years, a playlist of five,
/// two liked songs, an album and three artists.
List<ChosenFile> _spotify() => [
  _file('Streaming_History_Audio_2024-2025_0.json', [
    _stream('2024-03-01T10:05:00Z', 'Teardrop', 'Massive Attack'),
    _stream('2024-06-01T10:05:00Z', 'Roygbiv', 'Boards of Canada'),
    _stream('2025-01-01T10:05:00Z', 'Archangel', 'Burial'),
    _stream('2025-02-01T10:05:00Z', 'Dreams', 'Fleetwood Mac'),
    _stream('2025-03-01T10:05:00Z', 'Alison', 'Slowdive'),
    _stream('2025-04-01T10:05:00Z', 'Teardrop', 'Massive Attack'),
  ]),
  _file('Playlist1.json', {
    'playlists': [
      {
        'name': 'Road Trip',
        'lastModifiedDate': '2026-11-01',
        'items': [
          _entry('Teardrop', 'Massive Attack'),
          _entry('Roygbiv', 'Boards of Canada'),
          _entry('Zzyzx', 'Nobody'),
          _entry('Dreams', 'Fleetwood Mac'),
          _entry('Archangel', 'Burial'),
        ],
      },
    ],
  }),
  _file('YourLibrary.json', {
    'tracks': [
      {'artist': 'Slowdive', 'album': 'Souvlaki', 'track': 'Alison'},
      {'artist': 'Nobody', 'album': 'Nothing', 'track': 'Qqq'},
    ],
    'albums': [
      {'artist': 'Radiohead', 'album': 'In Rainbows'},
    ],
    'artists': [
      {'name': 'Radiohead'},
      {'name': 'Burial'},
      {'name': 'Slowdive'},
    ],
  }),
];

/// What the app puts on the clipboard from now on.
List<String> _clipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

/// The app with [chosen] as what the file chooser hands over.
Future<TestApp> _app(
  WidgetTester tester,
  Size size, {
  FakeServer? server,
  List<ChosenFile>? chosen,
}) => pumpApp(
  tester,
  size,
  server: server,
  sidebarFolded: false,
  overrides: [
    exportChooserProvider.overrideWithValue(() async => chosen ?? _spotify()),
  ],
);

/// Lets what is read, a slice at a time, and what is sent, a piece at a
/// time, get done.
Future<void> _settle(WidgetTester tester) async {
  for (var turn = 0; turn < 12; turn++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

/// Opens Import from its row in Settings.
Future<void> _open(WidgetTester tester) async {
  await openSettings(tester, section: 'Account');
  await tester.tap(find.text('Import'));
  await tester.pumpAndSettle();
}

/// The page's title.
final _title = find.descendant(
  of: find.byType(ImportsPage),
  matching: find.text('Import'),
);

/// The button that sends what is ticked.
final _send = find.widgetWithText(FilledButton, 'Import');

Future<void> _choose(WidgetTester tester) async {
  await tester.tap(find.text('Choose an export'));
  await _settle(tester);
}

/// The server's answer for an import as far along as [lists] say, each a
/// name, how many it holds, and how many of those were found and not.
Map<String, dynamic> _says(
  String state,
  List<(String kind, String? name, int items, int found, int missing)> lists, {
  required DateTime created,
  int plays = 0,
}) => {
  'state': state,
  'created_at': created.millisecondsSinceEpoch,
  'plays': plays,
  'first_play': plays == 0
      ? null
      : DateTime.utc(2019, 3).millisecondsSinceEpoch,
  'last_play': plays == 0
      ? null
      : DateTime.utc(2026, 11).millisecondsSinceEpoch,
  'songs': {
    'found': lists.fold(0, (sum, list) => sum + list.$4),
    'waiting': lists.fold(0, (sum, list) => sum + list.$3 - list.$4 - list.$5),
    'missing': lists.fold(0, (sum, list) => sum + list.$5),
  },
  'lists': [
    for (final (index, (kind, name, items, found, missing)) in lists.indexed)
      {
        'id': 'list-${index + 1}',
        'kind': kind,
        'name': name,
        'items': items,
        'found': found,
        'waiting': items - found - missing,
        'missing': missing,
        'playlist_id': null,
        'made': items == found + missing,
      },
  ],
};

void main() {
  for (final (name, size) in [('desktop', desktop), ('phone', phone)]) {
    group('on a $name', () {
      testWidgets('the page is reached, and says how to get an export', (
        tester,
      ) async {
        await _app(tester, size);
        await _open(tester);

        expect(find.byType(ImportsPage), findsOneWidget);
        expect(_title, findsOneWidget);
        expect(_send, findsNothing);
        expect(
          find.text(
            'Playlists, liked songs, albums, and what you listened to.',
          ),
          findsOneWidget,
        );
        expect(find.text('Imported'), findsNothing);
        expect(find.text('privacy.apple.com'), findsNothing);

        await tester.tap(find.text('How to get one'));
        await tester.pumpAndSettle();
        expect(find.text('Spotify'), findsOneWidget);
        expect(find.text('Apple Music'), findsOneWidget);
        expect(find.text('YouTube Music'), findsOneWidget);
        expect(find.text('spotify.com/account/privacy'), findsOneWidget);
        expect(find.text('takeout.google.com'), findsOneWidget);

        // The app opens nothing outside itself: the address is copied.
        final copied = _clipboard(tester);
        await tester.tap(find.text('privacy.apple.com'));
        await tester.pumpAndSettle();
        expect(copied, ['https://privacy.apple.com']);
        expect(find.text('Copied privacy.apple.com'), findsOneWidget);
      });

      testWidgets('what is in the export chosen is shown, part by part, '
          'before any of it is sent', (tester) async {
        final app = await _app(tester, size);
        await _open(tester);
        await _choose(tester);

        expect(find.textContaining('3 files'), findsOneWidget);
        expect(find.text('1 playlist'), findsOneWidget);
        expect(find.text('5 songs'), findsOneWidget);
        expect(find.text('2 liked songs'), findsOneWidget);
        expect(find.text('1 album'), findsOneWidget);
        expect(find.text('3 artists'), findsOneWidget);
        expect(find.text('6 plays'), findsOneWidget);
        expect(find.text('2024 to 2025'), findsOneWidget);
        expect(
          find.text('Only these are sent to your server. The file stays here.'),
          findsOneWidget,
        );
        expect(app.server.broughtIn, isEmpty);
      });

      testWidgets('what is ticked is brought in, and what is not is left', (
        tester,
      ) async {
        final app = await _app(tester, size);
        await _open(tester);
        await _choose(tester);

        await tester.tap(find.text('3 artists'));
        await tester.pumpAndSettle();
        await tester.tap(_send);
        await _settle(tester);

        final import = app.server.broughtIn.single;
        expect(import.service, 'spotify');
        expect(import.state, 'matching');
        expect(import.plays, hasLength(6));
        expect(
          {for (final list in import.lists.values) list.kind},
          {'playlist', 'liked', 'albums'},
        );
        // The card is gone, and the import is among what was brought in.
        expect(_send, findsNothing);
        expect(find.text('Imported'), findsOneWidget);
        expect(find.text('Road Trip'), findsOneWidget);
        expect(find.text('Liked songs'), findsOneWidget);
        expect(find.text('Albums'), findsOneWidget);
        expect(find.textContaining('Finding songs'), findsOneWidget);

        // Watched while its songs were found, it stays open once they are.
        import.state = 'done';
        await tester.pump(importsPollMatching + const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.textContaining('Finding songs'), findsNothing);
        expect(find.text('Road Trip'), findsOneWidget);
        expect(find.text('5 of 5'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
      });

      testWidgets('sending that stops part way goes on from there', (
        tester,
      ) async {
        final server = FakeServer()..importPiecesToFail = 1;
        await _app(tester, size, server: server);
        await _open(tester);
        await _choose(tester);

        await tester.tap(_send);
        await _settle(tester);
        expect(find.text('Try again'), findsOneWidget);
        expect(server.broughtIn.single.state, 'receiving');

        await tester.tap(find.text('Try again'));
        await _settle(tester);
        expect(find.text('Try again'), findsNothing);
        final import = server.broughtIn.single;
        expect(import.state, 'matching');
        expect(import.plays, hasLength(6));
        expect(import.lists, hasLength(4));
      });

      testWidgets('while songs are found, each list says how far along it is', (
        tester,
      ) async {
        final server = FakeServer();
        await _app(tester, size, server: server);
        server.broughtIn.add(
          FakeImport('import-1', 'spotify')
            ..says = _says('matching', [
              ('playlist', 'Road Trip', 120, 118, 2),
              ('playlist', 'Sunday', 212, 150, 24),
              ('liked', null, 2104, 1310, 23),
            ], created: tester.binding.clock.now()),
        );
        await _open(tester);

        expect(find.textContaining('· today'), findsOneWidget);
        expect(find.text('Finding songs · 1,627 of 2,436'), findsOneWidget);
        expect(find.text('174 of 212'), findsOneWidget);
        expect(find.text('1,333 of 2,104'), findsOneWidget);
        // A list all looked for says how many were found.
        expect(find.text('118 of 120'), findsOneWidget);
        expect(find.text('Remove'), findsNothing);
      });

      testWidgets('a list with songs not found opens to them, one list at a '
          'time, and each can be looked for', (tester) async {
        final server = FakeServer();
        final app = await _app(tester, size, server: server);
        final created = tester.binding.clock.now().subtract(
          const Duration(days: 1),
        );
        server.broughtIn.add(
          FakeImport('import-1', 'spotify')
            ..state = 'done'
            ..says = _says(
              'done',
              [
                ('playlist', 'Road Trip', 120, 118, 2),
                ('playlist', 'Late night', 64, 64, 0),
                ('albums', null, 212, 198, 14),
              ],
              created: created,
              plays: 48210,
            )
            ..missing.addAll([
              {
                'title': 'Olson (Live)',
                'artist': 'Boards of Canada',
                'album': null,
                'list': 'list-1',
              },
              {
                'title': 'Untitled demo 3',
                'artist': 'Slowdive',
                'album': null,
                'list': 'list-1',
              },
              {
                'title': 'Lost Album',
                'artist': 'Somebody',
                'album': null,
                'list': 'list-3',
              },
            ]),
        );
        await _open(tester);

        // Done, it is one line: what it brought, and how much was not found.
        final line = find.textContaining(
          '· yesterday · 48,210 plays, 2019 to 2026',
        );
        expect(line, findsOneWidget);
        expect(find.text('16 not found'), findsOneWidget);
        expect(find.text('Road Trip'), findsNothing);
        expect(find.text('Remove'), findsNothing);

        await tester.tap(line);
        await tester.pumpAndSettle();
        expect(find.text('16 not found'), findsNothing);
        expect(find.text('Remove'), findsOneWidget);
        expect(find.text('118 of 120'), findsOneWidget);
        expect(find.text('64 of 64'), findsOneWidget);
        expect(find.text('Not found'), findsNothing);

        await tester.tap(find.text('Road Trip'));
        await tester.pumpAndSettle();
        expect(find.text('Not found'), findsOneWidget);
        expect(find.text('Olson (Live)'), findsOneWidget);
        expect(find.text('Untitled demo 3'), findsOneWidget);

        // A list with nothing missing does not open.
        await tester.tap(find.text('Late night'));
        await tester.pumpAndSettle();
        expect(find.text('Olson (Live)'), findsOneWidget);

        await tester.tap(find.text('Albums'));
        await tester.pumpAndSettle();
        expect(find.text('Lost Album'), findsOneWidget);
        expect(find.text('Olson (Live)'), findsNothing);

        await tester.tap(find.text('Find'));
        await tester.pumpAndSettle();
        expect(currentSection(tester), Destination.search);
        expect(
          find.widgetWithText(TextField, 'Lost Album Somebody'),
          findsOneWidget,
        );
        expect(app.server.broughtIn, hasLength(1));
      });

      testWidgets('an import is removed once the person is sure', (
        tester,
      ) async {
        final server = FakeServer();
        await _app(tester, size, server: server);
        server.broughtIn.add(
          FakeImport('import-1', 'youtube_music')
            ..state = 'done'
            ..says = _says('done', [
              ('playlist', 'Mix', 12, 12, 0),
            ], created: DateTime(2013, 12, 2, 12)),
        );
        await _open(tester);
        // The test's clock is at the turn of 2015.
        final line = find.textContaining('· 2 Dec 2013 · 1 playlist');
        expect(line, findsOneWidget);
        await tester.tap(line);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(
          find.text('Remove what came from YouTube Music?'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(server.broughtIn, hasLength(1));

        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
        await tester.pumpAndSettle();
        expect(server.broughtIn, isEmpty);
        expect(find.text('Imported'), findsNothing);
      });

      testWidgets('files that are no export say so', (tester) async {
        final app = await _app(
          tester,
          size,
          chosen: [ChosenFile.bytes('holiday.txt', utf8.encode('hello'))],
        );
        await _open(tester);
        await _choose(tester);

        expect(
          find.text(
            'Nothing in that is an export from Spotify, Apple Music or '
            'YouTube Music.',
          ),
          findsOneWidget,
        );
        expect(_send, findsNothing);
        expect(app.server.broughtIn, isEmpty);
      });

      testWidgets('a server that imports nothing offers no way to', (
        tester,
      ) async {
        await _app(
          tester,
          size,
          server: FakeServer()..importsAvailable = false,
        );
        await openSettings(tester, section: 'Account');
        expect(find.text('Change password'), findsOneWidget);
        expect(find.text('Import'), findsNothing);
      });

      testWidgets('Settings leads to it, and the account menu does not', (
        tester,
      ) async {
        await _app(tester, size);
        await tester.tap(find.byTooltip('Account').first);
        await tester.pumpAndSettle();
        expect(find.text('Shared links'), findsOneWidget);
        expect(find.text('Import'), findsNothing);
        await tester.tap(find.text('Settings').last);
        await tester.pumpAndSettle();
        await showSettingsSection(tester, 'Account');

        final row = find.widgetWithText(ListTile, 'Import');
        expect(
          find.descendant(
            of: row,
            matching: find.text('Spotify, Apple Music or YouTube Music'),
          ),
          findsOneWidget,
        );
        // In the account's card, under its password.
        expect(
          tester.getTopLeft(row).dy,
          greaterThan(tester.getTopLeft(find.text('Change password')).dy),
        );
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(_title, findsOneWidget);
      });
    });
  }

  testWidgets("the library's + has no way to it", (tester) async {
    await _app(tester, desktop);
    await tester.tap(find.byTooltip('Add to your library'));
    await tester.pumpAndSettle();

    expect(find.text('Add from a link'), findsOneWidget);
    expect(find.text('Import'), findsNothing);
  });

  testWidgets("offline, its row in Settings can't be pressed, and says why", (
    tester,
  ) async {
    await _app(tester, desktop);
    await openSettings(tester, section: 'Account');
    ProviderScope.containerOf(tester.element(find.byType(SettingsPage)))
        .read(onlineProvider.notifier)
        .set(online: false);
    await tester.pumpAndSettle();

    final row = find.widgetWithText(ListTile, 'Import');
    expect(tester.widget<ListTile>(row).enabled, isFalse);
    expect(
      find.descendant(of: row, matching: find.text('Unavailable offline')),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(ImportsPage), findsNothing);
  });

  testWidgets('with a mouse and a screen reader: parts say whether they are '
      'ticked, and lists whether they are open', (tester) async {
    final server = FakeServer();
    await _app(tester, desktop, server: server);
    server.broughtIn.add(
      FakeImport('import-1', 'spotify')
        ..state = 'done'
        ..says = _says('done', [
          ('playlist', 'Road Trip', 120, 118, 2),
        ], created: DateTime(2013, 12, 1, 12))
        ..missing.add({
          'title': 'Olson (Live)',
          'artist': 'Boards of Canada',
          'album': null,
          'list': 'list-1',
        }),
    );
    final handle = tester.ensureSemantics();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    Future<void> click(Finder target) async {
      await mouse.moveTo(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 300));
      await mouse.down(tester.getCenter(target));
      await mouse.up();
      await _settle(tester);
    }

    await click(find.byTooltip('Account').first);
    await click(find.text('Settings').last);
    await click(
      find.descendant(
        of: find.byKey(SettingsPage.sectionsKey),
        matching: find.text('Account'),
      ),
    );
    await click(find.text('Import'));
    await click(find.text('How to get one'));
    await mouse.moveTo(tester.getCenter(find.text('takeout.google.com')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Copy link'), findsOneWidget);
    // Folded again, what is chosen shows without scrolling.
    await click(find.text('How to get one'));
    expect(find.text('takeout.google.com'), findsNothing);

    await click(find.text('Choose an export'));
    SemanticsNode part(String words) => tester.getSemantics(
      find
          .ancestor(of: find.text(words), matching: find.byType(MergeSemantics))
          .first,
    );
    expect(part('3 artists').flagsCollection.isChecked, CheckedState.isTrue);
    await click(find.text('3 artists'));
    expect(part('3 artists').flagsCollection.isChecked, CheckedState.isFalse);
    expect(part('3 artists').label, contains('3 artists'));

    SemanticsNode list() => tester.getSemantics(
      find
          .ancestor(
            of: find.text('Road Trip'),
            matching: find.byType(MergeSemantics),
          )
          .first,
    );
    SemanticsNode whole() => tester.getSemantics(
      find
          .ancestor(
            of: find.textContaining('· 1 Dec 2013'),
            matching: find.byType(MergeSemantics),
          )
          .first,
    );
    expect(whole().flagsCollection.isExpanded, Tristate.isFalse);
    await tester.ensureVisible(find.textContaining('· 1 Dec 2013'));
    await click(find.textContaining('· 1 Dec 2013'));
    expect(whole().flagsCollection.isExpanded, Tristate.isTrue);
    expect(list().flagsCollection.isExpanded, Tristate.isFalse);
    await tester.ensureVisible(find.text('Road Trip'));
    await click(find.text('Road Trip'));
    expect(list().flagsCollection.isExpanded, Tristate.isTrue);
    await tester.ensureVisible(find.text('Find'));
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(find.text('Find')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Look for it in Search'), findsOneWidget);
    handle.dispose();
  });

  test('a whole number is grouped in threes', () {
    expect(counted(0), '0');
    expect(counted(999), '999');
    expect(counted(1000), '1,000');
    expect(counted(48210), '48,210');
    expect(counted(1234567), '1,234,567');
  });
}
