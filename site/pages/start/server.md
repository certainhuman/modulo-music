# Run the server

Run Modulo on a computer or NAS that stays on while you listen.
The Docker image includes the server, web app, yt-dlp and ffmpeg.
Docker automatically selects the x86-64 or ARM64 image for your server.
Use the same Compose file on either architecture.

!!! warning "Start on a trusted network"
    Anyone who can reach a new server can create its first administrator
    account. [Create yours](first-sign-in.md) before allowing remote access.

## With Docker Compose

Install [Docker with Compose](https://docs.docker.com/get-docker/) and Git.
If you already manage your own Compose files, you can
[skip the checkout](#with-your-own-compose-file).

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
```

By default, Modulo scans `./music` beside `compose.yaml`. You can start
with an empty folder. To use an existing collection, create a file named
`.env` beside `compose.yaml`. Replace the example path with your own.

```dotenv
MODULO_MUSIC_FOLDER=/srv/music
```

For read-only access, add `MODULO_MUSIC_MODE=ro`. For other options, see
[Server settings](../server/settings.md). Keep `.env` out of version control.

Start the server from the folder containing `compose.yaml`.

```bash
docker compose up -d
docker compose ps
```

When the server is healthy, open `http://localhost:4650` on the same
computer. From another device on your network, use the server's address,
for example `http://192.168.1.20:4650`. [Create your account](first-sign-in.md).

- If startup fails, check `docker compose logs -f server` and [Help](../help.md).
- After editing `.env` or `compose.yaml`, run `docker compose up -d` again.
- To stop the server, run `docker compose stop`.

The supplied configuration stores the database and fetched files in a
Docker volume. [Back it up](../server/backups.md) separately from your music. See
[Storage and retention](../server/storage.md) for cache limits.

## With your own Compose file

Create a folder for `/data` before starting Docker. The server user needs
write access to this folder and read access to your music. The example
uses user and group ID 1000. Replace the IDs and paths for your system.

```yaml
services:
  server:
    image: ghcr.io/certainhuman/modulo-music:0.15.0
    restart: unless-stopped
    user: "1000:1000"
    ports:
      - "4650:4650"
    volumes:
      - ./data:/data
      - /srv/music:/music:ro
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
```

Save this as `compose.yaml` and run `docker compose up -d`. The example
pins a specific release. See [Upgrading](../server/upgrading.md) for how to
change it. To let Modulo [save fetched files in your music folder](../music/music-folder.md#saving-what-modulo-fetches-into-the-folder),
change `:ro` to `:rw` and enable saving in the server environment.

## On TrueNAS

Create datasets for the server data and your music. Grant the apps user
(568:568 in this example) write access to the data dataset and read
access to the music dataset. Change both paths below before saving.

Under **Apps**, choose **Discover Apps → ⋮ → Install via YAML**.

```yaml
services:
  server:
    image: ghcr.io/certainhuman/modulo-music:0.15.0
    restart: unless-stopped
    user: "568:568"
    ports:
      - "4650:4650"
    volumes:
      - /mnt/tank/apps/modulo/data:/data
      - /mnt/tank/media/music:/music:ro
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
```

Include both datasets in your backup plan. On other NAS systems that
support Compose, use the [custom Compose example](#with-your-own-compose-file)
with the NAS paths and user IDs.

## Build it yourself

Use the repository checkout on an x86-64 or ARM64 machine. Set a separate
image name in `.env` to distinguish your build from the release image.

```dotenv
MODULO_IMAGE=modulo-server:local
```

To build and run on this machine, use `docker compose up -d --build`.

To build for a NAS with the same processor architecture, run these
commands in Bash on the build machine.

```bash
docker compose build
docker save modulo-server:local | gzip > modulo-server.tar.gz
```

Copy the archive to the NAS and run `docker load -i modulo-server.tar.gz`.
Use `image: modulo-server:local` in your NAS Compose file or set
`MODULO_IMAGE=modulo-server:local` with the supplied Compose file.

## Install without registry access

On a connected machine, download the archive for your server from
[Releases](https://github.com/certainhuman/modulo-music/releases).
Copy it to the server and load it with `docker load -i <archive>`.
Use the local image name in `MODULO_IMAGE` or `image:`.

| Server | Archive | Local image |
|---|---|---|
| x86-64 | `modulo-server-<version>.tar.gz` | `modulo-server:<version>` |
| ARM64 | `modulo-server-<version>-arm64.tar.gz` | `modulo-server:<version>-arm64` |

The 0.15.0 release has only an x86-64 archive. To transfer its ARM64 image,
run these commands on a connected machine with Docker.

```bash
docker pull --platform linux/arm64 ghcr.io/certainhuman/modulo-music:0.15.0
docker save --platform linux/arm64 -o modulo-arm64.tar ghcr.io/certainhuman/modulo-music:0.15.0
```

Copy `modulo-arm64.tar` to the ARM64 server and run `docker load -i modulo-arm64.tar`.
Use `ghcr.io/certainhuman/modulo-music:0.15.0` as the image name.
