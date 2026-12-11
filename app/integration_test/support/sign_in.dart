import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/cover_grid.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The account the end-to-end tests use on their test server. It is created
/// through the app's first-time setup if the server is new, so these tests
/// need a server that is either fresh or was set up by an earlier run.
///
/// These are throwaway values for a throwaway server. Never use them, or
/// run these tests, against a server that holds real accounts.
const testUsername = 'tester';
const testPassword = 'end-to-end-test-password';

/// Pumps frames until [condition] holds, failing after [timeout].
Future<void> waitFor(
  WidgetTester tester,
  String what,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool shown(Finder finder) => finder.evaluate().isNotEmpty;

/// One of the chips that choose what a page shows: a kind of search result,
/// a list of the library.
Finder chipNamed(String label) => find.widgetWithText(ChoiceChip, label);

/// The button in a search result's row that adds [title]'s album to the
/// library, or, once it is there, opens it.
String addTooltip(String title) => 'Add "$title" to your library';
String openTooltip(String title) => 'Open "$title"';

/// A section's entry in whichever navigation the window's size gives: the
/// desktop's sidebar, folded or not, or a phone's tabs.
Finder section(String label) {
  // The sidebar calls the library "Your library".
  final names = {label, if (label == 'Library') 'Your library'};
  return find
      .descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is Sidebar || widget is NavigationBar,
        ),
        matching: find.byWidgetPredicate(
          (widget) =>
              (widget is Text && names.contains(widget.data)) ||
              (widget is Tooltip && names.contains(widget.message)),
        ),
      )
      .first;
}

/// Waits for [wanted] to show, pressing "Try again" (or [pressAgain])
/// whenever it is offered in the meantime.
///
/// For anything that goes through MusicBrainz, which turns away a share of
/// all requests when it is busy. The test does what a person would.
Future<void> waitThroughBusyAnswers(
  WidgetTester tester,
  String what,
  Finder wanted, {
  Finder? pressAgain,
}) async {
  final retry = pressAgain ?? find.text('Try again');
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  while (!shown(wanted)) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $what');
    if (shown(retry)) {
      await tester.tap(retry.first);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 250));
  }
}

/// Finds an album by searching MusicBrainz for [words], adds it to the
/// library unless it is there already, and opens it, in Search. [title] is
/// the album's title, which must be the first result.
Future<void> addAndOpenAlbum(
  WidgetTester tester, {
  required String words,
  required String title,
}) async {
  await tester.tap(section('Search'));
  // The search page itself: the library has a text field too.
  await waitFor(
    tester,
    'the search page',
    () => shown(find.byType(SearchPage)),
  );
  // Albums alone, rather than everything.
  await tester.tap(chipNamed('Albums'));
  await tester.pump();
  await tester.enterText(find.byType(TextField), words);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await waitThroughBusyAnswers(
    tester,
    'the album results',
    find.widgetWithText(ListTile, title),
  );

  final row = find.byType(ListTile).first;
  expect((tester.widget<ListTile>(row).title! as Text).data, title);
  Finder inRow(String tooltip) =>
      find.descendant(of: row, matching: find.byTooltip(tooltip));
  if (!shown(inRow(openTooltip(title)))) {
    await tester.tap(inRow(addTooltip(title)));
    await tester.pump();
    await waitThroughBusyAnswers(
      tester,
      'the album to be added',
      inRow(openTooltip(title)),
      pressAgain: inRow(addTooltip(title)),
    );
  }
  await tester.tap(inRow(openTooltip(title)));
  await waitFor(
    tester,
    'the album',
    () => shown(find.byTooltip('Back')) && shown(find.byType(ListTile)),
  );
}

/// Where to put pictures of the app, if the tests were started with
/// `--dart-define=MODULO_TEST_SHOTS=<folder>`.
const _shots = String.fromEnvironment('MODULO_TEST_SHOTS');

/// Saves a picture of the app as it is drawn at this moment, as
/// `<name>.png` in the folder the tests were given. Does nothing if they
/// were given none.
Future<void> saveScreenshot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final image = await layer.toImage(
    Offset.zero & view.flutterView.physicalSize,
  );
  final png = await image.toByteData(format: ImageByteFormat.png);
  image.dispose();
  await File('$_shots/$name.png').writeAsBytes(png!.buffer.asUint8List());
}

/// Gets from the sign-in page into the app's library, creating the test
/// account first if the server has none. Unless [libraryHasAlbums] is
/// false, also waits for the library to list them.
Future<void> signInThroughTheApp(
  WidgetTester tester, {
  bool libraryHasAlbums = true,
}) async {
  final signIn = find.widgetWithText(FilledButton, 'Sign in');
  final createAccount = find.widgetWithText(FilledButton, 'Create account');
  await waitFor(
    tester,
    'the sign-in page',
    () => shown(signIn) || shown(createAccount),
  );
  final firstAccount = shown(createAccount);

  await tester.enterText(
    find.widgetWithText(TextField, 'Username'),
    testUsername,
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Password'),
    testPassword,
  );
  if (firstAccount) {
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      testPassword,
    );
  }
  await tester.pump();
  // The desktop sidebar folded to covers, so that what it lists of the
  // library does not stand beside every page's titles. Read when the shell
  // first shows, just after this.
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool('sidebar_collapsed', true);
  // The albums alone, as these tests look at them, rather than a little of
  // each, which the library shows at first.
  await preferences.setString('library_view', 'albums');
  await tester.tap(firstAccount ? createAccount : signIn);

  await waitFor(
    tester,
    'the library after signing in',
    () => shown(find.byType(Sidebar)) || shown(find.byType(NavigationBar)),
  );
  // The app opens on Home; these tests start from the library.
  await tester.tap(section('Library'));
  await tester.pump();
  // Let the keyboard go and the library load.
  if (libraryHasAlbums) {
    await waitFor(
      tester,
      'the album list',
      () => shown(find.byType(CoverTile)),
    );
  }
}

/// Opens the library's first album by title and waits for its tracks.
Future<void> openFirstAlbum(WidgetTester tester) async {
  await waitFor(tester, 'the albums', () => shown(find.byType(CoverTile)));
  // Its own menu, or, in a narrow window, the one it shares with the
  // library's other buttons.
  if (shown(find.byTooltip('Sort'))) {
    await tester.tap(find.byTooltip('Sort'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<VoidCallback>, 'Title'),
    );
  } else {
    await tester.tap(find.byTooltip('Order and show'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Title').last);
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.byType(CoverTile).first);
  await waitFor(
    tester,
    'the track list',
    () => shown(find.byTooltip('Back')) && shown(find.byType(ListTile)),
  );
}
