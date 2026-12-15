# Modulo

A self-hosted music platform: a cross-platform player app, and a server that
syncs, fetches and streams music for its users.

## Layout

| Path | What it is |
|---|---|
| `crates/core` | `modulo-core`: file-level audio work shared by the app and the server (tag reading so far). |
| `crates/server` | `modulo-server`: the HTTP server (axum). |
| `app` | The Flutter app for Android, iOS, Windows, macOS and Linux. |
| `app/rust` | `modulo_bridge`: exposes `modulo-core` to Dart through flutter_rust_bridge, and drives Windows' media controls. |
| `app/rust_builder` | Generated build glue that compiles the bridge during `flutter build`. Do not edit. |
| `tool` | Scripts for working on Modulo: cleaning old build cache (see Build cache). |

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
| `MODULO_DATA_DIR` | `data` | Folder for the SQLite database (`modulo.db`), fetched audio (`audio/`), pictures (`art/`), songs being streamed (`streaming/`) and songs converted to lower bitrates (`transcodes/`). |
| `MODULO_MUSIC_DIR` | none | Folder of audio files to serve. Without it, no local files are served. |
| `MODULO_SAVE_TO_MUSIC_DIR` | `off` | `on` saves fetched audio into the music folder, filed and tagged, instead of into `audio/` under the data folder. Needs `MODULO_MUSIC_DIR`, and the server needs write access to it. See Saving into the music folder. |
| `MODULO_WEB_DIR` | none | The web app, as `flutter build web` leaves it (`app/build/web`), to serve at `/`. Without it, only the API is served. See Web app. |
| `MODULO_YTDLP` | none | The yt-dlp program, as a path or as a name on `PATH`. Without it, the server fetches and streams no audio. See Fetching audio and Streaming. |
| `MODULO_FFMPEG` | `ffmpeg` | The ffmpeg program, as a path or as a name on `PATH`. Used to decode audio the server cannot decode by itself when measuring loudness, and, where it has libopus, to convert songs to lower bitrates. See Loudness and Lower bitrates. |
| `MODULO_CONTACT` | none | A URL or email address sent, in the User-Agent, to MusicBrainz and the other services the server asks for metadata, pictures and lyrics. They ask every client for one, and MusicBrainz may throttle clients without it. A contact set in Administration is sent instead; this is sent where none is, so it can be left unset. |
| `MODULO_PUBLIC_URL` | none | The address people outside reach the server at, such as `https://music.example.org`: share links, and what other sites are told of them, are made with it. Only a scheme and a host (and port). An address set in Administration is used instead; where neither is set, a link is made with the address it was asked at, which behind a tunnel or proxy is usually what it should be. See Share links. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or a mirror of it. Administration can point it elsewhere and say how often it is asked (see Administration); this is used where it has not. |
| `MODULO_LISTENBRAINZ_URL` | `https://labs.api.listenbrainz.org` | Where artists like the ones played here are asked for, for recommendations. `off` asks nobody. See Recommendations. Administration can turn it on or off and point it elsewhere; this is used where it has not. |
| `MODULO_LISTENBRAINZ_API_URL` | `https://api.listenbrainz.org` | Where radio asks for songs by an artist and by artists like them. `off` asks nobody, and radio plays from the library alone; off too when `MODULO_LISTENBRAINZ_URL` is `off` and this is not set. See Radio. Administration can change it, as above. |
| `MODULO_LRCLIB_URL` | `https://lrclib.net/` | Where lyrics are looked up. `off` looks up none; lyrics in the music folder are found all the same. See Lyrics. Administration can change it, as above. |
| `MODULO_YOUTUBE_DIRECT` | `on` | Whether YouTube Music is asked directly, before yt-dlp, when searching and streaming. `off` asks only yt-dlp. See Asking YouTube Music directly. |
| `MODULO_TRUSTED_PROXIES` | none | Reverse proxies in front of the server, as addresses or CIDR ranges separated by commas, such as `127.0.0.1`. Only these are believed when they say, in `X-Forwarded-For`, who a request comes from. See HTTPS. |

### Accounts

Everything except the health check, first-time setup and signing in needs an
account.

- **First run.** A new server has no accounts. The first person to open the
  app against it is asked to create one, and that account is the
  administrator. Do this before putting the server on a network: until it is
  done, anyone who can reach the server can claim it.
- **Signing in** returns a token, which the client sends with every request
  as `Authorization: Bearer <token>`. Tokens last until the device signs out,
  the account is deleted or disabled, or its password is changed on another
  device or reset. A web browser is given its token in a cookie instead; see
  Web app.
- **Administrators** run the server from Administration in the app (see
  Administration): they add and delete accounts, make others administrators
  or no longer, disable accounts, reset passwords, set up the sources of
  audio and start scans of the music folder. Everyone else can browse,
  search, import, ask for audio to be fetched, and play.
- **There is always an administrator.** Nobody can delete, demote or disable
  the account they are signed in with. Adding an account, or changing,
  deleting or resetting the password of another, only takes effect if
  whoever does it is still an administrator at that moment. So two
  administrators removing each other at once leave one of them, first-time
  setup never opens again, and one who has just been removed cannot finish
  making themselves a new account.
- **A disabled account** is signed out everywhere and cannot sign in: with
  the right password it is answered `403` with the code `account_disabled`,
  with a wrong one as any other wrong password is. Nothing of its own is
  deleted, and all of it is there again when an administrator enables it.
- **A reset password** is for someone who has forgotten theirs: the account
  is signed out everywhere. **An administrator who resets someone's password
  can then sign in as that person and see their private library,
  favorites, playlists and plays**, so make administrators only of people
  you would trust with that. Your own password is changed only with the
  current one.
- **What is stored.** Passwords are stored only as Argon2id hashes, and
  tokens only as SHA-256 hashes.
- **What is whose.** The catalog and its audio are shared by everyone on the
  server. Each account has its own library over it: the albums saved and
  the artists followed. The music folder's albums are in everyone's, new
  accounts included; anyone can take them out of their own. Libraries,
  favorites, playlists and what you have played belong to one
  account: nobody else can see or change them unless you share a
  playlist with them, with two exceptions for administrators. One who
  resets your password can sign in as you and see all of them, and
  administrators see which songs failed to fetch, which can include one you
  streamed or favorited (see below). They go when the account is
  deleted. A playlist's name is unique within its
  account, whatever its case.
- **What is kept of what you play.** For each song you play: which, when,
  for how long, and whether it ran to its end, was skipped or was stopped;
  how far your clock was from UTC, so the hour is yours; what you played
  it from (an album, a playlist, radio and so on) and as part of which
  album; whether it played in a listen party; and the name and kind of
  the device that played it. A song left before it counts as played is
  kept as a skip, with when, for how long and from what. All of it is
  yours alone, as your plays are, and goes with the account.
- **What is kept of what you bring in.** From another service's export
  (see Bringing in from another service) the app sends the server only
  the plays and the lists in it: for a play, the song's title, artist
  and album as the export names them, the service's own ID for the song,
  when it was played, for how long, how it ended, the offset from UTC
  and the kind of device, as far as the export says; for a list, its
  name and the songs, albums or artists in it. The file itself never
  reaches the server, and nothing else in it does: not the addresses it
  was listened from, not the account's name there. Imported plays are
  yours alone, as plays here are, shown to no administrator, and go with
  the import when you remove it, or with the account.
- **What is told of what you play.** How often you have played a song, an
  album or an artist, what your last weeks held, and the look back at a
  year (see Listening statistics) are worked out from your plays, here
  and brought in, and answered only to you: no other account can ask for
  them, and no administrator is shown them. Of all that only a year's
  summary is kept, once the year has been over two weeks, with whether
  you have opened it and which playlist you made of it. It goes with the
  account. The playlist is yours like any other, seen by nobody unless
  you share it.
- **What administrators see of people:** each account's name, role, when it
  was made, how many devices are signed in to it and when one was last
  heard from. **They also see which songs failed to fetch or upgrade, by
  title and artist, with why and when. That can include something someone
  streamed or favorited**, as the server fetches a copy of those, **though
  never who.** Songs waiting to be fetched are only counted, since one is
  queued as soon as it streams, and the server's log is not shown.
- **Sharing playlists.** A playlist's owner can share it with others on the
  server, each either to listen to or also to change its tracks (add,
  remove, move). Only the owner can rename or delete it, or change whom it
  is shared with; administrators are no exception. Someone it is shared
  with can stop seeing it, and can save a copy of their own. Anyone signed
  in can list the other accounts' usernames, to share with them.
- **Sharing collections.** A collection's owner chooses what everyone on
  the server may do with it (nothing, listen, or also change what is in
  it), and anyone's own level over that, including keeping one person out.
  Only the owner renames or deletes it, or says who may do what. **A
  playlist its owner puts in a collection can be played by everyone who
  can see the collection** (not changed; they can save a copy), for as long
  as it is in there and its owner can see the collection too. A playlist
  put in by anyone else shows only to those it is shared with otherwise,
  so nobody can pass someone else's playlist on. Someone a collection is
  shared with can stop seeing it.

- **Wrong passwords.** After 5 wrong passwords for one username from one
  address, or 20 for any usernames from one address, each further attempt
  has to wait twice as long as the one before, up to 15 minutes. Until then
  it is answered `429` with the code `too_many_attempts` and a `Retry-After`
  header, without the password being checked, even if it is right. Checking
  the current password when changing it counts the same way. Accounts are
  never locked: guessing from one address does not stop the owner signing
  in from another. The counts are forgotten an hour after the last wrong
  password, and when the server restarts.

### HTTPS

The server speaks plain HTTP. That is fine on the machine it runs on and on
a network you trust. To reach it from anywhere else, put a reverse proxy in
front of it that adds HTTPS, keep the server itself on `127.0.0.1` (the
default `MODULO_BIND`), and tell it to believe the proxy about who is
connecting, or every wrong password will seem to come from the proxy:

```bash
MODULO_TRUSTED_PROXIES=127.0.0.1 cargo run -p modulo-server --release
```

[Caddy](https://caddyserver.com) gets and renews a certificate by itself.
For a domain whose DNS points at the machine, with ports 80 and 443
reachable, the whole `Caddyfile` is:

```
music.example.com {
	reverse_proxy 127.0.0.1:4650
}
```

With nginx and a certificate you already have:

```nginx
server {
    listen 443 ssl;
    server_name music.example.com;
    ssl_certificate     /etc/ssl/music.example.com/fullchain.pem;
    ssl_certificate_key /etc/ssl/music.example.com/privkey.pem;
    # Albums can take a while to fetch.
    proxy_read_timeout 120s;

    location / {
        proxy_pass http://127.0.0.1:4650;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Both pass `Range` requests through untouched, which seeking needs. The app
then connects to `https://music.example.com`. It warns before signing in to
a plain `http://` address that is not on the local network.

### Web app

The app also runs in a web browser, served by the server itself, at its own
address beside the API. Build it from `app/`, and point the server at the
result:

```bash
flutter build web --release --no-web-resources-cdn
```

```bash
MODULO_WEB_DIR=app/build/web cargo run -p modulo-server
```

Then open the server's address, such as `http://127.0.0.1:4650`, in a
browser. `--no-web-resources-cdn` has the server send the parts of Flutter
that would otherwise come from Google, so the app works on a network
without the internet. Behind a reverse proxy, the app must be at the root of
its address: `https://music.example.com/`, not `.../music/`.

Every file of it is sent with `Cache-Control: no-cache`, so a browser asks
each time whether there is a newer one, and an upgraded server never runs an
old app; a file that has not changed costs a `304`. Where a `.br` or `.gz`
copy of a file lies beside it, browsers that take it get that instead. An
address without a file name extension is one of the app's own pages and gets
`index.html`. Anything under `/api` is always the API's.

**Signing in.** In a browser there is no address to choose: the server is
the one the page came from. The app signs in with `"cookie": true`, and the
server keeps the token in a cookie, `modulo_session`, out of reach of the
page's scripts (`HttpOnly`, `SameSite=Strict`, and `Secure` when the page is
served over HTTPS). The browser sends it with every request, the audio
player's included, which could not send an `Authorization` header. It lasts
400 days, the most browsers keep a cookie, counted afresh each time the app
opens. A request signed in by the cookie that changes anything must carry
the `X-Modulo-Client` header, which the app sends and a page on another site
cannot add; without it, it is refused `403` with the code
`client_header_required`. So is a sign-in asking for the cookie. Signing out
ends the session and has the browser forget the cookie.

**What it leaves out.** Nothing is kept in the browser: there are no
downloads, the library is fetched again when the page is opened again, and
favorites and plays made while the server cannot be reached are lost if
the page is closed first. A track the server streams from a source is
fetched when it is reached, not before. Media keys and the system's media
controls work through the browser's Media Session. The volume and loudness
leveling go through the Web Audio API, which can make a track louder as
well as quieter. Letters the app's font lacks, such as Chinese or emoji,
come from Google Fonts, so they need the internet.

### API

`GET /health` reports the server and core versions. An address the API does
not have is answered `404` with the code `not_found`. Everything else is
under `/api/v1`:

