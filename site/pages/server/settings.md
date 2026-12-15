# Settings

Most of Modulo is set up in the app, under **Administration**. A few things
are set before the server starts, as environment variables: in `.env` beside
`compose.yaml`, or under `environment:` in your own Compose file.

## For Docker Compose

Read by the `compose.yaml` that comes with Modulo:

| Variable | Default | What it does |
|---|---|---|
| `MODULO_MUSIC_FOLDER` | `./music` | Your music folder on this machine. |
| `MODULO_MUSIC_MODE` | `rw` | `ro` mounts it read-only, so Modulo never writes there. |
| `MODULO_PORT` | `4650` | The port on this machine. |
| `MODULO_UID`, `MODULO_GID` | `1000` | The user and group the server runs as. Use the owner of your folders: `568` on TrueNAS. |
| `MODULO_IMAGE` | `ghcr.io/certainhuman/modulo-music:<version>` | The image to run. `modulo-server:local` to [build it yourself](../start/server.md#build-it-yourself). |

## For the server

| Variable | Default | What it does |
|---|---|---|
| `MODULO_CONTACT` | none | A web or email address sent to MusicBrainz and the other services Modulo looks things up on, which ask for one. **Administration** → **Contact** does the same. |
| `MODULO_PUBLIC_URL` | none | The address people reach the server at from outside, such as `https://music.example.com`, for [share links](../use/share-links.md). **Administration** → **Public address** does the same. |
| `MODULO_TRUSTED_PROXIES` | none | The addresses of a reverse proxy or Cloudflare Tunnel in front of the server, separated by commas. See [Reach it from outside](../start/outside.md). |
| `MODULO_SAVE_TO_MUSIC_DIR` | `off` | `on` saves music Modulo fetches into your music folder, filed and tagged. See [Your music folder](../music/music-folder.md#saving-what-modulo-fetches-into-the-folder). |
| `MODULO_YOUTUBE_DIRECT` | `on` | `off` asks YouTube Music only through yt-dlp, which is slower. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or your own mirror of it. |
| `MODULO_LISTENBRAINZ_URL` | ListenBrainz Labs | Where similar artists come from, for Home. `off` turns it off. |
| `MODULO_LISTENBRAINZ_API_URL` | ListenBrainz | Where radio finds songs. `off` plays radio from the library alone. |
| `MODULO_LRCLIB_URL` | `https://lrclib.net/` | Where lyrics are looked up. `off` uses only lyrics in your music folder. |

**Administration** → **Metadata sources** can also switch the last four off,
or point them at a mirror, without a restart.

## Set by the image

The Docker image sets these, and you rarely need to change them:

| Variable | In the image | What it is |
|---|---|---|
| `MODULO_BIND` | `0.0.0.0:4650` | The address and port inside the container. |
| `MODULO_DATA_DIR` | `/data` | Where the database, fetched music and pictures live. |
| `MODULO_MUSIC_DIR` | `/music` | Your music folder. |
| `MODULO_WEB_DIR` | the web app | Empty to serve no web app, only the apps' API. |
| `MODULO_YTDLP`, `MODULO_FFMPEG` | the bundled ones | The yt-dlp and ffmpeg programs. |

## In the app

![Administration: the server and its tools, the accounts, the library, and the audio sources](../images/admin-desktop.webp){ .shot loading=lazy }

**Administration**, in the account menu, is for administrators:

- **Needs attention**, only when something's wrong.
- **Server**: its version, and the versions of yt-dlp and ffmpeg.
- **Library**: albums and songs, and **Scan now** for the music folder.
- **Fetches and upgrades**: what's waiting, and what failed and why.
- **Storage**: what takes how much room.
- **Cache**: how long songs nobody saved are kept, and how much room they
  and their pictures may take.
- **Accounts**: see [Accounts](accounts.md).
- **Audio sources**: YouTube Music, [Soulseek, and Prowlarr with
  qBittorrent](../music/better-audio.md).
- **Metadata sources**: MusicBrainz, cover art, lyrics, radio and similar
  artists.
- **Contact** and **Public address**.
