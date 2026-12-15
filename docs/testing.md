# Testing

How to test the server and the app. [platform-checks.md](platform-checks.md)
says how to check each platform by hand, and what has been checked so far.

## Automated tests

The server and the core, from the repository's root:

```bash
cargo test --workspace
```

The release workflow runs these on Ubuntu 24.04, whose ffmpeg (6.1) is
older than the one usually found on Windows, and `cargo test` stops at the
first test program that fails. Before a release that touches code calling
ffmpeg or ffprobe, run them on Linux too, in WSL for example, with a `PATH`
of Linux programs only: with WSL's `/mnt/c/...` entries in it, a test that
expects a program to be missing finds a Windows copy, which
then fails to run.

From `app/`, widget tests (no native code needed):

```bash
flutter test
```

They run the web app's way of signing in and its missing downloads too, in
`test/web_app_test.dart`, but not in a browser. That the web app still
builds is checked with:

```bash
flutter build web --release --no-web-resources-cdn
```

Every one of these also checks what the app tells assistive technology. The
Windows, macOS and Linux engines refuse an accessibility update that does
not fit the tree they hold, then refuse every update after it, printing
`Failed to update ui::AXTree` each time. Flutter itself sends such updates
in a few situations, a slider being one. A test fails if the app sent one;
`app/test/support/semantics_contract.dart` has the rules.

## End-to-end tests

From `app/`, end-to-end tests that call the Rust core through the bridge, and
check that the real audio engine plays at the volume it is given and does
as it was last asked while it opens a queue:

```bash
flutter test integration_test -d windows
```

Four more tests in that folder are skipped unless they are given a running
server. One plays, seeks and skips through the first album. One downloads
that album, starts the app again with the network cut off, and plays it from
the device. One favorites a track, builds and reorders a playlist, plays
from it, and removes both again. The fourth, on Windows only, asks Windows
what it believes is playing and sends the app its pause, play, seek and next
commands. All need the first album to have at least two playable tracks of
20 seconds or more.

They sign in through the app with the throwaway account named in
`app/integration_test/support/sign_in.dart`, creating it if the server is new.
Give them a server started on an empty data folder, never one with real
accounts:

```bash
flutter test integration_test -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650
```

One more test searches the real MusicBrainz, adds Radiohead's "Kid A" to the
test server and opens it in the library. It needs the internet, so it has to
be asked for as well, and because it changes what the library's first album
is, it is best given a server of its own:

```bash
flutter test integration_test/search_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 --dart-define=MODULO_TEST_MUSICBRAINZ=live
```

On Android, `background_download_test.dart` also has the system download a
track in the background and checks that it arrives in the app's store.

Another has the server fetch an album from YouTube Music and plays the first
track to arrive. It needs a server started with `MODULO_YTDLP`, and it adds
Nine Inch Nails' "The Slip", which was released under a Creative Commons
license, and starts the server fetching all ten of its tracks:

```bash
flutter test integration_test/fetch_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 --dart-define=MODULO_TEST_FETCH=live
```

A third, with the same server and settings, plays a song from "The Slip"
straight from a search, seeks in it, skips through the songs after it, and
waits for the server to keep a copy. It prints how long each song took to
start:

```bash
flutter test integration_test/stream_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 --dart-define=MODULO_TEST_FETCH=live
```

Adding `--dart-define=MODULO_TEST_SHOTS=<folder>` makes any of these save
pictures of the app at each step into that folder, which must exist.

## Build cache

Cargo never deletes what it built before, and each new version, feature or
compiler builds new copies beside the old: about 14 GB for one version bump of
the server's tests and program on Windows. With Python 3.9 or newer, from the
repository's root:

```bash
python tool/clean_build_cache.py            # says what it would delete
python tool/clean_build_cache.py --delete   # deletes it
```

That is whatever no build has used for 14 days (`--days` changes it, down to
2) in this checkout and its other git worktrees: Cargo's units and
incremental state, in `target/` and in the folders Cargokit makes under
`app/build/`, and Flutter's state of each way the app was built or tested.
Dependencies built long ago and still used stay, as do built programs, the
built apps and web app, and anything outside those folders. A folder Cargo is
building in is skipped, and on a disk that does not record when files are
read, nothing is deleted. Nothing runs it by itself.

Its tests:

```bash
python -m unittest discover -s tool
```