| Request | What it does |
|---|---|
| `GET /setup` | Whether the server still needs its first account. Open to all. |
| `POST /setup` | Create the first account and sign in. Works once. Body: `{"username", "password", "device_name"}`, and `"cookie": true` from a web browser. |
| `POST /auth/sign-in` | Sign in. Same body; answers with `{"token", "user"}`, or with `"cookie": true`, sets the session cookie and answers `{"user"}`. See Web app. Open to all. |
| `GET /auth/me`, `POST /auth/sign-out` | The signed-in account; end this session. |
| `POST /auth/password` | Change your own password. Body: `{"current_password", "new_password"}`. |
| `GET /devices` | Your devices that are online, or have something to carry on from: each with its `id`, `name`, `platform`, whether it is `online`, `asleep` while it is online but can't start music sent to it (left out otherwise), what it plays (`state`: its `queue`, `index`, `position_ms`, `playing`, `error` while it could not play, and the rest) and how old that is (`updated_ms_ago`). `this_device` is the one asking. See Playing on other devices. |
| `PUT /devices/this` | Rename the device asking. Body: `{"name"}`. |
| `GET /devices/connect` | The WebSocket each app keeps open: it says what it plays, hears what your other devices play, and passes commands between them, each dated (`sent_at`) by the server, whose time the welcome gives (`now`), both in Unix milliseconds. A frame may be up to 1 MiB, and a queue up to 2000 tracks. An app out of sight where nothing keeps it awake sends `{"type": "asleep", "asleep": true}`, and `false` once back; each new connection starts awake. See Playing on other devices. A browser signed in by cookie may open it only from a page of this server. It also carries listen parties (see Listen parties). |
| `DELETE /devices/{id}` | Take one of your devices that is offline off the list until it connects again: what it last played is forgotten, and it stays signed in. Your other devices are told (`device_removed`, with `"reason": "removed"`), and a party it hosted ends. 409 `device_online` for a device that is online, the one asking included; 404 for one that is not yours. |
| Listen party frames | On the same WebSocket. `clock {t}` is answered `clock {t, now, now_us}`, to compare clocks, `now_us` being `now` to the microsecond. A device starts a party with `party_start {mode}` (`host`, `add` or `everyone`: who besides the host may change the music), and as its host sends `party_mode {mode}` and `party_end`; any device on the server joins one with `party_join {code}` (its six letters and digits, in either case, spaces and dashes left out) and leaves with `party_leave`. The server sends `party` (the party: its `code`, host, mode, those listening as `people`, and what the host plays) to the host and those listening whenever it changes, `party_state` to those listening whenever the host says what it plays (its `position_at` is when, by the server's clock, and `position_at_us` the same to the microsecond, from an app that can tell; a device controlling another shows how far in it is by them too), `party_ended {reason}` and `party_refused {reason}` (`no_party` for a code no party has). The host sends `party_share` to give the party a link and `party_unshare` to take it back (`not_host` from anyone else); the party the host is sent then has `link` (`{url, guests}`, `guests` being how many listen by it), and what those listening are sent never has. A listener's commands reach the host's device as far as the mode allows (`command_failed` `not_allowed` otherwise); the host's answers reach them back. The welcome carries the device's `party`. Parties are kept in memory only. |
| `GET /users`, `POST /users`, `DELETE /users/{id}` | List, add and delete accounts. Each listed is `{"id", "username", "is_admin", "disabled", "created_at", "last_seen_at", "devices"}`: when a signed-in device of it was last heard from, to within five minutes, and how many there are. Your own cannot be deleted (409 `cannot_delete_self`). Administrators only. |
| `PATCH /users/{id}` | Make an account an administrator or no longer one, and disable or enable it. Body: `{"is_admin", "disabled"}`, either or both; what is left out stays. Disabling signs it out everywhere. Answers the account as `GET /users` lists it. Not your own (409 `cannot_change_self`). Administrators only. |
| `PUT /users/{id}/username` | Rename an account, your own included. Body: `{"username"}`, trimmed, as for a new account. It stays signed in everywhere and keeps everything it has. Answers the account as `GET /users` lists it. A name another account has, in any case, is refused (409 `username_taken`). Administrators only. |
| `POST /users/{id}/password` | Reset someone else's password and sign them out everywhere. Body: `{"new_password"}`. Not your own (409 `cannot_reset_self`): that is `POST /auth/password`. Administrators only. |
| `GET /admin/status` | How the server is, cheap enough to ask every few seconds: `server_version`, `core_version`, `uptime_seconds`; `library` (`albums`, `tracks`, `tracks_with_audio`); `scan`, as `GET /library/scan` gives it, or null without a music folder; `loudness`, as `GET /library/loudness` gives it; `queues`, `fill` and `upgrade`, each only `waiting` and `running` counts; and `youtube_music`: whether it is `enabled`, and how asking it directly goes for `streams` and for `searches`, which rest separately, each `{"state", "resting_seconds"}` with a state of `untried`, `answering`, `unreachable`, `refusing` or `resting`, or null where it is not asked directly. Administrators only. |
| `GET /admin/tools` | Whether `ytdlp` and `ffmpeg` run, each `{"state", "version"}` with a state of `ready`, `not_set`, `not_found` or `failed`, and `checked_at`. Found by running them, at most every five minutes; `?refresh=true` runs them now. Administrators only. |
| `GET /admin/storage` | Bytes taken: `database_bytes`, `fetched_bytes` (of which `cached_audio_bytes` is the audio of songs nobody saved), `pictures_bytes`, `streaming_bytes`, and `music_bytes` as last scanned (null without a music folder). And `disks`, the data folder's and the music folder's, each `{"holds", "free_bytes", "total_bytes", "low"}`, low being under 5 GiB free. Counted at most once a minute; `?refresh=true` counts now. Administrators only. |
| `GET /admin/failures` | The last 20 fetches and upgrades that failed and have not worked since, as `{"items": [{"kind", "title", "artist", "error", "failed_at"}]}`. Every one names its song, copies of what streamed and favorites' fetches included, and never who asked. `artist` is null only for a song that credits nobody. `error` has secrets taken out: the sources' secret settings as they now are, whatever follows a name such as key, token or password given with `:` or `=`, and all of an address after its scheme. Administrators only. |
| `GET /admin/limits` | How much room what the server caches may take, and for how long: `{"stream_keep_hours", "popular_keep_days", "stream_budget_gb", "picture_budget_gb"}`, by default 6, 30, 20 and 2. See docs/persistence.md. Administrators only. |
| `PUT /admin/limits` | Set all four, as `GET` gives them: hours 1 to 168, days 1 to 365, gigabytes 1 to 2000. Kept in the database, and held to from the next housekeeping, which this brings forward. Answers as `GET` does. Administrators only. |
| `GET /admin/contact` | Who outside services are told to contact about the server, in the User-Agent of every request to MusicBrainz, the Cover Art Archive, Wikimedia, ListenBrainz and LRCLIB: `{"value", "environment", "in_use", "from", "user_agent"}`. `value` is what Administration set and `environment` what `MODULO_CONTACT` says, each null if not set; `in_use` is `value` when it is set and `environment` otherwise, and `from` says which (`administration`, `environment` or null). Administrators only. |
| `PUT /admin/contact` | Set the contact. Body: `{"contact": "..."}`, trimmed, at most 200 characters and no control characters; `null` or empty text clears it, so that `MODULO_CONTACT` is sent again. The field must be given. Sent from the next request on, without a restart, and kept in the database. Answers as `GET` does. Administrators only, and still one once the body has arrived. |
| `GET /admin/public-address` | The address share links are made with: `{"value", "environment", "in_use"}`, as for the contact, `environment` being `MODULO_PUBLIC_URL`. Administrators only. |
| `PUT /admin/public-address` | Set it: `{"address": "https://music.example.org"}`, only a scheme and host, kept as `https://host`; `null` or empty text clears it. Answers as `GET` does. Administrators only. |
| `GET /admin/sources` | Every source of audio: whether it is `enabled` and `available` (and if not, `unavailable_reason`), its `lane` (`fill` or `upgrade`) and its settings. Secret settings are only said to be set (`is_set`), never given. Administrators only. |
| `PUT /admin/sources/{key}` | Turn a source on or off and change its settings. Body: `{"enabled", "settings": {"<setting>": "value" or null}}`; settings left out stay as they are. Administrators only, and still one once the body has arrived. |
| `PUT /admin/sources/order` | The order sources are asked in. Body: `{"keys": [...]}`, naming every source once. Administrators only, and still one once the body has arrived. |
| `POST /admin/sources/{key}/check` | Try a source as it is set up. Answers `{"ok", "message"}`. Administrators only. |
| `GET /admin/metadata` | Every service asked for metadata, pictures and lyrics, in order: `musicbrainz`, `cover_art_archive`, `wikimedia`, `listenbrainz_labs`, `listenbrainz` and `lrclib`. Each is `{"key", "name", "purpose", "about", "optional", "enabled", "address", "fields"}`: `optional` is false only for MusicBrainz, which is always asked; `address` is where it is asked, null for Wikimedia, whose address is fixed. Fields are as sources' are, and each also says what is used while it is not set (`fallback`): the address from the environment variable or built in, and for MusicBrainz's `per_second`, the rate. Administrators only. |
| `PUT /admin/metadata/{key}` | Turn a service on or off and change its settings, as for sources: `url`, an `http` or `https` address, and for MusicBrainz `per_second`, a whole number from 1. MusicBrainz's own servers are never asked more than once a second, whatever is set; a mirror is asked as often as it says. Used from the next request on, without a restart, and kept in the database. 400 for turning MusicBrainz off. Administrators only, and still one once the body has arrived. |
| `POST /admin/metadata/{key}/check` | Ask a service something small where it is set to answer, on or off. Answers `{"ok", "message"}`. Administrators only. |
| `GET /metadata/artists?q=` | Search MusicBrainz for artists. |
| `GET /metadata/artists/{id}` | An artist's page: who they are (`kind`, `country`, `begin`, `end`), their `catalog_id` if the catalog has them, whether you are `following` them, everything they have released (`releases`, up to 300 release groups, newest first, leaving out those with no official release, such as bootlegs, unless that is all there is; each with its `kind`, `secondary_kinds` such as `Live` or `Compilation`, and `catalog_id` if it is in the catalog), and their songs most played on this server (`popular`, up to 10). What MusicBrainz says is kept for an hour. |
| `GET /metadata/albums?q=` | Search MusicBrainz for albums (release groups), best match first. Each result has a `catalog_id` if it is already in the catalog. Also `youtube_music_albums`: up to eight albums, singles and EPs YouTube Music has that MusicBrainz did not find, each `{"link", "title", "artist", "kind", "year", "picture"}`, best first (see Albums and playlists from YouTube Music); `link` is its YouTube Music page, to pass to `POST /links/preview` and `POST /links`. Empty where the server cannot read links. |
| `GET /metadata/playlists?q=` | Search YouTube Music for playlists, best first: `{"items", "partial"}`, each `{"link", "title", "owner", "featured", "songs", "views", "picture"}`, `featured` for YouTube Music's own, `songs` and `views` where it says them. `link` is its page, to pass to `POST /links/preview` and `POST /links/playlist`. 409 `youtube_music_off` where the server does not ask YouTube Music (it needs yt-dlp and `MODULO_YOUTUBE_DIRECT`), 503 `youtube_music_unavailable` with why when it would not answer. |
| `GET /metadata/tracks?q=` | Search MusicBrainz for tracks (recordings), best match first. Each names the `album` to import to get it, and its catalog `track_id` if it has been played or added before. Also `youtube_music`: up to eight songs YouTube Music has that MusicBrainz did not find, each `{"video_id", "title", "artist", "album", "album_link", "duration_ms", "official", "picture", "track_id", "catalog_album_id"}`, best first (see Songs from YouTube Music); `album_link` is its album's YouTube Music page, to pass to `POST /links`, and `track_id` and `catalog_album_id` say what the catalog has of it. Empty where the server cannot read links. |
| `POST /links/preview` | What the page at a link has on it, as adding it would bring it in, without adding it: `{"url", "title", "artist", "kind", "year", "picture", "tracks"}`, each track with its `position`, `title`, `artist`, `duration_ms`, `source` and its own `picture` where the page shows one, as a playlist's songs have. Body: `{"url"}`. A page read in the last ten minutes is answered as it was then, so that looking at a page and then playing or adding it reads it once. 400 for a link to another site, 409 `links_unavailable` without yt-dlp, 503 `link_unreadable` with why when the page could not be read. A share link of this server's is looked up instead, without yt-dlp, and also has `shared`: `{"kind", "id", "album_id", "covers", "tracks"}`, the songs as lists show them; 409 `share_link_ended` for one that has ended, `share_link_elsewhere` for another server's, `share_link_party` for a listen party's. See Adding from a link and Adding a share link. |
| `POST /links` | Add what the page at a link has on it: an album and its songs, put in your library, with their audio fetched from the page itself. Body: `{"url", "library"}`; with `"library": false` it is only added to the catalog, as for a song played from a search. Answers `{"album_id", "tracks"}`, the songs as lists show them, each with the `source` it came from: a YouTube video's ID or a page's address. A share link of this server's adds the album shared, or the song's album, its songs' `source` empty; 400 for a playlist's, or a song on no album. |
| `POST /links/playlist` | Bring in a playlist's songs each as itself, rather than as an album of the playlist, and save them as a new playlist of yours named as the page names it. Body: `{"url", "save"}`; with `"save": false` they are only brought into the catalog, to play. Answers `{"playlist", "tracks"}`: the playlist as `GET /playlists` lists it (`null` unless saved), and the songs in the page's order, a song listed twice there twice, each with its `source`. A share link of this server's to a playlist puts that playlist among yours instead, to listen to as its owner changes it (see Adding a share link); 400 for an album's or a song's. See Saving a playlist. |
| `GET /art/remote?url=` | A picture from YouTube, YouTube Music, Bandcamp or SoundCloud, by its address, as YouTube Music's search results give them, fetched through the server. 404 `no_art` for an address on another site. |
| `GET /art/release-groups/{id}?size=` | The cover of a MusicBrainz release group, at least `size` pixels wide (250, 500 or 1200; 500 if not said). 404 `no_art` when there is none, 503 `art_unavailable` when it could not be fetched just now. See Pictures. |
| `GET /catalog/albums/{id}/art?size=` | The cover of a catalog album: its release group's, its edition's, or its own (the music folder's, or the page's it came from), in the same sizes. |
| `GET /art/artists/{id}?size=` | A photo of a MusicBrainz artist (250, 500 or 960 wide), with whom to credit in `X-Modulo-Credit`, percent-encoded. |
| `GET /metadata/albums/{id}` | An album (release group) as adding it would bring it in, without adding it: the same edition, with its `tracks` in order, each with its recording's `musicbrainz_id`, `disc` and `position`. `catalog_id` says if it is in the catalog already. Its tracks stream at `/listen/{recording}/stream`, and the first is got ready to stream. |
| `POST /catalog/albums` | Import an album with its artists and tracks, and put it in your library. Body: `{"musicbrainz_id": "<release group>"}`. |
| `GET /me/albums` | The albums in your library, most recently added first, each with when it was (`added_at`, Unix seconds). |
| `PUT /me/albums/{id}`, `DELETE /me/albums/{id}` | Put a catalog album in your library, or take it out. The catalog keeps it, and its audio. |
| `GET /me/songs` | The tracks of the albums in your library, albums most recently added first and each in its order, as favorites list them, with `added_at`. All of them at once, for keeping to list them without the server, with the library's `version` as pages give it. |
| `GET /me/songs/page?q=&order=&offset=&limit=` | A page of those songs, found and ordered on the server: those with every word of `q` in their title, artist or album, in any case, ordered by `added` (the default, as `GET /me/songs` lists them), `title`, `artist` or `album`, any "The " in front left out, or `plays`: the account's most played first, then the one played last, then those never played, as added; each item then also has its `plays`, which count plays brought in from another service too (see Listening statistics). `limit` is 100 unless said, at most 500. Answers `{"items", "offset", "total", "library_total", "version"}`: how many songs match and how many the library has, and a `version` that changes when songs come into the library or leave it, after which a page may have its songs elsewhere. |
| `GET /me/artists` | The artists credited on your albums and those you follow, by name, each with how many of your `albums` are theirs and whether you are `following` them. |
| `PUT /me/artists/{id}`, `DELETE /me/artists/{id}` | Follow a catalog artist, or stop. |
| `POST /me/artists` | Follow an artist by their MusicBrainz ID, adding them to the catalog from MusicBrainz if it has not got them. Body: `{"musicbrainz_id"}`; answers with their catalog `id`. |
| `POST /catalog/tracks` | Import a single track. Body: `{"musicbrainz_id": "<recording>"}`. |
| `GET /catalog/albums`, `GET /catalog/albums/{id}` | List albums; one album with its tracks. |
| `POST /catalog/albums/{id}/fetch` | Queue a fetch of audio for each of the album's tracks that has none. |
| `POST /catalog/albums/{id}/refresh` | Read the album again from wherever it came from: MusicBrainz, the music folder, the page it was added from. Answers `{"album", "refreshed", "problems", "added"}`. See Refreshing an album. |
| `GET /catalog/albums/{id}/fetch` | Whether the server can fetch at all (`available`), and which of the album's tracks are `queued`, `running` or `failed`, with the reason and when it failed (`finished_at`). |
| `POST /playlists/{id}/fetch`, `GET /playlists/{id}/fetch` | The same for a playlist's tracks, in its order, for a playlist of yours or shared with you (404 `not_found` otherwise). |
| `GET /catalog/artists`, `GET /catalog/artists/{id}` | List artists; one artist with their albums. |
| `GET /catalog/artists/{id}/youtube-music` | A catalog artist's page from their page on YouTube Music, for an artist some of whose songs came from there, which the app shows when MusicBrainz does not know them or lists nothing of theirs: `catalog_id`, `name`, `page` (their page there), `picture` (the wide one at its top), whether you are `following` them, `releases` (their albums, then their singles and EPs, as album search offers YouTube Music's: `link`, `title`, `artist`, `kind`, `year`, `picture`, and `catalog_id` if it was added already) and `popular`, as on `GET /metadata/artists/{id}`. The artist is found through their songs that came from YouTube, which say which artist on YouTube Music they are; for an artist with none, `page` is `null` and `releases` empty. What YouTube Music says is kept for an hour. 503 `youtube_music_unavailable` when YouTube Music cannot be asked directly. |
| `GET /catalog/tracks/{id}` | One track, with its renditions. |
| `GET /catalog/tracks/{id}/lyrics` | The track's lyrics: `lines` (each `{"time_ms", "text"}`, an empty text for a pause, and `words` where it is known when each word is sung: each `{"time_ms", "text"}`, the texts together making the line's) when they are timed, `plain` words, whether it is `instrumental`, and their `source` (`file`, `tags` or `lrclib`). 404 `no_lyrics` when none were found, 503 `lyrics_unavailable` when they could not be looked up just now. See Lyrics. |
| `GET /catalog/tracks/{id}/levels` | How loud the track is from moment to moment, band by band from 40 Hz to 16 kHz, for drawing what moves with the music: its best rendition's, or with `?rendition=<id>` that one's, or for a track streamed from a source, the stream's. Binary, little-endian: `MLVL`, a format version, the number of bands, the frame length in ms (u16) and the number of frames (u32), then each frame's bands, lowest first, a byte each. With `?format=2` (`application/vnd.modulo.levels`, compressed for a client that accepts it): 32 bands every 20 ms, a byte being 255 for a full-scale sine in the band and each step down 0.375 dB quieter, the loudest the band got within the frame, not scaled to the track; every frame after the first is sent as each band's difference from the frame before, wrapping. Without it, format 1 (`application/octet-stream`), as apps made before read it: 16 bands every 50 ms, from 0 for the band's quiet floor to 255 for its loudest in the track, frame *k* centered at (*k* + ½) × the frame length. Levels kept from before the richer analysis are sent in format 1 whatever is asked; asking for format 2 has that rendition measured again ahead of its turn, and answers `levels_pending` meanwhile. `X-Modulo-Rendition` names the rendition, or `X-Modulo-Levels-Source` the stream; an `ETag` lets a client ask again cheaply (304). With `?partial=true`, a track still downloading from its source is answered with the levels of what has arrived so far, while the rest comes: 200 with `X-Modulo-Levels-Partial: true`, `Cache-Control: no-store` and no `ETag`, to be asked for again; without it, `levels_pending` meanwhile. 404 `levels_pending` while they are being worked out, `no_levels` when they cannot be. A rendition's `levels` says whether its are ready. See Loudness. |
| `POST /catalog/tracks/{id}/upgrade` | Look for better audio for the track, in the background. 409 `upgrades_disabled` without an upgrade source. |
| `GET /catalog/tracks/{id}/upgrade` | The track's best audio now (`current`), the latest request's `state` (`queued`, `running`, `done`, `failed` or `stopped`) and `error`, and the `offers` the sources made, best first, each saying whether it is `better` and whether it was `chosen`. An offer's `id` is opaque: the source's own can hold secrets, such as Prowlarr's API key in a download link, and is never sent. Also where it has got to (`stage`, below), the copies given up on (`tried`: each copy's `source`, `source_name`, `title`, `quality`, `size_bytes`, `detail`, and the `reason`), once done the `quality` of the audio it `replaced`, `requested_at` and `finished_at` (Unix seconds), and `can_stop`: whether the one asking may stop it. |
| `POST /catalog/tracks/{id}/upgrade/choose` | Fetch one of the offers and keep it whatever the server thinks of it. Body: `{"source", "id"}`, as the offer gave them. 409 `upgrade_in_progress` while the server is still busy with the track. |
| `POST /catalog/tracks/{id}/upgrade/stop` | Stop the track's upgrade: one still waiting is dropped, and a download under way is canceled at its source (slskd drops it; qBittorrent stops fetching the track's file and keeps the torrent). Waits up to five seconds for it to end, then answers as `GET` does. Only whoever asked for it, or an administrator: 403 `not_allowed` otherwise. Stopping what is not waiting or under way changes nothing. A stopped upgrade is no failure in `GET /admin/failures`. |
| `GET /catalog/albums/{id}/upgrade`, `POST /catalog/albums/{id}/upgrade` | Which of the album's tracks are waiting for, getting, failed to get or stopped getting better audio, each with its `state`, `error`, `stage` and `finished_at`; ask for every track of it. |
| `GET /upgrades` | The upgrades the one asking asked for that wait or are under way, and those that ended in the last week: the latest for each track, newest first, at most 100. Each item is the track as favorites list it, with `upgrade`: its `state`, `error`, `stage`, `tried`, `replaced`, `requested_at`, `finished_at` and `can_stop`, as above. Also `available`, as in `GET /capabilities`. |
| `GET /catalog/tracks/{id}/stream` | The audio of the track's best rendition, or with `?rendition=<id>` of that one (404 if it has gone). Supports `Range`. The `X-Modulo-Rendition` header names the rendition sent. A track with no audio is streamed from a source where the server can, with `X-Modulo-Streamed: true` (see Streaming); 503 `stream_failed` if that fails. `?max_kbps=<n>` sends a rendition well over `n` kbps converted to Opus in WebM (`audio/webm`), at 192 kbps, or 96 where `n` is under 192, saying so in `X-Modulo-Kbps`; see Lower bitrates. The listen streams below take it too. |
| `GET /capabilities` | What the server can do: `{"streaming", "upgrades", "song_pages", "top_songs", "play_details", "imports", "listening", "years"}`, `song_pages` and `top_songs` for `GET /me/songs/page` and its `order=plays`, `play_details` for what `POST /plays` keeps beyond a play's time and length, and its `skips`, `imports` for `/me/imports`, `listening` for the `heard` of a track, an album or an artist and for `/me/listening`, `years` for `/me/years`. |
| `POST /listen` | The catalog track for a recording, added as a song on its own if the catalog has not got it. Body: `{"musicbrainz_id": "<recording>"}`. Needs no MusicBrainz request for a recording a search just found. |
| `GET /listen/{recording}/stream` | As `POST /listen`, then the track's audio as `GET /catalog/tracks/{id}/stream` sends it. |
| `POST /listen/link` | The catalog track for a song of a page at a link (a YouTube Music album, a playlist), added as a song on its own, with its album's cover, if the catalog has none from where it streams; none of the page's other songs. Body: `{"page", "source"}`, as `POST /links/preview` gives them. 400 for a song not on the page. |
| `GET /listen/link/stream?page=&source=` | As `POST /listen/link`, then the track's audio. What the app plays a page's songs by, so that each comes into the catalog only as it starts to play. |
| `GET /listen/{recording}/ready` | Whether a recording can be played now: 204 if the catalog has audio for it or a source can stream it, which is then found and kept so the stream asked for next starts at once. Otherwise 503 `stream_failed` with why, as "Nothing on YouTube Music matches this track.", or 404 `no_audio` on a server that cannot stream. Adds nothing. |
| `GET /listen/{recording}/next?album=<release group>` | The songs after the recording on that album, as `{"items": [{"musicbrainz_id", "title", "artist", "artists", "duration_ms"}]}`. They are not added until they are played. |
| `GET /library/scan` | Whether a scan of the music folder is running, and the last scan's result, with the files it could not read. Administrators only. |

When something the server depends on fails, MusicBrainz, YouTube Music, a
picture's site, it answers 503 with a code saying what, never 502 or 504:
Cloudflare, which many servers sit behind, puts its own page in place of
those, and the reason would be lost.

