# Platform checks

Use [Testing](testing.md#isolated-server) to start an isolated server on
`127.0.0.1:4651` for same-machine tests. Run Flutter commands from `app/`.
Check the [fixture requirements](testing.md#end-to-end-tests) before
running a full suite.

On physical phones, bind the test server to the computer's trusted LAN
address on port 4651 and use that address in the app. Keep the test
instance off public networks.

## Common checks

- Play an album, seek, skip and pause. Compare the displayed track,
  cover and position with the audio and system controls.
- Restart the installed app. Verify the sign-in persists. Download an
  album, stop the server and play it offline. Favorite a track, reconnect
  and verify that the server receives the change.
- Toggle **Even out volume** between a loud and a quiet track. Check the
  displayed gain and listening level.
- Check keyboard focus, icon tooltips and reduced motion. On a phone,
  check a width of 360 with text scaled to 1.3. Controls should remain usable.

## Windows

```bash
flutter test integration_test -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

1. Use a build from this checkout for `window_frame_test.dart`. Check
   that the app draws one title bar and the top edge resizes.
2. Drag, snap, maximize and restore the window. Check the first click
   after a drag and the window menu.
3. Press F11 in the full player. Verify coverage and restoration on each
   monitor. Check media keys and Windows playback controls.

## Android

Use `flutter devices` to find the emulator ID. The Android emulator
reaches the host at `10.0.2.2`. Replace the example ID as needed.

```bash
flutter test integration_test -d emulator-5554 --dart-define=MODULO_TEST_SERVER=http://10.0.2.2:4651
```

1. Lock the phone during playback. Check pause, skip and seek from the
   lock screen. Disconnect headphones and check that playback pauses.
2. With no download limit, start an album download and dismiss the app
   from Recents. Check notification progress and reopen the app to
   verify the downloaded files. The automated test exercises WorkManager.

## Linux

On Ubuntu 24.04 install the build dependencies.

```bash
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libmpv-dev mpv
```

Use Linux builds of Rust and Flutter, including inside WSL. Run in a
desktop session for `window_linux_test.dart`.

```bash
flutter test integration_test -d linux --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
MODULO_TITLE_BAR=system flutter test integration_test/window_linux_test.dart -d linux
```

Check KDE and GNOME under Wayland and X11 where available.

1. Change the desktop button layout and icon theme. Check order, icons
   and a single title bar. Repeat with system decorations.
2. Drag the top strip and panel gaps to move and snap. Double-click to
   maximize and restore. Right-click for the window menu. Verify clicks
   still work after dragging.
3. Resize from edges and corners down to 360 × 560. Check composited
   shadows, rounded corners and square edges when maximized or snapped.
4. Run the release's `./install.sh` and verify the task manager icon.
   Toggle full screen with F11 and exit with Esc. Check MPRIS controls
   and Secret Service persistence.

## macOS

Use a Mac with Xcode, Rust and Flutter.

```bash
flutter test integration_test -d macos --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

1. Check the window controls at sign-in, with the sidebar expanded and
   collapsed, and in the full player. Resize and toggle full screen.
   Verify alignment and that controls never cover page content. The app's
   name starts well clear of them, level with their middle.
2. Drag empty space at the top and click immediately afterward. Double-click
   and compare with the title bar preference in **Desktop & Dock**.
3. Check Now Playing, media keys and Keychain access after relaunch and
   after an [ad hoc build update](releasing.md#the-apple-apps).

## iOS and iPadOS

1. Connect to a LAN server. Check the local network permission prompt.
   Deny access, then allow it in Settings and retry the connection.
2. Sign in, relaunch and check Keychain persistence. Test the preferences
   fallback separately in a host that denies Keychain access.
3. Lock the device, use Control Center and disconnect headphones. Check
   background playback and pause behavior.
4. Start a download on Wi-Fi, background the app and reopen it. Check
   completed tracks and resumption of remaining work. Repeat with a
   download limit and verify scheduling one song at a time.

## Browser

1. Open the server root. Sign in and reload. Check the session, queue
   and remembered pages with browser storage available.
2. Disconnect the server, change a favorite and reload after restoring
   connectivity. Verify pending changes sync. Confirm offline audio
   download controls are absent.
3. Play and seek with browser controls and supported Media Session keys.
   Check volume leveling and Auto quality.
4. Through the intended proxy, open **Devices** on two clients and join
   a listen party. Verify live updates. Open a guest link in a signed-out
   window, revoke it and verify guest playback ends.
