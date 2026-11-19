// Where a track's audio is, shown the same way everywhere: it streams, it
// is on your server, or it is downloaded to this device.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/widgets/track_row.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

/// The one recorded audio of "OK Computer", Paranoid Android's.
const _paranoidAndroidFlac = '01a1e33e-1a88-7148-9dac-88ed33a5a603';

Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(find.text(title).first);
  await tester.pumpAndSettle();
}

/// Where the row of the track called [title] says its audio is.
Availability _markOf(WidgetTester tester, String title) => tester
    .widget<AvailabilityMark>(
      find.descendant(
        of: find.ancestor(
          of: find.text(title),
          matching: find.byType(TrackRow),
        ),
        matching: find.byType(AvailabilityMark),
      ),
    )
    .availability;

/// The icons on the cover of the album called [title] in the library.
Finder _onCover(String title, IconData icon) => find.descendant(
  of: find.ancestor(of: find.text(title), matching: find.byType(CoverTile)),
  matching: find.byIcon(icon),
);

void main() {
  testWidgets('an album\'s tracks say where their audio is, and its header '
      'sums it up', (tester) async {
    await pumpApp(tester, desktop, server: FakeServer()..fetchAvailable = true);
    await _open(tester, 'OK Computer');

    expect(_markOf(tester, 'Paranoid Android'), Availability.onServer);
    expect(find.byTooltip('On your server · FLAC'), findsOneWidget);
    // This server cannot stream, so a track without audio has none at all.
    expect(_markOf(tester, 'Airbag'), Availability.none);
    expect(trackShowing(Availability.none, 'No audio  4:44'), findsOneWidget);
    expect(inHeader('1 of 12 on your server'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Get audio'), findsOneWidget);
  });

  testWidgets('where the server streams, tracks without audio stream, and '
      'the album offers to keep them on the server', (tester) async {
    await pumpApp(
      tester,
      desktop,
      server: FakeServer()
        ..streamingAvailable = true
        ..fetchAvailable = true,
    );
    await _open(tester, 'OK Computer');

    expect(_markOf(tester, 'Airbag'), Availability.streams);
    expect(_markOf(tester, 'Paranoid Android'), Availability.onServer);
    expect(find.widgetWithText(FilledButton, 'Keep on server'), findsOneWidget);
    expect(
      find.byTooltip(
        'Have your server keep copies of the 11 tracks that stream',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a downloaded album is marked so, in its rows and header', (
    tester,
  ) async {
    await pumpApp(tester, desktop);
    await _open(tester, 'OK Computer');
    expect(inHeader('Downloaded'), findsNothing);

    await tester.tap(find.byTooltip('Download album'));
    await tester.pumpAndSettle();

    expect(_markOf(tester, 'Paranoid Android'), Availability.downloaded);
    expect(find.byTooltip('Downloaded to this device · FLAC'), findsOneWidget);
    expect(inHeader('Downloaded'), findsOneWidget);
  });

  testWidgets('the library marks an album that only streams, and leaves '
      'those on the server plain', (tester) async {
    final server = FakeServer()..goneRenditions.add(_paranoidAndroidFlac);
    await pumpApp(tester, desktop, server: server);

    expect(_onCover('OK Computer', Availability.streams.icon), findsOneWidget);
    expect(_onCover('Fixtures', Availability.streams.icon), findsNothing);
    expect(_onCover('Fixtures', Availability.downloaded.icon), findsNothing);
  });
}
