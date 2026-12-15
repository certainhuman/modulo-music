# Backups

Everything Modulo knows is in `/data`: accounts, libraries, playlists,
history, fetched music and pictures. Back that up, and your music folder.

Stop the server first, so the database isn't being written.

## A named volume

With the `compose.yaml` that comes with Modulo, `/data` is the volume
`modulo_data`. From the folder with `compose.yaml`:

```bash
docker compose stop
docker run --rm -v modulo_data:/data:ro -v "$PWD":/backup debian:trixie-slim \
  tar -czf /backup/modulo-data.tar.gz -C /data .
docker compose start
```

To restore it into an empty volume, the same the other way round:

```bash
docker compose stop
docker run --rm -v modulo_data:/data -v "$PWD":/backup debian:trixie-slim \
  tar -xzf /backup/modulo-data.tar.gz -C /data
docker compose start
```

## A folder of your own

If `/data` is a folder or a dataset (such as on TrueNAS), stop the server
and copy the folder, or take a snapshot of the dataset.

## What you can leave out

- `streaming/` and `transcodes/` in `/data`: songs being streamed and
  converted. They come back on their own.
- Fetched music in `audio/` can be fetched again, but takes long to: keep
  it if you can.
