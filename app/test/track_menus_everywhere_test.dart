// Every track listed has its menu, from a right click on a desktop or held
// on a phone, whatever the catalog has of it: songs in the library, songs
// only MusicBrainz knows (an album looked at, a search's), YouTube Music's,
// and the queue's. One the catalog has not got is brought in for what
// needs it there, as playing it would bring it.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_search.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/widgets/actions_menu.dart' show PhoneMenuScope;

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// "Creep", the second track of "Pablo Honey", by its recording.
const _creep = '70595637-9310-45f2-a266-58f8de4874a7';

const _demise = {
  'video_id': 'qj9kRCH6VY0',
  'title': 'DEMISE',
  'artist': 'bookworm',
  'album': 'A New Beginning',
  'album_link': 'https://music.youtube.com/browse/MPREb_ZLw7oUkRWXD',
  'duration_ms': 124000,
  'official': true,
  'picture': null,
};

const _soundtrack = {
  'link': 'https://music.youtube.com/browse/MPREb_8w6768D59yo',
  'title': 'The Wind Rises Soundtrack',
  'artist': 'Joe Hisaishi',
  'kind': 'Album',
  'year': '2013',
  'picture': null,
};

const _soundtrackPage = {
  'url': 'https://www.youtube.com/playlist?list=x',
  'title': 'The Wind Rises Soundtrack',
  'artist': 'Joe Hisaishi',
  'kind': 'Album',
  'year': null,
  'picture': null,
  'tracks': [
    {
      'position': 1,
      'title': 'A Journey (A Dream of Flight)',
      'artist': 'Joe Hisaishi',
      'duration_ms': 176000,
      'source': 'RaZnFWM-C60',
      'picture': null,
    },
  ],
};

/// What a track's menu has, in the catalog or not.
const _queueing = ['Play next', 'Add to queue'];
const _going = ['Start radio', 'Add to playlist'];

/// A row of an open desktop menu, by its own label.
Finder _item(String label) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    MenuItemButton(child: Text(:final data)) ||
    SubmenuButton(child: Text(:final data)) => data == label,
    _ => false,
  },
);

/// A phone's menu's row, by its words: in its sheet, or over the page,
/// where holding a song that can be picked up opens it.
Finder _inSheet(String text) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is BottomSheet || widget is PhoneMenuScope,
  ),
  matching: find.text(text),
);

Finder _row(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(ListTile)).first;

Finder _within(Type type, Finder what) =>
    find.descendant(of: find.byType(type), matching: what);

PlaybackState _playback(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AdaptiveShell, skipOffstage: false)),
).read(playbackProvider);

