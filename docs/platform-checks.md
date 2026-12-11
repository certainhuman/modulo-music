# Checking Modulo on each platform

The app's widget tests run anywhere. What they cannot show is whether the
native parts work on a given system: libmpv, the media controls, the Rust
bridge, background downloads. This is how to check those by hand, and what
has been checked so far.

Every end-to-end test needs a throwaway server on an empty data folder,
never one with real accounts. From the repository root:

```bash
MODULO_BIND=0.0.0.0:4651 MODULO_DATA_DIR=/tmp/modulo-check MODULO_MUSIC_DIR=/path/to/a/few/albums cargo run -p modulo-server
```

The first album (by title) needs at least two playable tracks of 20 seconds
or more.

## Windows

Checked on Windows 11 on 2026-11-17, against a throwaway server:

- All integration tests: playback, offline playback, favorites and
  playlists, the credential store, Windows' media controls, and the volume
  leveling (that a gain set in libmpv comes out at the expected level).
- That the server measures the loudness of the music folder.
- Pictures, against a throwaway server: the covers of "OK Computer" (1.1 s
  the first time, 0.02 s after) and "The Slip" (2.1 s); none for D☆DATE's
  "GLORY DAYS", which the Cover Art Archive does not have; and photos of
  Radiohead (5.4 s) and the Russian band Kino (4.1 s), each with its
  credit.
- Getting around, with `getting_around_test.dart` against a throwaway
  server: Radiohead found under Artists, their page with photo, credit and
  discography, an album of theirs opened from it and its artist's name
  leading back, back a page at a time, and a song's album opened from its
  row. On a fresh server, on an evening when MusicBrainz turned the server
  away 5 to 9 times (it was not given `MODULO_CONTACT`), the page took 9.6
  and 12.8 s and its first covers 5 s more; seen again, 0.3 s, with the
  covers on screen 0.2 s after.
- Each person's library, with `library_test.dart` against a fresh
  throwaway server whose music folder has one album: a new account starts
  with that album; "OK Computer" and "In Rainbows" added from Search come
  first among the covers; ordering by year and filtering by "radiohead"
  leave the two; one removed from its menu goes and comes back with Undo;
  the artists of the albums are listed; Radiohead is followed from their
  page; and the songs of all three albums order by title.
- The queue, with `queue_test.dart` against a throwaway server whose music
  folder has three tones and a `cover.jpg`: on the real engine, the last
  track moved to play next, the next one skipped to, a track put in at the
  end and taken out again, and a jump to the last, with libmpv playing what
  the app showed throughout. Windows' media session showed a picture beside
  the track, read back through `GlobalSystemMediaTransportControlsSession`
  (it has none when the app has no cover file to give it). The test only
  reads Windows' side, so it can run beside another copy of the app.
- Lyrics, against a fresh throwaway server: LRCLIB had timed lyrics for
  four of OK Computer's tracks, found in 0.15 to 0.5 s and read back from
  the database in 2 to 3 ms after; a test tone with an `.lrc` file beside
  it had those, without LRCLIB being asked; one without had none, which
  was remembered. With `lyrics_test.dart`, the line being sung moved on as
  the tone played, and tapping a later line played from it.
- Home, against a fresh throwaway server where the test account had added
  "OK Computer", played four of its tracks, and followed Radiohead and
  Defects. Once the server had been started again: OK Computer to jump back
  into; nothing new from Radiohead, whose latest release (August 2025) is
  over a year old, as MusicBrainz confirmed; Defects' two releases of
  September and October 2026; six albums by artists like Radiohead; and
  eight artists to try, Radiohead not among them. The server answered in 6
  to 28 ms. With `home_test.dart`, the rows showed with their covers, a new
  release opened in Home with "Add to library", and an artist to try opened
  their page, with photo and credit, and led back to Home.
- The redesigned shell (sidebar with the library, the player bar with its
  volume and panels, Settings as a page), on 2026-11-18, against the same
  throwaway server: `home_test.dart`, `getting_around_test.dart`,
  `queue_test.dart` and `lyrics_test.dart` all passed. Home showed again in
  47 ms and its first cover 0.16 s after; an artist page seen before in
  0.36 s, with its covers 0.12 s after that.
