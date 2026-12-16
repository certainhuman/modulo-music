# Back up and restore Modulo

Back up these items together before an upgrade.

- **Server data** — `/data` contains `modulo.db`, accounts, libraries,
  history, playlists, cached audio, pictures and source settings.
- **Music** — back up the folder mounted at `/music` separately, including
  any files Modulo [saves there](../music/music-folder.md). Back up each
  additional collection at its source.
- **Configuration** — save `compose.yaml` and any custom proxy settings.
  Record the running image version.

Keep a copy off the server. Restrict access to backups because they can
contain private history, passwords for external services and API keys.

## Back up a named volume

These Bash examples use the [repository's Compose file](../start/server.md#use-the-repositorys-compose-file). Run them in the
folder containing `compose.yaml`. Verify the actual volume name first.

```bash
docker inspect "$(docker compose ps -q server)" \
  --format '{{range .Mounts}}{{println .Destination .Type .Name .Source}}{{end}}'
```

For `/data`, the supplied Compose file normally shows `volume modulo_data`.
The standalone Docker example uses `modulo-data`. If you see `bind`, use
[the folder instructions](#back-up-a-folder) instead.

Set `volume` below to the verified name. Docker can create a new empty
volume if you mistype it. Choose a backup directory outside the checkout.

```bash
volume=modulo_data
backup="$HOME/modulo-backups"
mkdir -p "$backup"
archive="modulo-data-$(date +%Y%m%d-%H%M%S).tar.gz"
docker volume inspect "$volume" &&
  docker compose stop server &&
  docker run --rm -v "$volume:/data:ro" -v "$backup:/backup" \
    debian:trixie-slim tar -czf "/backup/$archive" -C /data .
docker compose start server
tar -tzf "$backup/$archive" | grep -Fx './modulo.db'
```

Confirm that the archive contains `./modulo.db` and that the server
restarted. If any step failed, keep the previous backup until you have
verified a new one.

## Back up a folder

The [setup guide](../start/server.md#with-docker-compose) mounts `./data`
at `/data`. Stop the server, copy the entire folder or take a snapshot,
then restart the server. Back up `./music` separately.
Preserve permissions. You can omit `streaming/` and `transcodes/`.

## Restore

1. On an existing host, stop the server and preserve the current data.
   On a new host, restore your configuration and music folder first.
   Use the same server image version that made the backup.
2. Restore into an empty folder or a **new** volume. For a folder, point
   the `/data` mount at the restored copy and check write permissions.
   For a named volume, check `docker volume ls` and choose an unused name.
   In Bash, replace the archive name below with the backup you verified.

    ```bash
    backup="$HOME/modulo-backups"
    archive=modulo-data-20261201-100000.tar.gz
    docker volume create modulo_restored
    docker run --rm -v modulo_restored:/data -v "$backup:/backup:ro" \
      debian:trixie-slim tar -xzf "/backup/$archive" -C /data
    ```

3. For the supplied Compose file, change the **top-level** volume
   declaration to use the restored volume. Keep the service's `data:/data`
   mount.

    ```yaml
    volumes:
      data:
        external: true
        name: modulo_restored
    ```

4. After a successful restore, run `docker compose up -d`.
   Check `docker compose ps`, sign in, open a familiar playlist and play
   a song. If Modulo asks you to create the first account, stop and
   check the mount and database before continuing.
