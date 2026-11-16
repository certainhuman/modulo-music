# Modulo

A self-hosted music platform: a cross-platform player app, and a server that
syncs, fetches and streams music for its users.

## Layout

| Path | What it is |
|---|---|
| `crates/core` | `modulo-core`: file-level audio work shared by the app and the server (tag reading so far). |
| `crates/server` | `modulo-server`: the HTTP server (axum). |
| `app` | The Flutter app for Android, Windows, macOS and Linux. |
| `app/rust` | `modulo_bridge`: exposes `modulo-core` to Dart through flutter_rust_bridge. |
| `app/rust_builder` | Generated build glue that compiles the bridge during `flutter build`. Do not edit. |

The three Rust crates form one Cargo workspace rooted here.

## Prerequisites

- Rust (stable) and Flutter 3.50 or newer.
- The bridge code generator, at the same version as the `flutter_rust_bridge`
  dependency in `app/pubspec.yaml` and `app/rust/Cargo.toml`:
  `cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked`
- On Windows, Developer Mode must be on (Flutter needs symlinks for plugins).

## Server

```bash
cargo run -p modulo-server
```

Configuration is by environment variable:

| Variable | Default | Purpose |
|---|---|---|
| `MODULO_BIND` | `127.0.0.1:4650` | Address the server listens on. |
| `MODULO_DATA_DIR` | `data` | Folder for the SQLite database (`modulo.db`). |
| `MODULO_MUSIC_DIR` | none | Folder of audio files to serve. Without it, no local files are served. |
| `MODULO_CONTACT` | none | A URL or email address sent to MusicBrainz in the User-Agent. MusicBrainz asks every client for one and may throttle clients without it. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or a mirror of it. |

There is no authentication yet, so keep the server on loopback.

### API

`GET /health` reports the server and core versions. Everything else is under
`/api/v1`:

| Request | What it does |
|---|---|
| `GET /metadata/artists?q=` | Search MusicBrainz for artists. |
| `GET /metadata/albums?q=` | Search MusicBrainz for albums (release groups). |
| `GET /metadata/tracks?q=` | Search MusicBrainz for tracks (recordings). |
| `POST /catalog/albums` | Import an album with its artists and tracks. Body: `{"musicbrainz_id": "<release group>"}`. |
| `POST /catalog/tracks` | Import a single track. Body: `{"musicbrainz_id": "<recording>"}`. |
| `GET /catalog/albums`, `GET /catalog/albums/{id}` | List albums; one album with its tracks. |
| `GET /catalog/artists`, `GET /catalog/artists/{id}` | List artists; one artist with their albums. |
| `GET /catalog/tracks/{id}` | One track, with its renditions. |
| `GET /catalog/tracks/{id}/stream` | The audio of the track's best rendition. Supports `Range`. |
| `GET /library/scan` | Whether a scan of the music folder is running, and the last scan's result. |
| `POST /library/scan` | Start a scan in the background. |

Searches take `limit` (default 20, at most 100). Lists take `limit` (default
100, at most 500) and `offset`. Importing something already in the catalog
refreshes it rather than duplicating it.

Requests to MusicBrainz are spaced at least a second apart, as its API rules
require, so an album import takes about two seconds.

### Local files

The catalog is metadata. The audio available for a track is listed as its
renditions, best quality first: lossless before lossy, then higher resolution
or bitrate.

With `MODULO_MUSIC_DIR` set, the folder is scanned at start-up and whenever a
scan is requested. Each audio file becomes a rendition of a catalog track,
matched by its tags:

1. A MusicBrainz recording ID in the tags decides the match on its own.
2. Otherwise the file matches a track with the same title at the same disc and
   track number of the same album, where an album is identified by its title
   and album artist.
3. Otherwise new catalog entries are created from the tags. An untagged file is
   named after itself and credited to "Unknown Artist".

Matching is deliberately cautious: when unsure it creates a separate entry
rather than merging two tracks that might differ. Scanning does not contact
MusicBrainz. Unchanged files are skipped on later scans, and when a file
disappears, so do its rendition and any entries that only its tags vouched for.
Hidden files and folders are ignored.

## App

Run these from `app/`:

```bash
flutter run -d windows
```

The app picks the desktop shell at window widths of 840 and up, and the mobile
shell below that.

It browses and plays what a Modulo server has. Set the server's address under
Settings; it defaults to `http://127.0.0.1:4650`, a server on the same machine.
From an Android emulator, the host machine is `http://10.0.2.2:4650`.

Playback goes through media_kit (libmpv). Windows, macOS and Android builds
bundle it. On Linux, install it first, for example
`sudo apt install libmpv-dev mpv`.

After changing anything under `app/rust/src/api`, regenerate the Dart bindings:

```bash
flutter_rust_bridge_codegen generate
```

## Tests

```bash
cargo test --workspace
```

From `app/`, widget tests (no native code needed):

```bash
flutter test
```

From `app/`, end-to-end tests that call the Rust core through the bridge:

```bash
flutter test integration_test -d windows
```

The playback test in that folder is skipped unless it is given a running
server. It plays, seeks and skips through the first album, so that album needs
at least two playable tracks of 20 seconds or more:

```bash
flutter test integration_test -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650
```
