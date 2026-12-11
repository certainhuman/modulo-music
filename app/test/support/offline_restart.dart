import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';

import 'app_harness.dart';
import 'fakes.dart';

/// The one track of "OK Computer" the fake server has audio for.
const paranoidAndroid = '01a1e33e-1a88-7148-9dac-88ec77e87e56';

/// "Fixtures", in the library but never downloaded here.
const fixturesAlbum = '01a1e33e-1a8a-70e4-b070-701cf85b665c';

/// "Night Drive", the one track of "Fixtures", which has audio on the
/// server.
const nightDrive = '01a1e33e-1a8a-70e4-b070-701d3eb10a97';

/// Runs the app once with [server], at a desktop's size, starting at Home
/// so that what it lists is saved, downloads "OK Computer" from the
/// library's albums, and does [online]. Then starts it again at [size],
/// showing [libraryView] in the library, over what it saved, with the same
/// server unreachable and the documents named in [forget] left out, as
/// never saved.
Future<TestApp> restartOffline(
  WidgetTester tester,
  Size size, {
  FakeServer? server,
  Future<void> Function(TestApp app)? online,
  Set<String> forget = const {},
  bool sidebarFolded = true,
  Destination start = Destination.library,
  LibraryView? libraryView = LibraryView.albums,
}) async {
  final first = await pumpApp(
    tester,
    desktop,
    server: server,
    start: Destination.home,
  );
  await tester.tap(inNavigation('Library'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK Computer').first);
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Download album'));
  await tester.pumpAndSettle();
  await online?.call(first);
  await closeApp(tester);

  first.server.unreachable = true;
  return pumpApp(
    tester,
    size,
    server: first.server,
    sidebarFolded: sidebarFolded,
    start: start,
    libraryView: libraryView,
    prepare: (app) async {
      app.offline.documents.addAll({
        for (final MapEntry(:key, :value) in first.offline.documents.entries)
          if (!forget.contains(key)) key: value,
      });
      for (final entry in first.offline.audio.entries) {
        await app.offline.saveAudio(
          entry.key,
          Stream.value(entry.value),
          extension: 'flac',
        );
      }
    },
  );
}

/// Takes the app off the screen, as when it is closed.
Future<void> closeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// The app's providers, for doing what a test does not do through the
/// screen.
ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)));

/// Finds the server again with "Try again", as a person would once it is
/// back, and lets what waited be sent.
Future<void> backOnline(WidgetTester tester, TestApp app) async {
  app.server.unreachable = false;
  await tester.tap(find.text('Try again'));
  await tester.pumpAndSettle();
}
