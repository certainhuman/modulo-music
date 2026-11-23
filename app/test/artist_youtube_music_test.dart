// What YouTube Music has of an artist's, on their page: for an artist some
// of whose songs came from there, what MusicBrainz does not list.

import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Map<String, dynamic> _onYoutubeMusic(List<Map<String, dynamic>> albums) => {
  'page': 'https://music.youtube.com/channel/UCwq4KnUVZ3SR2NHaZ8GShDA',
  'albums': albums,
};

Map<String, dynamic> _album(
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

Future<void> _openRadiohead(WidgetTester tester) async {
  await tester.tap(find.text('OK Computer'));
  await tester.pumpAndSettle();
  await tester.tapOnText(find.textRange.ofSubstring('Radiohead').first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets("an artist's page shows what else YouTube Music has", (
    tester,
  ) async {
    final server = FakeServer()
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([
        _album('MPREb_astoria00001', 'Live at the Astoria', year: '1994'),
        _album('MPREb_lift00000001', 'Lift', kind: 'Single', year: '2017'),
      ]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    await scrollTo(tester, find.text('On YouTube Music'));
    expect(find.text('Live at the Astoria'), findsOneWidget);
    // On their own page, what kind it is rather than whose.
    expect(find.text('1994 · Album'), findsOneWidget);
    expect(find.text('2017 · Single'), findsOneWidget);
    expect(server.youtubeMusicArtists, [radioheadArtistId]);
    // MusicBrainz's discography is there as before.
    expect(find.text('Discography'), findsOneWidget);
  });

  testWidgets('one the catalog has opens as the catalog has it', (
    tester,
  ) async {
    final server = FakeServer()
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([
        _album(
          'MPREb_oknotok0001',
          'OKNOTOK',
          year: '2017',
          catalogId: okComputerAlbumId,
        ),
      ]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);
    await scrollTo(tester, find.text('OKNOTOK'));

    await tester.tap(find.text('OKNOTOK'));
    await tester.pumpAndSettle();

    // OK Computer's own page, its tracks and all.
    expect(find.text('Paranoid Android'), findsWidgets);
  });

  testWidgets('an artist MusicBrainz lists nothing of has what YouTube Music '
      'has instead', (tester) async {
    final server = FakeServer()
      ..musicBrainzListsNothing = true
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([
        _album('MPREb_astoria00001', 'Live at the Astoria', year: '1994'),
      ]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Nothing released'), findsNothing);
    await scrollTo(tester, find.text('Live at the Astoria'));
    expect(find.text('On YouTube Music'), findsOneWidget);
  });

  testWidgets('with nothing there either, the page says nothing is released', (
    tester,
  ) async {
    final server = FakeServer()..musicBrainzListsNothing = true;
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Nothing released'), findsOneWidget);
    expect(find.text('On YouTube Music'), findsNothing);
  });

  testWidgets('without YouTube Music the page is as MusicBrainz has it', (
    tester,
  ) async {
    final server = FakeServer()
      ..youtubeMusicOff = true
      ..onYoutubeMusic[radioheadArtistId] = _onYoutubeMusic([
        _album('MPREb_astoria00001', 'Live at the Astoria', year: '1994'),
      ]);
    await pumpApp(tester, desktop, server: server);
    await _openRadiohead(tester);

    expect(find.text('Discography'), findsOneWidget);
    expect(find.text('On YouTube Music'), findsNothing);
    expect(find.textContaining('YouTube Music cannot'), findsNothing);
  });
}
