# Upgrading

Upgrade the server first, then the apps. Apps and servers of different
versions work together: an older app does without what's new.

!!! tip "Back up first"
    The server updates its database when it starts, and an older server
    can't open it afterward. [Back up](backups.md) `/data` if you might
    want to go back.

## Built with Docker Compose

From the folder you cloned:

```bash
git pull
docker compose up -d --build
```

The container is replaced by one from the new image, with the same data.
`docker image prune` removes the old image afterward.

## From a release

1. Download `modulo-server-<version>.tar.gz` from the
   [latest release](https://github.com/certainhuman/modulo-music/releases/latest),
   and load it:

    ```bash
    docker load -i modulo-server-<version>.tar.gz
    ```

2. Change `image:` in your Compose file to `modulo-server:<version>`.
3. Recreate the container: `docker compose up -d`, or on TrueNAS, edit the
   app and save it.

Restarting the container alone keeps the old image.

## The apps

- **Windows, macOS, Linux:** download the new version, as you
  [installed](../start/apps.md) it.
- **Android:** install the new `.apk` over the old one.
- **iPhone and iPad:** SideStore offers each new version as an update.
- **Web:** nothing to do. It's always the server's own.

## yt-dlp

Upgrading brings the latest yt-dlp. In between, when YouTube Music stops
working, update yt-dlp in place:

```bash
docker compose exec server yt-dlp -U
```
