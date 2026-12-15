# Running the server in Docker

The repository's `Dockerfile` builds an image of the server with everything
it runs beside it, and `compose.yaml` runs that image with its data kept in a
volume and your music folder mounted. Each release publishes the image on
GitHub's container registry, for x86-64 machines:

```text
ghcr.io/certainhuman/modulo-music:0.15.0   # one release
ghcr.io/certainhuman/modulo-music:0.15     # the latest 0.15.x
ghcr.io/certainhuman/modulo-music:latest   # the latest release
```

It is the same image as the release's `modulo-server-<version>.tar.gz`
(see Running it without the registry). On another kind of machine, such as
ARM, build it (see Building it yourself).

The image holds:

- `modulo-server`, built from this checkout in release mode;
- [yt-dlp](https://github.com/yt-dlp/yt-dlp), its standalone Linux build, at
  the latest release when the image was built;
- ffmpeg and ffprobe, built from source with ffmpeg's own codecs and formats
  only, which covers every audio format the server meets: yt-dlp needs both
  to turn what YouTube sends into an audio file, and the server decodes with
  ffmpeg what it cannot measure the loudness and levels of by itself, such as
  Opus, the songs it streams from YouTube among them, and takes the copy it
  keeps of a streamed song out of its video wrapping. libopus is added, with
  which the server converts songs for connections too slow to carry them as
  they are (`?max_kbps=` on the stream routes), and libmp3lame: a share
  link's songs download as Opus or MP3 as well as their own file;
- the system's CA certificates, against which MusicBrainz, ListenBrainz,
  LRCLIB, the Cover Art Archive and YouTube are checked;
- [tini](https://github.com/krallin/tini) as process 1, which passes signals
  on to the server and reaps what yt-dlp leaves behind.

It is based on Debian 13 (trixie) slim, is about 180 MB unpacked and 90 MB
compressed, and runs without privileges as an ordinary user: `modulo`
(1000:1000), or whichever user it is given (see Running as another user).

## Quick start

First, say where your music is, and give MusicBrainz the contact it asks
every client for, in a `.env` file beside `compose.yaml` (or in the shell).
The contact can instead be set later, in the app's Administration:

```bash
MODULO_MUSIC_FOLDER=/srv/music
MODULO_CONTACT=you@example.org
# The port on this machine, 4650 unless set.
MODULO_PORT=4650
```

Without `MODULO_MUSIC_FOLDER`, the music is read from `./music`, which Docker
creates, empty, if it is not there. Then, from the repository's root:

```bash
docker compose up -d
```

This downloads the image, `ghcr.io/certainhuman/modulo-music:0.15.0`, and
starts the server. **Create the administrator account at once**, from the
app pointed at `http://<this machine>:4650`: until an account exists,
anyone who can reach the server can claim it.

`compose.yaml` names the image at the checkout's own version, with
`pull_policy: missing`: Docker downloads it only when it doesn't have it.
If the download fails, as on a checkout whose version isn't released yet,
Compose builds the image from the checkout instead, which takes a few
minutes the first time.

`docker compose logs -f` follows the server's log; `docker compose ps` shows
whether it is healthy. After changing `.env` or `compose.yaml`,
`docker compose up -d` again applies the change.

Every variable `compose.yaml` reads:

| Variable | Default | |
|---|---|---|
| `MODULO_MUSIC_FOLDER` | `./music` | The music folder on this machine. |
| `MODULO_MUSIC_MODE` | `rw` | How it is mounted: `rw`, so that the server can save fetched tracks into it, or `ro` to have it only ever read. |
| `MODULO_UID`, `MODULO_GID` | `1000` | The user and group the server runs as. See Running as another user. |
| `MODULO_PORT` | `4650` | The port on this machine. |
| `MODULO_IMAGE` | `ghcr.io/certainhuman/modulo-music:0.15.0` | The image to run. See Building it yourself. |
| `MODULO_CONTACT` | none | Passed on to the server. See Environment. |
| `MODULO_PUBLIC_URL` | none | Passed on to the server: the address share links are made with. See Environment. |
| `MODULO_TRUSTED_PROXIES` | none | Passed on to the server. See Behind a reverse proxy. |

Only the last three reach the server; the others are for Compose.

## Without Compose

```bash
docker volume create modulo-data
docker run -d --name modulo --restart unless-stopped \
  -p 4650:4650 \
  -v modulo-data:/data \
  -v /srv/music:/music \
  -e MODULO_CONTACT=you@example.org \
  --cap-drop ALL --security-opt no-new-privileges:true \
  ghcr.io/certainhuman/modulo-music:0.15.0
```

Add `--user 568:568` to run as another user.

## Volumes

| In the container | What | Mount |
|---|---|---|
| `/data` | The database (`modulo.db`), fetched audio (`audio/`) and pictures (`art/`). Everything the server knows lives here. | A named volume (`data` in `compose.yaml`), or a folder of your own. Read-write. |
| `/music` | Your music folder, scanned at start-up and whenever an administrator asks. | Read-write by default (`MODULO_MUSIC_MODE`). |

- **A folder of your own for `/data`** must exist before the server starts,
  and be writable by the user the server runs as. A named volume needs
  nothing: it starts out writable by any user.
- **The music folder** must be readable by that user, and writable too if
  the server is to save fetched tracks into it, which
  `MODULO_SAVE_TO_MUSIC_DIR=on` asks of it (see
  [Saving into the music folder](server.md#saving-into-the-music-folder)). If the server should only
  ever read it, mount it read-only: `MODULO_MUSIC_MODE=ro`, or `:ro` on the
  mount. Without a mount, `/music` is an empty folder and no local files are
  served.
- **slskd and qBittorrent.** Their downloads folders, which an administrator
  enters in the app's Administration, are read by the server *as it sees them*.
  Mount each into the container, read-only is enough since the server copies
  what it takes, and enter the path inside the container, such as
  `/downloads/slskd`:

  ```yaml
      volumes:
        - /srv/slskd/downloads:/downloads/slskd:ro
  ```

### Backing up

Stop the server, so the database is not being written, and copy the volume:

```bash
docker compose stop
docker run --rm -v modulo_data:/data:ro -v "$PWD":/backup debian:trixie-slim \
  tar -czf /backup/modulo-data.tar.gz -C /data .
docker compose start
```

(`modulo_data` is the volume of the Compose project named `modulo`; `docker
volume ls` lists it.) With a folder of your own for `/data`, back up that
folder, or the dataset it is on, while the server is stopped.

## Running as another user

The server runs as 1000:1000 unless given another user. To read and write
folders that belong to someone else, run it as their owner:
`MODULO_UID` and `MODULO_GID` with `compose.yaml`, `user:` in a Compose file
of your own, or `--user` with `docker run`. On TrueNAS, apps' folders belong
to the `apps` user, 568:568:

```yaml
    user: "568:568"
```

Any user works; it need not exist in the image. The folders mounted for
`/data` and `/music` must be that user's (or writable by it); a named volume
and yt-dlp's own folder are writable by every user, so yt-dlp can still
update itself in place.

## Environment

The image sets these, so that the server works as it is:

| Variable | In the image | |
|---|---|---|
| `MODULO_BIND` | `0.0.0.0:4650` | All of the container's addresses. Which of the host's addresses it is reachable on is decided by the published port (`ports:` or `-p`). |
| `MODULO_DATA_DIR` | `/data` | |
| `MODULO_MUSIC_DIR` | `/music` | |
| `MODULO_YTDLP` | `/opt/yt-dlp/yt-dlp` | The bundled yt-dlp. |
| `MODULO_FFMPEG` | `/opt/ffmpeg/bin/ffmpeg` | The bundled ffmpeg. |
| `MODULO_WEB_DIR` | `/usr/share/modulo/web` | The web app, built into the image and served at `/`. Set it empty to serve only the API. |
| `NO_COLOR` | `1` | Plain log lines, without terminal colors. |
| `XDG_CACHE_HOME` | `/tmp/cache` | Where yt-dlp keeps its cache, whatever the user. |

Every other variable in [server.md](server.md#environment) can be set in `compose.yaml`'s
`environment:` (or with `-e`), and keeps its default otherwise. The ones most
worth setting:

- `MODULO_CONTACT`: a URL or email address sent, in the User-Agent, to
  MusicBrainz and the other services the server asks for metadata,
  pictures and lyrics. A contact set in the app's Administration is sent
  instead, from the next request on, with no restart. Without either, the
  server logs a warning at start-up, Administration says it needs
  attention, and MusicBrainz may throttle it.
- `MODULO_TRUSTED_PROXIES`: see Behind a reverse proxy.
- `MODULO_SAVE_TO_MUSIC_DIR`: `on` saves fetched tracks into `/music` as
  `Artist/Album/01 Title.opus`, tagged, instead of into `/data`. The music
  folder must then be mounted read-write and be writable by the server's
  user.
- `MODULO_LISTENBRAINZ_URL`, `MODULO_LISTENBRAINZ_API_URL`,
  `MODULO_LRCLIB_URL`, `MODULO_YOUTUBE_DIRECT`: `off` turns each off.

## Upgrading

```bash
git pull
docker compose up -d
```

The new `compose.yaml` names the new version's image, which Compose
downloads, and the container is replaced by one from it, with the same
volume. The server brings the database up to date by itself when it starts.
Back up `/data` first (see Backing up) if you want to be able to go back: a
database moved forward cannot be opened by an older server.

With a Compose file of your own, change the version in `image:` and run
`docker compose up -d`. A file that names `:latest` or `:0.15` instead is
brought up to date with `docker compose pull && docker compose up -d`; when
it says `pull_policy: missing`, as `compose.yaml` does, `docker compose
pull` skips an image it already has, and `docker compose pull --policy
always` is needed.

A new image also brings the yt-dlp release that was current when it was
built (see below). `docker image prune` removes the images left unused.

## Building it yourself

The published image is for x86-64. To run the server on another kind of
machine, such as ARM, or with changes of your own, build the image from the
checkout, under a name of its own so that it isn't taken for the published
one. In `.env`:

```bash
MODULO_IMAGE=modulo-server:local
```

Then `docker compose up -d --build` builds it, which takes a few minutes
the first time (see Building), and starts the server. After `git pull`, the
same command builds the new version. Rebuilding also brings yt-dlp up to
date (see below).

## Running it without the registry

For a machine that can't reach ghcr.io, each release also has the image as
an archive that `docker load` takes, `modulo-server-<version>.tar.gz`,
about 90 MB:

```bash
docker load -i modulo-server-0.15.0.tar.gz
```

It loads as `modulo-server:0.15.0`. Name that in `MODULO_IMAGE`, or in
`image:` in a Compose file of your own, and Compose runs it without
downloading anything.

An image built here can be carried over the same way, such as to a NAS
with little memory to spare for a Rust build. Build on a machine of the
same kind as the one it runs on (both x86-64, or both ARM), or add
`--platform linux/amd64` (or `linux/arm64`) to `docker build`. Where the
user on the other machine can run `docker` without a password:

```bash
docker compose build
docker save modulo-server:local | gzip | ssh nas docker load
```

**Updating** is the same again: load the new image, name it in `image:` if
its name changed, and have the container recreated from it: `docker
compose up -d`, or on TrueNAS, edit the app and save it. Restarting the
container alone keeps the image it was created from.

### On TrueNAS SCALE

As a custom app installed with Install via YAML:

```yaml
services:
  server:
    image: ghcr.io/certainhuman/modulo-music:0.15.0
    restart: unless-stopped
    user: "568:568"
    ports:
      - "4650:4650"
    environment:
      MODULO_CONTACT: you@example.org
      MODULO_SAVE_TO_MUSIC_DIR: "on"
    volumes:
      - /mnt/tank/apps/modulo/data:/data
      - /mnt/tank/media/music:/music:rw
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
```

- Change the two paths to datasets of yours, and create them first, owned
  by `apps` (568:568), or by the user named in `user:`. A folder that does
  not exist is created by Docker owned by root, and the server cannot write
  to it.
- The image's health check needs nothing here; TrueNAS shows it.
- `/mnt/tank/apps/modulo/data` is everything the server knows: snapshot or
  back up that dataset.
- To upgrade, edit the app, change the version in `image:`, and save.

## Keeping yt-dlp current

YouTube changes often, and an old yt-dlp soon stops working. When fetching
or streaming starts failing with what yt-dlp said, update it, in one of two
ways:

- **Update it in place**, for a quick fix:

  ```bash
  docker compose exec server yt-dlp -U
  ```

  (or `docker exec <container> yt-dlp -U`, such as from TrueNAS's shell).
  The server uses the new yt-dlp from its next run of it, without a restart.
  The update lasts until the container is replaced, as by a new image or a
  change to the app's settings; a restart keeps it. When a fix is only in
  yt-dlp's nightly builds so far, `yt-dlp --update-to nightly` takes the
  latest of those.
- **A new image**: the next release's, or one you build (see Building it
  yourself; `docker compose up -d --build`, or build and carry it over as
  above). The image takes the latest yt-dlp release whenever it is built:
  Docker checks the download for a newer one on every build, so a rebuild is
  quick when only yt-dlp has changed, and nothing needs clearing. This is
  the lasting way.

In the app's Administration, the YouTube Music source's Check button has the
server run yt-dlp and say which version it found.

### Choosing which yt-dlp is built in

The build argument `YTDLP_RELEASE_URL` says where yt-dlp is downloaded from.
Set it under `build:` → `args:` in `compose.yaml`, or with `--build-arg`:

| To build in | `YTDLP_RELEASE_URL` |
|---|---|
| The latest release (the default) | `https://github.com/yt-dlp/yt-dlp/releases/latest/download` |
| One release, such as 2026.10.26 | `https://github.com/yt-dlp/yt-dlp/releases/download/2026.10.26` |
| The latest nightly build | `https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download` |

Whichever it is, the download is checked against the checksums published
with it.

### Deno

yt-dlp recommends a JavaScript runtime for YouTube, and looks for Deno.
Without one it still finds YouTube's audio today, but warns that this is
deprecated and that some formats may be missing. Deno adds about 90 MB to
the image (45 MB compressed), so it is left out of the published image and
of your own builds unless asked for with the build argument `DENO=on`. With
an image of your own (see Building it yourself):

```bash
docker compose build --build-arg DENO=on && docker compose up -d
```

or `DENO: "on"` under `build:` → `args:` in `compose.yaml`. If yt-dlp starts
failing for want of a JavaScript runtime, this is the fix.

## Behind a reverse proxy

To add HTTPS with a proxy on the same machine, publish the port on loopback
only, so that nothing reaches the server except through the proxy:

```yaml
    ports:
      - "127.0.0.1:4650:4650"
```

Docker hands the proxy's connections to the server from its own network,
so the server sees them coming from the network's gateway rather than from
`127.0.0.1`. Tell it to believe that address about who is connecting; trust
all of Docker's usual private range, since the gateway's address depends on
the network Docker created:

```yaml
    environment:
      MODULO_TRUSTED_PROXIES: 172.16.0.0/12
```

Only do this when the port is published on loopback only: anyone who could
connect directly from that range could otherwise claim to be someone else.

### Behind a Cloudflare Tunnel

With a [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/),
`cloudflared` connects out to Cloudflare and passes requests for your public
hostname on to the server. Every request then comes from `cloudflared`, and
Cloudflare adds the visitor's own address to `X-Forwarded-For`. Trusting
`cloudflared`'s address, and nothing else, lets the server see who each
request is from, so that its limits on wrong passwords apply to each
visitor rather than to everyone at once.

**Create the administrator account before the public hostname goes live.**
Until it exists, anyone on the internet who finds the hostname can claim the
server.

The simplest is to run `cloudflared` beside the server, in the same Compose
file, at an address of its own on a network of known addresses:

```yaml
services:
  server:
    # ...as above, and:
    environment:
      MODULO_TRUSTED_PROXIES: 172.30.46.10
  cloudflared:
    image: cloudflare/cloudflared:latest
    command: tunnel --no-autoupdate run
    environment:
      TUNNEL_TOKEN: <the tunnel's token>
    restart: unless-stopped
    networks:
      default:
        ipv4_address: 172.30.46.10

networks:
  default:
    ipam:
      config:
        - subnet: 172.30.46.0/24
```

In Cloudflare's dashboard, point the public hostname at `http://server:4650`.
If Docker says the address pool overlaps another network's, choose another
`/24` that is free, and change all three addresses to match. The server's
port need not be published at all for the tunnel; publish it only if you
also want to reach the server directly on your own network.

If `cloudflared` runs somewhere else, such as its own TrueNAS app or another
machine, point the public hostname at `http://<the NAS's address>:4650` and
find which address its requests arrive from: before setting
`MODULO_TRUSTED_PROXIES`, sign in once with a wrong password through the
public hostname. The server's log then says
`sign-in with a wrong username or password address=…`, and that address is
the one to trust. Afterwards, the same test should log your own public
address instead.

## Health and stopping

The image's health check asks the server's `/health` route every 30 seconds;
`docker compose ps` shows the result. `docker compose stop` asks the server
to stop with SIGINT, the signal it shuts down cleanly on, and it does so
within seconds.

## Building

- **The server and the web app are built.** The build context is limited by
  `.dockerignore` to the workspace's manifests, `crates/`, the app's Rust
  bridge, which Cargo needs to read the workspace, and what the web app is
  built from (`app/lib/`, `app/web/`, `app/assets/` and its packages). A
  local `data/`, `target/`, `app/build/` or the app's platform folders never
  reach the image.
- **The web app** is built with Flutter, cloned from its own repository at
  `FLUTTER_VERSION` (`3.50.0`, the app's), and served by the server at `/`.
  It is built with `--no-web-resources-cdn`, so a browser loads all of it
  from the server and the page works without the internet. Brotli and gzip
  copies are built beside each file, which the server sends to browsers
  that take them. Note that it is
  the checkout as it is, uncommitted changes included, that is built.
- **Caching.** Dependencies are built in a layer of their own, from the
  manifests and `Cargo.lock` alone, so changing the server's code rebuilds
  only the workspace's own crates. ffmpeg is built once and kept until its
  version changes.
- **Build arguments**, besides the ones above: `FLUTTER_VERSION` (`3.50.0`), `RUST_VERSION` (`1.97`),
  `DEBIAN_RELEASE` (`trixie`), `FFMPEG_VERSION` with `FFMPEG_SHA256`, and
  `CARGO_CHEF_VERSION`.
- **The image's tag** follows the server's version in `Cargo.toml`
  (`0.15.0`). When that changes, change the default of `MODULO_IMAGE` in
  `compose.yaml` to match, and the other places
  [releasing.md](releasing.md#cutting-a-release) lists.
- **A newer ffmpeg.** Download the release and its signature from
  <https://ffmpeg.org/download.html>, check the signature against FFmpeg's
  release key (fingerprint `FCF9 86EA 15E6 E293 A564 4F10 B432 2F04 D676
  58D8`), and change `FFMPEG_VERSION` and `FFMPEG_SHA256` in the
  `Dockerfile` to the release and its SHA-256.
- **Platforms.** The image builds for `linux/amd64`, and the `Dockerfile`
  also picks the arm64 builds of yt-dlp and Deno for `linux/arm64`. Releases
  publish the `linux/amd64` image only.

How long a build takes, measured on a 16-core machine:

| Build | Time |
|---|---|
| The first, with no cache (once the Rust and Debian base images are downloaded) | about 2 minutes 20 seconds |
| The web app's stage, the first time: Flutter cloned and set up (about 2 minutes), then the app built (about 1 minute 15 seconds), alongside the server's | about 3 minutes 35 seconds in all |
| After changing the server's code | about 17 seconds |
| With nothing changed, yt-dlp checked for a new release | about 5 seconds |
