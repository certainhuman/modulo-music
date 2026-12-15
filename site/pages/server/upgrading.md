# Upgrading

Upgrade the server first, then the apps. Apps and servers of different
versions work together: an older app does without what's new.

!!! tip "Back up first"
    The server updates its database when it starts, and an older server
    can't open it afterward. [Back up](backups.md) `/data` if you might
    want to go back.

## With Modulo's compose.yaml

From the folder you cloned:

```bash
git pull
docker compose up -d
```

The new `compose.yaml` names the new version, which Docker downloads, and
the container is replaced by one from the new image, with the same data.
If you [build it yourself](../start/server.md#build-it-yourself), run
`docker compose up -d --build` instead. `docker image prune` removes the
old image afterward.

## With your own Compose file

1. Change the version at the end of `image:` to the new one. The
   [releases](https://github.com/certainhuman/modulo-music/releases) list
   them.
2. Recreate the container: `docker compose up -d`, or on TrueNAS, edit the
   app and save it.

With `ghcr.io/certainhuman/modulo-music:latest` instead, download the
newest and recreate the container:

```bash
docker compose pull
docker compose up -d
```

Restarting the container alone keeps the old image.

## From a release file

If you loaded `modulo-server-<version>.tar.gz` from a release, load the new
one, change `image:` to `modulo-server:<version>`, and recreate the
container as above.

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