Who made something comes two ways: `artist`, the credit as printed ("Easy
Star All-Stars feat. Citizen Cope"), and `artists`, each artist credited
with their `name` as credited, the `join_phrase` that follows it, and their
MusicBrainz `musicbrainz_id`, which their page is found by. In the catalog's
albums and tracks each also has its `artist_id` there; an artist known only
from the music folder has no `musicbrainz_id`.
| `GET /library/loudness` | How many renditions have had their loudness measured, how many are `waiting`, and how many could not be (`failed`); `levels` counts the same for their levels, those worked out by an older analysis among the waiting. |
| `POST /library/scan` | Start a scan in the background. Administrators only. |
| `GET /recommendations` | What the app's Home shows, in `sections`, each with a `kind` (`jump_back_in`, `new_releases`, `your_artists`, `others_playing`, `similar_artists`, `artists_to_try`), a `title`, `albums`, and for `artists_to_try`, `artists` (`{"musicbrainz_id", "name", "catalog_id"}`). An album has a `catalog_id` if the catalog has it, a `musicbrainz_id` to add it by, and for a new release the day it came out (`released`). Sections with nothing in them are left out. |
| `POST /plays` | Record plays, and songs left before they counted as played. Body: `{"plays": [{"track_id", "played_at", "listened_ms"}], "skips": [{"track_id", "started_at", "listened_ms"}]}`, with the times in Unix milliseconds, at most 500 of each at a time; either list may be left out. A play may also say its `utc_offset_min` (the device's offset from UTC then, in minutes, east positive), how it `ended` (`finished`, `skipped` or `stopped`), its `source` (`album`, `playlist`, `collection`, `favorites`, `artist`, `link` or `radio`) and `source_id` (which playlist, artist or link), the `album_id` it was played as part of, and its `party` (`host` or `member`, in a listen party); a skip, its `utc_offset_min`, `source` and `source_id`. Each new play is also marked with the name and kind of the device that sent it. A play sent again, with the same `track_id` and `played_at`, is recorded once, and adds what it says that the first did not: a longer `listened_ms`, how it `ended`, and anything else not said before. So an app reports a play when it counts and again when the song is over. Left out, without refusing the rest: plays and skips of tracks that are gone, and ones dated more than a day ahead or lasting less than nothing. What the server does not know, such as another way to end, is dropped from the play. Answers `{"recorded", "updated", "skips"}`: plays newly recorded, plays already recorded that it said more of, and skips newly recorded. |
| `GET /plays/recent` | Your most recent plays, newest first, each with the album it is from. Takes `limit` (default 50, at most 500). |
| `GET /catalog/tracks/{id}/heard` | How often you have played the track: `{"plays", "first_played", "last_played"}`, the times in Unix milliseconds, null for one never played. Plays brought in from another service count with those made here (see Listening statistics). 404 for a track the catalog does not have. |
| `GET /catalog/albums/{id}/heard` | The same three for the album's tracks together, and `tracks`: `[{"track_id", "plays"}]`, those of them you have played, in the album's order. |
| `GET /catalog/artists/{id}/heard` | The same three for the songs that credit the artist, and `top`: your five most played of them, most played first, each as favorites list a track, with its `plays`. `top` is empty until you have played five different songs of theirs. |
| `GET /me/listening?window=&utc_offset_min=` | What you listened to in the last four weeks (`window=4w`, the default) or the last six months (`6m`); 400 for any other. `utc_offset_min` is how far your clock is from UTC now, in minutes, east positive, 0 unless said: it says which day today is, and which day a play that carries no offset of its own was made on. Answers `{"window", "from", "to", "listened_ms", "estimated", "songs", "artists", "bars", "songs_top", "artists_top", "albums_top"}`. `from` and `to` are the first and last of your days it covers, as `YYYY-MM-DD`, `to` being today; `listened_ms` is everything heard, and `estimated` whether some of it is a guess; `songs` and `artists` are how many different ones you played. `bars` has 28, one a day, for `4w`, and 26, one a week, the last ending today, for `6m`: each `{"from", "days", "listened_ms", "plays", "album"}`, with the album most played in it, or null. The three `_top` lists have up to ten each, most played first: a song as `{"plays", "title", "artist", "track", "recording"}` (`track` as favorites list one where the catalog has the song, else null; `recording` its MusicBrainz ID where that is known), an artist as `{"plays", "name", "artist_id", "musicbrainz_id"}`, an album as `{"plays", "title", "artist", "album_id", "release_group"}`. An ID is null where the catalog or MusicBrainz has none; an album with neither of its two has no cover. |
| `GET /me/listening/days/{day}?days=&utc_offset_min=` | What one of your days held (`days=1`, the default), or the week from it (`days=7`): `{"from", "days", "listened_ms", "estimated", "plays", "albums"}`, with up to six albums, most played first. 400 for a `day` that is not a date written `YYYY-MM-DD`, and for any other `days`. |
| `GET /me/years?utc_offset_min=` | The years you can look back at, newest first: `{"items": [{"year", "seen"}]}`. A year runs from 1 December to 30 November by your own days, 2027 from 1 December 2026, and a play in December belongs to the next year. Each listed is over by your clock, which it is from its 1 December, and has at least 20 plays; `seen` says whether you have opened it. |
| `GET /me/years/{year}?utc_offset_min=` | A look back at one of them (see Listening statistics). 404 until the year is over, on its 1 December by your clock, or where it has fewer than 20 plays. Answers `{"year", "total", "calendar", "streak", "top_song", "songs", "artists", "albums", "top_album_through", "months", "clock", "weekdays", "biggest_day", "new", "how", "playlist"}`, with songs, artists and albums as `GET /me/listening` gives them. `total` is `{"listened_ms", "estimated", "plays", "songs", "artists", "days", "days_in_year"}`, `days` being the days with music and `days_in_year` 365, or 366 for a year with a 29 February in it. `calendar` is a digit for each day of the year, from its 1 December: 0 for a day with nothing, 1 to 4 by how much was heard, the fullest day 4. `streak` is the longest run of days with music, `{"days", "from", "to"}`, if it is three or more. `top_song` is `{"song", "first_played", "months", "peak_month"}`: the song most played, when you first played it, its plays in each of the year's twelve months, and the month with the most by the calendar's number, January being 1 and December 12. Every twelve months here begin with the December before, then January to November. `songs`, `artists` (each also with its `listened_ms`) and `albums` have up to five each. `top_album_through` is how many times the most played album was played from its first track to its last. `months` has those twelve as `{"listened_ms", "album"}`; `clock`, the plays begun in each of the 24 hours of your day; `weekdays`, the time listened on each, Monday first. `biggest_day` is `{"day", "listened_ms", "plays", "first", "last", "blocks", "albums"}`: `first` and `last` are `{"title", "at"}`, `blocks` the stretches of listening as `{"from_min", "to_min", "album"}` in minutes of that day, past 1440 where one ran on after midnight, and `albums` up to three. `new` is `{"artists", "songs", "stuck", "also"}`: how many artists and songs you first played that year, having played neither before its 1 December, the new artist you played most as `{"artist", "first_played", "months"}`, and up to four more. `how` is `{"sources", "platforms", "party_ms"}`: what the plays were played from, `[{"source", "share"}]`, and on, `[{"platform", "share"}]` with `phone`, `computer`, `tablet`, `web` or `other`, each share in hundredths of the plays that say, summing to 100, largest first; and the time heard in listen parties. `playlist` is `{"songs", "duration_ms", "playlist_id"}`: what the year's playlist holds, and the one made of it while that exists. Null where the plays cannot tell: `streak`, `top_song`, `top_album_through`, `biggest_day`, `new` (nothing was played before the year), `how` (no play of the year says) and `new`'s `stuck`. |
| `PUT /me/years/{year}/seen` | Say you have opened it: 204. 404 for a year that is not over. |
| `POST /me/years/{year}/playlist` | Make the year's playlist, "Your 2027", or "Your 2027 (2)" where you have one of that name: up to 50 of the songs you played most that year that the catalog has, in the order you first played each in it. Answers `{"playlist"}`, as `GET /playlists` lists one. Asked again, it answers the one already made, while you still have it. 404 as the year's summary is. |
| `POST /me/imports` | Begin bringing in an export of another service's (see Bringing in from another service). Body: `{"service"}`, one of `spotify`, `apple_music` and `youtube_music`; 400 for any other. Answers `{"id"}`. What follows is sent to it in pieces, each body under 2 MB. |
| `POST /me/imports/{id}/plays` | Plays made there. Body: `{"plays": [...]}`, at most 1,000 at a time, each `{"at", "listened_ms", "ended", "utc_offset_min", "platform", "title", "artist", "album", "ext_id", "duration_ms"}`: `at` is when it began, in Unix milliseconds; `ext_id` the service's own ID for the song, a Spotify URI or a YouTube video's ID; `duration_ms` the song's own length; `ended` is `finished`, `skipped` or `stopped`; each of them `null` where the export does not say. Answers `{"taken"}`, the plays newly kept: a play sent twice (the same song at the same `at`) is kept once, across imports of the same service too, and one that names no song is left out. 409 `import_finished` once `finish` was sent. |
| `POST /me/imports/{id}/lists` | Pieces of the lists in it. Body: `{"lists": [{"key", "kind", "name", "from", "items"}]}`, at most 2,000 items a request over all its pieces. `kind` is `playlist`, `liked`, `albums` or `artists` (400 for any other); `key` names the list within its import, and a later piece with the same key goes on with it from the place `from`; `name` is a playlist's. Each item is `{"title", "artist", "album", "ext_id", "duration_ms", "added_at"}`: a song, or an album by its `title` and `artist`, or an artist by `artist` alone; `added_at` when it was added there, in Unix milliseconds. A song of YouTube Music's may have its `ext_id` alone. Answers `{"taken"}`, the items newly kept: a piece sent twice changes nothing. 409 `import_finished` as above. |
| `POST /me/imports/{id}/finish` | Say it is all here: 204. Its lists are made once their songs are found. Doing it twice changes nothing. |
| `GET /me/imports` | Your imports, newest first, each `{"id", "service", "created_at", "state", "plays", "first_play", "last_play", "songs", "lists"}`. `state` is `receiving` until `finish`, `matching` while songs are looked for or lists are still to be made, then `done`. `songs` is `{"found", "waiting", "missing"}`, counting the distinct songs its plays and lists name. Each of `lists` is `{"id", "kind", "name", "items", "found", "waiting", "missing", "playlist_id", "made"}`: for a list of songs, `found` are those the catalog now has; `playlist_id` is the playlist it made, while that exists; `made` says whether what it makes has been made. There is nothing pushed: ask again to see it go on. |
| `GET /me/imports/{id}/missing` | What was not found, as `{"items": [{"title", "artist", "album"}]}`: of one list with `?list=<its id>`, in its order, or of all the songs the import names. Takes `limit` (default 200, at most 1,000). A song known only by its ID has that as its `title`. |
| `DELETE /me/imports/{id}` | Remove an import: its plays and its record of its lists. 204. What it made, playlists, favorites, library albums and follows, stays. |
| `GET /favorites` | Your favorite tracks, newest first, each with the album it is from. |
| `PUT /favorites/{track_id}`, `DELETE /favorites/{track_id}` | Make a track a favorite, or no longer one. Doing either twice changes nothing more. |
| `GET /playlists`, `POST /playlists` | Your playlists by name, then those shared with you; make one. Body: `{"name"}`. Each says its `owner`, whether it `is_owner` and whether you `can_edit` it, and has the `covers` it is pictured by: those of its first four albums, each once, in playing order, as `{"album"}` (a catalog album's ID) or, for a song on no album of the catalog, `{"release_group"}` (MusicBrainz's). Every answer that gives a playlist gives its covers. |
| `GET /playlists/{id}` | One playlist with its tracks in order. Each has an `entry_id` for its place in the playlist. |
| `PATCH /playlists/{id}`, `DELETE /playlists/{id}` | Rename a playlist (`{"name"}`); delete it. |
| `POST /playlists/{id}/tracks` | Add a track at the end. Body: `{"track_id"}`. A track can be in a playlist more than once. |
| `DELETE /playlists/{id}/tracks/{entry_id}` | Take one place out of a playlist. |
| `GET /accounts` | Everyone else on the server who can sign in, as `{"id", "username"}`, to share playlists with. |
| `GET /playlists/{id}/shares` | Whom your playlist is shared with. Owner only. |
| `POST /share-links` | Make a share link: `{"kind": "song" \| "album" \| "playlist", "id", "lasts": "1d" \| "7d" \| "30d" \| "forever"}`, `lasts` 7 days if left out; `forever` is for administrators (403 `not_allowed`). A playlist must be your own or shared with you. Answers the link as `GET` lists it, with its `url`: the only time it is said, as the server keeps only a hash of it. See Share links. |
| `GET /share-links` | Your links that work, newest first: `{"items": [{"id", "kind", "item_id", "title", "artist", "album_id", "release_group_id", "created_at", "expires_at", "opened_count", "last_opened_at"}]}`, `expires_at` null for one that does not end. `?everyone=true` lists everyone's, each with its `owner`: administrators only. |
| `PATCH /share-links/{id}` | Make a link last a new length from now: `{"lasts"}`. Yours, or anyone's for an administrator; anyone else's answers 404. |
| `DELETE /share-links/{id}` | Take a link back: it stops working at once. Yours, or anyone's for an administrator. |
| `PUT /playlists/{id}/shares/{account_id}`, `DELETE /playlists/{id}/shares/{account_id}` | Share your playlist with someone (`{"can_edit"}`), or stop. Someone it is shared with can delete their own share, to stop seeing it. Refusals answer 403 with the code `not_allowed`. |
| `POST /playlists/{id}/copy` | Make your own copy of a playlist you can see. Body: `{"name"}`, optional. |
| `POST /playlists/{id}/tracks/{entry_id}/move` | Move one entry. Body: `{"position"}`, counted from zero. |
| `GET /collections`, `POST /collections` | The collections you can see, yours by name, then those shared with you; make one (`{"name"}`, 409 `collection_exists` for one of yours of that name). Each is `{"id", "name", "owner", "is_owner", "can_edit", "everyone", "people", "album_count", "playlist_count", "album_ids", "playlist_ids", "covers"}`: `everyone` is what everyone may do (`"none"`, `"listen"` or `"change"`), `people` how many have a level of their own other than none, the counts, IDs and `covers` of only what you can see, the covers of its first four items as playlists' are (an album's own, a playlist's first). See Sharing collections. |
| `GET /collections/{id}` | One collection with its `items` in order, each `{"id", "added_at"}` and either an `album` (as `GET /me/albums` lists one, without `added_at`) or a `playlist` (as `GET /playlists` lists one). A playlist you see only for its being in a collection says `"through_collection": true`; it opens with `GET /playlists/{id}`, is not among yours, and has no share of yours to delete. Playlists you may not listen to are left out. |
| `PATCH /collections/{id}`, `DELETE /collections/{id}` | Rename your collection or change what everyone may do with it (`{"name", "everyone"}`, either); delete it, leaving what was in it as it was. Owner only: 403 `not_allowed`. |
| `POST /collections/{id}/items` | Put an album or a playlist you can see at the end: `{"album_id"}` or `{"playlist_id"}`. Answers `{"id"}`, the item's. One already in it stays where it is; a playlist's owner putting it in again makes it theirs to share by the collection. Needs `change`. An album in a collection is kept on the server, with its audio, as one in a library is. |
| `DELETE /collections/{id}/items/{item_id}`, `POST /collections/{id}/items/{item_id}/move` | Take an item out; move it (`{"index"}`, counted from zero among everything in it). Need `change`. |
| `GET /collections/{id}/shares` | Who may do what with your collection: `{"everyone", "people": [{"account_id", "username", "level"}]}`, `people` being those with a level of their own. Owner only. |
| `PUT /collections/{id}/shares/{account_id}`, `DELETE /collections/{id}/shares/{account_id}` | Give someone a level of their own (`{"level"}`), or take it away, leaving them everyone's. Owner only, but anyone may set their own to `"none"`, to stop seeing a collection shared with them. |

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

#### Songs from YouTube Music

MusicBrainz lacks much: game soundtracks, songs only their artist has put
up. So where the server can read links (see Adding from a link) and asks
YouTube Music directly, a song search also asks YouTube Music, at the same
time, for its songs and its videos, and offers up to eight that MusicBrainz
did not find. YouTube Music lists the same song many times over, under
names made for videos, so what it says is tidied first:

- **Names are cleaned.** What says what an upload is rather than what the
  song is called goes: "(Official Video)", "[HD]", "| Lyrics", "out now".
  "Artist - Song" and "Artist // Song" give up their artist, "Game OST #01
  - Song" and "Song - Game (OST)" their game, and a channel's name gives its
  artist: "Radiohead - Topic", "RadioheadVEVO" and "Radiohead Official" are
  all Radiohead. Brackets that say something about the song, "(Live)" or
  "(feat. Someone)", stay, and artists listed twice are listed once.
- **Each song is offered once.** Songs are told apart by artist and title,
  compared in lower case, without accents or featured artists. A video's
  channel is often not the artist, so a video of the same title and length
  as another result is the same song, whoever put it up. Of the same song
  twice, the song as released wins over a video of it. A different
  take, live, a remix, acoustic, sped up, is a different song.
- **What MusicBrainz found is left out**: the same title by the same artist
  within ten seconds of the same length, or a video of the same title and
  length by anyone. Its own result has the album.
- **Ranking is by** how many of the words asked for the song's title,
  artist and album have (more than half of them, with at least one in the
  title, or it is not offered at all), then a title that is exactly the
  words, a song as released over a video, and how often it has been played.
  Takes rarely meant, sped up, slowed, nightcore, karaoke, an hour on loop,
  are pushed down unless the search names them, as are uploads over a
  quarter of an hour (unless it asks for a "full" album, an "OST" or a
  "mix") and under thirty seconds.

So "bookworm DEMISE", which MusicBrainz knows nothing of, offers DEMISE by
bookworm once, from its album A New Beginning, rather than its song, its
video and its lyric video.

#### Albums and playlists from YouTube Music

An album search asks YouTube Music for its albums, singles and EPs too, at
the same time and on the same terms as a song search, and offers up to
eight. That finds what MusicBrainz has not got, and what it names
otherwise, such as a soundtrack MusicBrainz has only by its Japanese name.

- **What MusicBrainz found is left out**: the same title by the same artist.
  The same album twice is offered once.
- **What YouTube Music plays only for its Premium members is left out**,
  albums and playlists alike: its search says so, and neither YouTube Music
  nor yt-dlp gives the server any of it. Studio Ghibli's soundtracks are
  such, Joe Hisaishi's The Wind Rises Soundtrack among them.
- **YouTube Music's order mostly stands**, as it knows what is listened to,
  with more than half the words asked for in the title or the artist (one
  in the title) or the album is not offered. An album comes before a single
  sharing its words, and takes rarely meant, nightcore, sped up, karaoke,
  go to the end.

Playlists are searched for on their own (`GET /metadata/playlists`), only
when asked for, as anyone may make one and most of what YouTube Music
offers is not what was meant. Both YouTube Music's own playlists and those
people made are asked for, and up to twenty offered:

- **Only those named for the search**: more than half its words in the
  title or the maker's name, one in the title. Playlists of a film rather
  than its music, named "full movie", "dubbed", "explained", "trailer",
  "reaction" or "episode", are left out unless the search says the same.
- **Ranking is by** how many of the words it has, then YouTube Music's
  order, YouTube Music's own before people's, and how often it has been
  played.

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
A song stays, without audio, if it is someone's favorite, in a playlist or
played; a scan never touches songs that stream from a link or YouTube Music.
Hidden files and folders are ignored. What is kept, and for how long, is set
out in docs/persistence.md.

### Sources of audio

Administrators choose, in the app's Administration, which sources of audio are
enabled and in what order they are asked, and set up each source's
addresses and keys. The server starts using a change at once.

Sources work in one of two queues, so a slow one never holds up a quick
one:

- **Fill** sources answer within seconds and fill in audio for tracks that
  have none. YouTube Music is one.
- **Upgrade** sources may take hours, and are asked for better audio than a
  track has.

What the server runs as a program is only ever set by environment variable
(`MODULO_YTDLP`, `MODULO_FFMPEG`), never from the app, so a stolen
administrator's token cannot make the server run something else. The YouTube
Music source is enabled until an administrator turns it off, and can only
be used with `MODULO_YTDLP` set.

### Soulseek

The Soulseek source works through [slskd](https://github.com/slskd/slskd),
a Soulseek client that runs separately, signed in with its own Soulseek
account and sharing its own files, as the Soulseek network expects of
everyone. It is an upgrade source, off until an administrator sets it up
with:

- slskd's address, such as `http://localhost:5030`;
- an API key from slskd's configuration (`web.authentication.api_keys`).
  `role: ReadWrite` is enough: the server only searches, downloads and asks
  slskd whether it is signed in, none of which slskd keeps for
  Administrator keys;
- slskd's downloads folder as the server sees it, which must be readable by
  the server: on the same machine, or a shared or mounted folder;
- optionally, how long a download may go with nothing arriving from
  whoever shares it before it is given up (an hour by default);
- optionally, how many people are downloaded from at once (4 by default, at
  most 10);
- optionally, how many files it asks slskd for at once: 1 (the default) or
  2.

For a track on an album, the server searches Soulseek for the artist and
album, and takes from each folder found the audio file whose name has every
word of the track's title (the shortest such name, so not "Victory
(Reprise)" for "Victory"). What that search found serves the album's other
tracks for ten minutes, so an album upgraded together is searched for once,
and while it is under way the other tracks wait for it. A track none of
those folders has, or one on no album, is searched for by artist and title.
A search goes on until peers have been quiet for 15 seconds, and is stopped
after 25 if they keep answering; the server reads what it found once slskd
has saved it, and ranks the audio files offered: lossless first, then by bit
depth, sample rate and bitrate, then people with a free upload slot, a short
queue and a fast connection. It asks slskd to download its choice, waits
for it, and copies the finished file out of slskd's folder; slskd keeps its
copy and goes on sharing it. A download slskd already has, as after the
server restarted, is waited for rather than asked for again. The file is
only looked for inside slskd's folder, by its name and size, and is thrown
away unless it is audio the server can read. slskd says a download is done
before it has moved the file out of its incomplete folder, a copy that takes
a few seconds when the two folders are separate mounts, so the server keeps
looking for up to two minutes, and takes the file once it is whole and has
stopped changing.

slskd starts one search at a time and takes two requests to queue a
download at a time, for everyone using it, and turns away more (HTTP 429)
rather than have them wait. So the server starts its searches one at a
time, and asks for one file at a time unless the administrator says two;
1 leaves room for someone queuing from slskd's own page, and 2 gets past
someone slow to answer. A request slskd turns away as busy all the same is
sent again every three seconds for up to a minute. Once queued, downloads
run side by side.

Someone sharing on Soulseek sends one file at a time to each person, and
queues the rest. So the tracks of an album are spread over the people who
share a copy as good (as many as the server downloads from at once), each
track waiting in one person's queue, rather than all wait for one person.
A download is given up once nothing has arrived from that person for the
time limit: waiting behind another of the server's files they are sending
does not count.

The server's tests check this against stand-ins for slskd's API, written
from its documentation and its source (version 0.26.2).

### Prowlarr and qBittorrent

The Prowlarr source finds torrents through
[Prowlarr](https://prowlarr.com) and downloads them with
[qBittorrent](https://www.qbittorrent.org). It is an upgrade source, off
until an administrator sets it up with Prowlarr's address and API key,
qBittorrent's Web UI address, username and password, qBittorrent's
downloads folder as the server sees it, and optionally how long a torrent
may go with nothing of it arriving (three hours by default) and how many
torrents download at once (2 by default, at most 10).

A torrent is usually a whole album, so for a track the server asks Prowlarr
for the artist and the album the track is best known from, in the Audio
categories. It leaves out Usenet results, torrents nobody seeds, and titles
that name no audio format, and ranks the rest by what their titles say:
FLAC or ALAC first, then 24-bit and higher sample rates, then MP3 bitrate,
then the number of seeders.

The chosen torrent is added to qBittorrent under the category `modulo`,
with every file turned off except the track's, which is the audio file whose
name has every word of the track's title. Once that file is complete it is
copied out of qBittorrent's folder, waiting up to a few minutes for it to
be whole there if qBittorrent is still moving or renaming it. The torrent
stays in qBittorrent and
seeds under qBittorrent's own rules; give the `modulo` category a ratio or
time limit there if it should not seed for ever. When another track of the
same album is wanted later, that file of the same torrent is turned on. A
download is given up, but left in qBittorrent, once nothing of its torrent
has arrived for the time limit.

Prowlarr's links may lead to a `.torrent` file or to a magnet link; either
works. The server's tests check all this against stand-ins for both
programs' APIs written from their documentation; it has not been run
against real ones yet.

### Recommendations

Recommendations, which the app's Home shows, are in these sections, each
left out when it has nothing:

- **Jump back in:** the albums you played most lately.
- **New from artists you follow:** what the artists you follow (from their
  pages) released in the last 90 days, newest first. Only releases with a
  day of release count: a year alone could be any time in it.
- **More from artists you play:** albums of theirs in the library that you
  have not played.
- **Others here are playing:** albums other people on the server have played
  in the last month and you have not. An album only shows once at least two
  other people have played it, so it never gives away what one particular
  person listens to.
- **Artists like ...:** for your three most-played artists, artists like
  them according to [ListenBrainz](https://listenbrainz.org), with albums of
  theirs from the library, or their best-known studio albums from
  MusicBrainz to add.
- **Artists you might like:** artists like the ones you play, best match
  first, that are not in your library already.

"Your artists" are the ones you listen to most: your plays over the last 90
days, recent ones counting for more (a play a month ago counts half as much
as one today), and your favorites, each counting as three plays.

Some sections need things the server fetches in the background, when the
server starts and then every ten minutes, at most 20 MusicBrainz lookups a
round as its pace allows: artists like those played here, from
ListenBrainz, and their albums, from MusicBrainz, both kept for a week; and
what followed artists have released in the last year, from MusicBrainz,
fetched again daily. Only artists' MusicBrainz IDs are sent to ListenBrainz,
never anything about who listens.
The similar-artists data comes from ListenBrainz Labs, which is not an
officially documented API; if it stops answering, that kind of
recommendation is simply left out.

### Radio

`POST /api/v1/radio` gives the next songs of a station built around a
song, an album, an artist, a playlist, or what was just played, a batch
at a time, leaving out what the app says is queued or played already, and
what the person played in the last three hours. The songs come from:

- ListenBrainz's artist radio (`/1/lb-radio/artist`): songs by the seed's
  artists, at most three, and by artists like them, among the better known
  of each artist's songs. Live takes, remixes, demos and recordings of
  concerts are left out by their titles and releases. What each song is,
  ListenBrainz says too (`/1/metadata/recording`), in one request, so
  starting one asks MusicBrainz nothing. ListenBrainz picks the artists
  like an artist afresh each time it is asked, so the server asks again
  for each batch, using an answer again only within ten minutes and while
  most of its songs are still unheard. An older answer, up to six hours
  old, serves while ListenBrainz cannot be reached. Once a station has
  queued a few dozen songs it reaches further: to artists less like the
  seed's, and to their less known songs.
- The person's own library: songs on albums in it, and favorites, by the
  same artists and artists like them, about one song in three. Never
  anyone else's.

No artist plays twice running, or more than their share of a batch. A song the
catalog has comes as it is there; one it has not comes to stream (where
the server can stream), and joins the catalog as a song on its own when it
starts to play. Nothing is added to anyone's library. Only artists' and
recordings' MusicBrainz IDs are sent to ListenBrainz. Its other radio
endpoints now want an account's token, and are not used. If ListenBrainz
cannot be reached, radio plays from the library alone, and says so when
that finds nothing.

The server keeps its own copy of a song it streams, except one radio
plays (`?radio=true` on the stream), which it keeps only if someone has it
among their favorites or on an album in their library. Hearting a song
that has no copy has the server fetch one.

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

A fetch is asked for per album or per playlist and worked through in the
background, one track at a time, about ten seconds each. For each track the server:

1. Searches YouTube Music's songs for the artist and title, and looks at the
   first four results. The search is asked of YouTube Music directly (see
   below), and of yt-dlp if that fails.
2. Takes one that is as long as the track, to within four seconds or two
   percent, preferring one whose title has all the words of the track's.
   That is what tells the album recording from a live version or an edit. A
   track whose length the catalog does not know must match by title.
3. Where no song fits both ways, looks at the first eight of YouTube
   Music's videos too: much music, game soundtracks among it, is there
   only as uploads. Anyone can upload a video, so one must fit more
   closely than a song: as long as the track, with all the words of its
   title, no other take ("Piano Cover", "Extended", "sped up") unless the
   track or its album is one or the artist's own channel put it up, and
   something besides the title that says it is this song, the artist's
   name or a word of the album's, in its title or its channel's name. So "Katawa
   Shoujo OST - Lullaby of Open Eyes" stands for the song on "Katawa Shoujo
   Enigmatic Box of Sound". A video that fits comes before a song that fits
   only by length. The track needs a known length for this.
4. Fetches its best audio as it is, usually Opus at around 130 kbps, without
   re-encoding, into `audio/youtube/` under the data folder, and records it
   as a rendition. From then on the track plays like any other.

A track that nothing matches, or that could not be fetched, is marked failed
with the reason, and is tried again the next time the album is asked for.
Requests survive a restart of the server.

Not there yet: choosing a different YouTube match by hand.

### Adding from a link

A link to a song, an album or a playlist on YouTube, YouTube Music, Bandcamp
or SoundCloud can be added as it is, for music MusicBrainz has not got. Only
links to those sites are read: yt-dlp would follow any address, and the
server must not be made to visit others, such as the machines beside it.
This needs yt-dlp (see Fetching audio).

The server has yt-dlp list what the page has, without downloading
anything, which takes two or three seconds:

- A song is added as a single of its own name, or, where YouTube Music
  names its album, on that album, with its year.
- An album or a playlist is added as an album of its songs, up to 200, in
  their order, credited to its uploader. "Album - " before a YouTube
  album's name goes. Where the quick listing leaves out the artist or
  the cover, as Bandcamp's does, the first song is read in full for them.
- Names are cleaned as YouTube Music's search results are (see Songs from
  YouTube Music).

What is added has no MusicBrainz IDs, like what the music folder brings in.
Each song remembers the page it came from, and its audio comes from there,
to be streamed or kept, rather than from a search for its name. The album's
cover is the page's own picture, fetched from the site it is on. Adding a
link again adds nothing more. A song the catalog has from the same page is
that song, as a MusicBrainz ID would say: one added on its own and then
with its album takes its place on the album rather than coming twice.

An album or playlist page added is remembered, to refresh the album from.

#### Saving a playlist

A playlist is not an album: its songs are each from somewhere else. A
playlist found in Search (or any playlist link, through
`POST /links/playlist`) is brought in song by song instead:

- A song the catalog has from the same page stays where it is, on its
  album. The rest come in each on its own, as a song from a link does, with
  its video's picture for a cover, and none joins your library.
- They are saved as a new playlist of yours, in the page's order, named as
  the page names it, or "Name (2)" and so on where you have one so named.
  A song listed twice is in it twice.
- Their audio comes from their own pages, as they play.

The same, with `"save": false`, plays a playlist without saving it.

#### Adding a share link

A share link of this server's (see Share links), pasted into Search or
"Add from a link", shows what it shares from the catalog, without yt-dlp,
read nowhere:

- An album goes into your library.
- A song can be made a favorite or put in a playlist, and its album, if it
  is on one, added to your library.
- A playlist is put among yours as if its owner had shared it with you to
  listen to, not change: it follows the owner's changes, and stays once
  the link has ended. The owner sees you among those it is shared with and
  can stop it; you can leave it. Your own, or one shared with you already,
  is left as it is.

A link works at the public address or at any address of this server's. One
that has ended says so; one that works on no server here and is not at
this server's address is taken for another server's, and said to be.

### Bringing in from another service

What a person played and kept on Spotify, Apple Music or YouTube Music can
be brought in from the export that service gives them (`/me/imports`
above). The app reads the export on the device and sends the server only
its plays and its lists, in pieces. The file itself never reaches the
server.

- **Google's Takeout writes the history as a web page** unless it is asked
  for JSON. The app reads either. The page says when in words ("Dec 10,
  2026, 8:35:47 PM EST"), which it reads in English and for zones named
  unambiguously or as `GMT+10:30`; a page in another form is refused, with
  word to export the history as JSON. Only records headed "YouTube Music"
  are plays. Ordinary YouTube's are not, though they name a video that a
  playlist holds by its ID alone.
- **Takeout's playlists are every YouTube playlist, not only those of
  music.** A video is YouTube Music's if it was played there, is among the
  library's songs, or comes from one of YouTube's own channels for an
  artist's songs ("Artist - Topic"). A playlist with no such video is left
  out, and the app says which; one with any is brought in whole. "Liked
  videos", which is everything liked on YouTube, keeps only its songs.
  "Watch later" is never brought in. An export with no history and no
  library songs has nothing to tell by, and its playlists are all kept.
- **Plays there are kept apart from plays here**, each on the song as the
  export names it, never among the plays `POST /plays` records. Nothing
  that goes by plays reads them: not what is popular here, not
  recommendations, not radio, not which audio is kept, not what holds a
  song in the catalog. Only the person's own listening statistics count
  them (see Listening statistics). A play of a song nobody can find is
  kept all the same, so the hours and days of an import are whole. The
  same play brought in twice is kept once.
- **The songs named are found in the background**, one at a time, and what
  was left undone when the server stopped is gone on with when it starts.
  MusicBrainz is asked at half the pace it may be, so that searches stay
  quick: from musicbrainz.org, a song every two seconds, which for ten
  thousand songs is about five and a half hours. For each song the catalog
  comes first (a YouTube video it already has as that very video, then a
  song of that title by that artist), then MusicBrainz, asked for the
  title and the artist each in its own field.
- **A song is taken for the one named only when it surely is.** Its title
  is the same once notes of its pressing ("Remastered 2011", "Explicit")
  are left out; it is credited to the artist named; it is the same take, a
  live version never the studio one; and it is as long, where both
  lengths are known. Nothing is guessed: a song that fails any of these
  is left unfound.
- **A song only plays name** is given its MusicBrainz recording and no
  more. The catalog gains nothing by it; it is the catalog's song whenever
  the catalog has that recording.
- **A song a list names** is to go on a playlist or among the favorites,
  where a wrong song is heard, so more must agree: where the export names
  its album, the recording must be on a release of that name, or be as
  long as the export says the song is. One found is brought into the
  catalog as a song on its own. One MusicBrainz lacks is looked for on
  YouTube Music, where the server asks it directly (see Asking YouTube
  Music directly), and taken only with the same title by the same artist.
- **YouTube Music's own lists need no finding**: each song there is a
  video, and is brought in as that video, as a song from a link is. One
  the export gives only the ID of takes its names from elsewhere in the
  export, or failing that from its page, which needs yt-dlp.
- **A list is made once the import is all here and every song of it is
  settled**, whole and in order, never half-made. A playlist gets each
  song found, added when the export says it was, and is named "Name (2)"
  where the name is taken. Liked songs become favorites, each from when
  it was liked. Saved albums go into the library as they are found.
  Artists are followed only where a song or an album found for the same
  import credits an artist of that name: a name alone is many artists'.
  What was not found is left out, and `GET /me/imports/{id}/missing`
  lists it.
- **A favorite made this way has no audio fetched for it**, as hearting a
  song does: thousands at once would hold up everything else asked for.
  It gets its copy when it is first played.
- **Bringing the same export in again makes nothing twice.** Its plays
  are kept once; a playlist an earlier import of the same service made
  from a list of that name gets only the songs it lacks, at its end.
- **Removing an import** removes its plays and its record. What it made
  is the person's own, and stays.
- An import the app began and never finished sending is taken as it is
  after a day.

### Listening statistics

The server tells each person what they have listened to: how often a
song, an album or an artist (`.../heard` above), what the last four weeks
or the last six months held (`GET /me/listening`), and, once a year is
over, a look back at it (`/me/years`). All of it is worked out from that
person's own plays, for them alone.

- **Day to day, only stretches ending today are counted.** A year is
  counted up nowhere but in its summary, so nothing seen through the year
  tells what the look back at it will say.
- **Plays brought in from another service count with plays here** (see
  Bringing in from another service). A play here is one the app recorded
  with `POST /plays`, which it does once half the song or four minutes of
  it has been heard. A play from elsewhere counts when as much of it was
  heard: half the song, by the length its export gives or else the
  catalog's, or four minutes if that is less; thirty seconds where nobody
  knows the song's length. One from an export that does not say how long
  it was heard, as YouTube Music's does not, counts.
- **One song is one song wherever it was played.** A play elsewhere is a
  play of the catalog's song when its song was brought into the catalog,
  or is the same MusicBrainz recording as one there. A song the catalog
  does not have is told by its recording, and one nobody found, by its
  title and artist as the export names them. It is counted and listed all
  the same, without a cover.
- **Time listened is everything heard**: plays, songs left before they
  counted, and plays elsewhere too short to count. A play from an export
  that does not say how long it lasted is taken to have lasted until the
  next play of that export began: at most the song's length, and where
  that is not known, four minutes. Whatever such a guess went into says
  `estimated`.
- **Days and hours are the listener's own.** Each play is put on the day
  and hour it was by the clock it was made on, from the offset from UTC
  kept with it. A play that has none, an older one or one from an export
  that gives none, goes by the offset the request gives
  (`utc_offset_min`). There are no time zones in it, only offsets: a play
  made on a trip is on the day it was there.
- **An album for each play.** The album the app said it was played as part
  of; else the album the song is on, or the album MusicBrainz says a song
  on its own comes from. For a play elsewhere of a song the catalog does
  not have, the album the export names, which has no cover.
- **A song counts toward the first artist it credits** in the lists of the
  Listening page and the year. `GET /catalog/artists/{id}/heard` counts
  every song that credits the artist anywhere.
- **A year runs from 1 December to 30 November**, by the listener's own
  days: 2027 is 1 December 2026 to 30 November 2027, and a play in December
  belongs to the next year. A year is over, and its look back ready, on its
  1 December. So the look back arrives in December and nothing is left out
  of it: a calendar year looked back at in December would be told without
  its last month. Its months are told in its own order, the December before
  first, and it has 365 days, or 366 with a 29 February in it.
- **A year can be looked back at** once it is over by the listener's clock,
  from its 1 December, and has at least 20 plays. Its summary tells the
  time listened and on how many days, with every day of the year by how
  much was heard; the longest run of days; the song played most, month by
  month; the top songs, artists and albums, and how often the top album was
  played right through; each month's time and album; the hours of the day
  and days of the week; the biggest day, stretch by stretch; what was new
  that year, and the new artist that stuck; and what the music was played
  from and on. A part the plays cannot tell is left out: what was new needs
  something played before the year's 1 December, and how it was played
  needs plays that say.
- **A year's summary is kept as made.** Until the year has been over 14
  days, through 14 December, it is worked out afresh each time, so plays
  made offline at the year's end and sent late still land in it. From 15
  December it is kept: a play sent later, or a song renamed or gone from
  the catalog, does not change what the year was. The songs in it are still
  given as the catalog has them now, so they can be played. It is made
  again only when what was brought in from another service for that year
  changes: an import with plays in the year arrives or is removed, or more
  of its songs are found. Having opened it, and the playlist made of it,
  stay through that.
- **The year's playlist** is made when asked for and once: up to 50 of the
  year's most played songs that the catalog has, in the order each was
  first played in the year. It is a playlist of the person's like any
  other, to rename, change, share or delete; after it is deleted, another
  can be made.
- **What a play was played on** is told as `phone`, `computer`, `tablet`,
  `web` or `other`, from the kind of device the app wrote on the play
  (`windows/laptop`, `web/android/phone`) or the export's name for it
  (`Android OS`, `web_player`).
- **Nothing else goes by any of this.** What is popular here,
  recommendations and radio read the plays made here alone, as before.

### Refreshing an album

Any album can be refreshed (`POST /catalog/albums/{id}/refresh`, or
Refresh in its menu): read again from wherever it came from, one or more
of these:

- **MusicBrainz**, for an album added from it: its edition is asked for
  again, and the titles, artists and track list brought up to date. A song
  added on its own, with an album of one song named after its release
  group, gets the rest of that album.
- **The music folder**, for an album with files there: those changed since
  they were last read are read again, as a scan would, without scanning the
  whole folder, so retagged files show, and a new `cover.jpg` too. A
  changed file is matched afresh, as a scan matches it. A file that has
  gone loses its audio. Refused while a scan of the folder is running.
- **A link's page**, for an album added from one: the album's page is read
  again and what it has put on this album, whatever the page now calls it.
  An album that began as one song from YouTube has no album page
  remembered; YouTube Music is asked which album that song is on, and its
  page is remembered from then on. New songs on an album in someone's
  library have their audio fetched from the page.

Its cover is looked for afresh too, wherever it came from. Refreshing adds
and updates; from MusicBrainz and links it takes nothing away that people
have made of the album: plays, favorites, playlists and kept audio stay. It answers what the album
is now, where it was read from again (`refreshed`), what could not be and
why (`problems`), and how many songs it gained (`added`); 503
`refresh_failed` when nothing it came from could be read, and 409
`nothing_to_refresh` for an album that came from nowhere it can be read
from again.

### Saving into the music folder

With `MODULO_SAVE_TO_MUSIC_DIR=on`, audio the server fetches, from any
source and for any reason, goes into the music folder instead of the data
folder, where other players and file browsers see it too:

- It is filed as `Album Artist/Album/01 Title.opus`, with the disc first on
  an album of several (`2-01 Title.opus`), or as `Artist/Title.opus` for a
  track on no album. A track on several albums is filed under one that
  someone has in their library, else a studio album over a single or a
  compilation, else the earliest. Names lose the characters Windows does not
  allow (`AC/DC` becomes `AC_DC`). A name already taken gets a number:
  `01 Title (2).opus`. The server never overwrites a file.
- It is tagged with what the catalog says: title, artist, album, album
  artist, track and disc number, release date, and MusicBrainz IDs, so a
  scan, or Picard, or another player, knows exactly what it is.
- Its rendition is a file of the music folder that remembers the server
  saved it, so a scan finds it unchanged. When better audio replaces it
  (see Upgrades), the server deletes it, and the folders it leaves empty.
  Files the server did not save are never deleted, and they alone are put in
  each new account's library.

Where the data and music folders are on different drives, the file is
copied across under a hidden name and renamed into place, so a scan never
sees half a file. If the music folder cannot take the file, as when the
server may not write there, the server keeps it in its own folder as before
and logs why. Audio fetched before the setting was turned on stays where it
is.

### Asking YouTube Music directly

yt-dlp takes a few seconds to start and answer each time it is run, and
longer while it runs more than once. So searching, and finding where a
song's audio can be read, are first asked of YouTube Music directly, over
the API its own apps use: the search as YouTube Music's website, the audio
as YouTube's visionOS app, the client yt-dlp itself uses for that today.
Each is one request of a fraction of a second, and the addresses work as
they are, for whole files. Fetching a copy is still left to yt-dlp.

YouTube changes what its clients may do without notice, so:

- A request that fails asking directly is asked of yt-dlp, that request
  only. The next is asked directly again.
- A song YouTube will not give this way, as one with an age limit, or whose
  address YouTube refused when it was read, is asked of yt-dlp for the next
  30 minutes. That song only.
- Only when YouTube refuses three times in a row, with no answer between,
  does the server ask only yt-dlp, for the next 10 minutes. A refusal is a
  check for robots, a request turned away (HTTP 403 or 429), an answer no
  longer understood, or an address refused when read. Not getting through
  at all does not count.
- `MODULO_YOUTUBE_DIRECT=off` asks only yt-dlp.

The requests carry a visitor ID that YouTube hands out with every answer,
as it does to anyone visiting signed out, and which YouTube may use to tell
the server's requests apart. No account is used.

### Streaming

Where the server can fetch from YouTube Music, it can also stream from it,
so a track it has no audio for plays all the same, as soon as it is asked
for. It finds the match the way a fetch does, asks where that video's audio
can be read, and passes the audio on to the app, `Range` requests and all,
so seeking works. It has to pass it on rather than send the app there: the
address YouTube gives only works for the machine that asked for it.

Each song is downloaded from YouTube once, whoever asks for it, into a file
under `streaming/` in the data folder:

- Every client playing it, a phone, a browser and a computer at once, is
  answered from that download as it arrives, waiting for a part it asks
  for until that part is there.
- A client that jumps more than 2 MB past what has arrived is answered
  straight from YouTube, so it does not wait for the rest.
- The download is decoded once, for the song's loudness and levels (see
  Loudness).
- When the server keeps the song, the copy kept is that download, taken
  out of its video wrapping without re-encoding, as a fetch would have it.
- It asks YouTube for 4 MB at a time, as YouTube sends a whole file asked
  for without a range at a crawl. If YouTube refuses an address part way,
  the server looks the song up again and carries on.
- The file goes once nobody has used it for ten minutes. Whatever a server
  stopped part way through leaves there is deleted when it starts again.
- Until it goes, it is what the song plays from, also once the server has
  kept its copy (below). The copy is another file, and a player fetches a
  song a part at a time: a part of the copy after a part of the download is
  noise to it, at which it gave the song up and went on to the next.

Asked directly (see above), YouTube Music finds a song and its address in
under a second. yt-dlp, when it has to be asked instead, takes about five
seconds, and longer while it is busy with other lookups or fetches. The app
waits up to 30 seconds for a track to start. So that a song starts at once:

- What was found is kept in memory until five minutes before its address
  expires, which is some hours. If YouTube refuses an address all the same,
  the server looks the track up once more.
- A song search readies its first three results in the background. Playing
  a song from a search readies the song after it on its album, and the app
  asks for the next track a little before the current one ends.
- At most three lookups run at once. Requests for a track already being
  looked up wait for that lookup rather than start another.
- A lookup that failed is remembered for two minutes, so the player
  opening a track early and again when it is reached, or the app asking
  why, get the answer at once. A failed stream answers 503 `stream_failed`
  with the reason, as "Nothing on YouTube Music matches this track."

The first time a track streams, the server also keeps a copy of it, as a
fetch would, made from the download it streamed from, with the loudness and
levels worked out from that download. The track plays from that copy once
the download has gone, ten minutes after it was last read, and at once for
whoever asks for the copy by its rendition, as a download to a device does.
Until its loudness is known it plays at the gain assumed for audio not
yet measured. A copy asked for after the download has gone, as after the
server restarts, is fetched from YouTube again, the same video.

A song played from a search is added to the catalog as a song on its own
(`POST /listen`), not with its album, using what the search found, so
without asking MusicBrainz again. The songs after it on its album are added
only as each starts to play (`GET /listen/{recording}/stream`). Songs from
YouTube Music or a link are the same (`GET /listen/link/stream`): played
from a search, an album's page or a playlist's, each comes in on its own as
it starts, and an album or playlist comes in whole only when it is added or
saved. So the catalog holds only what was played or kept (see
docs/persistence.md).

A song added on its own, from a search or the radio, remembers the album
it comes from: of the releases MusicBrainz lists it on, the official studio
album before an EP, a single, or a compilation or live album, the earliest
first. Lists of songs give it as `release_group` (`musicbrainz_id`,
`title`) where the song is on no album of the catalog, and the app shows
that album's cover and name, leading to the album. At start-up, the server
asks MusicBrainz once about songs added on their own before their albums
were remembered.

Without yt-dlp, or with YouTube Music turned off, nothing streams, and
`GET /capabilities` says so. Soulseek and torrents take too long to start to
stream from.

### Lower bitrates

A lossless file is 1.4 to 1.9 Mbit/s, more for high-resolution audio: more
than a connection through a slow upload, or a weak phone signal, carries
as it plays. Asked with `?max_kbps=` (see the API), the server sends such a
song converted to Opus, which sounds the same as lossless to nearly anyone
at 192 kbps and holds up at 96:

- Of the two bitrates it converts to, 192 and 96 kbps, a song gets the
  highest under the ceiling asked for, or 96 under that. A file no more
  than a quarter over the ceiling, or over what it would be converted to,
  is sent as it is: converting lossy audio again for so little would only
  make it worse. So YouTube Music's Opus, about 130 kbps, is converted only
  for 96.
- A song is converted whole, once, into `transcodes/` in the data folder,
  and sent from there like any file, `Range` requests and all. A song of a
  few minutes takes a second or two, and a player that opens the next song
  early finds it ready. Whoever asks for a song being converted waits for
  that conversion, up to 20 seconds; past that, or if it fails, the song is
  sent as it is, and goes on being sent so until nobody has asked for it
  for two minutes, as a player part way through one file must not be sent
  parts of another. Two songs are converted at once.
- The conversion leaves out the cover, tags and chapters a file carries: a
  cover of several megabytes comes before the sound, and the app shows the
  server's own.
- Songs streamed from a source as they come are sent as they are. Songs
  saved for offline are always as they are.
- Share links' audio plays at most at 192 kbps whatever asks, so a link
  passed around costs the server's upload no more than that; a shared
  song's download sends the file as it is.
- Conversions go a week after they were last sent, or once the audio they
  were made from has, and the least lately sent past 5 GB in all.
- It needs ffmpeg with libopus, as the Docker image's has; ffmpeg's own
  Opus encoder is too poor at these bitrates. Without it, songs are sent as
  they are whatever is asked, and the server says so once in its log.

In the app, **Streaming quality** in Settings chooses: **Auto** (the
default), **Original**, **High** (at most 192 kbps) or **Low** (at most 96).
Auto asks, song by song as each starts, for at most a third of how fast the
server's audio has been arriving, which the app measures as it fetches;
until it has measured, it asks for High. A song that waits six seconds for
more of it, once it has begun to arrive, is opened again a step lower, to
High and then Low, from where it had got to; what was arriving of it stops,
and the lower step lasts until ten minutes after the last stall. A song is
never switched part way through otherwise. In a browser Auto is High, and a
browser that cannot play Opus (Safari before 17.4) is sent songs as they
are.

### Share links

Anyone signed in can make a link to a song, an album or a playlist from its
menu in the app. Whoever has the link can listen without an account, in
any browser, and download the songs: **Download** opens a menu of the
song's own file, an MP3 at 320 kbps and an Opus file at 192, each about
as large as it says, the smaller two tagged with the song's name, artist
and album (the MP3 with its cover too) and made as they are sent. A link
lasts a day, a week or 30 days; an administrator can also make one that
does not end. On a desktop, **Share link** opens these beside the menu; on a phone
it makes a link lasting a week. The Shared links page, from the account
menu, lists your links, changes how long each lasts, and takes them back:
on a phone a link unfolds where it is, and on a desktop it has a menu, from
its "…", a click or a right click, as the app's other rows do.
Where the song playing has lyrics, **Lyrics** shows them in place of the
cover, the line sung now bright when they are timed, and any line
pressed plays the song from there; pressed again, the cover is back.
Every page names the app's icon, under `/s/_/` as all a link needs is.

A link is `/s/` and 24 random characters: 144 bits, which cannot be
guessed, and of which the server keeps only a hash, so a copy of the
database opens no link. It opens that one song, album or playlist and
nothing else: the page, its pictures, its songs' audio (with `Range`, so
seeking works) and nothing of whose link it is. It stops working, for every
request after, as soon as it ends or is taken back, when its owner's
account is disabled or deleted (disabling takes the links back for good),
when a link that does not end belongs to someone who is no longer an
administrator, and when a playlist's owner can no longer see it. Every link
that does not work shows the same page, whatever the reason. Nothing under
`/s/` may be kept by a cache on the way, such as Cloudflare's, or indexed,
and every address that asks is held to an allowance: plenty for listening,
and one guess at a link every half minute after 20 that opened nothing. A
link keeps what it shares, and its audio, as a library does (see
docs/persistence.md). A playlist's link shows the playlist as it is when
opened.

| Route | |
|---|---|
| `GET /s/{token}` | The page: a song's is its player; an album's or playlist's lists its songs above a player bar, with lock-screen controls. `?play=3` opens it with the third song ready. |
| `GET /s/{token}/embed` | A small player for other sites to frame, 152 pixels tall for a song and 352 for a list. Only this may be framed. |
| `GET /s/{token}/cover.jpg`, `/s/{token}/tracks/{track}/cover.jpg` | The cover, 1200 pixels, or 300 with `?size=small`, or 352 with `?size=card`, as wide as a Discord card; a playlist's is its first four albums' covers. |
| `GET /s/{token}/tracks/{track}/audio` | A song's audio, as `GET /catalog/tracks/{id}/stream` sends it with `?max_kbps=192`, whatever is asked: the server, not the visitor, holds shared songs to High (see Lower bitrates). `?download=1` sends it as it is and names it "Artist - Title"; with `&format=mp3` (320 kbps, with the cover) or `&format=opus` (192 kbps), converted as it is sent, two at a time, and tagged with the catalog's title, artist and album. A format the server's ffmpeg cannot make (MP3 needs libmp3lame, Opus libopus) is 404; a song whose file is not on the server yet, 503. |
| `GET /s/{token}/tracks/{track}/download` | What Download's menu says of a song: `original` (`format`, such as FLAC, and `size_bytes`) and `formats`, those the server can make of it (none while its file is not on the server), each `format`, `label`, `kbps` and about how large, `size_bytes`. |
| `GET /s/{token}/tracks/{track}/lyrics` | A shared song's lyrics as `GET /catalog/tracks/{id}/lyrics` finds them: `lines` (each `{time_ms, text}`, with `words` where known) when they are timed, `plain`, and `instrumental`, but not where they came from. 404 for a song without; 503 while they cannot be looked up, which the page asks again after a while. |
| `GET /oembed?url=...` | oEmbed for a link of this server, as JSON only (anything else 501): a `rich` answer whose `html` frames the small player. `maxwidth` and `maxheight` are kept to. A party's link has a `link` answer: "Listen party" and the cover of what plays. |

What other sites show comes from the page itself: Open Graph and Twitter's
tags, the cover's color as `theme-color`, and oEmbed. Discord draws a card
from a `discord:component-embed` the page carries: the name, who and from
where, and for a list its songs a row each, with each song's length on a
button that opens the page at that song; for a song, its cover, as wide as
the card, then Open player and Download. Discord reads only the first 3000
bytes, so a long list shows its first songs and how many more.

A listen party's link (see Listen parties) is a link like these, kept only
in memory with its party, and under the same allowance. Its page says
"Listen party" and what plays, and its card in Discord the same; neither
says whose party it is. The page keeps a live connection, which gives it
a key, and only with that key is any audio sent, once **Listen** is
pressed: the song playing, the one before it and the next two, nothing else
of the host's queue. It plays in step with the host as a device in the
party does (see Listen parties), comparing its clock with the server's over
that connection: within a millisecond or so, as near as the browser can
tell. Beside **Listen**, how loud: a slider and mute, kept
in the browser for the next party. A phone has none: its own buttons do
it, and an iPhone lets no page set it. Up to 20 listen by one link at
once; the 21st is told it is full. When the link ends, whether the host
takes it back or the party ends, pages open on it say so at once and
stop; one that could not hear it (the server restarted, say) finds out
as it connects again.

| Route | |
|---|---|
| `GET /s/{token}` | The party's page: what plays, large, and up next. |
| `GET /s/{token}/live` | A WebSocket. First `hello {key}`; then `live` whenever the host plays something else, pauses, seeks or goes away: `now` (the server's clock), `host_online`, `playing`, `position_ms` as of `position_at` (and `position_at_us`, to the microsecond, where the host's app says), and up to six `tracks` from the one playing, each `n` (its place in the queue), `id`, `title`, `artist`, `album`, `duration_ms`. `ended` when the party or its link does, then it closes with code 4000; `full` when 20 already listen (4002). Closed with 4001, it is to be opened again: whoever fell behind is let go. `clock {t}` sent to it is answered `clock {t, now, now_us}`, as on the devices' WebSocket, for the page to compare its clock with the server's; anything else sent to it is ignored. |
| `GET /s/{token}/now/audio?id={track}&g={key}` | A song of the party's as `GET /catalog/tracks/{id}/stream` sends it with `?max_kbps=192`, whatever is asked, with `Range`: 403 without a key, 404 for a song not playing now or next. |
| `GET /s/{token}/cover.jpg`, `/s/{token}/now/cover.jpg?id={track}` | The cover of what plays, or of a song playing or up next; `?size=small` as above. |
| `GET /s/{token}/now/lyrics?id={track}&g={key}` | The lyrics of a song playing or up next, as for a shared song: 403 without a key, 503 for a song not yet added. The page asks again after either, at once with a new key. |

### Upgrades

Anyone can ask for better audio for a track, or a whole album. The upgrade
sources (Soulseek, Prowlarr) are each asked what they have, and what they
offer is kept with the request so the app can show it. The server picks the
best offer that is better than the track's best audio (lossless before
lossy, then resolution, then bitrate) and, when the source says how long it
is, about as long as the track. It fetches that and checks the file itself:
if it is not as long as the track, or not better after all, it is thrown
away and the next offer is tried, up to three. If nothing is better, the
request fails and says so.

A person can also choose any of the offers themselves; that one is fetched
and kept even if the server would not have ranked it best, or it is not as
long as the track.

Asking the sources takes seconds and downloading can take hours, so the two
are done apart. Requests are searched for three at a time as soon as they
are made, so a track with nothing better hears so at once, and downloads run
side by side, as many at a time as each source is set to: a copy sitting in
someone's Soulseek queue holds up nothing else. Downloads a source does
together count as one: files of one torrent (the tracks of an album
upgraded together usually pick the same torrent, and are added to
qBittorrent once, each turning its own file on), or files one person shares
on Soulseek, where an album is spread over the people with a copy as good.
Prowlarr's answer to a search is used again for ten minutes, as each track
of an album searches for the album.

Where an upgrade has got to is its `stage`, while it waits or is under way:

| `step` | Means | With |
|---|---|---|
| `waiting` | Waiting for the sources to be asked | `ahead`: how many wait before it |
| `searching` | Asking them | `since` |
| `found` | Something better was found; waiting its turn to download | `ahead` |
| `fetching` | A source is downloading a copy | `copy`, `attempt` of `attempts` (at most three), `since`, `gives_up_at`, `transfer` |
| `checking` | Reading what arrived, and putting it in place of the old audio | `copy`, `since` |

`transfer` is what the source last said, once it has: `starting`; `queued`,
with its `place` where known and whether it waits in the sharer's queue
(`remote`, Soulseek) or the source's own (qBittorrent's queue, slskd's
slots); `metadata`, a torrent finding out what it holds; `stalled`, nobody
sharing it reachable, with `done_bytes` and `total_bytes`; or `downloading`,
with `done_bytes`, `total_bytes`, `bytes_per_second` and, for torrents,
`peers`. slskd is asked every three seconds and qBittorrent every five.
`gives_up_at` moves later each time something arrives.
These are held in memory only: after a restart an upgrade begins its step
again, from where slskd or qBittorrent left it. A torrent qBittorrent says
has an error or missing files fails that copy at once.

Whoever asked for an upgrade, or an administrator, can stop it.

Once better audio has arrived, audio fetched for the track before is deleted
along with its file. Files in the music folder are never touched. When the
server starts it also deletes fetched files that no rendition refers to any
more, such as those of tracks that left the catalog. An upgrade cut short by
a restart is taken up again with the copy it had chosen, which slskd or
qBittorrent may have half done already.

### Pictures

Albums have covers and artists have photos, fetched once by the server,
kept in the data folder's `art/` folder, and sent from there:

- **Album covers** come from the [Cover Art Archive](https://coverartarchive.org/),
  which has them for about seven albums in ten: the cover it picks for the
  album, or failing that the one of the edition the catalog has. An album
  from the music folder can also have a `cover.jpg`, `folder.jpg`,
  `front.jpg` or `album.jpg` beside its files (or `.jpeg`, `.png`), or a
  picture inside one of them. An album added from a link has the page's
  own picture. The Cover Art Archive makes them 250, 500 and 1200 pixels
  wide, and the server makes the music folder's and links' pictures the
  same sizes: one larger than the size asked for is averaged down to fit
  inside a square that wide, so thin lines survive, and kept. A video's
  thumbnail that is a square cover between plain bars is cropped to the
  cover. A picture that fits already is sent as it is.
- **Artist photos** come from Wikimedia Commons: the image of the artist's
  Wikidata entry, which MusicBrainz names, or, where that has none, the
  freely licensed picture leading the artist's Wikipedia article, as
  MusicBrainz or Wikidata links it. Many artists have an article with a
  photo and an entry without one. Photos are fetched 250, 500 or 960 pixels
  wide. Their licenses ask for their authors to be named,
  so each comes with a credit, such as "Photo: Raph_PH, CC BY 4.0, via
  Wikimedia Commons", which the app shows beside it. Requests carry the
  server's contact in the User-Agent, as Wikimedia asks (see
  Administration).

Asking is gentle: at most four requests to the Cover Art Archive and two
to Wikimedia at once, and one artist lookup waiting in MusicBrainz's queue
at a time, so photos never hold up searches for long. That there is no
picture is remembered for a month, and that a service could not be reached
for five minutes. Adding an album fetches its cover at once.

### Lyrics

Tracks' lyrics come from, in order:

1. An `.lrc` file beside the track's file in the music folder, with the same
   name: `03 Night Drive.lrc` for `03 Night Drive.flac`.
2. Lyrics in the file's own tags (`LYRICS`, `UNSYNCEDLYRICS`, ID3's
   `USLT`), timed if they are written as LRC.
3. [LRCLIB](https://lrclib.net), a free, open database of lyrics, many of
   them timed line by line, and many word by word. It is asked for the
   track by title, artist, album and length, and failing that searched by
   title and artist for a match within three seconds of the track's length,
   word-timed ones first, then line-timed. Requests carry the server's
   contact in the User-Agent, two at most at once.

Where lyrics say when each word is sung, each line carries its words with
their times, and the app lights them up as they are sung. In a file that
is enhanced LRC, a `<mm:ss.xx>` before each word
(`[00:12.00]<00:12.00>Night <00:12.40>drive`); from LRCLIB it is the
word-timed lyrics it keeps as a Lyricsfile. A line without word times is
followed line by line, as before.

Lyrics that are only "[Instrumental]", as taggers and some of LRCLIB's
write for a song without words, mark it instrumental, and in a file or
beside it, a last line saying where they were found
("Source: https://lrclib.net/api/get/…", as beets adds) is left out.

What LRCLIB says is kept in the database: lyrics for good, that there are
none for two weeks, and that it could not be reached for five minutes.
Lyrics kept before word times were are asked for again once, one track
every two seconds after the server starts, those played most lately first;
lyrics that now have word times take the place of those kept.
Lyrics in the music folder are read afresh each time, so editing an `.lrc`
file shows at once.

### Loudness

Every rendition's loudness is measured in the background, as EBU R 128
describes: its integrated loudness in LUFS and its true peak in dBTP. Each
rendition in the API carries them as `loudness_lufs` and `true_peak_dbtp`,
which are `null` until measured. The app uses them to play every track at
about the same volume.

- Measuring starts when the server starts, after each scan of the music
  folder that finds something new or changed, after each fetch, and every
  five minutes besides. It goes one file at a time and decodes all of it, so
  a large music folder takes a while the first time.
- The server decodes FLAC, ALAC, WAV, AIFF, MP3, AAC and Vorbis itself.
  Anything else, Opus from YouTube Music among it, is decoded by ffmpeg. If
  ffmpeg is missing, those renditions wait, and are measured once it is
  there.
- A file that is silent, or that nothing can decode, is not tried again
  until it changes. A changed file is measured again.
- A mono file is measured as heard from both speakers.
- In the same decode, the server works out each rendition's levels: fifty
  times a second, how loud it is in 32 bands from 40 Hz to 16 kHz, in
  decibels below full scale. A frame's value is the loudest the band got
  within it, from a few short looks, so a drum hit lands in the frame it
  sounds in at its full height. Nothing is scaled to the track: the app
  sets each band against the track's own loud passages as it draws, so
  quiet and loud recordings move alike, as they sound alike once their
  volume is evened out, while a quiet passage still looks quieter. They
  take about 95 KB for each minute of a song, 380 KB for four minutes, and
  two thirds of that on the way to a player.
- AAC files are decoded with ffmpeg where it is there: an AAC file begins
  with samples its encoder put there, which players and ffmpeg skip, and
  the server's own decoder does not, so what it measured came out 14 to
  23 ms late.
- Renditions whose levels are from the analysis before (16 bands, twenty
  times a second, scaled to the track), or that have none, are gone through
  again in the background, one at a time, which takes a while for a large
  library; `GET /library/loudness` shows how far it has got, as
  Administration does. One that someone starts to play meanwhile is
  measured first. Until a rendition's turn comes, its old levels are sent
  as they are, and the app draws from those. Apps made before the richer
  levels are sent what they read, made from the new.
- A song streamed from a source has its levels from its first play: the
  download it streams from (see Streaming) is decoded with ffmpeg once it
  has arrived, a few seconds in. They are kept in memory for the 32 songs
  streamed last. The copy the server keeps of the song is given the same
  loudness and levels, rather than decoded again.

## App

Run these from `app/`:

```bash
flutter run -d windows
```

It browses and plays what a Modulo server has, on a computer, a phone, or
in a web browser (see Web app). On first launch it asks for
the server's address and a sign-in; the address defaults to
`http://127.0.0.1:4650`, a server on the same machine. From an Android
emulator, the host machine is `http://10.0.2.2:4650`. If the address is
plain `http://` and outside the local network (anything but loopback,
private and link-local addresses, single-word and `.local` or `.lan` names,
and Tailscale), the sign-in page warns that the password would cross the
internet unencrypted.

In a window 840 wide or more, the app has a sidebar at the left: Home and
Search, then **Your library**, a list of your playlists, albums and the
artists you follow, with chips to show one kind, a filter and an order,
and what is playing marked. The library icon opens the Library's page,
folded or not. Dragging the sidebar's edge makes it 240 to 440 wide, the
edge staying under the pointer; dragged in past halfway to covers, it
folds down to covers alone, which scroll with no scroll bar, and back out
it unfolds, as the chevron beside Your library does. It folds itself below
1000; the app remembers its width and whether it is folded. The page is
beside it, and the player bar along the foot. Narrower, on a phone, there
are three tabs at the foot (Home, Search, Library) with the mini player
above them.
Where a phone has the system's buttons for back, home and recent apps
along its foot, they sit on the app's own background rather than on a
strip of their own.

The round button with your initial, at the top right of the page in a
window and at the top of Home, Search and the Library on a phone, opens
**Settings**, for administrators **Administration** too, or signs you out.
Settings, in cards: the account (its password can be changed, which signs
it out on every other device), the server, with a way to Administration
for administrators, how loud tracks play and what moves with the music in
the players, and what is saved on the device. On a computer it also lists
the keyboard shortcuts.

The app keeps the sign-in token, never the password. On Windows, macOS and
Linux the token goes into the system's credential store (Credential Manager,
Keychain, Secret Service) through the Rust bridge. On iOS it goes into the
Keychain too, readable from the first unlock after the phone starts, and
never into a backup; if the Keychain refuses it, as it may for an app run
inside LiveContainer, it goes into the app's own preferences instead, so
the sign-in still lasts. On Android it goes into the app's private storage,
which other apps cannot read and which is excluded from backups.

### Installing a release

Each release on GitHub carries the apps; docs/releasing.md lists its files.
The iOS and macOS apps are in releases made since the repository became
public.

**iPhone and iPad.** Modulo is not on the App Store: SideStore installs it,
signed with your own Apple ID. It needs iOS 15 or later.

1. Install SideStore on the phone, as [its site](https://sidestore.io)
   explains.
2. In SideStore's Sources, add
   `https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json`,
   and install Modulo from it. SideStore offers each new release there as
   an update. (Or download `Modulo-<version>-ios.ipa` from a release and
   open it in SideStore.)
3. The first time Modulo reaches a server on your network, iOS asks
   whether it may find devices on the local network. Allow it, or a server
   at a local address can't be reached.

With a free Apple ID, an app SideStore signs works for 7 days, and SideStore
must refresh it before then: in the background, or with Refresh All. An app
left past that won't open until it is refreshed; what it saved stays. A
free Apple ID signs at most 3 apps at a time, SideStore itself among them.
A paid developer account signs for a year.

**In LiveContainer.** LiveContainer, often installed through SideStore,
runs unsigned apps inside itself, so they need no app ID or signing of
their own. Modulo should run there from the same `.ipa`, or from the
SideStore source added in LiveContainer, though no one has tried it yet.
The app has no extensions and asks for no entitlements, which LiveContainer
would not pass on. Background playback and plain `http://` rely on
LiveContainer's own settings instead. They allow playing in the background
and `http://` on the local network, but with local networking allowed, iOS
ignores the setting that would allow it anywhere: reach a server by its
domain name over `https://` there.

**Mac.** Download `Modulo-<version>-macos.zip`, open it, and move Modulo to
Applications. It runs on macOS 12 or later, natively on Apple silicon and
Intel. It is signed ad hoc, not by a developer Apple knows, so macOS stops
it the first time, and again for each new version:

- On macOS 15 and later, open it and choose Done in the warning. Then in
  System Settings → Privacy & Security, choose Open Anyway beside the
  message about Modulo, and confirm with your password.
- On macOS 14 and earlier, Control-click it in Applications, choose Open,
  and Open again.
- Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/Modulo.app`

Each new version also asks once whether it may use the sign-in kept in the
Keychain: enter your Mac's password and choose Always Allow.

### Administration

Only administrators are offered it, in the account menu and in Settings,
and the server refuses its requests from anyone else. It is cards: in one
column on a phone, in two in a wide window.

- **Needs attention**, at the top, only while something is wrong: yt-dlp
  missing while YouTube Music is on, ffmpeg not running, YouTube Music
  resting, a scan that stopped early, a disk with less than 5 GB free, or
  no contact set.
- **Server:** its version and how long it has run, the versions of yt-dlp
  and ffmpeg with a way to check again, and how YouTube Music is doing
  when asked directly. It rests separately for streams and for searches,
  so it is said for each, with until when.
- **Library:** how many albums and songs there are and how many have
  audio, the last scan of the music folder with the files it could not
  read, **Scan now**, and how far loudness and levels have got.
- **Fetches and upgrades:** how many wait and are under way in each queue,
  and the songs that failed lately, by title and artist, with why.
  **A failed song can be one someone streamed or favorited**: it is named
  all the same, though never who. Keys and passwords are taken out of the
  reasons.
- **Storage:** what the music, fetched audio, pictures, songs being
  streamed and database take, and how full their disks are.
- **Cache:** how much audio of songs nobody saved the server keeps, against
  the room it may take, and four limits stepped in place: how long a
  streamed song is kept after it last played (6 hours), how long one played
  three times or more in a month is (30 days), and the room for streamed
  songs (20 GB) and for pictures nothing saved needs (2 GB). Every hour the
  server lets go of what is past them, of albums and songs nobody saved or
  played, whole albums at a time, of upgrades and fetches ended a month
  ago, and of sign-ins unused for half a year; what is saved is never let
  go. See docs/persistence.md.
- **Accounts:** add one, and from the menu beside anyone's but your own,
  make them an administrator or no longer, disable or enable the account,
  reset its password (which lets you sign in as them and see what is
  private to them), or delete it.
- **Where audio comes from:** the sources, switched on and off, set up,
  tried, and dragged into the order they are asked in.
- **Where metadata comes from:** MusicBrainz, the Cover Art Archive,
  Wikimedia, ListenBrainz Labs (similar artists), ListenBrainz (radio) and
  LRCLIB, each with what it gives and where it answers. Any but
  MusicBrainz can be switched off: the Cover Art Archive and Wikimedia
  then show only the covers and photos already kept, radio plays from the
  library and lyrics come only from the music folder. Each can be pointed
  at a mirror of your own, and tried there. MusicBrainz is the one most
  worth it: musicbrainz.org takes a request a second from each server, and
  a search takes several, so a mirror can be asked as many times a second
  as it can take. Left empty, an address is what the environment variable
  says, or the service's own.
- **Contact:** a web or email address where whoever runs the server can
  be reached. It is sent, in the User-Agent of every request, to
  MusicBrainz, the Cover Art Archive, Wikimedia, ListenBrainz and LRCLIB,
  and to nobody else: they ask every client for one, so that they can get
  in touch about a server that misbehaves rather than block it, and
  MusicBrainz may slow down a server that names nobody. One set here is
  sent from the next request on, with no restart, and kept. Empty, what
  `MODULO_CONTACT` says is sent, and the card says that is where it comes
  from. It starts empty.

While it is on screen it asks the server how it is every five seconds, and
for the rest every minute. Under another page, in another section or with
the app out of sight, it asks nothing. The app learns of being made an
administrator, or no longer one, when it starts, comes back to the front
or opens the account menu.

### How it looks

The app is dark, always, so that covers carry the color. An album's,
artist's or playlist's page takes its color from the cover or photo,
fading down from behind it; so do the player and, on a phone, the mini
player. The color is worked out once from a small copy of the picture and
kept on the device, so it shows at once next time, offline too. Text is
set in Figtree, bundled with the app (under the SIL Open Font License, in
`app/assets/fonts/`), and is readable, at 4.5 to 1 or more, on every color
a cover can give.

While something loads, gray shapes stand where it will be, shaped like
rows, covers or lines of lyrics. A page with nothing on it says what would
be there and, where it can, offers the way to it: an empty library has a
**Find music** button, and a filter that matches nothing a button that
clears it. Where the system asks for less movement, nothing moves that
need not: the bars by the playing track, the light passing over what loads,
and what moves with the music in the players, which is not drawn at all.

What is playing is marked the same wherever it shows: three bars that
bounce while it plays and the pause sign while it is paused, by its row in
a list (on its cover, for a row with one), and on the cover of the album or
playlist it plays from in the sidebar, folded or not.

Everything fits a phone 360 wide with text 1.3 times its usual size, and
every button that is only an icon says what it does when pointed at, and
to screen readers.

On Windows the app draws the window's title bar itself, as part of the
page rather than a strip above it: the panels reach the top of the window,
the minimize, maximize and close buttons are round, like the app's own, in
the top row of the panel at the top right (or of the full player), and the
account button moves to the top of the sidebar, by the app's name. Each
side panel is hidden from the start of its heading, so the only cross in
the corner is the window's. The gaps around the panels and the empty parts
of their top rows move the window as the system's caption would (drag
them, snap the window to an edge, double-click to maximize, right-click
for the window's menu). Maximized, the buttons reach the top of the screen
and the close button its corner. Over signing in, and a phone's layout in
a narrow window, a plain strip along the top holds the buttons instead.
The runner (`app/windows/runner/window_frame.cpp`) takes the system's
caption away only once the app asks, so a runner built before it keeps
the system's title bar. On macOS and Linux the system draws the title bar
as before, and the account stays over the page's corner. The window can
be made no smaller than 360 by 560.

### Covers

Albums show their covers wherever they appear: the library, search
results, Home, the album's own page (large), favorites and playlists,
and the player. The app keeps the pictures it has shown on the device, up
to about 300 MB (50 MB in a web browser, which holds them in memory),
dropping those not shown for longest, so they show offline too.
Downloading an album keeps its cover for good, beside its audio, until the
download is removed.

### Keyboard

On a computer, these work anywhere in the app, over the full player too:

| Keys | What they do |
|---|---|
| Space | Play or pause |
| Ctrl+K | Search your library, over the page; again to close |
| Ctrl+F | Go to Search, ready to type |
| Alt+← | Back a page, or close the full player |
| Ctrl+←, Ctrl+→ | The previous or the next track |
| Esc | Close the full player |

And in the full player, in a window:

| Keys | What they do |
|---|---|
| F11 | Over the whole screen, and back into the window, as Esc is (on Windows and Linux) |
| L, Q, D | The lyrics, what is up next, and the devices: on or off |
| ←, → | Five seconds back, or on |
| ↓, ↑ | Quieter, or louder |

On a Mac, ⌘ takes the place of Ctrl, and ⌘[ also goes back. None of them
takes a key from a text field with the cursor in it, and Space still
presses whatever Tab has moved to, which is ringed if it is a button and
lit up if it is a row or a cover.

### The player and the queue

The bar at the foot of the window has what is playing at its left, with
its heart; shuffle, previous, play, next and repeat, over the seek bar, in
the middle; and at its right, buttons for the panels beside the page
(**Lyrics**; **Up next**; the **Listen party**, where there is room; and **Devices**),
the volume, and the full-screen player. Several panels can be open at
once: they stack in one column, in the order of their buttons. Devices
and the listen party keep the height they need, and Lyrics and Up next
share the rest; drag the gap between those two to give one more of it.
Which are open, and how they share, is kept for next time. Resting the pointer on the seek
bar shows, over it, the time there and the line of lyrics being sung then
(the time alone where none is: before the first line, between lines and
after the last, and without timed lyrics), following the pointer until it
leaves; a click plays from that moment, and dragging it shows where it is
dragged to. On a
phone, the mini
player has the cover, the title, the heart and play, with how far along it
is along its foot, and with other devices to play on, **Devices** (which on
a screen narrower than 360 takes the heart's place); tapping it anywhere
else opens the player, which the
mini player grows into: its card to fill the screen, its cover into the
large one with the title and artist staying beside it as it grows, and
then, as the rest fades in around them, the title and artist going under
the cover where the player has them. Dragged up, the mini player grows
with the finger, as far as the finger takes it, up or back down; let go,
it goes on to where it was heading, or the way it was flicked. Swiped
sideways, it goes on to the next track or back to the one before.

Something moves with the music wherever it plays from: behind the mini
player, behind the bar along the foot of a window, under the cover in the
phone's full player, and along the foot of the full player in a window.
**Visualizer** in Settings turns it off, and chooses its look:

- **Bars**: each band its own bar, bass at the left, up at once and
  falling as if dropped. Under the phone's cover they are a row of pills
  that open about their middle, and at rest a row of dots. Along the foot
  of the full player in a window, as behind the bar, the bass is in the
  middle; every bar there has the same height to rise through, is brighter
  the higher it reaches, and leaves a marker floating at its peak.
- **Ridges**: the song's next two seconds as ridges, one behind another,
  coming nearer as their time comes; the one in front is what sounds now.

Behind the mini player and the bar, where names are over it, it is drawn
in a deeper shade of the cover's color, never a lighter one, so the names
stay as readable as anywhere, with light along the foot, under the names,
that swells on a kick. It moves only while something plays, settles when
it pauses, and goes with the card as it grows into the player. Under the
phone's cover it has what room there is to spare, the cover moving up for
it; on a phone too short to spare any, it is not drawn there.

The levels it follows come from the server (see Loudness): for a song
played from the server's own copy, its file's, worked out in the
background; for one streamed from a source, the stream's, a few seconds
into its first play; and for a song saved on the device, the copy saved
with it, so it moves offline too. Levels saved from a server made before
the richer ones are drawn from as they are, and replaced once the server
has richer ones. Between the player's reports of where it is, the app
works out the position itself, so it moves smoothly, at the screen's own
rate.

In a window, the full player fills it, over the cover blurred: the cover,
large, with the title, the artist and album under it (each opening its
page, the player making way; a right click on them has the track's menu),
and the lyrics beside it, set large, a line of them played from when it is
pressed, which the pointer over it says. At the right, for as long as one
is asked for, is what is up next, or the devices or the listen party: a
column set large, as the lyrics are, on the backdrop itself with nothing
drawn around it, larger and wider in a larger window, and fading at its
foot. Its heading names it, and for what is up next says how many songs
and minutes wait, with **Clear** beside it; a song there is its cover and
names until the pointer is on it, and then has what takes it out and what
it is dragged by. A party's code is the largest thing in its column, and
those in it are their pictures in a row, names under them. What moves with
the music has a band of its own along the foot, which the cover, its names,
the lyrics and the column at the right all keep above, and it stays within
it. At rest
there is nothing else but a line along the foot for how far the song is,
and what plays next, with its cover. One line of controls comes with the
pointer, or a key, and goes three seconds after it rests, with the pointer
and the window's own buttons; it stays while the pointer is on it or the
keyboard's focus in it. It is in three: at its start, under the track's
names, what is done with the track (the heart, "Add to playlist" and its
menu); apart from that, playing, with the seek bar and, in a wider window,
shuffle and repeat; and at its end the player's own, the buttons that turn
the lyrics and the column on and off (as L, Q and D do), the volume, and
the one that closes the player, as the arrow at the top left and Esc do.
Whatever is lit in it is lit in the cover's color. The cover takes the room of what is
off, and a song with no lyrics has the cover in the middle, its lyrics
button saying why. Whether the lyrics show is kept for next time. In a
window too narrow for both, the column has the lyrics' room. On Windows
and Linux, F11 has it over the whole screen, with nothing of the window,
the taskbar or the desktop's panels around it; F11 or Esc brings the window
back where it was, the player still in it, and closing the player does
too. On a phone, it says
what it is playing from and
takes the cover's color; the cover is swiped sideways to go on a track or
back one, the next cover coming with the finger; the title and heart, seek
bar and controls are under it, and while a finger drags the seek bar the
lyrics come into the cover's place, following it (**Lyrics while
seeking** in Settings turns that off); and the **Listen party**, **Devices**,
**Lyrics** and **Up next** buttons at the foot, by the thumb, each show
theirs in the cover's place, the rest of the player folding under it to
make the room: the track's names on a line, play and next, and a line
for how far along it is, with the buttons still at the foot. Dragged down, anywhere that does not scroll, it goes back into the
mini player the way it came, with the finger, as the button at its top
left and the system's back do; Android's back gesture shows it on its way
before it is let go. A finger can catch it while it is still on its way up
or down, and take it the other way. With the system set to reduce motion
it fades in and out where it is instead, and the gestures still open and
close it.

The queue:

- **Now playing**, then **Up next**: everything after it, in order. Drag a
  track by its handle to move it, swipe it away or press its ✕ to take it
  out, tap it to play it now, or **Clear** the lot.
- **Shuffle up next** puts what comes after the current track in a random
  order; pressed again, back in the order it was, with anything added
  meanwhile after it.
- **Repeat** goes from off, to everything (from the last track back to the
  first), to this track, and stays as set from one album to the next.
- **Lyrics**, beside Up next. Timed lyrics follow the song in large type,
  the line being sung bright and the rest dimmed, and tapping a line plays
  from it. Where it is known when each word is sung, the line's words light
  up one by one as they are (at once where the system asks for less
  movement);
  scrolling by hand leaves them where they are for a few seconds. Lyrics
  without times are shown as they are. Each says where it came from (see
  Lyrics, under the server). Lyrics once shown are kept on the device, and
  downloading an album keeps the lyrics of each of its tracks, so they show
  offline.

**Start radio**, in the menu of a song, an album, an artist or a playlist,
and of what is playing in the full player (a song found by a search has it
on a right click or a long press), plays it, or what is in it, and then
songs like it, more coming as the queue runs low. The player says it plays
from radio, and the queue says what the station is based on, with a button
that stops it; what it queued stays. Songs added to the queue while it
plays go in before radio's. With **Keep playing similar music** on in
Settings, as it is unless turned off, songs like the last few played
follow once the queue is done, unless repeating. Radio needs the server.

The menu of a track, and of an album (on its cover, in its row, or on its
page), has **Play next**, which puts it right after what is playing, and
**Add to queue**, which puts it at the end. With nothing playing, either
starts it. What cannot be played now, such as a track that is not on the
device while offline, is left out, and if that is all of it, a message says
so.

### Playing on other devices

Every device signed in as you tells the server what it plays, and hears
what your other devices play. **Devices** is by the volume in the player
bar, at the foot of the full player on a phone (and on the mini player
while it controls another device), and in the account menu. The devices are part of the player, and nothing opens
over it to show them: in a window they are a panel beside the page, like
Up next and Lyrics, or the column of the full-screen player where the window
is too narrow for the one beside the page; on a phone they show in the full
player, in the
cover's place, at its foot where a thumb reaches them, and the mini
player's button opens the player on them. What is chosen happens with the
list still there, which shows it happening.

Each device is a row: its name, and what it plays, with bars that move
while it does. This device is first, then the others that are on, by name,
then those that are off but have something to carry on with ("The Tourist ·
2 hours ago"). At the end of a row is what tapping it does, and beside
that, in a word or two, the other thing it offers, which says the rest
when pointed at.

- **Move to it**: tapping a device moves the music to it, from where it
  is, and the player becomes its remote. The music plays on where it was
  until it has played for a second on the other device, and only then
  pauses there; the other device starts at the very moment of the song
  heard where it was, and keeps in step with it until then, so nothing is
  heard twice or missed. If it never does, as on a phone that is asleep or a browser
  page not clicked since it loaded, nothing stops, and a message says why.
  While it is on its way, **Cancel** calls it off. Called off, it is paused
  where it was sent, and again if it starts there late, as an older app
  can once it wakes.
- **Control**: a device playing something of its own is only controlled
  when tapped, and nothing stops, on either. **Move to it**, beside that,
  is how to play over it on purpose. Paused music moves paused, and only
  onto a device with nothing of its own; otherwise that device is
  controlled.
- **Bring here**, on this device, brings the music back from where it has
  got to; **Switch back** leaves the music where it is.
- **Play here**, on another device, plays on here with what that one has,
  also one that is off. Listening on your phone, open Modulo on the
  computer and carry on: while nothing plays on it, the computer's player
  bar says what the phone is playing, under "Nothing playing", and that
  shows the devices. A phone with nothing in its player has no mini
  player; a card in its place shows what another device plays, or has
  paused, and where, and leads to the devices, which its player, with
  nothing in it, lists.

While the app controls another device, the player shows what that device
plays, at the moment heard there (its seek bar and time, the lyrics and the
visualizer all go by when that device said it was where), and everything
in it acts there: play and pause, next and previous,
seeking, the volume, the queue, shuffle and repeat. So does playing an
album, a playlist, a song or radio, or putting something next. Each shows
at once, and is put back, saying why, if the device cannot do it. Where
the music is, the player says only with its **Devices** button, never in
words of its own: lit while another device plays it, waiting while the
music moves or the device is reconnecting or slow to answer, and broken
off, in red, once it can't be reached. Pointed at, the button says it
("Playing on studio-pc", "Moving to studio-pc…", "Waiting for
studio-pc…"), and so it is told to assistive technology. The volume
is the device's too, since a phone's volume buttons are for the phone: on
a phone it is on the device's row in the list, as is the phone's own
whenever that is not full, so that a phone turned down from another device
can be turned back up.

If either device drops out, the app waits for it: "Reconnecting to
studio-pc…", and after half a minute "Can't reach studio-pc", on the
**Devices** button. Until you choose **Switch back** on this device in the
list, or the app is started again, nothing meant for that device plays on
this one instead.

A device being controlled says who by, in passing: "Galaxy S24 started
playing here".
What another device asks of it is done there without changing which
device its own player controls, except that music starting on it brings
its player back, saying so.

Devices play on their own: two can play at once, and nothing stops one
because another starts. Only moving playback pauses the device it moves
from. A device is named when it signs in, after the computer, the phone
(the name in its settings, or its maker and model), or in a browser, after
the browser; **Device name**, under Account in Settings, renames it. A
phone signed in with an earlier version of the app, as "localhost
(android)", takes its own name the next time it connects.

Some limits:

- On Android, music can move to a phone with its screen off or another
  app in front while Modulo has music of its own there, paused or
  playing, which its notification keeps going. With none, Android puts
  Modulo to sleep soon after it leaves the screen, and the list says so,
  as for a phone's browser below: keeping it awake would take a
  notification of its own, always there. Swiped away from the recent
  apps, it stops, and the phone shows as offline a minute or so later. A
  command that reaches a phone more than 15 seconds late, as it wakes, is
  not done; a long queue on a slow connection is allowed longer.
- A phone's browser puts Modulo to sleep once it is out of sight, and
  nothing can keep it awake. The list says so ("Asleep · open Modulo on
  it"), and sends it nothing it could not start until it is opened again;
  what it had can still play here. An app on a computer plays minimized
  as it does in sight, and so does a browser tab in the background once
  it has been clicked since it loaded.
- Of a very long queue, devices tell each other of the part around what
  plays, up to 2000 tracks or about 900 KB, and moving it moves that part.
- Devices with older versions of the app work with newer ones, without
  what is new: they do not answer commands, so moving to one waits on
  what it says it plays. With an older server, commands are not dated, so
  late ones are done.

This needs the server. Offline, the list shows only this device and
whichever it was controlling, and nothing is tried until the server is
back. The server keeps what each device last played, even through a
restart, until the device signs out. A device that is off, such as an old
one signed in again under another name, can be taken off the list with the
**×** at the end of its row. It stays signed in, and is listed again once
it connects.

### Listen parties

A **listen party** is devices of others on the server listening to what
one device plays, in step. It has its own button, by **Devices** in the
full player (on a phone, at its foot), and in the player bar where there
is room for it beside the volume or while this device is in a party; the
account menu leads to it too. It shows as the devices do, in the panel
beside the page or in the player (in a window, in its column), and
nothing opens over it. The button and the tab are the one place the
player shows the party: lit while this device keeps up with one, and
marked with how many listen to the one it hosts; pointed at, the button
says whose party it is.

**Start** makes this device the host of a party with a code of six
letters and digits, shown in two threes ("K7Q 4MD") with a button that
copies it. Whoever is given the code types it in under **Listen
together**, in either case, and joins. In place, the host chooses who
besides them may change the music (**Only me**, **Add songs** or
**Everyone**), and sees who listens, and whose device is away. **End**
ends it for everyone, and while anyone listens it asks to be pressed
again ("End for 2?").

The host can also **Share** a link to the party, which is copied as it
is made: whoever opens it listens along in a browser, without an account,
and sees what plays and what plays next, but can change nothing (see Share
links). The party's panel says how many listen by it, copies it again,
and **Stop** takes it back. It ends with the party.

Joined, this device plays what the host plays: the same queue and track,
the same moment of it, playing or paused as the host is; on each device
the seek bar, the lyrics and the visualizer keep to what is heard there,
the delay of its own audio output allowed for. Each device
compares its clock with the server's every few seconds, the host says
exactly when its sound was where it was, and the others keep within a
millisecond or so of it: a little out, a device plays up to a hundredth
faster or slower until it is in step, which isn't heard as a jump; further
out, as after the host seeks or skips, it seeks to where the host will be
once the seek is done. Joining, or the host playing on after a pause, it
starts there too. The web app does the same, as nearly as the browser says
when its sound comes out: in Chrome, within a millisecond. An app from
before keeps within a second. Songs the host adds come in without stopping
what plays. Someone coming lights up the host's button
for a moment, and is counted on it.

What a listener does to the player goes to the host's device as far as
the host allows. With **Only me**, nothing does: previous, next, shuffle,
repeat and the seek bar look it, and pressing one lights up the party's
button for a moment, which says "sam controls the music". Pausing pauses
only this device, which sits the party out until played again, when it
catches up; meanwhile the button is not lit, and the party's panel says
so. With **Add songs**, Play next and Add to queue go to the host too.
With **Everyone**, everything does but the volume, which is always each
device's own. **Leave** stops following; what plays plays on. Joining on
another of your devices moves you there.

A party lasts until its host ends it, signs out, or has been away for a
minute, and its code with it; the server does not keep parties through a
restart. It needs the server, and those listening need audio the server
can stream.

### Getting around

Each section (Home, Search, Library) keeps its own trail of pages: an
album, an artist, another album of theirs. The back button at the top of
each page, the system's back gesture, and Alt+← go back one page at a time;
choosing the section you are already in goes back to its top. Going to
another section and back finds each trail as it was left, each page
scrolled where it was. What the sidebar's list of your library opens goes
on the Library's trail.

On a phone, a page slides in from the side over the one before, the cover
that was tapped growing into the one at its top, and a finger dragging it
to the right, from anywhere on it that does not itself scroll sideways,
takes it back. Android's back gesture shows the page underneath before it
is let go. The library's lists (albums, artists, songs, playlists) are
side by side, and a swipe goes from one to the next. Everything a gesture
does, a button does too, but for one thing: rows and covers have no button
for their menu on a phone, where holding a finger on one opens it, and a
screen reader offers that as the row's own long press. With the system set
to reduce motion, pages change without moving. In a window, pages fade,
and a mouse drags nothing.

An album's, artist's or playlist's page starts with its picture, what it
is, its name as large as fits and who made it, over its color; then a
round play button and what else can be done with it. While the player is
on a song played from that page (on an album's, any of its songs), the
button pauses it, and paused, it plays on from there rather than from the
start. As the page scrolls, the name moves into the bar at the top.

Wherever a song or an album shows, the names in it lead somewhere: each
credited artist opens their page, and an album's title opens the album, on
top of the section you are in. That goes for album pages, search results,
favorites and playlists, and the player; on a phone, the full player gets
out of the way first. The menu at the end of a track's row also has "Go to
album" and "Go to artist" (or one entry per artist, by name, when there are
several), which work offline too.

An artist's page has their photo, with the credit its license asks for;
what they are, where from and since when; their songs most played on the
server, under "Popular here", five at first; and everything they have
released, from MusicBrainz, as a shelf of covers with chips for albums,
singles and EPs, and live albums and compilations, each newest first, or
all of a kind at once with "Show all". What the library has is marked with
a tick. Any of them opens like an album found in Search. An artist some
of whose songs came from YouTube Music, whom MusicBrainz does not know or
lists nothing of, has the same page from their page on YouTube Music: its
picture, and its albums, singles and EPs as their discography, opening
like an album from YouTube Music found in Search, or as the library has
it once added. Under an album's tracks come the day it came out and "More
by" its artist.
An artist known only from the server's music folder, or any artist while
the server cannot be reached, has a page of the library's albums of
theirs.

### Your library

Each person has their own library: the albums they have added, and the
artists they follow. Everyone on a server shares one catalog behind it, so
an album someone else added, or the server's music folder has, is added to
yours at once, without asking MusicBrainz, and its audio is shared. Albums
in the music folder are in everyone's library from the start.

The Library has six lists:

- **All**, the first until another is chosen (remembered): shelves of
  collections, playlists, albums and artists, and your top songs (those you play
  most, where the server counts plays; otherwise the first songs), each
  with **Show all**.
- **Albums**, as covers or as a list (remembered), most recently added
  first, or by title,
  artist or year. A cover's menu, from its button (not on a phone), a long
  press or a right click, plays the album, shuffles it, downloads it,
  goes to its artist,
  refreshes it (see the server's Refreshing an album), or removes it from
  the library; removing it also takes its download off the
  device, and can be undone from the message that says so. A row's menu
  has the same.
- **Artists**: those credited on your albums and those you follow, with
  their photos, by name or by how many albums.
- **Songs**: every track of your albums, most recently added first, or by
  title, artist or album. Tapping one plays the list as it is shown.
- **Playlists**, as a list or as covers (remembered), with your favorite
  songs first.
- **Collections**: **New collection**, then each collection as a shelf of
  its albums and playlists, under its name and what it holds (or whose it
  is), with **Open**.

Pointed at, an album's or a playlist's cover shows a button that plays it
without opening it.

One line at the top holds it all. Chips choose the list, scrolling
sideways where they do not fit. The search button opens a filter in their
place, which keeps what matches every word typed, in its title, artist,
album or name; its **✕** or Escape clears it and gives the line back to
the chips, as leaving it empty does. At the end, **Only downloads** keeps
only what is downloaded to the device, as the Library always does without
the server, then the order and covers or rows, where the list has them.
On a phone those three are under one button, lit while only downloads
show. In a wide window, lists of songs show each song's album in a
column, under the heads of the columns.

Ctrl+K searches the whole library from anywhere, over the page: up to a
few collections, playlists, albums, artists and songs whose names have the
words typed (a collection's by whose it is too), the best answers first.
The arrow keys choose, Enter opens the one chosen (or plays a song), and
the button at the end of a collection, playlist or album plays
it. While the server is there, the last choice searches for the words
under Search, beyond the library.

An album's page and a playlist's have the same row under the title,
whether or not the album or playlist is yours: Play (Pause while one of
its songs plays), Shuffle, a plus that adds it to your library or saves it
among your playlists and a tick that takes it out again (asking first for
a playlist), Download, and a menu with Play next, Add to queue, Start
radio and "Keep on server" (or "Get audio" where the server cannot
stream). An album's menu also finds better audio for it, refreshes it,
saying what it gained and what could not be read again, and removes it; a
playlist's renames, shares or deletes it, or, shared with you, saves a
copy or stops showing it. None of it needs the album added first; what
keeps audio (downloading, keeping on the server, finding better audio)
adds it, so the server keeps it too. Favorite songs have the row too,
without the plus; their Download is the setting that downloads every
favorite. A refreshed album's cover changes where it is shown at once,
on the device too for an album downloaded. An artist's page has Follow,
and the ticks on their releases mark what is in your library.

### Finding and adding music

The Search section looks albums, songs and artists up on MusicBrainz,
and albums, songs and playlists on YouTube Music, through the server. It
searches as you type, once typing pauses for 0.6 seconds: no sooner,
because the server may ask MusicBrainz only one question a second and an
answer can take several. A single letter waits for Enter, which searches
at once. Clearing the field clears the results, and leaving Search's own
page for another section ends the search, so it starts afresh on the way
back (left from something opened from the results, going back to them
still works). With the field empty, it offers what you searched for
lately: words searched for with Enter, or whose results you opened
something from. They are kept with your other things on the device and
go when you sign out.

**All**, the first chip, shows everything at once: the likeliest match
large (an artist of just the name typed, or else the first album), four
songs, and shelves of albums, of albums on YouTube Music, and of artists.
The other chips show all of one kind; **Playlists**, the last, is the only
place playlists are, and YouTube Music is only asked for them there. An album in your library has a quiet icon to open it, and the rest
one to add it. An album the catalog has opens as the catalog has it, with
its audio. Artists open their page; the first three found have photos,
which each cost the server a lookup.

Tapping an album that is not in the catalog opens it in Search, as adding
it would bring it in, without adding it: the same edition, with its tracks.
Where the server can stream, its tracks play from the one tapped, each
added to the library as a song on its own as it starts, as songs from a
search are. "Add to library" adds the whole album, and the page becomes the
library's page for it. Going back returns to the results as they were.

On a server that can stream (see Streaming), tapping a song plays it at
once, with a spinner on its row until it starts, and the rest of its album
follows it. The song is added to the library as a song on its own; the ones
after it are added as each starts to play. The icon at the end of the row
still adds or opens the whole album. Without streaming, tapping a song opens
its album, in the library or as above, and a song is added by adding its
album.

Under the songs MusicBrainz found, the Songs chip lists those it did not,
from YouTube Music, and All shows four of them. They are named,
deduplicated and ranked as the server's Search section says, and behave as
the songs MusicBrainz found do:

- Tapping one plays it at once, and the rest of its album after it, all
  added to the catalog as the album YouTube Music has, but not to your
  library. A video, or a song YouTube Music names no album for, plays on
  its own.
- Its "+" adds its album to your library, the server keeping the audio,
  and then opens it instead.
- The row shows when it is playing.

Every song a search finds, from MusicBrainz or YouTube Music, has a heart.
Hearting one the catalog has not got adds it first, as playing it would,
and the server keeps a copy, as of every favorite.

Under the albums MusicBrainz found, the Albums chip lists those it did not,
from YouTube Music. Tapping one opens it as YouTube Music has it, its songs
read from its page by the server, a few seconds the first time. A song
tapped there plays the album from that song, and the round play button
from the first, each song coming into the catalog on its own as it starts
to play, and nothing into your library. Its "+", or "Add to
library" on its page, adds it, the server keeping the audio, and then
opens it.

The Playlists chip lists YouTube Music's playlists, who made each, and how
many songs it has or plays it has had. Tapping one opens it, each song
with its own picture, to play from any of them without saving it. Its
save button, or "Save as playlist" on its page, saves it as a playlist of
yours (see Saving a playlist), once: then it opens it.

A link to YouTube, YouTube Music, Bandcamp or SoundCloud typed or pasted
into Search is read rather than searched for, and what the page has is
shown, its cover, name, artist and songs, with "Add to your library". The
library's "+" has "Add from a link" too.

What you had on Spotify, Apple Music or YouTube Music comes in from the
export that service gives you (see Bringing in from another service), on
the page "Bring in from elsewhere": in the account menu, and under the
library's "+" on a desktop with the sidebar unfolded, where the server can
do it. "How to get one" says, for each service, what to ask it
for and where; the address is copied when pressed, since the app opens
nothing outside itself.

- "Choose an export" takes the zip the service sent, or files from it.
  The app reads them on the device and says whose export it is and what is
  in it: playlists, liked songs, albums, artists and plays, each with how
  many and a tick. Only what is ticked is sent, in pieces; the file itself
  never leaves the device. Sending that stops part way goes on from there
  with "Try again".
- Everything brought in is listed under "Brought in", newest first. While
  the server finds its songs, each list says how far along it is; the page
  asks again every five seconds. Once done, an import is one line: when,
  what it brought, and how much was not found. It opens to its lists, each
  with how many were found; a list with some not found opens to them by
  name, each with "Find", which searches for it.
- "Remove" takes away an import's plays and its record. The playlists,
  favorites, albums and follows it made stay.

Before a song tapped in Search, or on an album looked at, starts, the
server makes sure it can be played (`GET /listen/{recording}/ready`). A
song nothing on YouTube Music matches says so, and whatever is playing
carries on. When a track further down the queue cannot be streamed, the
player says why, as the server tells it, until another track plays.

Adding brings in what an album is: its artists, tracks and their order. It
does not bring audio. Where the server can stream, every track plays all the
same, marked as streaming until the server has kept a copy. Otherwise a
track plays once the server has audio for it, which comes one of two ways:

- On a server set up to fetch audio, an album with tracks that have none
  shows a "Keep on server" button ("Get audio" where the server cannot
  stream). The server then fetches them in the background, and the album's
  page shows each track waiting, being fetched, and becoming playable. A
  track it could not get says why.
- A file in the server's music folder that matches the track (see Local
  files), after a scan.

### Where the audio is

Every track says where its audio is, with one mark at the end of its row,
the same in every list. The words are the same everywhere too:

| Mark | Says | Means |
|---|---|---|
| Waves | Streams | Neither the server nor this device has a copy. It plays by streaming, where the server can. |
| Cloud with a tick | On your server | The server has its audio, fetched or from the music folder; its format follows, as "FLAC" (on a phone, only in what the mark says when held). |
| Tick over a line, in color | Downloaded | This device has its audio too, and plays it without the server. |

While audio is on its way, a track is marked as the server getting it, or
upgrading it, or as downloading. Offline, a track that is not downloaded is
marked so and grayed out. A track nothing can play says "No audio".

An album's page sums its tracks up beside the year: "On your server", "10 of
12 on your server" or "Streams", then "Downloaded" or "Partly downloaded".
In the library, a cover is marked only where it differs from the usual, on
the server and not downloaded: downloaded (in color), partly downloaded,
or only streaming. The server lists with each album how many of its tracks
it has audio for (`track_count`, `tracks_with_audio` in
`GET /api/v1/me/albums`).

### Home

The app opens on **Home**, with a greeting for the time of day and up to
eight shortcuts, two to four across: your favorite songs, the albums you
played and added lately, and your playlists, each once. In a window, an
album's shortcut has a play button that comes up when pointed at. Then
rows of covers, each scrolling sideways: **New from artists you follow**,
**Jump back in** (albums you played lately), **Recently added** (to your
library), and the server's other recommendations (see Recommendations,
under the server), with **Artists you might like** as round photos. An album opens in Home: as the catalog has it,
with a tick if it is in your library, or else as adding it would bring it
in, as in Search. An artist opens their page. Recently added comes from the
copy of your library on the device, and the rest is what the server last
said, so Home shows offline too. Pull down to refresh it.

### What you listened to

Where the server counts what you played (see Listening statistics, under
the server), the app says how often, where a thing is already named:

- **An album's page** has a line under its details: "318 plays · last
  played yesterday". In a window, from 900 wide, its songs have a **Plays**
  column, each song's own count in gray, empty for one never played. On a
  phone the rows are as they were.
- **A song** says "92 plays · first heard 14 Nov" under its credits where
  it plays: in the full player on a desktop.
  On a phone, a song's menu is headed with its cover and "92 plays · last
  played yesterday".
- **Songs**, in the Library, ordered **Most played**: a Plays column in a
  wide window, and on a phone "· 92 plays" on each song's second line.
- **An artist's page** says "652 plays · since Nov 2026", and once you
  have played five of their songs it has **Your most played**: five of
  them, each with how often, beside Popular here in a wide window. On a
  phone the two lists share one place, under chips **Popular here** and
  **Yours**.

Nothing is said of what was never played. A day is "today", "yesterday",
then "3 Dec", with the year once it is another.

**Listening**, a page like Upgrades, is in the account menu: what you
listened to over the last **4 weeks** or the last **6 months**, by the
switch at its top. Under how much that was ("48 h · 412 songs · 58
artists") is a bar for each day, as tall as you listened on it and in the
color of the album you played most, with the day's letter under it and the
date under each Monday. One bar is opened, today's at first; pressing
another opens that one instead, under the bars: the day, how long and how
many songs ("Friday 13 August", "3 h 6 min · 44 songs"), and its albums
with how often each was played. Over six months the bars are weeks, and a
week opens the same way. Beside the days in a wide window, and under them
on a phone, chips **Songs**, **Artists** and **Albums** choose one list of
the most played, eight of them on a desktop and five on a phone. Then
**Recently played**, each song with how long ago. A song the catalog has
plays when pressed, with its menu as elsewhere, and an album or an artist
opens; what the catalog has not got is only named. Time the server partly
guessed, as for plays brought in from a service that does not say how long
each lasted, is said with "about". A stretch with nothing in it says
"Nothing played in the last 4 weeks." Where the server can bring things
in, **Bring in history from elsewhere** at the foot of the page opens that
page.

With a server that does not count plays this way, none of it shows.

### Your year

Where the server looks back at years (see Listening statistics), a year
that is over can be looked back at as a story: cards over the whole window,
one at a time. A year runs from 1 December to 30 November and its story is
ready on its 1 December, so "Your 2027" arrives on 1 December 2027 and
tells everything from December 2026 to November 2027: nothing is left out
of it, and it comes in December.

On Home, the year just over has one wide row at the top until you open it:
"Your 2027", "A look back at your year", a fan of its covers and an arrow,
with "Ready today" over it on 1 December. Once opened, it is the first of
Home's shortcuts for the rest of that December, and from January it has left
Home. The Listening page has every year under **Years**, after Recently
played: a tile for each, the year over four of its covers, with "612 hours ·
50 songs" under its name. A year brought in from another service is there as
soon as its plays are; only the year just over is ever on Home.

The story opens as the full player does, and closes by the same arrow, by
Esc, or by going back. What is playing plays on. It has up to twelve cards,
each over a color of its own, with a tick for each along the top: the year,
with the months it runs over ("December 2026 to November 2027, everything
you played."); how long you listened, with every day of the year lit where
there was music, the longest run of days in white and the fullest day
ringed; the song you played most, with when you first heard it and its plays
month by month; your top five songs; your top artist and the next four; your
top album, with how often you played it start to finish, and the next four;
the album of each month; the hours of the day round a ring, and the days of
the week; the day you listened most, from its first song to its last; what
was new to you, with the new artist you played most; what you played from,
and on what; and the year's playlist. A card the server could not fill is
left out, as most are for a year brought in from a service that says little,
and the ticks count those that are left. Months are in the year's own order
wherever they are shown, December first. Time that is partly a guess says
"about". An album or an artist the catalog has not got has a plain tile with
its name where its picture would be.

On a phone, tap the right two thirds of the screen for the next card and
the left third for the one before, and hold a finger down to stop it. In a
wide window the cards are in two parts side by side: the arrow keys, a
click, or the round buttons at the sides move through them, Space stops it
and sets it going, and Esc leaves. Left alone, a card gives way to the next
after eight seconds; where the device asks for less motion, it waits for
you.

The last card is the year's playlist: up to 50 of the songs you played
most, in the order they arrived. **Save as a playlist** makes it, "Your
2027", among your playlists, and then says **Saved**, with **Open** beside
it; **Play it** makes it if need be and plays it.

With a server that does not look back at years, none of it shows.

### Better audio

The menu at the end of a track's row (held, on a phone) has **Find better
audio**, which asks the server to look there and then: the row marks how it
is going from then on. An album's own menu asks for better audio for all of
its tracks.

While an upgrade waits or is under way, the track's row shows it in place
of the mark for where its audio is, as an icon for each step: an hourglass
waiting its turn to search, a magnifier searching, an arrow in a dotted
ring once a copy is chosen and waits (in the sharer's queue, for a free
slot, for a torrent's metadata), an arrow in a ring that fills as it
downloads, a pause where it stalled, and a waveform while it is checked and
put in place. The rings turn while it is at it, unless the device asks for
less motion. Pointed at, or to a screen reader, the mark says it in words:
"Waiting to search · 3rd in line", "In the sharer's queue · #12",
"Downloading · 42% · 1.2 MB/s". Where there is room (not on a phone), a
download also says how fast it comes in place of the audio's format. For an hour after better audio arrives, the mark is a sparkle; an
upgrade that found nothing better leaves the row as it was, as the track
plays as before. On an album's page that is anyone's upgrade; elsewhere
(favorites, playlists), the ones you asked for.

**Upgrades**, a page like Settings, lists the upgrades you asked for: those
under way and waiting, in the order they will be dealt with, then those that
ended today, with the rest of the week folded under **Earlier this week**.
The account menu leads to it, and so does the menu of a track you asked
about lately, which has **See how the upgrade is going**, or **went**, in
place of Find better audio, and opens the page with that track's row
unfolded. A row is the track, its artist and the same mark; where there is
room, a word or two beside it ("Searching", "3rd in line", "MP3 → FLAC",
"Not upgraded"), or how far along a download is and how fast ("42% · 1.2 MB/s").
Pressed, it unfolds where it is, one at a time: its three steps as icons
(search, download, check), colored by how each stands, then in a line the
copy on its way, as "FLAC · 24-bit, 96 kHz · 42 MB · Soulseek", or once
done what it replaced and when.
On a phone it also says where it has got to in words. An upgrade that found
nothing better says why, or lists the copies given up on with why. **Stop**
stops it, for whoever asked or an administrator, and **Look again** asks
once more. **Copies** lists what the sources offered; once the server is
done, any other can be chosen with **Use**.

While any upgrade you asked for waits or is under way, the account button
is marked with how many there are, in a ring that fills as the one furthest
along downloads; nothing is laid over the page. Its menu's **Upgrades**
says the same in a word or two ("4 · 42%"), and to a screen reader the
button says it in full: "Upgrading 4 · Airbag 42%". When they have all
ended, the ring is whole, with a tick where any got better audio and a
cross where none did, until you open Upgrades; the menu says "2 upgraded,
1 not", and a screen reader hears one by name or several counted. One you
stopped yourself is not marked.
The app asks the server every three seconds while any is under way, and
every minute otherwise. A copy saved on the device is replaced too, the
next time the album is opened.

### Favorites and playlists

- **Favorites.** Every track has a heart: on its row in an album, a
  playlist or the favorites (in a window, it shows when the row is pointed
  at, or when the track is a favorite), and beside whatever is playing. On
  a phone the heart is on the mini player and beside the title in the full
  player, within reach of the thumb. "Favorite songs", first among the playlists, lists
  them newest first, and tapping one plays them all from there.
- **Playlists.** The menu at the end of a track's row adds it to a playlist,
  or to a new one made on the spot; the full player has the same button on a phone, and in a window it is in the track's menu there. A playlist plays from the track tapped, can hold a track more than
  once, and is reordered by dragging a track by its handle. Its own menu
  renames, shares or deletes it. **Share…** lists everyone else on the server,
  each "Not shared", "Can listen" or "Can change".
- **How a playlist looks.** Wherever it is listed (the sidebar, folded or
  not, the library, Home, the sheet that adds to one) and on its own page,
  a playlist is pictured by the covers of its first four albums, four to a
  square. Two or three fill the square again across its diagonal; one
  alone has a playlist mark in its corner, so it is not taken for that
  album; none shows the playlist icon.
- **Shared with you.** Playlists others share with you are listed apart,
  with who they are from. One shared to listen to plays but cannot be
  changed; its menu can save a copy of your own, or stop showing it.

Both are kept on the server, so they are the same on every device you sign
in on. Tracks without audio can be favorites and in playlists; they are
skipped when playing.

### Collections

A collection gathers albums and playlists under a name, to share: a road
trip, Sunday mornings, the children's music.

- **Adding.** The menu of an album or a playlist (its cover, row or page)
  has **Add to collection**: in a window, a chooser beside the menu, to
  find a collection or name a new one; on a phone, a sheet with the new
  one last, nearest the thumb. Only the collections you can change, and
  that do not have it already, are offered. The sidebar's **+** makes one,
  too.
- **Its page.** Its albums and playlists in its order, as covers or as
  rows (the last button of the row under its name; remembered), each
  opening its own page. Play and Shuffle play all of them, in its order.
  Each one's menu, from its **⋯**, a right click or a long press, is the
  album's or the playlist's own, with **Remove from this collection** at
  its end for whoever can change the collection. As rows, they are moved
  by dragging their handles.
- **Sharing.** Its owner's menu has **Share**, which opens **Who can see
  it** in place under the header: Not shared, Listen or Change for
  everyone, and each person under that, their own level in the accent. A
  choice the same as everyone's goes back to everyone's. See Sharing
  collections, under Accounts.
- **How it looks.** The covers of its first four albums and playlists, set
  a little apart, so it is not taken for one playlist's square; one alone
  has a collection mark.
- **Downloads.** **Download** keeps every album and playlist in it on the
  device, and follows it: what is put in later downloads, and what is taken
  out goes, unless you downloaded it yourself or another downloaded
  collection has it. Removing the download does the same for all of it.
  Its page, as last seen, opens without the server.

### Working without the server

The app keeps a copy of what the server tells it about the library, and
albums can be downloaded to the device from their page. When the server
cannot be reached, the app opens anyway, lists the albums that have audio
downloaded to the device, and plays them from there. A strip across the top of
the page says it is offline and offers to try again. Search, and an album
not in the library, say they need the server, and Search leads to the
library instead.

- Downloaded audio is always played from the device, online or not.
- Tracks the server streams cannot be played offline, unless they were
  downloaded after the server kept a copy.
- Albums and playlists download from their page. A track the server has no
  audio for yet is asked of it, and downloads once it arrives, whether or
  not the page is still open; one added to a downloaded playlist later
  downloads too, one taken out goes unless something else downloaded has
  it, and a deleted playlist takes its download with it.
- Downloads are the server's best rendition as it is, so lossless albums take
  lossless space. Each download remembers which rendition it is. When the
  server later has a better one, as after an upgrade, opening the album
  downloads that too, and it replaces the old file once it is complete.
- A download cut short keeps what arrived, and continues from there with a
  `Range` request. If the server cannot be reached, downloading pauses and
  the album says so; it carries on by itself once the server is back. What
  was queued is saved, so it also carries on after the app is closed and
  opened again.
- On Android and iOS, downloads are handed to the system (WorkManager on
  Android, a background URLSession on iOS, through the background_downloader
  plugin), so an album keeps downloading with the app in the background or
  closed, on Android with a notification showing progress. The system may
  fetch a few tracks at once. The files are moved into the app's own folder
  when the app next runs. Signing out stops them.
- Everything saved lives under the app's own data folder, in `offline/`:
  `documents/` holds the server's JSON and `audio/` one file per track.
- Settings shows how many tracks are downloaded and how much room they take
  up, and can remove them all. It can also set a limit (2, 5, 10, 20 or
  50 GB; off at first): past it, new downloads wait, and Settings and the
  album say so, until a limit is raised or something is removed. With a
  limit set, a phone hands the system one track at a time, so downloads
  no longer carry on while the app is closed.
- Removing a download removes its lyrics and its kept cover too, unless
  another download still needs them, as a downloaded favorite on the same
  album does.
- Pages looked at but not saved (albums outside the library, playlists not
  listed, lyrics) are kept a week for use offline, then removed: at start-up
  and once a day. The library's albums, the playlists listed and what
  downloads need stay. Online, every page is asked for again when it opens.
- Signing out keeps the downloads for 30 days, for the same account to find
  again, and removes everything else saved for the account; another account
  signing in on the device has them removed first.
- The queue is saved a moment after each change, and comes back paused,
  where it was, when the app starts, before the account's other devices
  are told what this one plays. It goes when the account signs out.
- The first sign-in on a device needs the server. After that the app
  remembers who was signed in and trusts that while offline.
- Favorites and the playlists you have opened are shown from the saved
  copy, and play as far as their audio is saved. Hearts still work: a
  change is shown at once, kept on the device, and sent when the server is
  back. Changing playlists needs the server, so their menus are switched
  off while offline.
- The app looks for the server again 2 seconds after losing it, then after
  5, 10 and 30 seconds, then every minute, and at once when it comes back
  to the foreground or "Try again" is pressed. Once it finds the server it
  refreshes what is on screen and sends whatever waited. If the server no
  longer accepts this device's sign-in, as after a password change
  elsewhere, the app signs out.
- A track counts as played once half of it, or four minutes, has been
  heard, not counting what was skipped by seeking; tracks under 30 seconds
  never count. A play is dated from when the song is first heard, not
  from when it was queued, and a song on repeat counts each time it comes
  round. Plays are sent to the server for recommendations, and wait on
  the device while it is out of reach.
- The server hears of a play when it counts, and again when the song ends
  or is left, or playing pauses after ten more seconds of it: with how
  much was heard in all, and whether it ran to its end, was left for
  another song, or stopped. A song left after two seconds or more, before
  it counted, is sent as a skip. If the app is closed while a song plays,
  the server keeps what it was last told. A server too old to keep these
  is told of each play once, as before.
- One play the server refuses no longer costs the others sent with it:
  the app sends them again one by one.
- Plays and favorite changes still waiting belong to the account that made
  them. Signing out gives them a last try of up to three seconds; whatever
  is left stays on the device and is sent when the same account signs in
  there again. Another account signing in drops them unsent.

Playback goes through media_kit (libmpv). Windows, macOS, Android and iOS
builds bundle it. On Linux, install it first, for example
`sudo apt install libmpv-dev mpv`.

The Linux app loads the system's unwinder, `libgcc_s`, before Flutter's
engine, which exports an unwinder of its own (`app/linux/runner/CMakeLists.txt`).
A distribution's libmpv may run its built-in Lua scripts on LuaJIT, and
LuaJIT crashes in Flutter's unwinder the first time a script raises an
error: on Arch, the app crashed at random, at start or after signing in.
Builds up to 0.1.7 don't have this. For them,
`LD_PRELOAD=/usr/lib/libgcc_s.so.1 ./modulo` does the same.

Outside a web browser, libmpv fetches the server's audio through a small
proxy inside the app, on the device's loopback
(`app/lib/playback/stream_proxy.dart`). libmpv opens a new connection for
every jump within a file, and opening one takes several jumps: an Ogg file is
read at its start, at its end for its length, and twice more near the start;
an MP3's tags are at its end too. Through HTTPS and a proxy such as
Cloudflare each new connection costs several round trips, which on a phone
added up to seconds before a song began. The app's proxy keeps its
connections to the server open and asks for bounded parts of a file, so each
connection can be used again. It fetches the start and end of a song the
server keeps a file of as soon as it is chosen, and keeps the starts and ends
of recent songs. Songs streamed from a source are only fetched where libmpv
asks, and then all of what follows in one go, up to 24 MB: the server keeps
its own copy of such a song seconds after it starts, another file at the
same address, and one answer is of one file. In tests with a 200 ms round
trip, a song started in 0.8 s instead of
2.7 s, and skipping to another in 0.3 s. The proxy only answers at a random
path on the loopback, and only for the songs it was given, so other apps on
the device cannot fetch through the person's sign-in. A web browser keeps its
connections open by itself and is left to fetch directly.

Settings has **Even out volume**, on by default. It plays each track at a
gain that brings it to one loudness: Standard is −18 LUFS, the ReplayGain 2.0
reference, with Quieter (−23) and Louder (−14) to choose from. A quiet track
is raised only as far as keeps its peaks below −1 dBTP, and no track is
raised or lowered by more than 12 dB. A track the server has not measured
yet is assumed to be a typical modern master and lowered by 6 dB. The gain
changes as each track starts, so the first instant of a track can play at
the previous one's level.

The app also tells the operating system what is playing, with its album's
cover, and obeys its media controls: media keys, the lock screen, headset
buttons. The cover is the copy the app keeps on the device, fetched as each
track starts if the app has not shown it already.

| Platform | How |
|---|---|
| Windows | System Media Transport Controls, driven from the Rust bridge (`app/rust/src/windows_media.rs`). |
| Android | The audio_service plugin. Its foreground service is also what keeps music playing in the background, and the app pauses for phone calls and when headphones are unplugged. |
| iOS | The audio_service plugin: the lock screen and Control Center. The audio session's playback category and the audio background mode keep music playing in the background, and the app pauses for phone calls and when headphones are unplugged. |
| macOS, Linux | The audio_service plugin (Now Playing on macOS, MPRIS on Linux). |

If the system's controls cannot be set up, the app still plays, without them.

### Logging

The app keeps no log unless it is started with `--log`, on Windows or
Linux. With it, the app writes its errors, what it reports while it runs
and what libmpv says to a file, and prints where that is:

```bash
./modulo-<version>/modulo --log                    # Linux
./modulo-<version>/modulo --log="$HOME/modulo.log" # or into a file of your choice
```

```powershell
.\modulo.exe --log
```

Without a file named, the log goes in the app's data folder:
`~/.local/share/com.modulomusic.modulo/modulo.log` on Linux and
`%APPDATA%\com.modulomusic\modulo\modulo.log` on Windows. Each run is added
to the end, and a log past 10 MB starts over. Each line is written to the
file as it happens, so the lines before a crash are there even when the
crash takes the app down. Sign-in tokens, passwords and keys it recognizes
are hidden, so the file can be shared.

A crash inside a native library, such as libmpv or the keyring, ends the log
without saying why. The terminal the app was started from says more, and on
Linux `coredumpctl info modulo` (or `/var/crash` on Ubuntu) has the crash
itself. The macOS app does not pass its command line on to the app's code,
and the Android and web apps have none, so none of them can be asked for a
log.

After changing anything under `app/rust/src/api`, regenerate the Dart bindings:

```bash
flutter_rust_bridge_codegen generate
```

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

## Tests

```bash
cargo test --workspace
```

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
[docs/platform-checks.md](docs/platform-checks.md) says how to check each
platform by hand, and what has been checked so far.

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