Future<void> _search(WidgetTester tester, String text, {String? kind}) async {
  await tester.tap(inNavigation('Search'));
  await tester.pumpAndSettle();
  if (kind != null) {
    await tapChip(tester, kind);
    await tester.pumpAndSettle();
  }
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// A mouse that comes to rest before it clicks, each press with a pointer
/// of its own, as a real mouse's.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  static Future<_Mouse> plugIn(WidgetTester tester) async {
    final gesture = await tester.createGesture(
      pointer: 7,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  final WidgetTester _tester;
  final TestGesture _gesture;
  var _presses = 100;

  Future<void> _press(Finder target, int buttons) async {
    final at = _tester.getCenter(target);
    await _gesture.moveTo(at);
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
    final pointer = ++_presses;
    await _tester.sendEventToBinding(
      PointerDownEvent(
        pointer: pointer,
        device: 1,
        kind: PointerDeviceKind.mouse,
        buttons: buttons,
        position: at,
      ),
    );
    await _tester.sendEventToBinding(
      PointerUpEvent(
        pointer: pointer,
        device: 1,
        kind: PointerDeviceKind.mouse,
        position: at,
      ),
    );
    await _tester.pumpAndSettle();
  }

  Future<void> pointAt(Finder target) async {
    await _gesture.moveTo(_tester.getCenter(target));
    await _tester.pump(const Duration(milliseconds: 500));
    await _tester.pumpAndSettle();
  }

  Future<void> click(Finder target) => _press(target, kPrimaryMouseButton);

  Future<void> rightClick(Finder target) =>
      _press(target, kSecondaryMouseButton);
}

/// Right-clicks [target] and checks its menu [has] and [lacks] those
/// entries, then closes it, unless [keep].
Future<void> _expectMenu(
  WidgetTester tester,
  _Mouse mouse,
  Finder target, {
  required String where,
  List<String> has = const [],
  List<String> lacks = const [],
  bool keep = false,
}) async {
  await mouse.rightClick(target);
  for (final label in has) {
    expect(_item(label), findsOneWidget, reason: '"$label" $where');
  }
  for (final label in lacks) {
    expect(_item(label), findsNothing, reason: 'no "$label" $where');
  }
  if (keep) return;
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
  expect(find.byType(MenuItemButton), findsNothing, reason: 'closed $where');
}

void main() {
  group('on a desktop, from a right click', () {
    testWidgets('songs in the library: on an album, in the search of the '
        'library, and among upgrades', (tester) async {
      final server = FakeServer()
        ..upgradeFinds(nightDriveTrackId, [])
        ..playCounts[paranoidAndroidTrackId] = 3;
      await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);

      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();
      await _expectMenu(
        tester,
        mouse,
        find.text('Airbag'),
        where: 'on its album',
        has: [..._queueing, ..._going, 'Go to artist', 'Share link'],
        lacks: ['Go to album'],
      );

      // The search of the library, over the page.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search your library'),
        'paranoid',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await _expectMenu(
        tester,
        mouse,
        _within(LibrarySearch, find.text('Paranoid Android')),
        where: 'in the search of the library',
        has: [..._queueing, ..._going, 'Go to album', 'Share link'],
        keep: true,
      );
      // Going elsewhere leaves the search.
      await mouse.click(_item('Go to artist'));
      expect(find.byType(LibrarySearch), findsNothing);
      expect(find.text('Group · GB · Since 1991'), findsOneWidget);
      // Their popular songs, as rows of favorites and playlists are.
      await _expectMenu(
        tester,
        mouse,
        find.text('Paranoid Android').first,
        where: "among an artist's popular songs",
        has: [..._queueing, ..._going, 'Go to album', 'Share link'],
      );

      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixtures').first);
      await tester.pumpAndSettle();
      await mouse.rightClick(find.text('Night Drive'));
      await mouse.click(_item('See how the upgrade is going'));
      expect(find.text('Night Drive'), findsOneWidget);
      await _expectMenu(
        tester,
        mouse,
        find.text('Night Drive'),
        where: 'among upgrades',
        has: [..._queueing, ..._going, 'Go to album', 'Share link'],
      );
    });

    testWidgets('songs in the queue, and next in the panel beside the page', (
      tester,
    ) async {
      await pumpApp(tester, const Size(1500, 900));
      final mouse = await _Mouse.plugIn(tester);
      await tester.tap(find.text('OK Computer').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paranoid Android'));
      await tester.pumpAndSettle();
      await tester.tap(inNavigation('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixtures').first);
      await tester.pumpAndSettle();
      await mouse.rightClick(find.text('Night Drive'));
      await mouse.click(_item('Add to queue'));
      expect(_playback(tester).upNext.map((item) => item.track.title), [
        'Night Drive',
      ]);

      await mouse.click(find.byTooltip('Now playing view'));
      await _expectMenu(
        tester,
        mouse,
        _within(NowPlayingPanel, find.text('Night Drive')),
        where: 'next, in the panel',
        has: [..._going, 'Go to album'],
        lacks: _queueing,
      );

      await mouse.click(find.byTooltip('Up next'));
      await _expectMenu(
        tester,
        mouse,
        _within(QueueView, find.text('Paranoid Android')),
        where: 'playing, in the queue',
        has: [..._going, 'Go to album'],
        lacks: [..._queueing, 'Remove from the queue'],
      );
      await _expectMenu(
        tester,
        mouse,
        _within(QueueView, find.text('Night Drive')),
        where: 'next in the queue',
        has: [..._going, 'Go to album', 'Remove from the queue'],
        lacks: _queueing,
        keep: true,
      );
      await mouse.click(_item('Remove from the queue'));
      expect(_within(QueueView, find.text('Night Drive')), findsNothing);
      expect(_playback(tester).upNext, isEmpty);
    });

    testWidgets('songs of an album only MusicBrainz has come into the '
        'catalog for a playlist', (tester) async {
      final server = FakeServer()..streamingAvailable = true;
      final running = server.addPlaylist('Running');
      await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);
      await _search(tester, 'radiohead', kind: 'Albums');
      await tester.tap(find.text('Pablo Honey'));
      await tester.pumpAndSettle();

      // A heart, as on a library album's rows.
      expect(
        find.descendant(
          of: _row('Creep'),
          matching: find.byTooltip('Add to favorites'),
        ),
        findsOneWidget,
      );
      await _expectMenu(
        tester,
        mouse,
        find.text('Creep'),
        where: 'on an album only MusicBrainz has',
        has: [..._queueing, ..._going, 'Go to artist'],
        // On its page; and not in the catalog to link to.
        lacks: ['Go to album', 'Share link'],
        keep: true,
      );
      await mouse.pointAt(_item('Add to playlist'));
      await mouse.click(_item('Running'));

      expect(server.listened.keys, [_creep]);
      expect(running.trackIds, ['listened-$_creep']);
      expect(find.text('Added "Creep" to "Running".'), findsOneWidget);
    });

    testWidgets('songs a search finds, from MusicBrainz and YouTube Music', (
      tester,
    ) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..youtubeMusic = [_demise];
      final app = await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);
      await _search(tester, 'karma police', kind: 'Songs');

      await _expectMenu(
        tester,
        mouse,
        find.textContaining('Pierce the Veil', findRichText: true).first,
        where: 'found by MusicBrainz',
        has: [..._queueing, ..._going, 'Go to album'],
        lacks: ['Share link'],
      );
      await _expectMenu(
        tester,
        mouse,
        find.text('DEMISE'),
        where: 'found on YouTube Music',
        has: [..._queueing, ..._going, 'Go to album'],
        lacks: ['Share link'],
        keep: true,
      );
      // A station is built on the song once the catalog has it.
      await mouse.click(_item('Start radio'));
      expect(app.server.radioRequests.single['seed'], {
        'kind': 'track',
        'id': paranoidAndroidTrackId,
      });
      expect(_playback(tester).radio, isNotNull);
    });

    testWidgets('songs of an album on YouTube Music', (tester) async {
      final server = FakeServer()
        ..streamingAvailable = true
        ..nothingFound = true
        ..youtubeMusicAlbums = [_soundtrack]
        ..linkPreview = _soundtrackPage;
      final running = server.addPlaylist('Running');
      await pumpApp(tester, desktop, server: server);
      final mouse = await _Mouse.plugIn(tester);
      await _search(tester, 'the wind rises', kind: 'Albums');
      await tester.tap(find.text('The Wind Rises Soundtrack'));
      await tester.pumpAndSettle();

      await _expectMenu(
        tester,
        mouse,
        find.text('A Journey (A Dream of Flight)'),
        where: 'on a YouTube Music album',
        has: [..._queueing, ..._going],
        lacks: ['Go to album', 'Share link'],
        keep: true,
      );
      await mouse.pointAt(_item('Add to playlist'));
      await mouse.click(_item('Running'));

      expect(server.linksListened, [
        {
          'page': 'https://www.youtube.com/playlist?list=x',
          'source': 'RaZnFWM-C60',
        },
      ]);
      expect(running.trackIds, hasLength(1));
    });
  });

  group('on a phone, held', () {
    testWidgets('a song of an album only MusicBrainz has', (tester) async {
      await pumpApp(
        tester,
        phone,
        server: FakeServer()..streamingAvailable = true,
      );
      await _search(tester, 'radiohead', kind: 'Albums');
      await tester.tap(find.text('Pablo Honey'));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('Creep'));
      await tester.pumpAndSettle();
      // Saying what it is of.
      expect(_inSheet('Creep'), findsOneWidget);
      for (final label in [..._queueing, ..._going]) {
        expect(_inSheet(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('a song a search finds on YouTube Music', (tester) async {
      await pumpApp(
        tester,
        phone,
        server: FakeServer()
          ..streamingAvailable = true
          ..nothingFound = true
          ..youtubeMusic = [_demise],
      );
      await _search(tester, 'bookworm demise');

      await tester.longPress(find.text('DEMISE'));
      await tester.pumpAndSettle();
      for (final label in [..._queueing, ..._going, 'Go to album']) {
        expect(_inSheet(label), findsOneWidget, reason: label);
      }
    });
  });
}
