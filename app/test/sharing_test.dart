// Sharing playlists with others on the server.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ListTile));

Future<void> _showPlaylists(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byWidgetPredicate((widget) => widget is SegmentedButton),
      matching: find.text('Playlists'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(_row(title).first);
  await tester.pumpAndSettle();
}

Future<void> _playlistMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Playlist options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'a playlist shared to listen to is shown apart, and only played',
    (tester) async {
      final server = FakeServer()
        ..sharedWithAdmin('sam', 'Sam\'s Mix', trackIds: [nightDriveTrackId]);
      await pumpApp(tester, desktop, server: server);
      await _showPlaylists(tester);

      expect(find.text('Shared with you'), findsOneWidget);
      expect(find.text('From sam · 1 track'), findsOneWidget);

      await _open(tester, 'Sam\'s Mix');
      expect(find.text('Night Drive'), findsOneWidget);
      expect(find.byTooltip('Drag to move'), findsNothing);
      await tester.tap(
        find.descendant(
          of: _row('Night Drive'),
          matching: find.byTooltip('More'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Remove from this playlist'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Playlist options'));
      await tester.pumpAndSettle();
      expect(find.text('Save a copy'), findsOneWidget);
      expect(find.text('Stop seeing it'), findsOneWidget);
      expect(find.text('Rename'), findsNothing);
      expect(find.text('Share…'), findsNothing);
    },
  );

  testWidgets('a shared playlist can be copied to keep', (tester) async {
    final server = FakeServer()
      ..sharedWithAdmin('sam', 'Sam\'s Mix', trackIds: [nightDriveTrackId]);
    await pumpApp(tester, desktop, server: server);
    await _showPlaylists(tester);
    await _open(tester, 'Sam\'s Mix');

    await _playlistMenu(tester, 'Save a copy');
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Mine now');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    final mine = server.playlistsOf['admin']!.single;
    expect(mine.name, 'Mine now');
    expect(mine.trackIds, [nightDriveTrackId]);
    expect(find.text('Saved "Mine now" among your playlists.'), findsOneWidget);
  });

  testWidgets('a shared playlist can be put out of sight', (tester) async {
    final server = FakeServer();
    final theirs = server.sharedWithAdmin('sam', 'Sam\'s Mix');
    await pumpApp(tester, desktop, server: server);
    await _showPlaylists(tester);
    await _open(tester, 'Sam\'s Mix');

    await _playlistMenu(tester, 'Stop seeing it');

    expect(server.shares[theirs.id], isEmpty);
    expect(find.text('Sam\'s Mix'), findsNothing);
    expect(find.text('Shared with you'), findsNothing);
  });

  testWidgets('one shared to change can be reordered and added to', (
    tester,
  ) async {
    final server = FakeServer()
      ..sharedWithAdmin(
        'sam',
        'Sam\'s Mix',
        trackIds: [nightDriveTrackId],
        canEdit: true,
      );
    await pumpApp(tester, desktop, server: server);
    await _showPlaylists(tester);
    await _open(tester, 'Sam\'s Mix');

    expect(find.byTooltip('Drag to move'), findsOneWidget);
  });

  testWidgets('only playlists that can be changed are offered to add to', (
    tester,
  ) async {
    final server = FakeServer()
      ..addPlaylist('Mine')
      ..sharedWithAdmin('sam', 'Look only')
      ..sharedWithAdmin('kim', 'Join in', canEdit: true);
    await pumpApp(tester, desktop, server: server);
    await tester.tap(_row('Fixtures').first);
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: _row('Night Drive'),
        matching: find.byTooltip('More'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to playlist'));
    await tester.pumpAndSettle();

    expect(find.text('Mine'), findsOneWidget);
    expect(find.text('Join in'), findsOneWidget);
    expect(find.text('Look only'), findsNothing);
  });

  testWidgets('the owner chooses who may listen, and who may change it', (
    tester,
  ) async {
    final server = FakeServer()..addAccount('sam', 'sam-password');
    final mix = server.addPlaylist('Mix', [nightDriveTrackId]);
    await pumpApp(tester, desktop, server: server);
    await _showPlaylists(tester);
    await _open(tester, 'Mix');

    await _playlistMenu(tester, 'Share…');
    expect(find.text('Share "Mix"'), findsOneWidget);
    expect(find.text('Not shared'), findsOneWidget);

    await tester.tap(find.text('Not shared'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Can change').last);
    await tester.pumpAndSettle();
    expect(server.shares[mix.id], {'sam': true});
    expect(find.text('Can change'), findsOneWidget);

    await tester.tap(find.text('Can change'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not shared').last);
    await tester.pumpAndSettle();
    expect(server.shares[mix.id], isEmpty);
  });
}
