# Upgrade Modulo

[Back up your data](backups.md) before changing the server image.
If the new release migrates the database, rolling back may require the
old image **and** the matching backup.

Upgrade the server first, then the apps. Apps use the features the server
advertises, so newer features may be unavailable until both are updated.

## Update the server image

Both [Compose examples](../start/server.md) use `latest`. In the folder
containing `compose.yaml`, run the command for your service.

| Compose file | Command |
|---|---|
| README or setup guide | `docker compose up -d --pull always modulo` |
| Repository | `docker compose up -d --pull always server` |

If you use a different image, follow the matching instructions.

- **Fixed version** — change the tag in `image:` to the
  desired [release](https://github.com/certainhuman/modulo-music/releases)
  and run `docker compose up -d`. On TrueNAS, edit the app and save it.
- **Local build** — run `git pull` in the checkout, check that `image:`
  still uses your local tag, then run `docker compose up -d --build`.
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