- The redesigned album and artist pages, the same day: `home_test.dart`
  and `getting_around_test.dart` passed, the artist's page in 0.31 s, with
  the discography as a shelf under chips, and "More by Radiohead" under OK
  Computer's tracks, asked for once it came on screen.
- The redesigned Home, Search and library, the same day:
  `search_test.dart` (asking MusicBrainz live), `getting_around_test.dart`
  and `home_test.dart` passed. Home opened with its shortcuts, the first
  cover 0.18 s after; a search for "radiohead" showed the band as the top
  result, beside four songs and over shelves of albums and artists; an
  album was added and opened from the quiet add and open icons; the
  artist's page came in 0.33 s.
- The redesigned player, the same day: `queue_test.dart` and
  `lyrics_test.dart` passed on the real engine, with the queue and lyrics
  now in tabs beside the cover. On a desktop the player showed over its
  cover blurred, with "Playing from album" over it and the controls along
  its foot; on a phone, in its cover's color, the lyrics and Up next took
  the cover's place from the buttons under the controls, and the line
  being sung moved on as the tone played.
- The finishing touches, the same day, in a tour of every screen against
  the same throwaway server, at a window's size and a phone's: the sign-in
  card, Settings in its cards (with the keyboard shortcuts in the window),
  a filter matching nothing offering to clear itself, and what Tab moved
  to lit up. The tour's pictures showed the chosen volume chip's
  label white on white, which a widget test now checks.
- The app's own title bar, on 2026-11-18, with `window_frame_test.dart`
  against the same throwaway server, on the runner built from this
  checkout: Windows reported no caption above the page; the strip along
  the top answered as caption, passed through Flutter's view, and its
  buttons and the page below as Flutter's own; its top edge resized the
  window; and the app's buttons maximized, restored and minimized it, the
  middle one saying Restore while maximized. Pictures of the window as
  Windows drew it showed its rounded corners and edge, and the strip at
  the top of the screen when maximized.
- The title bar as part of the page, on 2026-11-25, with
  `window_frame_test.dart` on a runner built from that checkout: the whole
  window answered as Flutter's but for its edges (the strip over signing
  in too, which the app now moves the window from itself), the top edge
  still resized it and, maximized, was Flutter's; asked to move the window
  with no button held, the runner left it where it was and answered at
  once; asked for the window's menu, the system's opened with Restore
  grayed out and Maximize not, and closed on WM_CANCELMODE; and the
  buttons maximized, restored and minimized it. Moving the window by
  dragging needs a real pointer and was left to a person.
- The window over the whole screen, on 2026-12-04, with
  `window_frame_test.dart` on a runner built from a worktree of that
  checkout, on a desktop of two screens: asked to cover the screen, the
  window was its screen's rectangle exactly, all of it the page's, in front
  of the taskbar, and said so; asked there to be moved or maximized, it
  stayed; asked back, it was where it had been, placed and maximized alike;
  and moved to the other screen, it covered that one and came back there.
  F11 itself, which asks for it from the full player, is pressed in
  the widget tests only.
- The window over the whole screen on Linux, on 2026-12-10, with
  `window_linux_test.dart` on a runner built in WSL (Ubuntu 24.04, GTK
  3.24) and shown through WSLg, once under GTK's Wayland backend and once
  under its X11 one: asked to cover the screen, the window was the size of
  the screen it was on, 3840 by 2160, and the runner said so; asked back,
  it was the size it had been; three times over each way. Asked a fifth of
  a second apart on Wayland, WSLg's compositor twice left the window
  covering the screen, which a bare GTK window did not show, and nothing
  did a second apart; the test waits that second. KDE's own compositor,
  and F11 on a real keyboard there, were left to a person.
