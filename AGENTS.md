# Working on Modulo

For developers and coding agents. [README.md](README.md) and the
[docs site](https://certainhuman.github.io/modulo-music/) (from
[site/](#the-docs-site)) are for people who use Modulo; how each part
behaves, in detail, is in [docs/](#reference).

## Layout

| Path | What it is |
|---|---|
| `crates/core` | `modulo-core`: file-level audio work shared by the app and the server: tags, loudness, levels, lyrics, pictures. |
| `crates/server` | `modulo-server`: the HTTP server (axum, SQLite). Migrations in `migrations/`, tests in `tests/it/` (one program, a module per area). |
| `app` | The Flutter app for Windows, macOS, Linux, Android, iOS and the web. Code in `lib/`, widget tests in `test/`, end-to-end tests in `integration_test/`. |
| `app/rust` | `modulo_bridge`: exposes `modulo-core` to Dart through flutter_rust_bridge, keeps the sign-in token in the system's credential store, and drives Windows' media controls. |
| `app/hook/build.dart` | Flutter's build hook: compiles the bridge during `flutter build`, `run` and `test`, with the Rust version in `app/rust/rust-toolchain.toml`. |
| `app/tool/make_icons.py` | Makes every platform's icons. |
| `ci` | The release PC's runners (`ci/pc-runner/`) and the SideStore source writer. |
| `.github/workflows/release.yml` | Tests, builds and publishes a release. |
| `Dockerfile`, `compose.yaml` | The server's image, with yt-dlp, ffmpeg and the web app. |
| `docs` | Reference, listed below. |
| `site` | The docs site for people using Modulo, built with Zensical. |
| `fixtures` | Audio files for tests. |
| `tool` | Scripts for working on Modulo, such as cleaning old build cache. |

The three Rust crates form one Cargo workspace rooted here.

## Prerequisites

- Rust (stable), through rustup, and Flutter 3.50 or newer (releases build
  with the `FLUTTER_VERSION` in `release.yml`). For the app, rustup also
  fetches the Rust version in `app/rust/rust-toolchain.toml`, with every
  platform's target, the first time.
- The bridge code generator, at the same version as the `flutter_rust_bridge`
  dependency in `app/pubspec.yaml` and `app/rust/Cargo.toml`:
  `cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked`
- On Windows, Developer Mode must be on (Flutter needs symlinks for plugins).
- On Linux, libmpv: `sudo apt install libmpv-dev mpv`, and what
  [platform-checks.md](docs/platform-checks.md#linux) lists for building.

## Build and run

```bash
mkdir -p music
MODULO_MUSIC_DIR=./music cargo run -p modulo-server
```

The server listens on `127.0.0.1:4650` and needs read and write access
to `music/`. It stores its database and caches in `data/`.
[server.md](docs/server.md#environment) lists its environment variables.
Without `MODULO_YTDLP` the server can still play stored audio. Online
fetching and streaming through yt-dlp are unavailable.

From `app/`:

```bash
flutter run -d windows
```

The app asks for the server's address, `http://127.0.0.1:4650` by default;
from an Android emulator the host machine is `http://10.0.2.2:4650`.

After changing anything under `app/rust/src/api`, regenerate the Dart
bindings, from `app/`:

```bash
flutter_rust_bridge_codegen generate
```

From the repository root, build and serve the web app in Bash.

```bash
(cd app && flutter build web --release --no-web-resources-cdn)
mkdir -p music
MODULO_MUSIC_DIR=./music MODULO_WEB_DIR=app/build/web cargo run -p modulo-server
```

In PowerShell, start in the same directory.

```powershell
Push-Location app
flutter build web --release --no-web-resources-cdn
Pop-Location
New-Item -ItemType Directory -Path music -Force | Out-Null
$env:MODULO_MUSIC_DIR = "./music"
$env:MODULO_WEB_DIR = "app/build/web"
cargo run -p modulo-server
```

## Test

```bash
cargo test --workspace
cargo test -p modulo-server --test it stream::   # one area of the server's tests
```

From `app/`:

```bash
flutter analyze
flutter test
flutter test integration_test -d windows
```

A release runs `cargo test --locked -p modulo-server -p modulo-core`, `flutter
analyze` and `flutter test` on Ubuntu 24.04, whose ffmpeg is older than
Windows' usually is: run the server's tests on Linux too (in WSL, say) when a
change touches code that runs ffmpeg. End-to-end tests against a server, live
tests and the build cache are in [testing.md](docs/testing.md); checking each
platform by hand is in [platform-checks.md](docs/platform-checks.md).

## Conventions

- **American spelling** everywhere: code, identifiers, file names, the API,
  stored keys, docs and what the app says. Only applied migrations and
  outside data (fixtures, upstream strings such as slskd's "Cancelled")
  keep theirs.
- **Never edit an applied migration**, comments included: the server checksums
  each one, so a changed file stops every database that ran it from opening
  (`.gitattributes` keeps `*.sql` LF for the same reason). Add a new numbered
  file to `crates/server/migrations/`. A migration makes the next release a
  minor one ([releasing.md](docs/releasing.md#choosing-the-version)).
- **Format only the files you change.** The tree is not wholly `rustfmt`- or
  `dart format`-clean, so `cargo fmt` or `dart format .` would bury a change
  in unrelated edits. Check new Rust files with `rustfmt --check --edition
  2024 <file>` (2021 under `app/rust`; never `lib.rs` or `main.rs`, which pull
  in everything), and give `dart format` only the Dart files you changed.
- **No version checks.** The app asks the server what it can do
  (`GET /api/v1/capabilities`) and leaves out what it can't, and the server
  keeps answering older apps as they expect. A new server feature the app
  relies on gets a capability.
- **The app's accessibility tree is tested.** The desktop engines refuse an
  update that doesn't fit the tree they hold, and every test fails if the
  app sends one; `app/test/support/semantics_contract.dart` has the rules.
  Everything must fit a phone 360 wide with text at 1.3 times, and every
  button that is only an icon has a tooltip.
- **UI:** in place rather than popups (panels, rows that unfold, pages
  rather than dialogs and sheets); few words and dense layouts; on a phone,
  actions low, within the thumb's reach; a setting shows its effect in view.
- **Docs follow behavior.** When behavior changes, change the topic file in
  `docs/` that describes it, and [api.md](docs/api.md) for the API. Plain
  words, no filler. The README stays short and for users. Change the
  [docs site](#the-docs-site)'s page too where what someone sees or sets
  up changes.
- **Commits:** a subject that says, as a plain imperative sentence, what
  changes for the person using Modulo ("Wait on the song when no sound
  output opens, rather than skip the queue"), no prefix; a body that says
  what was wrong and why the change fixes it. Releases are commits titled
  `Modulo X.Y.Z`.
- **Text files are UTF-8, LF in the repository.** On Windows, scripts that
  edit them must read and write UTF-8 explicitly (Python's default there is
  cp1252, which once emptied the README).
- **Release logs are public.** Keep personal names, paths and machine
  details out of CI output and the docs.

## The docs site

`site/` is the [docs site](https://certainhuman.github.io/modulo-music/),
written for people setting up and using Modulo rather than for developers:
`zensical.toml`, the pages in `site/pages/`, and the pinned
[Zensical](https://zensical.org) in `site/requirements.txt` (Python 3.11 or
newer). To preview it, from `site/`:

```bash
python -m venv .venv
.venv/bin/pip install -r requirements.txt   # .venv\Scripts\pip on Windows
.venv/bin/zensical serve                    # .venv\Scripts\zensical serve on Windows
```

After editing pages, headings or navigation, run `zensical build --clean --strict`
from `site/` with the virtual environment active. This matches CI and checks
internal links in the generated site. Check the README's published paths
and fragments separately against `site/build/`. Preview at
`http://localhost:8000` with `zensical serve`.

Keep pictures in `site/pages/images/`. Generate them from a widget test
with the fake server and a made-up band. Never use real covers or lyrics.

`.github/workflows/site.yml` builds and publishes it to GitHub Pages on every
push to `master` that touches `site/`, and when run by hand. It is skipped
while the repository is private. Once it is public, set **Settings → Pages →
Source** to **GitHub Actions**, once, then run the workflow.

## Releasing

[releasing.md](docs/releasing.md): set the version in the workspace's
`Cargo.toml` and `Cargo.lock`, commit, and push a `vX.Y.Z` tag.
Keep the default image tag in `compose.yaml` and the setup examples at `latest`.
The workflow builds on two self-hosted runners on the release PC. While the
repository is public, GitHub-hosted runners build the ARM64 server image
and the Apple apps. The release PC publishes both x86-64 and ARM64 under
the same tags at `ghcr.io/certainhuman/modulo-music`.

## Reference

| File | What it covers |
|---|---|
| [server.md](docs/server.md) | Running a server: environment variables, HTTPS, the web app, the music folder, Administration. |
| [docker.md](docs/docker.md) | The Docker image, Compose, volumes, upgrading, TrueNAS, reverse proxies and Cloudflare Tunnel. |
| [accounts.md](docs/accounts.md) | Accounts, administrators, privacy, and sharing playlists and collections. |
| [api.md](docs/api.md) | The HTTP API under `/api/v1`. |
| [catalog.md](docs/catalog.md) | Search and its ranking, YouTube Music results, adding from links, refreshing, pictures, lyrics, recommendations and radio. |
| [sources.md](docs/sources.md) | Where audio comes from: yt-dlp and YouTube Music, Soulseek, Prowlarr and qBittorrent, and upgrades. |
| [playback.md](docs/playback.md) | Streaming, lower bitrates, loudness and levels, and the app's audio engine. |
| [devices.md](docs/devices.md) | Playing on other devices, listen parties, and their WebSocket protocol. |
| [sharing.md](docs/sharing.md) | Share links, their pages, and listen party links. |
| [listening.md](docs/listening.md) | How plays are recorded, listening statistics, a year's look back, and imports from Spotify, Apple Music and YouTube Music. |
| [app.md](docs/app.md) | The app screen by screen: layout, the player and queue, the library, search, Home, playlists and collections. |
| [offline.md](docs/offline.md) | Downloads and working without the server. |
| [persistence.md](docs/persistence.md) | What the server and the apps keep, and for how long. |
| [install.md](docs/install.md) | Installing the apps from a release, and keeping a log. |
| [testing.md](docs/testing.md) | Automated and end-to-end tests, and cleaning the build cache. |
| [platform-checks.md](docs/platform-checks.md) | How to check each platform by hand. |
| [releasing.md](docs/releasing.md) | Versions, cutting a release, the Apple apps, Android signing, and registry publication. |
| [release-runners.md](docs/release-runners.md) | Set up, restart and retire the release PC runners. |
