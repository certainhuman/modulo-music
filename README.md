# Modulo

A self-hosted music platform: a cross-platform player app, and a server that
syncs, fetches and streams music for its users.

## Layout

| Path | What it is |
|---|---|
| `crates/core` | `modulo-core`: file-level audio work shared by the app and the server (tag reading so far). |
| `crates/server` | `modulo-server`: the HTTP server (axum). |
| `app` | The Flutter app for Android, Windows, macOS and Linux. |
| `app/rust` | `modulo_bridge`: exposes `modulo-core` to Dart through flutter_rust_bridge, and drives Windows' media controls. |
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
| `MODULO_YTDLP` | none | The yt-dlp program, as a path or as a name on `PATH`. Without it, the server fetches no audio. See Fetching audio. |
| `MODULO_CONTACT` | none | A URL or email address sent to MusicBrainz in the User-Agent. MusicBrainz asks every client for one and may throttle clients without it. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or a mirror of it. |

### Accounts

Everything except the health check, first-time setup and signing in needs an
account.

- **First run.** A new server has no accounts. The first person to open the
  app against it is asked to create one, and that account is the
  administrator. Do this before putting the server on a network: until it is
  done, anyone who can reach the server can claim it.
- **Signing in** returns a token, which the client sends with every request
  as `Authorization: Bearer <token>`. Tokens last until the device signs out,
  the account is deleted, or its password is changed on another device.
- **Administrators** can add and delete accounts and start a scan of the music
  folder. Everyone else can browse, search, import, ask for audio to be
  fetched, and play.
- **What is stored.** Passwords are stored only as Argon2id hashes, and
  tokens only as SHA-256 hashes.
- **What is whose.** The catalog and its audio are shared by everyone on the
  server. Favourites and playlists belong to one account: nobody else can
  see or change them, administrators included, and they go when the account
  is deleted. A playlist's name is unique within its account, whatever its
  case.

Two things the server does not do yet: it does not limit repeated sign-in
attempts, and it speaks plain HTTP. To use it beyond a network you trust, put
it behind a reverse proxy that adds HTTPS.

### API

`GET /health` reports the server and core versions. Everything else is under
`/api/v1`:

| Request | What it does |
|---|---|
| `GET /setup` | Whether the server still needs its first account. Open to all. |
| `POST /setup` | Create the first account and sign in. Works once. Body: `{"username", "password", "device_name"}`. |
| `POST /auth/sign-in` | Sign in. Same body; answers with `{"token", "user"}`. Open to all. |
| `GET /auth/me`, `POST /auth/sign-out` | The signed-in account; end this session. |
| `POST /auth/password` | Change your own password. Body: `{"current_password", "new_password"}`. |
| `GET /users`, `POST /users`, `DELETE /users/{id}` | List, add and delete accounts. Administrators only. |
| `GET /metadata/artists?q=` | Search MusicBrainz for artists. |
| `GET /metadata/albums?q=` | Search MusicBrainz for albums (release groups), best match first. Each result has a `catalog_id` if it is already in the catalog. |
| `GET /metadata/tracks?q=` | Search MusicBrainz for tracks (recordings), best match first. Each names the `album` to import to get it. |
| `POST /catalog/albums` | Import an album with its artists and tracks. Body: `{"musicbrainz_id": "<release group>"}`. |
| `POST /catalog/tracks` | Import a single track. Body: `{"musicbrainz_id": "<recording>"}`. |
| `GET /catalog/albums`, `GET /catalog/albums/{id}` | List albums; one album with its tracks. |
| `POST /catalog/albums/{id}/fetch` | Queue a fetch of audio for each of the album's tracks that has none. |
| `GET /catalog/albums/{id}/fetch` | Whether the server can fetch at all (`available`), and which of the album's tracks are `queued`, `running` or `failed`, with the reason. |
| `GET /catalog/artists`, `GET /catalog/artists/{id}` | List artists; one artist with their albums. |
| `GET /catalog/tracks/{id}` | One track, with its renditions. |
| `GET /catalog/tracks/{id}/stream` | The audio of the track's best rendition. Supports `Range`. |
| `GET /library/scan` | Whether a scan of the music folder is running, and the last scan's result. |
| `POST /library/scan` | Start a scan in the background. Administrators only. |
| `GET /favourites` | Your favourite tracks, newest first, each with the album it is from. |
| `PUT /favourites/{track_id}`, `DELETE /favourites/{track_id}` | Make a track a favourite, or no longer one. Doing either twice changes nothing more. |
| `GET /playlists`, `POST /playlists` | Your playlists, by name; make one. Body: `{"name"}`. |
| `GET /playlists/{id}` | One playlist with its tracks in order. Each has an `entry_id` for its place in the playlist. |
| `PATCH /playlists/{id}`, `DELETE /playlists/{id}` | Rename a playlist (`{"name"}`); delete it. |
| `POST /playlists/{id}/tracks` | Add a track at the end. Body: `{"track_id"}`. A track can be in a playlist more than once. |
| `DELETE /playlists/{id}/tracks/{entry_id}` | Take one place out of a playlist. |
| `POST /playlists/{id}/tracks/{entry_id}/move` | Move one entry. Body: `{"position"}`, counted from zero. |

