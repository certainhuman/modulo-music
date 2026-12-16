# Running the server in Docker

## Quick start

The x86-64 release image includes the server, web app, yt-dlp and ffmpeg.
For ARM64, [build locally](#building-it-yourself).

**Start on a trusted network.** Anyone who reaches a new server can
create the first administrator. Finish setup before enabling remote access.

Install Git and Docker with Compose, then get the supplied configuration.

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
```

Start with the default `./music` folder or set `MODULO_MUSIC_FOLDER` to
an existing folder in a private `.env` beside `compose.yaml`. For read-only
access, add `MODULO_MUSIC_MODE=ro`. Check [permissions](#volumes) first.

```bash
docker compose up -d
docker compose ps
```

When healthy, open `http://localhost:4650` on the host and
[create the first account](../site/pages/start/first-sign-in.md).
If startup fails, inspect `docker compose logs -f server`. The health
check requests `/health` every 30 seconds. `docker compose stop` sends
SIGINT for a clean shutdown.

## Without Compose

This Bash example uses a named data volume. Replace the existing music
path with your own. It publishes on loopback only.

```bash
docker run -d --name modulo --restart unless-stopped \
  --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges:true \
  -p 127.0.0.1:4650:4650 \
  -v modulo-data:/data -v /srv/music:/music:ro \
  ghcr.io/certainhuman/modulo-music:0.15.0
```

## Volumes

| Mount | Supplied Compose file | Required access |
|---|---|---|
| `/data` | `modulo_data` by default | Read and write for the database, fetched files and caches. The standalone example uses `modulo-data`. |
| `/music` | `./music`, mounted read-write by default | Read for scanning. Write only to [save fetched audio](server.md#saving-into-the-music-folder) here. |

Create host folders before starting. Set the numeric UID and GID to an
account with the required permissions. Ownership alone does not determine
access. For a [custom Compose file](../site/pages/start/server.md#with-your-own-compose-file)
or [TrueNAS](../site/pages/start/server.md#on-truenas), use the host's
paths and IDs. To enable saving, mount `/music` read-write and set
`MODULO_SAVE_TO_MUSIC_DIR=on`.

### Backing up

Verify the actual mounted volume before archiving it. Stop the server,
back up `/data`, check for `modulo.db` in the archive and restart.
Back up your music, Compose file and environment separately. Protect
off-host copies as carefully as source credentials. Follow the
[backup and restore procedure](../site/pages/server/backups.md).

## Environment

The supplied [Compose file](../compose.yaml) reads these inputs from
the shell or `.env`. Keep secrets out of version control.

| Compose input | Default |
|---|---|
| `MODULO_IMAGE` | Release image pinned in `compose.yaml` |
| `MODULO_UID`, `MODULO_GID` | `1000` each |
| `MODULO_PORT` | `4650` on the host |
| `MODULO_MUSIC_FOLDER`, `MODULO_MUSIC_MODE` | `./music`, `rw` |

It also passes four settings to the server from those inputs —
`MODULO_CONTACT`, `MODULO_PUBLIC_URL`, `MODULO_TRUSTED_PROXIES` and
`MODULO_SAVE_TO_MUSIC_DIR`. For any other [server variable](server.md#environment),
add a line under the existing `services.server.environment`, for example
`MODULO_YOUTUBE_DIRECT: "off"`. Run `docker compose up -d` after edits.
With `docker run`, pass server variables with `-e`.

| Image setting | Value |
|---|---|
| `MODULO_BIND` | `0.0.0.0:4650` inside the container |
| `MODULO_DATA_DIR`, `MODULO_MUSIC_DIR` | `/data`, `/music` |
| `MODULO_YTDLP` | `/opt/yt-dlp/yt-dlp` |
| `MODULO_FFMPEG` | `/opt/ffmpeg/bin/ffmpeg` |
| `MODULO_WEB_DIR` | `/usr/share/modulo/web` (clear to disable the web app) |
| `XDG_CACHE_HOME`, `NO_COLOR` | `/tmp/cache`, `1` |

## Behind a reverse proxy

For a host proxy, replace the port mapping with `127.0.0.1:4650:4650`.
Forward WebSockets and byte ranges. [Verify the connecting address](../site/pages/start/outside.md#verify-the-proxy-address)
before trusting a proxy. Only trust addresses used exclusively by your proxy.

For a [Cloudflare Tunnel](../site/pages/start/outside.md#cloudflare-tunnel),
merge the tunnel service and network settings into the existing file.
Keep the token outside version control. Remove published ports for
tunnel-only access. Test sign-in, playback and **Devices** remotely.

## Upgrading

Back up first. A database migration may require the matching backup for
rollback. With the default image, run `git pull` and `docker compose up -d`.
Check for a `MODULO_IMAGE` override first. Follow the [upgrade guide](../site/pages/server/upgrading.md)
for pinned tags, moving tags and archives. Verify health and the running
version in **Administration → Server**.

## Building it yourself

Set `MODULO_IMAGE=modulo-server:local` in `.env` and run
`docker compose up -d --build` on x86-64 or ARM64. To transfer this
image to a machine of the same architecture, use
[Docker save and load](../site/pages/start/server.md#build-it-yourself).
To install the x86-64 release archive instead, follow
[Install without registry access](../site/pages/start/server.md#install-without-registry-access).

## Keeping yt-dlp current

[Diagnose failures and update yt-dlp](../site/pages/music/youtube-music.md#keeping-yt-dlp-current)
before rebuilding. An in-place update survives restarts until container
replacement. Build with `DENO=on` to include a JavaScript runtime.

## Maintainer notes

- `YTDLP_RELEASE_URL` selects a release download directory. The default
  is `https://github.com/yt-dlp/yt-dlp/releases/latest/download`.
  For a fixed build use `releases/download/<tag>` in that repository.
  For nightly builds use `https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download`.
  The build checks the published checksums.
- [Dockerfile](../Dockerfile) defines `FLUTTER_VERSION`, `RUST_VERSION`,
  `DEBIAN_RELEASE` and `CARGO_CHEF_VERSION`. The build uses uncommitted
  files included by [the build context](../.dockerignore). Dependency and
  ffmpeg layers are cached separately. The web build includes Flutter
  resources and precompressed Brotli and gzip assets.
- To update ffmpeg, verify the [release signature](https://ffmpeg.org/download.html)
  against the release key (`FCF9 86EA 15E6 E293 A564 4F10 B432 2F04 D676 58D8`).
  Update `FFMPEG_VERSION` and `FFMPEG_SHA256` together.
- Keep image tags aligned with [the release version](releasing.md#cutting-a-release).
