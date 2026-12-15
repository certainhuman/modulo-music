import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/app.dart';
import 'package:modulo/features/library/library_page.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/sync_channel.dart';
import 'package:modulo/offline/downloads.dart';
import 'package:modulo/offline/network_changes.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/system/background_presence.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/widgets/availability.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

const desktop = Size(1280, 800);
const phone = Size(400, 800);

/// The server the app talks to until told otherwise.
final defaultServer = Uri.parse(defaultServerUrl);

void resize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

/// The real app, wired to a fake server, audio engine and token store.
class TestApp {
  TestApp(this.server);

  final FakeServer server;
  final engine = FakeEngine();
  final presence = FakePresence();
  final tokens = MemoryTokenStore();

  /// What the app has saved for use without the server.
  final offline = MemoryOfflineStore();

  /// What says the device's network changed.
  final network = FakeNetwork();
  late final SharedPreferences preferences;
}

/// What the app keeps, once signed in, about who that was.
const rememberedAdmin = '{"id":"user-1","username":"admin","is_admin":true}';

/// Starts the app at [size].
///
/// By default it starts signed in as the fake server's administrator, the
/// way the app starts on a device that has been used before. Pass a
/// different [token], or `null` to start signed out. [prepare] can put
/// things into the app's stores before it starts.
///
/// With [browser] it runs as the web app does, with the token in the
/// browser's cookie rather than in the app's token store. [overrides] go
/// last, for what else a test needs of the device it runs on. [now] is the
/// day and time the app takes it to be throughout, for a test of how dates
/// are worded; without it, time starts where the test's own does and passes
/// as the test lets it.
///
/// Songs are kept ahead of playing (see `SongCache`) only with
/// [keepUpcomingSongs], so that what other tests play streams as it did.
Future<TestApp> pumpApp(
  WidgetTester tester,
  Size size, {
  FakeServer? server,
  String? token = FakeServer.adminToken,
  bool rememberUser = true,
  Future<void> Function(TestApp app)? prepare,
  Destination start = Destination.library,
  bool sidebarFolded = true,
  WindowState? window,
  bool browser = false,
  bool motion = false,
  String deviceName = 'test device',
  List<Override> overrides = const [],
  LibraryView? libraryView = LibraryView.albums,
  bool keepUpcomingSongs = false,
  bool autoplay = false,
  DateTime? now,
}) async {
  resize(tester, size);
  addTearDown(tester.view.reset);
  // As a person who asks for less motion would have it: what moves for as
  // long as music plays, such as the mark by the playing track, keeps
  // still, so tests can wait for the screen to settle. With [motion],
  // things move as they do for everyone else, and a test of that pumps
  // frame by frame while music plays.
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      FakeAccessibilityFeatures(disableAnimations: !motion);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

  final app = TestApp(server ?? FakeServer());
  // A browser holds its sign-in in a cookie, out of the app's reach.
  if (browser) {
    app.server.browserCookie = token;
  } else if (token != null) {
    app.tokens.tokens[defaultServer] = token;
  }
  SharedPreferences.setMockInitialValues({
    // A device that has signed in before also remembers who as.
    if (token == FakeServer.adminToken && rememberUser)
      'user:$defaultServer': rememberedAdmin,
    // The library's list chosen here before: most tests are of one list.
    // Without one, the library shows a little of each together.
    if (libraryView != null) SelectedLibraryView.preference: libraryView.name,
  });
  app.preferences = await SharedPreferences.getInstance();
  await prepare?.call(app);
  // Time as the test lets it pass, frame by frame, so what moves with the
  // music moves the same way every run.
  final started = tester.binding.clock.now();

  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        // The real provider calls into the native library, which is not
        // loaded in widget tests. A browser has none.
        coreVersionProvider.overrideWithValue(browser ? null : '9.9.9-test'),
        sharedPreferencesProvider.overrideWithValue(app.preferences),
        httpClientProvider.overrideWithValue(app.server.client),
        playbackEngineProvider.overrideWithValue(app.engine),
        steadyClockProvider.overrideWithValue(
          () => tester.binding.clock.now().difference(started),
        ),
        // And the time of day, so that what is dated ages as the test lets
        // time pass.
        clockProvider.overrideWithValue(
          now == null ? () => tester.binding.clock.now() : () => now,
        ),
        syncConnectorProvider.overrideWithValue(app.server.devices.connect),
        backgroundPresenceProvider.overrideWithValue(app.presence),
        tokenStoreProvider.overrideWithValue(app.tokens),
        offlineStoreProvider.overrideWithValue(app.offline),
        deviceNameProvider.overrideWithValue(deviceName),
        networkChangesProvider.overrideWithValue(app.network.changes),
        // Most tests are about the library, so they start there; the app
        // itself starts at Home.
        startingDestinationProvider.overrideWithValue(start),
        // The desktop sidebar folded to covers, as in a narrower window, so
        // that what it lists of the library does not stand beside every
        // page's titles; the sidebar's own tests unfold it.
        if (sidebarFolded)
          sidebarLayoutProvider.overrideWith(_FoldedSidebar.new),
        // Autoplay off unless a test is of it: on, its songs follow whatever
        // plays at once, in every queue. Not as a setting kept, which tests
        // of what is kept would see.
        if (!autoplay) autoplayProvider.overrideWith(_AutoplayOff.new),
        // As on Windows, where the app draws the window's title bar.
        if (window != null) windowChromeProvider.overrideWithValue(window),
        // As in a web browser, loaded from the server.
        if (browser) ...[
          fixedServerUrlProvider.overrideWithValue(defaultServer),
          cookieSessionProvider.overrideWithValue(true),
          downloadsAvailableProvider.overrideWithValue(false),
        ],
        if (!keepUpcomingSongs)
          songCacheLimitProvider.overrideWith(_NoSongsKept.new),
        ...overrides,
      ],
      child: const ModuloApp(),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

