# Run the server

Install [Docker with Compose](https://docs.docker.com/get-docker/) on
a computer or NAS that stays on while you listen. Docker picks the
x86-64 or ARM64 image for your machine. Both include the web app,
yt-dlp and ffmpeg.

<span id="with-your-own-compose-file"></span>

## With Docker Compose

Save this as `compose.yaml`.

```yaml
services:
  modulo:
    image: ghcr.io/certainhuman/modulo-music:latest
    restart: unless-stopped
    ports:
      - "4650:4650"
    volumes:
      - ./data:/data
      - ./music:/music
```

### Folders and permissions

Create both folders beside `compose.yaml` before starting the server.

- `./data` holds the database, settings and caches.
- `./music` holds your music. Modulo scans this folder at startup and
  saves new library downloads here.

The server runs as user and group `1000:1000`. Give that user read and
write access to both folders. To use a different account, add a line
such as `user: "1001:1001"` under `modulo:` with your own IDs.

To include a [read-only collection](../music/music-folder.md#read-only-access),
add a mount such as `- /srv/archive:/music/archive:ro` under `volumes:`.
Keep the main `/music` mount writable.

### Start the server

!!! warning "Start on a trusted network"
    Anyone who can reach a new server can create its first administrator
    account. Create yours before allowing remote access.

From the folder containing `compose.yaml`, run these commands.

```bash
docker compose up -d
docker compose ps
```

Once the server is healthy, open `http://localhost:4650` on the server
or use its network address from another device, for example
`http://192.168.1.20:4650`. [Create your administrator account](first-sign-in.md).

If startup fails, check `docker compose logs modulo` and [Help](../help.md).
[Back up both folders](../server/backups.md#back-up-a-folder) before
[upgrading](../server/upgrading.md).

## Advanced

### On TrueNAS

Create datasets for data and music. Give the apps user read and write
access to both. Under **Apps**, choose **Discover Apps → ⋮ → Install via YAML**
and paste the [Compose example](#with-docker-compose).

Add `user: "568:568"` under `modulo:` if those are your apps user's IDs.
Replace the host paths below with your dataset paths.

```yaml
volumes:
  - /mnt/tank/apps/modulo/data:/data
  - /mnt/tank/media/music:/music
```

Include both datasets in your backups.

### Use the repository's Compose file

The [repository's Compose file](https://github.com/certainhuman/modulo-music/blob/master/compose.yaml)
uses the same `latest` image with recommended settings. It drops all
Linux capabilities, prevents the container from gaining privileges and
stores `/data` in a [named volume](../server/backups.md#back-up-a-named-volume).

Save the file as `compose.yaml` and create a writable `./music` folder
beside it. You can edit the paths, port and user IDs directly in the file.
If you're switching from the example above, keep your existing data mount
so Modulo can find your database.

[Start the server](#start-the-server) from that folder. The service is
named `server`, so use `docker compose logs server` to check the logs.

### Build it yourself

Clone the repository and create a writable music folder.

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
mkdir -p music
```

In `compose.yaml`, set `image: modulo-server:local` under `server:`.
Run `docker compose up -d --build` to build and start the server.

To transfer that build to a NAS with the same processor architecture,
save the image on the build machine.

```bash
docker save modulo-server:local | gzip > modulo-server.tar.gz
```

Copy the archive to the NAS and run `docker load -i modulo-server.tar.gz`.
Set `image: modulo-server:local` in the NAS Compose file.

### Install without registry access

On a connected machine, download the archive for your server from
[Releases](https://github.com/certainhuman/modulo-music/releases).
Copy it to the server and load it with `docker load -i <archive>`.
Set `image:` in `compose.yaml` to the local image name in the table.

| Server | Archive | Local image |
|---|---|---|
| x86-64 | `modulo-server-<version>.tar.gz` | `modulo-server:<version>` |
| ARM64 | `modulo-server-<version>-arm64.tar.gz` | `modulo-server:<version>-arm64` |
