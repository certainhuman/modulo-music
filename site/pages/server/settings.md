# Server settings

Select your account picture and open **Administration** to manage the
server. Only administrators can change these settings. For playback or
downloads on one device, open **Settings** instead.

## For Docker Compose

Put these variables in `.env` beside the supplied `compose.yaml`.
Compose uses them to configure the container. After editing the file,
run `docker compose up -d`.

| Variable | Default | What it does |
|---|---|---|
| `MODULO_MUSIC_FOLDER` | `./music` | Your music folder on this machine. |
| `MODULO_MUSIC_MODE` | `rw` | `ro` mounts it read-only, so Modulo never writes there. |
| `MODULO_PORT` | `4650` | The port on this machine. |
| `MODULO_UID`, `MODULO_GID` | `1000` | Choose IDs with write access to `/data` and read access to `/music`. The TrueNAS example uses `568:568`. |
| `MODULO_IMAGE` | `ghcr.io/certainhuman/modulo-music:<version>` | The image to run. Set `modulo-server:local` to [build it yourself](../start/server.md#build-it-yourself). |

## Server environment

The supplied Compose file passes the following four settings from
`.env` to the server. In a custom Compose file, set them under
`services.server.environment`.

Values saved under **Contact** and **Public address** in Administration
override the environment values immediately. Clear a saved value to use
the environment again.

| Variable | Default | What it does |
|---|---|---|
| `MODULO_CONTACT` | none | An email address or URL included in requests to MusicBrainz, Cover Art Archive, Wikimedia, ListenBrainz and LRCLIB. |
| `MODULO_PUBLIC_URL` | none | The address people reach the server at from outside, such as `https://music.example.com`, for [share links](../use/share-links.md). |
| `MODULO_TRUSTED_PROXIES` | none | The addresses of a reverse proxy or Cloudflare Tunnel in front of the server, separated by commas. See [Access Modulo away from home](../start/outside.md). |
| `MODULO_SAVE_TO_MUSIC_DIR` | `off` | `on` saves music Modulo fetches in your music folder with tags. See [Your music folder](../music/music-folder.md#saving-what-modulo-fetches-into-the-folder). |

## Additional server variables

For these settings, add an entry to the server's existing `environment`
block. Setting them in `.env` alone has no effect with the supplied file.
For example, to use yt-dlp for all YouTube lookups, add this line and
run `docker compose up -d`.

```yaml
MODULO_YOUTUBE_DIRECT: "off"
```

| Variable | Default | What it does |
|---|---|---|
| `MODULO_YOUTUBE_DIRECT` | `on` | `off` disables direct requests. Searches for YouTube Music playlists require direct access. |
| `MODULO_MUSICBRAINZ_URL` | `https://musicbrainz.org` | MusicBrainz, or your own mirror of it. |
| `MODULO_LISTENBRAINZ_URL` | `https://labs.api.listenbrainz.org` | Similar artist recommendations for Home. Set to `off` to disable lookups. |
| `MODULO_LISTENBRAINZ_API_URL` | `https://api.listenbrainz.org` | Radio recommendations. Set to `off` to disable new lookups. |
| `MODULO_LRCLIB_URL` | `https://lrclib.net/` | Online lyrics service. Set to `off` for local lyrics only. |

In **Administration → Metadata sources**, you can change service addresses
without restarting. MusicBrainz stays enabled. You can change its request
rate for a private mirror. The other metadata sources can be disabled.
Setting `MODULO_LISTENBRAINZ_URL=off` also disables the radio API unless
you set `MODULO_LISTENBRAINZ_API_URL` separately.

## Set by the image

The Docker image supplies these defaults.

| Variable | In the image | What it is |
|---|---|---|
| `MODULO_BIND` | `0.0.0.0:4650` | The address and port inside the container. |
| `MODULO_DATA_DIR` | `/data` | Where the database, fetched music and pictures live. |
| `MODULO_MUSIC_DIR` | `/music` | Your music folder. |
| `MODULO_WEB_DIR` | `/usr/share/modulo/web` | Clear this value to disable the web app. |
| `MODULO_YTDLP`, `MODULO_FFMPEG` | Bundled executable paths | Used for fetching, analysis and conversion. |

## In the app

![Administration showing server status and audio sources](../images/admin-desktop.webp){ .shot loading=lazy }

Use the cards in **Administration** to check the server and change settings.

- **Needs attention** lists problems such as missing tools or low disk space.
- **Server** shows the server, yt-dlp and ffmpeg versions.
- **Library** shows album and song counts. Select **Scan now** to rescan files.
- **Fetches and upgrades** shows pending jobs and recent failures.
- **Storage** breaks down [disk usage](storage.md) by category.
- **Cache** sets retention times and size limits for unsaved audio and pictures.
- **Accounts** lets you [manage access and reset passwords](accounts.md).
- **Audio sources** lets you configure YouTube Music and
  [upgrade providers](../music/better-audio.md).
- **Metadata sources** controls lookups for music details, pictures, lyrics
  and recommendations. When editing a source, **Check** saves your changes
  before testing them.
- **Contact** identifies the server operator to metadata services.
- **Public address** sets the base URL for new share links.