Searches take `limit` (default 20, at most 100). Lists take `limit` (default
100, at most 500) and `offset`. Importing something already in the catalog
refreshes it rather than duplicating it.

Requests to MusicBrainz are spaced at least a second apart, as its API rules
require, so an album import takes about two seconds. When MusicBrainz is busy
it turns requests away; the server asks again up to four times before
answering `503` with the code `musicbrainz_busy`.

### Search

Album and track searches take words in any order: a title, an artist, or
both. MusicBrainz ranks only by how well the text matches, so a famous album
and an obscure single of the same name tie, and it returns 100 results at a
time. The server works around both:

- It asks for things with an official release that have every word in their
  title or their artist's name. If nothing has, it falls back to
  MusicBrainz's own looser matching.
- When no more than 300 things match, it fetches them all, which takes up to
  three requests a second apart.
- It ranks what it fetched by how much of the title (or of the artist's name)
  the words account for, plus how many releases the thing has or appears on,
  which stands in for how well known it is.

So `karma police` and `radiohead karma police` both put Radiohead's recording
first. When more than 300 match, as for a bare `love`, only the first 100 are
ranked and the answer says `"partial": true`: the best match may be missing,
and adding the artist's name is the way to reach it. Misspellings are not
corrected.

A track result names one album to import: the earliest official studio album
the recording is on, or failing that an EP, a single, or a compilation.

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

### Fetching audio

With `MODULO_YTDLP` set, the server can fetch audio for catalog tracks that
have none, from YouTube Music, by running
[yt-dlp](https://github.com/yt-dlp/yt-dlp). It needs:

- yt-dlp itself, kept up to date: YouTube changes often, and an old yt-dlp
  stops working. Its documentation also recommends installing a JavaScript
  runtime such as Deno for YouTube.
- ffmpeg and ffprobe on `PATH`, which yt-dlp uses to turn what YouTube sends
  into a plain audio file.

What you fetch is your responsibility. Check that you are allowed to, for
the music in question and where you live.

A fetch is asked for per album and worked through in the background, one
track at a time, about ten seconds each. For each track the server:

1. Searches YouTube Music's songs for the artist and title, and looks at the
   first four results.
2. Takes one that is as long as the track, to within four seconds or two
   percent, preferring one whose title has all the words of the track's.
   That is what tells the album recording from a live version or an edit. A
   track whose length the catalog does not know must match by title.
3. Fetches its best audio as it is, usually Opus at around 130 kbps, without
   re-encoding, into `audio/youtube/` under the data folder, and records it
   as a rendition. From then on the track plays like any other.

A track that nothing matches, or that could not be fetched, is marked failed
with the reason, and is tried again the next time the album is asked for.
Requests survive a restart of the server.

Not there yet: other sources, choosing a different match by hand, replacing
fetched audio with something better, and removing fetched files when their
track leaves the catalog.

## App

Run these from `app/`:

```bash
flutter run -d windows
```

The app picks the desktop shell at window widths of 840 and up, and the mobile
shell below that.

It browses and plays what a Modulo server has. On first launch it asks for
the server's address and a sign-in; the address defaults to
`http://127.0.0.1:4650`, a server on the same machine. From an Android
emulator, the host machine is `http://10.0.2.2:4650`.

The app keeps the sign-in token, never the password. On Windows, macOS and
Linux the token goes into the system's credential store (Credential Manager,
Keychain, Secret Service) through the Rust bridge. On Android it goes into the
app's private storage, which other apps cannot read and which is excluded
from backups.

### Finding and adding music

The Search section looks albums and songs up on MusicBrainz, through the
server. It searches when Enter is pressed rather than as you type, because
the server may ask MusicBrainz only one question a second and an answer can
take several. Results already in the library open there; the rest have an Add
button. A song is added by adding the album it comes on.

Adding brings in what an album is: its artists, tracks and their order. It
does not bring audio. A track plays once the server has audio for it, which
comes one of two ways:

- On a server set up to fetch audio, an album with tracks that have none
  shows a "Get audio" button. The server then fetches them in the
  background, and the album's page shows each track waiting, being fetched,
  and becoming playable. A track it could not get says why.
- A file in the server's music folder that matches the track (see Local
  files), after a scan.

