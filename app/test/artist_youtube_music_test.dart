// An artist's page from YouTube Music: for an artist some of whose songs
// came from there, whom MusicBrainz does not know or lists nothing of, the
// discography their page there has, as MusicBrainz's would be shown.

import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/widgets/cover_grid.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, dynamic> _onYoutubeMusic(
  List<Map<String, dynamic>> releases, {
  String? name,
}) => {
  'name': ?name,
  'page': 'https://music.youtube.com/channel/UCwq4KnUVZ3SR2NHaZ8GShDA',
  'picture': null,
  'releases': releases,
};

Map<String, dynamic> _release(
  String id,
  String title, {
  String kind = 'Album',
  String? year,
  String? catalogId,
}) => {
  'link': 'https://music.youtube.com/browse/$id',
  'title': title,
  'artist': 'Radiohead',
  'kind': kind,
  'year': year,
  'picture': null,
  'catalog_id': catalogId,
};

final _astoria = _release(
  'MPREb_astoria00001',
  'Live at the Astoria',
  year: '1994',
);
final _lift = _release(
  'MPREb_lift00000001',
  'Lift',
  kind: 'Single',
  year: '2017',
);

Future<void> _openRadiohead(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
  await tester.pumpAndSettle();
}

/// The page of The Long Band, whom MusicBrainz does not know.
Future<void> _openLongBand(WidgetTester tester) async {
  await scrollTo(tester, find.text('Long Player'));
  await tester.tap(find.text('Long Player'));
  await tester.pumpAndSettle();
  await tester.tapOnText(find.textRange.ofSubstring('The Long Band').first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an artist MusicBrainz lists releases of is as it has them', (
    tester,
  ) async {
    final server = FakeServer()
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([_astoria]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Discography'), findsOneWidget);
    expect(find.text('Live at the Astoria'), findsNothing);
    expect(server.youtubeMusicArtists, isEmpty);
  });

  testWidgets('an artist MusicBrainz lists nothing of has their discography '
      'from YouTube Music', (tester) async {
    final server = FakeServer()
      ..musicBrainzListsNothing = true
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([_astoria, _lift]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Nothing released'), findsNothing);
    expect(find.text('Discography'), findsOneWidget);
    expect(find.text('Live at the Astoria'), findsOneWidget);
    // An album says its year alone, as MusicBrainz's albums do.
    expect(find.text('1994'), findsOneWidget);
    await tester.tap(find.text('Singles and EPs'));
    await tester.pumpAndSettle();
    expect(find.text('Lift'), findsOneWidget);
    expect(find.text('2017 · Single'), findsOneWidget);
    // MusicBrainz's word on who they are stays.
    expect(find.textContaining('Group'), findsWidgets);
  });

  testWidgets('with nothing there either, nothing is released', (tester) async {
    final server = FakeServer()..musicBrainzListsNothing = true;
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Nothing released'), findsOneWidget);
    expect(
      find.text('MusicBrainz lists no releases of theirs.'),
      findsOneWidget,
    );
    expect(server.youtubeMusicArtists, [radioheadArtistId]);
  });

  testWidgets('one the catalog has opens as the catalog has it', (
    tester,
  ) async {
    final server = FakeServer()
      ..musicBrainzListsNothing = true
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([
        _release(
          'MPREb_oknotok0001',
          'OKNOTOK',
          year: '2017',
          catalogId: okComputerAlbumId,
        ),
      ]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    await tester.tap(find.text('OKNOTOK'));
    await tester.pumpAndSettle();

    // OK Computer's own page, its tracks and all.
    expect(find.text('Paranoid Android'), findsWidgets);
  });

  testWidgets('an artist MusicBrainz does not know has their page from '
      'YouTube Music, and can be followed', (tester) async {
    final server = FakeServer()
      ..addLongAlbum(count: 3)
      ..onYoutubeMusic['long-band'] = _onYoutubeMusic([
        _astoria,
        _lift,
      ], name: 'The Long Band');
    await pumpApp(tester, desktop, server: server);
    await _openLongBand(tester);

    expect(find.text('In your library'), findsNothing);
    expect(find.text('Discography'), findsOneWidget);
    expect(find.text('Live at the Astoria'), findsOneWidget);

    await tester.tap(find.text('Follow'));
    await tester.pumpAndSettle();

    expect(server.libraryChanges, contains('follow long-band'));
    expect(find.text('Following'), findsOneWidget);
  });

  testWidgets('one not on YouTube Music either has what the library has', (
    tester,
  ) async {
    final server = FakeServer()..addLongAlbum(count: 3);
    await pumpApp(tester, desktop, server: server);
    await _openLongBand(tester);

    expect(find.text('In your library'), findsOneWidget);
    expect(find.text('Discography'), findsNothing);
    expect(server.youtubeMusicArtists, ['long-band']);
  });

  testWidgets('without YouTube Music, the pages are as before', (tester) async {
    final server = FakeServer()
      ..youtubeMusicOff = true
      ..musicBrainzListsNothing = true
      ..addLongAlbum(count: 3)
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([_astoria]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Nothing released'), findsOneWidget);
    expect(find.textContaining('YouTube Music cannot'), findsNothing);
  });

  testWidgets('in the library, an artist MusicBrainz does not know has their '
      'photo asked for by their ID in the catalog', (tester) async {
    final server = FakeServer()..addLongAlbum(count: 3);
    await pumpApp(tester, desktop, server: server);
    await tester.tap(chip('Artists'));
    await tester.pumpAndSettle();
    await scrollTo(tester, find.text('The Long Band'));

    final tile = tester.widget<CoverTile>(
      find.ancestor(
        of: find.text('The Long Band'),
        matching: find.byType(CoverTile),
      ),
    );
    expect(tile.art, const ArtSource.artist('long-band'));
  });
}