- Pointing at things, on 2026-11-18, with a UI Automation client reading
  the window so that the engine kept its accessibility tree: a test
  pointed at the title bar's buttons, the hearts on an album's rows and
  every other tooltip, twice over. Before the fix the engine refused an
  update 94 times ("Failed to update ui::AXTree ... will not be in the tree
  and is not the new root"); after it, none.
- Streaming, with `stream_test.dart` against a throwaway server started with
  `MODULO_YTDLP` (see the README's Tests section), asking YouTube Music
  directly: a song from a search started 0.6 s after it was tapped, having
  been readied by the search; the next song on its album 0.4 s after
  skipping to it, having been opened early; a song skipped to before it
  could be readied 1.0 s after; a track of an album looked at without
  adding it, 1.5 s after it was tapped, with the album still not added.
  Seeking worked, and the server kept a copy of each song that streamed. A lookup took the server 0.1 to 0.9 s. Asking
  only yt-dlp, the same three took 0.7, 0.5 and 10.5 s: a lookup takes
  yt-dlp about 5 s alone on that machine, and about 10 s while other
  lookups or fetches run.
- Radio, on 2026-11-18, with `radio_test.dart` against a throwaway server
  started with `MODULO_YTDLP`, asking ListenBrainz and YouTube Music live:
  a station started from Nine Inch Nails had 24 songs queued 1.9 s later,
  by more than two artists, and the first was heard 5.0 s after starting.
  Skipping to near the end of the queue brought 20 more songs in 1.4 s, by
  ten artists, Incubus, Depeche Mode and Pearl Jam among them. (Before the
  server asked ListenBrainz again for each batch, a refill brought 3.) No
  album joined the library, and no copy was kept of a radio song after
  20 s; a radio song hearted had its copy 6 s later.

## Android

Checked on the Android 16 emulator (API 36, x86_64) on 2026-11-17, against
a throwaway server: all integration tests, including the volume leveling
on the real audio engine, and `background_download_test.dart`, which has the
system's background work (WorkManager) download a track and the app take it
into its store. Not checked yet: the steps by hand below, among them a
download carrying on with the app swiped away, and a real phone.

From `app/`, with an emulator or a device connected (`flutter devices`):

```bash
flutter test integration_test -d <device> --dart-define=MODULO_TEST_SERVER=http://10.0.2.2:4651
```

From an emulator, `10.0.2.2` is the computer it runs on. From a phone, use
the computer's address on the network, and start the server with
`MODULO_BIND=0.0.0.0:4651`.

Then by hand, in the app:

1. Sign in and play an album. Lock the phone: the music goes on, and the lock
   screen's controls pause, skip and seek it.
2. Unplug headphones while it plays: it pauses.
3. Download an album, then swipe the app away from Recents. The download
   notification keeps counting; open the app afterwards and the album is
   saved.
4. Stop the server. The app says it is offline. Heart a track. Start the
   server again: within a minute the app is back online and the heart has
   reached the server.
5. In Settings, turn "Even out volume" off and on while playing a loud and a
   quiet track: the difference is heard.

## Linux

Needs, on Ubuntu 24.04 for example:

```bash
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libmpv-dev mpv libsecret-1-dev
```

and Rust (<https://rustup.rs>) and Flutter for Linux (the Windows Flutter
under `/mnt/c` in WSL does not build for Linux). Then from `app/`:

```bash
flutter test integration_test -d linux --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

`window_linux_test.dart` among them needs no server, but a desktop session:
it is the window manager, or the Wayland compositor, that lets the window
cover the whole screen.

And by hand: F11 in the full player covers the whole screen, and F11 or
Esc brings the window back; the media keys and the desktop's media controls
(MPRIS) pause, skip and show the track; the token survives a restart of the app (Secret
Service); downloads, offline playback and reconnecting as on Android.

## macOS

From `app/` on a Mac with Xcode, Rust and Flutter:

```bash
flutter test integration_test -d macos --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

and by hand: Now Playing in the menu bar and the media keys; the token
survives a restart (Keychain); an album downloads and plays with the server
stopped. The app is sandboxed with network access only as a client, so a
download failing with a permissions error points at the entitlements in
`macos/Runner/*.entitlements`.