### Favourites and playlists

The Library has three lists: Albums, Favourites and Playlists.

- **Favourites.** Every track has a heart: on its row in an album, a
  playlist or the favourites, and beside whatever is playing. On a phone the
  heart is on the mini player and at the foot of the full player, within
  reach of the thumb. Favourites list newest first, and tapping one plays
  them all from there.
- **Playlists.** The menu at the end of a track's row adds it to a playlist,
  or to a new one made on the spot; the full player on a phone has the same
  button. A playlist plays from the track tapped, can hold a track more than
  once, and is reordered by dragging a track by its handle. Its own menu
  renames or deletes it.

Both are kept on the server, so they are the same on every device you sign
in on. Tracks without audio can be favourites and in playlists; they are
skipped when playing.

### Working without the server

The app keeps a copy of what the server tells it about the library, and
albums can be downloaded to the device from their page. When the server
cannot be reached, the app opens anyway, lists the albums that have audio
saved on the device, and plays them from there. A banner says it is offline
and offers to try again.

- Saved audio is always played from the device, online or not.
- Downloads are the server's best rendition as it is, so lossless albums take
  lossless space.
- Everything saved lives under the app's own data folder, in `offline/`:
  `documents/` holds the server's JSON and `audio/` one file per track.
- Signing out removes all of it, so the next person to sign in on the device
  starts clean. Settings shows how many tracks are saved and can remove them.
- The first sign-in on a device needs the server. After that the app
  remembers who was signed in and trusts that while offline.
- Favourites and the playlists you have opened are shown from the saved
  copy, and play as far as their audio is saved. Changing them needs the
  server: hearts and playlist menus are switched off while offline.

Playback goes through media_kit (libmpv). Windows, macOS and Android builds
bundle it. On Linux, install it first, for example
`sudo apt install libmpv-dev mpv`.

The app also tells the operating system what is playing and obeys its media
controls: media keys, the lock screen, headset buttons.

| Platform | How |
|---|---|
| Windows | System Media Transport Controls, driven from the Rust bridge (`app/rust/src/windows_media.rs`). |
| Android | The audio_service plugin. Its foreground service is also what keeps music playing in the background, and the app pauses for phone calls and when headphones are unplugged. |
| macOS, Linux | The audio_service plugin (Now Playing on macOS, MPRIS on Linux). |

If the system's controls cannot be set up, the app still plays, without them.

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

Every one of these also checks what the app tells assistive technology. The
Windows, macOS and Linux engines refuse an accessibility update that does
not fit the tree they hold, then refuse every update after it, printing
`Failed to update ui::AXTree` each time. Flutter itself sends such updates
in a few situations, a slider being one. A test fails if the app sent one;
`app/test/support/semantics_contract.dart` has the rules.

From `app/`, end-to-end tests that call the Rust core through the bridge:

```bash
flutter test integration_test -d windows
```

Four more tests in that folder are skipped unless they are given a running
server. One plays, seeks and skips through the first album. One downloads
that album, starts the app again with the network cut off, and plays it from
the device. One favourites a track, builds and reorders a playlist, plays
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

Another has the server fetch an album from YouTube Music and plays the first
track to arrive. It needs a server started with `MODULO_YTDLP`, and it adds
Nine Inch Nails' "The Slip", which was released under a Creative Commons
licence, and starts the server fetching all ten of its tracks:

```bash
flutter test integration_test/fetch_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4650 --dart-define=MODULO_TEST_FETCH=live
```

Adding `--dart-define=MODULO_TEST_SHOTS=<folder>` makes either of these save
pictures of the app at each step into that folder, which must exist.
