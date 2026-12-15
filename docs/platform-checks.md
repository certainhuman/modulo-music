# Checking Modulo on each platform

The app's widget tests run anywhere. What they cannot show is whether the
native parts work on a given system: libmpv, the media controls, the Rust
bridge, background downloads. This is how to check those.

Every end-to-end test needs a throwaway server on an empty data folder,
never one with real accounts. From the repository root:

```bash
MODULO_BIND=0.0.0.0:4651 MODULO_DATA_DIR=/tmp/modulo-check MODULO_MUSIC_DIR=/path/to/a/few/albums cargo run -p modulo-server
```

The first album (by title) needs at least two playable tracks of 20 seconds
or more.

## Windows

From `app/`, with the throwaway server running:

```bash
flutter test integration_test -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

They play on the real engine: playback and offline playback, the queue,
lyrics, favorites and playlists, the credential store, Windows' media
controls, and the volume leveling. `stream_test.dart` and `radio_test.dart`
need the server started with `MODULO_YTDLP` (see [testing.md](testing.md)),
and ask YouTube Music, MusicBrainz and ListenBrainz live.
`window_frame_test.dart` checks the app's own title bar and covering the
whole screen, on a runner built from the checkout. Moving the window by
dragging, and F11 on a real keyboard, are left to a person.

## Android

The integration tests include the volume leveling on the real audio engine,
and `background_download_test.dart`, which has the system's background work
(WorkManager) download a track and the app take it into its store.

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
it is the window manager, or the Wayland compositor, that maximizes the
window and lets it cover the whole screen. Run it again with
`MODULO_TITLE_BAR=system` for the desktop's own title bar.

And by hand, on KDE and GNOME, Wayland and X11: the desktop draws no title
bar over the window; its buttons are the desktop's, in its order and with
its glyphs, and change with its button layout and icon theme; dragging the empty strip at the top, or the gaps
between the panels, moves the window and snaps it to an edge;
double-clicking there maximizes it and back; right-clicking there shows the
desktop's menu for the window; the edges and corners resize it, down to
360 by 560; a click works as usual right after a drag; the window has a
shadow and rounded corners where the desktop composites windows, square
when maximized or snapped. After `install.sh`, the window and the task
manager show Modulo's icon. F11 in the full player covers the whole
screen, and F11 or Esc brings the window back; the media keys and the
desktop's media controls
(MPRIS) pause, skip and show the track; the token survives a restart of the app (Secret
Service); downloads, offline playback and reconnecting as on Android.

## macOS

From `app/` on a Mac with Xcode, Rust and Flutter:

```bash
flutter test integration_test -d macos --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

and by hand: the title bar draws nothing; the red, yellow and green
buttons are in the sidebar's top row, in line with the page's back button,
folded or not, and at the start of the full player's top row, and stay
there through resizing and full screen; they work, and nothing of the page
is under them; dragging what is empty at the top moves the window, and a
click works as usual right after; double-clicking it zooms the window, or
does what System Settings > Desktop & Dock says a double click on a title
bar does; over signing in they are in a strip along the top; Now Playing in the menu bar and the media keys; the token
survives a restart (Keychain); an album downloads and plays with the server
stopped. The app runs outside the App Sandbox (see
[releasing.md](releasing.md#the-apple-apps)).
