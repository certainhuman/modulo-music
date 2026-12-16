# Server settings

Select your account picture and open **Administration** to manage the
server. Only administrators can change these settings. For playback or
downloads on one device, open **Settings** instead.

## For Docker Compose

Edit the service in `compose.yaml`, then run `docker compose up -d`.
The [setup guide](../start/server.md#with-docker-compose) calls the service
`modulo`. The [repository's Compose file](../start/server.md#use-the-repositorys-compose-file)
calls it `server`.

| Setting | What to change |
|---|---|
| `volumes` | In `./music:/music`, replace `./music` with your [music folder](../music/music-folder.md) on the host. |
| `ports` | In `"4650:4650"`, change the first number to use a different port on the host. |
| `user` | Set the user and group IDs to an account that can read and write both folders. The default is `"1000:1000"`. |
| `image` | Use `ghcr.io/certainhuman/modulo-music:latest` for stable releases or `modulo-server:local` for a [local build](../start/server.md#build-it-yourself). |

## Server environment

Set these values under `environment:` in the same service. Add the block
if it's missing. For example, to set the public address for share links, use

```yaml
environment:
  MODULO_PUBLIC_URL: "https://music.example.com"
```

Values saved under **Contact** and **Public address** in Administration
override the environment values immediately. Clear a saved value to use
the environment again.

| Variable | Default | What it does |
|---|---|---|
| `MODULO_CONTACT` | none | An email address or URL included in requests to MusicBrainz, Cover Art Archive, Wikimedia, ListenBrainz and LRCLIB. |
| `MODULO_PUBLIC_URL` | none | The address people reach the server at from outside, such as `https://music.example.com`, for [share links](../use/share-links.md). |
| `MODULO_TRUSTED_PROXIES` | none | The addresses of a reverse proxy or Cloudflare Tunnel in front of the server, separated by commas. See [Access Modulo away from home](../start/outside.md). |

## Additional server variables

To use yt-dlp for all YouTube lookups, add this line under
`environment:` and run `docker compose up -d`.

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
| `MODULO_DATA_DIR` | `/data` | Database, cached audio and pictures. |
| `MODULO_MUSIC_DIR` | `/music` | Required writable music folder. |
| `MODULO_WEB_DIR` | `/usr/share/modulo/web` | Clear this value to disable the web app. |
| `MODULO_YTDLP`, `MODULO_FFMPEG` | Bundled executable paths | Used for fetching, analysis and conversion. |

## In the app

![Administration showing server status and audio sources](../images/admin-desktop.webp){ .shot loading=lazy }

Use the cards in **Administration** to check the server and change settings.

- **Needs attention** lists problems such as missing tools or low disk space.
- **Server** shows the server, yt-dlp and ffmpeg versions.
- **Library** shows album and song counts. Use **Scan now** to rescan the music folder.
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