/// A text field, found by its label.
Finder field(String label) => find.widgetWithText(TextField, label);

/// A section, found by its label, in whichever navigation the window's
/// size gives: the desktop's sidebar, folded or not, or a phone's tabs.
Finder inNavigation(String label) {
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

/// The section on screen.
Destination currentSection(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(AdaptiveShell)))
        .read(selectedDestinationProvider);

/// Opens Settings from the account button, at [section] if one is given
/// (see [showSettingsSection]).
Future<void> openSettings(WidgetTester tester, {String? section}) async {
  await tester.tap(find.byTooltip('Account').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Settings').last);
  await tester.pumpAndSettle();
  if (section != null) await showSettingsSection(tester, section);
}

/// Shows the part of Settings called [section]: chosen from the list of
/// them where the page is wide enough to have one, and otherwise scrolled to
/// the top, where the parts follow one another.
Future<void> showSettingsSection(WidgetTester tester, String section) async {
  final button = find.descendant(
    of: find.byKey(SettingsPage.sectionsKey),
    matching: find.text(section),
  );
  if (button.evaluate().isNotEmpty) {
    await tester.tap(button);
  } else {
    // Its heading at the top, with what is in it under it.
    final heading = find.byWidgetPredicate(
      (widget) => widget is SettingsGroup && widget.title == section,
    );
    await tester.scrollUntilVisible(heading, 200, scrollable: pageList);
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(heading));
  }
  await tester.pumpAndSettle();
}

/// Opens Administration from the account button, as an administrator can.
Future<void> openAdministration(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Account').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Administration').last);
  await tester.pumpAndSettle();
}

/// Chooses [action] from the menu of what can be done to [username]'s
/// account, in Administration.
Future<void> changeAccount(
  WidgetTester tester,
  String username,
  String action,
) async {
  final menu = find.byTooltip('Change $username');
  await scrollTo(tester, menu);
  await tester.tap(menu);
  await tester.pumpAndSettle();
  await tester.tap(find.text(action).last);
  await tester.pumpAndSettle();
}

/// What shows [label] in the cover's place, at the foot of a phone's
/// player: [words], its pill, or where the foot has no room for the pills'
/// names, as with the test font, which is wide, its icon alone.
Finder orPlayerIcon(String label, Finder words) {
  final icon = find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == label,
  );
  return icon.evaluate().isNotEmpty ? icon : words;
}

/// A devices button saying [words] when pointed at: where the music is,
/// when that is not here, which the player says nowhere else. In a window,
/// where the button is then the name of the device, it says "Devices" after
/// that; at rest there, the devices playing come after "Devices", a line
/// each.
Finder devicesSaying(String words) => find.descendant(
  of: find.byType(DevicesButton),
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is Tooltip &&
        switch (widget.message) {
          final message? =>
            message == words ||
                message == '$words. Devices' ||
                message.startsWith('$words\n'),
          null => false,
        },
    description: 'tooltip saying "$words"',
  ),
);

/// One of the chips that choose what a page shows: the library's lists,
/// the kinds of search result.
Finder chip(String label) =>
    find.descendant(of: find.byType(ChoiceChip), matching: find.text(label));

