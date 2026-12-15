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
docker compose up -d --build
```

The first build takes a few minutes. Then the server is at
`http://<this machine>:4650`.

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

## From a release, without building

Each [release](https://github.com/certainhuman/modulo-music/releases/latest)
has the server's image ready to load: `modulo-server-<version>.tar.gz`. It
runs on x86-64 machines. Use it where building would be slow, such as on a
NAS.

```bash
docker load -i modulo-server-<version>.tar.gz
```

Then run it with this `compose.yaml`, with your own folders and version:

```yaml
services:
  server:
    image: modulo-server:0.15.0
    pull_policy: never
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

The image is never downloaded from Docker Hub: Modulo isn't published
there. If Docker says the image is missing, load it first.

## On TrueNAS

1. Copy `modulo-server-<version>.tar.gz` from a release onto the NAS, and
   load it in TrueNAS's shell: `sudo docker load -i modulo-server-<version>.tar.gz`.
2. Under **Apps**, choose **Discover Apps** → **⋮** → **Install via YAML**,
   and paste:

    ```yaml
    services:
      server:
        image: modulo-server:0.15.0
        pull_policy: never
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

1. Load the image from a release (on an x86-64 NAS), or build it on a
   computer of the same kind and carry it over:

    ```bash
    docker compose build
    docker save modulo-server:0.15.0 | gzip > modulo-server.tar.gz
    ```

    Then `docker load -i modulo-server.tar.gz` on the NAS. Building on the
    NAS itself works too, but takes a lot of its memory.

2. Run it with the `compose.yaml` above, pointing `/data` and `/music` at
   folders on the NAS.
3. Run it as the user that owns those folders (`user:`), or make the
   folders writable by `1000:1000`.

!!! tip "Running out of room on `/data`?"
    Songs you stream but don't save are kept for a while, up to 20 GB by
    default. Change that in **Administration** → **Cache**.

## Next

[Create your account](first-sign-in.md).
