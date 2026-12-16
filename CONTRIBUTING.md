# Contributing to Modulo

To [report a bug](https://github.com/certainhuman/modulo-music/issues),
include your platform, steps to reproduce it, what you expected and what happened.
Remove passwords, tokens and private server addresses from logs and screenshots.

## Run Modulo locally

The [server](crates/server) handles accounts, the library and streaming.
The [Flutter app](app/lib) uses a [Rust bridge](app/rust) to share
[audio processing code](crates/core) with the server.

With stable Rust installed, start the server from the repository root.

```sh
mkdir -p music
MODULO_MUSIC_DIR=./music cargo run -p modulo-server
```

Check [the health endpoint](http://127.0.0.1:4650/health). The server
keeps its database and caches in `data/`. It scans `music/` and saves
new downloads there. To use a different folder, set
[`MODULO_MUSIC_DIR`](docs/server.md#the-music-folder) to its path.

For the app, install Flutter 3.50 or newer and the desktop tools for
your platform. Enable Developer Mode on Windows. On Linux, install the
[build dependencies](docs/platform-checks.md#linux).

In a second terminal, run these commands from the repository root.

```sh
cd app
flutter pub get
flutter run
```

Choose your desktop device if prompted. Connect to `http://127.0.0.1:4650`
and create the first account. For browser development, see
[serving the web app](docs/server.md#web-app).

## Test your change

| Area | Working directory | Checks |
| --- | --- | --- |
| Server or shared audio code | Repository root | `cargo test --locked -p modulo-server -p modulo-core` with FFmpeg installed |
| All Rust crates, including the bridge | Repository root | `cargo test --workspace` |
| Flutter app | `app/` | `flutter analyze` and `flutter test` |

To run just the streaming tests, use `cargo test -p modulo-server --test it stream::`.
If your change calls FFmpeg, test on Linux too. The version in Ubuntu
24.04, where the release tests run, may differ from yours.
For end-to-end tests that change accounts or music, use an
[isolated server](docs/testing.md#isolated-server).

If you change the [bridge API](app/rust/src/api), regenerate the Dart
bindings from `app/` before testing. Install the generator once with the
version of `flutter_rust_bridge` in [pubspec.yaml](app/pubspec.yaml).

```sh
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter_rust_bridge_codegen generate
```

## Documentation checks

Edit [site/pages](site/pages) for setup and usage guides. The
[technical reference](docs) covers how Modulo works, including the
[HTTP API](docs/api.md).

For the docs site, start in `site/` with Python 3.11 or newer. Create a
virtual environment with `python -m venv .venv`. Activate it with
`source .venv/bin/activate` in Bash or `.\.venv\Scripts\Activate.ps1` in PowerShell.

```sh
python -m pip install -r requirements.txt
zensical build --clean --strict
zensical serve
```

Preview the site at [localhost:8000](http://localhost:8000). The strict
build checks internal links. Check links from the [README](README.md)
separately against the pages and heading IDs in `site/build/`.

## Open a pull request

Keep the change focused and format only the files you touched. Include
a regression test for a bug fix when possible. Update the relevant guides
if the change affects what people see or how they set up Modulo.

For database changes, add a new [migration](crates/server/migrations).
If you edit an existing migration, its checksum changes and the server
refuses to open databases that already ran it.

Describe what changed, why, and which checks you ran. For UI changes,
include a screenshot and check the layout at 360 pixels wide with text
scaled to 130%.