/// Taps the chip saying [label], brought into view first where its line
/// scrolls, as the library's does on a phone. What it does next is for the
/// caller to pump.
Future<void> tapChip(WidgetTester tester, String label) async {
  final found = chip(label);
  await tester.ensureVisible(found);
  await tester.pumpAndSettle();
  await tester.tap(found);
}

/// Opens the menu that orders the library's list: its own, or, as narrow
/// as a phone, the one it shares with the library's other buttons.
Future<void> openLibraryOrder(WidgetTester tester) async {
  final sort = find.byTooltip('Sort');
  await tester.tap(
    sort.evaluate().isNotEmpty ? sort : find.byTooltip('Order and show'),
  );
  await tester.pumpAndSettle();
}

/// Does what the library's button saying [tooltip] does ("Show as a list",
/// "Show as covers", "Only downloads"): by the button, or, as narrow as a
/// phone, from the menu it shares with the others.
Future<void> useLibraryButton(WidgetTester tester, String tooltip) async {
  final button = find.descendant(
    of: find.byType(LibraryPage),
    matching: find.byTooltip(tooltip),
  );
  if (button.evaluate().isEmpty) {
    await tester.tap(find.byTooltip('Order and show'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tooltip).last);
  } else {
    await tester.tap(button);
  }
  await tester.pumpAndSettle();
}

/// Types [words] into the library's filter, opening it first, in place of
/// the lists.
Future<void> filterLibrary(WidgetTester tester, String words) async {
  final open = find.descendant(
    of: find.byType(LibraryPage),
    matching: find.byTooltip('Filter'),
  );
  if (open.evaluate().isNotEmpty) {
    await tester.tap(open);
    await tester.pumpAndSettle();
  }
  await tester.enterText(
    find.descendant(
      of: find.byType(LibraryPage),
      matching: find.byType(TextField),
    ),
    words,
  );
}

/// The track rows that say [shown] at their end: what their audio is, or
/// why there is none, then how long they are, as in "FLAC  6:24". On a
/// phone the format is left to the row's availability mark.
Finder trackStatus(String shown) => find.byWidgetPredicate(
  (widget) =>
      widget is TrackRow &&
      [
            widget.status ?? widget.format,
            widget.duration,
          ].whereType<String>().where((part) => part.isNotEmpty).join('  ') ==
          shown,
  description: 'track row showing "$shown"',
);

/// The marks saying a track's or album's audio is [availability]:
/// streamed, on the server, downloaded.
Finder mark(Availability availability) => find.byWidgetPredicate(
  (widget) => widget is AvailabilityMark && widget.availability == availability,
  description: '"${availability.label}" mark',
);

/// The track rows marked [availability] that say [shown] at their end, as
/// [trackStatus] reads them.
Finder trackShowing(Availability availability, String shown) =>
    find.byWidgetPredicate(
      (widget) =>
          widget is TrackRow &&
          widget.availability == availability &&
          [widget.status ?? widget.format, widget.duration]
                  .whereType<String>()
                  .where((part) => part.isNotEmpty)
                  .join('  ') ==
              shown,
      description: '${availability.label} track row showing "$shown"',
    );

/// Words in the header at the top of an album's, artist's or playlist's
/// page: in the line of who made it, when, and how long it is, or on their
/// own.
Finder inHeader(String words) => find.descendant(
  of: find.byType(CollectionHeader),
  matching: find.textContaining(words),
);

/// Scrolls the page until [finder] can be tapped: a track lower down an
/// album, under its header, or, [up], the header again. It is left in the
/// middle of the page where it can be, clear of the bar at the top.
Future<void> scrollTo(
  WidgetTester tester,
  Finder finder, {
  bool up = false,
}) async {
  await tester.scrollUntilVisible(
    finder,
    up ? -200 : 200,
    scrollable: pageList,
  );
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(finder.first), alignment: 0.5);
  await tester.pumpAndSettle();
}

/// The page's own list, which runs down; not the sidebar's, and not the
/// shelves of covers, which run across.
Finder get pageList => find
    .descendant(
      of: find.byType(CurrentPage),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    )
    .first;

/// No room for songs kept ahead, whatever the setting says.
class _NoSongsKept extends SongCacheLimit {
  @override
  int build() => 0;
}

class _AutoplayOff extends AutoplaySetting {
  @override
  bool build() => false;
}

class _FoldedSidebar extends SidebarLayoutNotifier {
  @override
  SidebarLayout build() => super.build().copyWith(collapsed: true);
}
