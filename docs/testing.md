# Testing

## Automated tests

From the repository root, run `cargo test --workspace` for all three
Rust crates. [Release CI](../.github/workflows/release.yml) runs
`cargo test --locked -p modulo-server -p modulo-core` on Ubuntu 24.04,
plus Flutter analysis and widget tests.

For ffmpeg or ffprobe changes, test on Linux too. In WSL use a Linux-only
`PATH` so tests for missing programs cannot pick up Windows binaries.

### The server's tests

The integration suite links one test program with a module per area.
Run a module or an individual test from the repository root.

```bash
cargo test -p modulo-server --test it stream::
cargo test -p modulo-server --test it stream::a_download_nobody_uses_is_let_go_of
```

Use the [shared helpers](../crates/server/tests/it/support) for setup and assertions.

- `TestApp` builds the server against simulated metadata, art, lyrics
  and recommendation services. Use `.admin()` or `.signed_in("sam")`
  for accounts, `.music()` and `.data_in()` for directories, and
  `.contact()`, `.fetch_from()`, `.limits()` and `.links()` for configuration.
- `call`, `send`, `get` and `post` send router requests. `code` reads API errors.
- `MusicFolder` writes temporary tracks. `until` polls for background work.
- The `test-support` feature enables test-only hooks such as direct sign-in
  and shorter party timeouts.

Upgrade tests simulate slskd (based on its documentation and 0.26.2
source), Prowlarr and qBittorrent. Check live provider behavior separately.

### Widget tests

From `app/` run `flutter analyze` and `flutter test`. Widget tests enforce
the [accessibility tree contract](../app/test/support/semantics_contract.dart).
Invalid updates can cause desktop engines to reject subsequent changes
with `Failed to update ui::AXTree`. `flutter test` first compiles the Rust
bridge, which takes a minute or so in a new checkout.

[Web widget tests](../app/test/web_app_test.dart) cover browser sign-in
and unavailable download controls. Also run
`flutter build web --release --no-web-resources-cdn` and the
[browser checks](platform-checks.md#browser).

## End-to-end tests

From `app/` run `flutter test integration_test -d windows`. Tests for the
bridge, audio engine, leveling and synchronization can run without a
separate Modulo server. Some tests start their own local HTTP service.

### Isolated server

Tests that connect to a server need an isolated instance. They can
create accounts, change the library and fetch audio. In Bash from the
repository root, point `MODULO_MUSIC_DIR` at a writable folder of test albums.

```bash
MODULO_BIND=127.0.0.1:4651 MODULO_DATA_DIR="$(mktemp -d)" \
  MODULO_MUSIC_DIR="$PWD/test-music" cargo run -p modulo-server
```

In another terminal, from `app/`, run the test you prepared for.

```bash
flutter test integration_test/playback_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651
```

[Sign-in support](../app/integration_test/support/sign_in.dart) creates
the test account on a fresh server. First album means first by title.
Select a specific test when other fixtures or external services are
unavailable. Some server tests contact external services with the server
address alone.

| Test file in `app/integration_test/` | Additional requirements |
|---|---|
| `playback_test.dart`, `offline_test.dart`, `windows_media_controls_test.dart` | Two playable tracks at least 20 seconds each. Windows for media controls. |
| `collections_test.dart` | Two playable tracks for favorite and playlist edits. |
| `queue_test.dart` | Three playable tracks and cover art such as `cover.jpg`. |
| `lyrics_test.dart` | First track with matching LRC lines “Invented line two” at 4 s and “Invented line four” at 13 s. |
| `background_download_test.dart` | Android. The first case needs audio on the first album. Other cases provide their own server. |
| `devices_test.dart` | Prepare the test account first. Run two clients together against the same server, one with `--dart-define=MODULO_TEST_ROLE=first` and one with `--dart-define=MODULO_TEST_ROLE=second`. Two tracks of at least one minute each. |
| `getting_around_test.dart`, `library_test.dart` | Live MusicBrainz, Cover Art Archive and Wikimedia. Library also needs a local test album. |
| `home_test.dart` | Add and play an album, follow an artist with a release in the past 90 days, then restart the server to refresh recommendations. |
| `search_test.dart` | `--dart-define=MODULO_TEST_MUSICBRAINZ=live` and MusicBrainz access. Use separate data because the imported album can change sort order. |
| `fetch_test.dart`, `stream_test.dart`, `radio_test.dart` | `--dart-define=MODULO_TEST_FETCH=live`, server `MODULO_YTDLP`, ffmpeg, MusicBrainz and YouTube access. Radio also needs ListenBrainz. |

Use `--dart-define=MODULO_TEST_SHOTS=<folder>` with an existing folder
for tests that capture screenshots. See [platform checks](platform-checks.md)
for device addresses and manual steps.

## Build cache

From the repository root with Python 3.9 or later, preview cleanup
before deleting anything.

```bash
python tool/clean_build_cache.py
python tool/clean_build_cache.py --delete
```

The script considers this checkout and its other Git worktrees. It
targets Cargo units and incremental state under `target/` and, for the
app's bridge, `app/.dart_tool/bridge/`, plus Flutter build and test state,
unused for 14 days. Set `--days` to change the threshold (minimum 2).

Active Cargo builds, recently used dependencies and built programs and
apps are excluded. Filesystems without access times skip deletion. Run
`python -m unittest discover -s tool` to test the script.
