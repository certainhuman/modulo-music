# Run the server

The server is one Docker container. It holds everything it needs:
yt-dlp, ffmpeg and the web app. Run it on any machine that's on when you
want music: a PC, a home server or a NAS.

You need [Docker](https://docs.docker.com/get-docker/) with Compose, and
about 200 MB of room for the image, plus whatever your music takes.

## With Docker Compose

Get Modulo's code, say where your music is, and start it:

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
echo "MODULO_MUSIC_FOLDER=/path/to/your/music" > .env
docker compose up -d
```

Docker downloads the server's image, about 90 MB, and starts it. Then the
server is at `http://<this machine>:4650`. The image runs on x86-64
machines; on ARM, [build it yourself](#build-it-yourself).

!!! warning "Create your account right away"
    Until the first account exists, anyone who can reach the server can
    claim it. [First sign-in](first-sign-in.md) says how.

The `.env` file beside `compose.yaml` holds your settings:

```bash
# Your music. Without it, Modulo reads ./music.
MODULO_MUSIC_FOLDER=/srv/music
# A web or email address MusicBrainz can reach you at. It asks every
# server for one. You can set it later in the app instead.
MODULO_CONTACT=you@example.org
# The port, 4650 unless you change it.
MODULO_PORT=4650
```

After changing `.env`, run `docker compose up -d` again. A few more:

| Setting | Default | What it does |
|---|---|---|
| `MODULO_MUSIC_MODE` | `rw` | `ro` to have Modulo only ever read your music folder. |
| `MODULO_SAVE_TO_MUSIC_DIR` | `off` | `on` to save music Modulo fetches into your music folder, filed and tagged. |
| `MODULO_UID`, `MODULO_GID` | `1000` | The user the server runs as. Give the owner of your music folder. |
| `MODULO_PUBLIC_URL` | none | The address people outside use, for [share links](../use/share-links.md). |

[Settings](../server/settings.md) lists them all.

Useful commands, from the same folder:

```bash
docker compose logs -f   # follow the server's log
docker compose ps        # is it running and healthy?
docker compose stop      # stop it
```

## With your own Compose file

You don't need Modulo's code to run it. Put this in a `compose.yaml` of
your own, with your own folders:

```yaml
services:
  server:
    image: ghcr.io/certainhuman/modulo-music:0.15.0
    restart: unless-stopped
    user: "1000:1000"
    ports:
      - "4650:4650"
    environment:
      MODULO_CONTACT: you@example.org
    volumes:
      - ./data:/data
      - /srv/music:/music
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
```

```bash
docker compose up -d
```

- `/data` holds everything Modulo knows: the database, fetched music and
  pictures. Create the folder first, owned by the user in `user:`.
- `/music` is your music folder. The server needs to read it, and write to
  it only if `MODULO_SAVE_TO_MUSIC_DIR` is `on`.
- `0.15.0` is the version. `ghcr.io/certainhuman/modulo-music:latest` is
  always the newest release instead; [Upgrading](../server/upgrading.md)
  says how each moves on.

## On TrueNAS

Under **Apps**, choose **Discover Apps** → **⋮** → **Install via YAML**,
and paste:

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

- Change both paths to datasets of yours, and create them first, owned by
  `apps` (568:568). A folder Docker creates belongs to root, and Modulo
  can't write to it.
- `/mnt/tank/apps/modulo/data` is everything Modulo knows: snapshot it.

## On another NAS

Any NAS that runs Docker containers, such as Synology's Container Manager,
Unraid or OpenMediaVault, runs Modulo the same way:

1. Run it with the `compose.yaml` above, pointing `/data` and `/music` at
   folders on the NAS.
2. Run it as the user that owns those folders (`user:`), or make the
   folders writable by `1000:1000`.

On an ARM NAS, build the image on a computer of the same kind and carry it
over, as below. Building on the NAS itself works too, but takes a lot of
its memory.

## Build it yourself

The published image is for x86-64. On ARM, such as a Raspberry Pi, or to
run changes of your own, build it from the code. Give it a name of its own
in `.env`:

```bash
MODULO_IMAGE=modulo-server:local
```

Then build it and start it. The first build takes a few minutes:

```bash
docker compose up -d --build
```

To carry it to another machine, save it to a file, copy that over, and
load it there with `docker load -i modulo-server.tar.gz`. Name
`modulo-server:local` in `image:` there.

```bash
docker compose build
docker save modulo-server:local | gzip > modulo-server.tar.gz
```

!!! tip "No internet on the server?"
    Each [release](https://github.com/certainhuman/modulo-music/releases/latest)
    also has the image as a file, `modulo-server-<version>.tar.gz`. Load it
    with `docker load -i`, and name `modulo-server:<version>` in `image:`.

!!! tip "Running out of room on `/data`?"
    Songs you stream but don't save are kept for a while, up to 20 GB by
    default. Change that in **Administration** → **Cache**.

## Next

[Create your account](first-sign-in.md).
