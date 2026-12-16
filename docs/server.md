# Running a server

From the repository root, start the server with stable Rust.

```bash
mkdir -p music
MODULO_MUSIC_DIR=./music cargo run -p modulo-server
```

Check `http://127.0.0.1:4650/health` and create the first administrator
using an installed client or the [web app](#web-app) before exposing the
server. For the bundled server and web app, see [Docker](docker.md).

## Environment

These defaults apply to a native process. [Docker overrides](docker.md#environment)
include the bind address and paths. For contact, public address and
configurable metadata endpoints, saved Administration settings take
precedence over environment variables, then built-in defaults. Clear a
saved override to restore the fallback.

| Variable | Default | Purpose |
|---|---|---|
| `MODULO_BIND` | `127.0.0.1:4650` | Listen address and port. |
| `MODULO_DATA_DIR` | `data` | SQLite database (`modulo.db`), `audio/`, `art/`, `streaming/` and `transcodes/`. |
| `MODULO_MUSIC_DIR` | required | Existing [music folder](#the-music-folder) with read and write access. |
| `MODULO_WEB_DIR` | unset | Web build directory to serve at `/`. |
| `MODULO_YTDLP` | unset | Executable path or command on `PATH`. Without yt-dlp, stored audio still plays. Online [fetching](sources.md#fetching-audio) and [streaming](playback.md#streaming) through yt-dlp are unavailable. |
| `MODULO_FFMPEG` | `ffmpeg` | Decoder fallback for analysis and encoder for [lower bitrates](playback.md#lower-bitrates) with libopus. |
| `MODULO_CONTACT` | unset | URL or email for the User-Agent sent to metadata, art and lyrics providers. MusicBrainz may throttle unidentified clients. |
| `MODULO_PUBLIC_URL` | unset | Origin for [share links](sharing.md), including scheme and optional port. Defaults to the request address. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | Metadata service or mirror. Required. |
| `MODULO_LISTENBRAINZ_URL` | `https://labs.api.listenbrainz.org` | Similar artists for [recommendations](catalog.md#recommendations). Set to `off` to disable. |
| `MODULO_LISTENBRAINZ_API_URL` | `https://api.listenbrainz.org` | [Radio](catalog.md#radio) lookups. Accepts `off`. Defaults to off if the Labs URL is off and this variable is unset. |
| `MODULO_LRCLIB_URL` | `https://lrclib.net/` | Lyrics lookup. `off` still allows local [lyrics](catalog.md#lyrics). |
| `MODULO_YOUTUBE_DIRECT` | `on` | Try [direct requests](sources.md#asking-youtube-music-directly) before yt-dlp. `off` skips direct requests. |
| `MODULO_TRUSTED_PROXIES` | unset | Comma-separated addresses or CIDR ranges allowed to supply client addresses via `X-Forwarded-For`. |

## HTTPS

Modulo serves HTTP. For public access, terminate HTTPS at a reverse proxy.
When the proxy and native server share a host, keep the default loopback
binding. Set `MODULO_TRUSTED_PROXIES=127.0.0.1` only if that is the
proxy's connecting address and you trust local connections. Otherwise
[verify the peer address](../site/pages/start/outside.md#verify-the-proxy-address)
before configuring trust. Sign-in limits depend on this address.

Use [Caddy](../site/pages/start/outside.md#caddy) or adapt this nginx
configuration. Forward range requests for seeking and WebSocket upgrades
for devices and parties.

```nginx
# In the http context, outside the server block
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 443 ssl;
    server_name music.example.com;
    ssl_certificate     /etc/ssl/music.example.com/fullchain.pem;
    ssl_certificate_key /etc/ssl/music.example.com/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:4650;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 120s;
    }
}
```

## Web app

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

Open `http://127.0.0.1:4650/`. Serve the app at the root of its origin.
The browser connects to that server automatically. Flutter resources
load locally. Missing glyphs can require Google Fonts, and online searches
and streaming need their respective services.

The server sets `Cache-Control: no-cache` so browsers revalidate assets
(304 if unchanged). It serves adjacent `.br` or `.gz` copies when supported.
Extensionless app routes return `index.html`. The API owns `/api`.

The browser requests `"cookie":true` and receives `modulo_session`
(`HttpOnly`, `SameSite=Strict` and `Secure` over HTTPS). Cookie requests
at sign-in and state changes authenticated by cookie require
`X-Modulo-Client` or return 403 `client_header_required`. Opening the app
renews the 400-day cookie lifetime. The server expires [sessions](accounts.md#sessions-and-sign-in-limits)
after 180 days of inactivity. Sign-out ends the session and clears the cookie.

When IndexedDB is available, the browser can retain pages, the queue and
pending changes across reloads. It has no offline audio downloads. See
[offline behavior](offline.md) and [browser playback](playback.md).

## The music folder

Before opening the database, the server lists the folder and checks that
it can create and remove a temporary file. Mount additional read-only
collections in subfolders. See [Docker volumes](docker.md#volumes).

Modulo scans at startup and on **Scan now**. A rendition is one audio
file for a track. Lossless files rank first, then resolution or bitrate.
For each new or changed file the scanner checks tags in this order.

1. Match a MusicBrainz recording ID.
2. Match title, disc and track number within the same album title and album artist.
3. Create catalog records. Untagged files use the filename and “Unknown Artist.”

Scans skip hidden paths and unchanged files. They run without a
MusicBrainz lookup. Removing a file removes its rendition and can remove
records whose only source was that file. Favorites, playlist entries and
played songs can remain without audio. Link and YouTube records have
separate lifetimes. See [retention](persistence.md).

## Saving into the music folder

Modulo saves new downloads in `MODULO_MUSIC_DIR` when someone keeps
the track in a library, favorites, a playlist, a collection or a share
link. Temporary streams stay in the data directory.

New files use catalog tags for
title, artist, album, album artist, track, disc, release date and MusicBrainz IDs.

- Example paths include `Album Artist/Album/01 Title.opus`,
  `Album Artist/Album/2-01 Title.opus` and `Artist/Title.opus` for a single
  track without an album. The extension follows the format.
- For multiple albums, Modulo prefers a saved album, then a studio album
  over a single or compilation, then the earliest. It replaces invalid
  Windows filename characters and adds a number on collision.
- Across drives, Modulo copies to a hidden file before renaming it.
  If writing fails, the download fails. Retry after fixing the folder.

Modulo tracks which files it saved. An [upgrade](sources.md#upgrades) can
delete the previous Modulo copy and empty directories it leaves behind.
User-supplied files stay in place. Only albums from user-supplied files
populate new accounts automatically.

## Administration

Open **Administration** from the account menu or Settings as an
administrator. Visible pages poll status every five seconds and other
data every minute. The app rechecks roles on startup, foregrounding and
opening the account menu.

| Card | What to check |
|---|---|
| Needs attention | Missing tools or contact, YouTube Music cooldowns, incomplete scans or less than 5 GiB free. |
| Server | Version, uptime, yt-dlp and ffmpeg checks, separate YouTube Music retry times for streams and searches. |
| Library | Album, track and audio counts, unreadable files, **Scan now** and analysis progress. |
| Fetches and upgrades | Waiting and active jobs, recent failed songs and errors. Includes streamed and favorited songs without requester names. |
| Storage and Cache | Disk use, space remaining and [cleanup limits](persistence.md). |
| Accounts | Create or rename accounts. Manage other users' roles, access, passwords and deletion. See [privacy and consequences](accounts.md#account-changes). |
| Audio sources | Configure, test and reorder [providers](sources.md). |
| Metadata sources | Configure MusicBrainz, Cover Art Archive, Wikimedia, ListenBrainz Labs, ListenBrainz and LRCLIB. MusicBrainz is required. The public endpoint allows one request per second. Set a higher rate only for a suitable mirror. Wikimedia has a fixed address. |
| Contact | Set the URL or email sent to those metadata providers. |
| Public address | Set the external origin for generated links, for example `https://music.example.com`. Configure network access separately. |
