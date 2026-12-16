# Upgrade Modulo

[Back up your data](backups.md) before changing the server image.
If the new release migrates the database, rolling back may require the
old image **and** the matching backup.

Upgrade the server first, then the apps. Apps use the features the server
advertises, so newer features may be unavailable until both are updated.

## With the supplied Compose file

Check `MODULO_IMAGE` in `.env`. If you haven't overridden the image,
run these commands from the repository folder.

```bash
git pull
docker compose up -d
```

The updated Compose file selects the release image. If you
[build locally](../start/server.md#build-it-yourself), run
`docker compose up -d --build` after `git pull` instead.

## With a custom image or Compose file

- **Fixed version** — update the tag in `MODULO_IMAGE` or `image:` to the
  desired [release](https://github.com/certainhuman/modulo-music/releases)
  and run `docker compose up -d`. On TrueNAS, edit the app and save it.
- **Moving tag** such as `latest` — run `docker compose pull --policy always server`
  and then `docker compose up -d`. Use the actual service name if you changed it.
- **Release archive** — [load the archive for your server](../start/server.md#install-without-registry-access),
  set the image name to the one Docker prints and recreate the container.

A restart alone keeps the previous image. Check `docker compose ps` for
a healthy container and **Administration → Server** for the running
version. Play a song before discarding any backup.

## Update the apps

Follow the [installation instructions](../start/apps.md) for your
platform. On Android, install the new APK over the old one. SideStore
lists iOS updates. Reload the web app to use the server's new build.

For YouTube playback errors between releases, see
[Update yt-dlp](../music/youtube-music.md#keeping-yt-dlp-current).
