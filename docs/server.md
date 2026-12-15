# Running a server

How to run and set up the Modulo server. [docker.md](docker.md) runs it in
Docker, with yt-dlp, ffmpeg and the web app built in; what follows holds
either way.

## Running it

From the repository's root, with Rust installed:

```bash
cargo run -p modulo-server
```

## Environment

Configuration is by environment variable:

| Variable | Default | Purpose |
|---|---|---|
| `MODULO_BIND` | `127.0.0.1:4650` | Address the server listens on. |
| `MODULO_DATA_DIR` | `data` | Folder for the SQLite database (`modulo.db`), fetched audio (`audio/`), pictures (`art/`), songs being streamed (`streaming/`) and songs converted to lower bitrates (`transcodes/`). |
| `MODULO_MUSIC_DIR` | none | Folder of audio files to serve. Without it, no local files are served. |
| `MODULO_SAVE_TO_MUSIC_DIR` | `off` | `on` saves fetched audio into the music folder, filed and tagged, instead of into `audio/` under the data folder. Needs `MODULO_MUSIC_DIR`, and the server needs write access to it. See [Saving into the music folder](#saving-into-the-music-folder). |
| `MODULO_WEB_DIR` | none | The web app, as `flutter build web` leaves it (`app/build/web`), to serve at `/`. Without it, only the API is served. See [Web app](#web-app). |
| `MODULO_YTDLP` | none | The yt-dlp program, as a path or as a name on `PATH`. Without it, the server fetches and streams no audio. See [Fetching audio](sources.md#fetching-audio) and [Streaming](playback.md#streaming). |
| `MODULO_FFMPEG` | `ffmpeg` | The ffmpeg program, as a path or as a name on `PATH`. Used to decode audio the server cannot decode by itself when measuring loudness, and, where it has libopus, to convert songs to lower bitrates. See [Loudness](playback.md#loudness-and-levels) and [Lower bitrates](playback.md#lower-bitrates). |
| `MODULO_CONTACT` | none | A URL or email address sent, in the User-Agent, to MusicBrainz and the other services the server asks for metadata, pictures and lyrics. They ask every client for one, and MusicBrainz may throttle clients without it. A contact set in Administration is sent instead; this is sent where none is, so it can be left unset. |
| `MODULO_PUBLIC_URL` | none | The address people outside reach the server at, such as `https://music.example.org`: share links, and what other sites are told of them, are made with it. Only a scheme and a host (and port). An address set in Administration is used instead; where neither is set, a link is made with the address it was asked at, which behind a tunnel or proxy is usually what it should be. See [Share links](sharing.md). |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or a mirror of it. Administration can point it elsewhere and say how often it is asked (see [Administration](#administration)); this is used where it has not. |
| `MODULO_LISTENBRAINZ_URL` | `https://labs.api.listenbrainz.org` | Where artists like the ones played here are asked for, for recommendations. `off` asks nobody. See [Recommendations](catalog.md#recommendations). Administration can turn it on or off and point it elsewhere; this is used where it has not. |
| `MODULO_LISTENBRAINZ_API_URL` | `https://api.listenbrainz.org` | Where radio asks for songs by an artist and by artists like them. `off` asks nobody, and radio plays from the library alone; off too when `MODULO_LISTENBRAINZ_URL` is `off` and this is not set. See [Radio](catalog.md#radio). Administration can change it, as above. |
| `MODULO_LRCLIB_URL` | `https://lrclib.net/` | Where lyrics are looked up. `off` looks up none; lyrics in the music folder are found all the same. See [Lyrics](catalog.md#lyrics). Administration can change it, as above. |
| `MODULO_YOUTUBE_DIRECT` | `on` | Whether YouTube Music is asked directly, before yt-dlp, when searching and streaming. `off` asks only yt-dlp. See [Asking YouTube Music directly](sources.md#asking-youtube-music-directly). |
| `MODULO_TRUSTED_PROXIES` | none | Reverse proxies in front of the server, as addresses or CIDR ranges separated by commas, such as `127.0.0.1`. Only these are believed when they say, in `X-Forwarded-For`, who a request comes from. See [HTTPS](#https). |

## HTTPS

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

## Web app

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

## The music folder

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
out in [persistence.md](persistence.md).

## Saving into the music folder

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
- Its rendition is a file of the music folder that remembers the server saved
  it, so a scan finds it unchanged. When better audio replaces it (see
  [Upgrades](sources.md#upgrades)), the server deletes it, and the folders it
  leaves empty. Files the server did not save are never deleted, and they
  alone are put in each new account's library.

Where the data and music folders are on different drives, the file is
copied across under a hidden name and renamed into place, so a scan never
sees half a file. If the music folder cannot take the file, as when the
server may not write there, the server keeps it in its own folder as before
and logs why. Audio fetched before the setting was turned on stays where it
is.

## Administration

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
  go. See [persistence.md](persistence.md).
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
