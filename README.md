<img src="app/assets/icon/modulo.svg" width="88" alt="">

# Modulo

Modulo is a self-hosted music server. Play your own files in a browser or
on Windows, macOS, Linux, Android, iPhone and iPad. You can also search
MusicBrainz and stream matching tracks from YouTube Music when available.

<p>
  <img src="docs/images/player-desktop.webp" height="400" alt="Desktop player with synchronized lyrics and the queue">
  <img src="docs/images/player-phone.webp" height="400" alt="Phone player with playback controls and a visualizer">
</p>

- Each account has its own library, playlists and listening history.
- Download music in the installed apps to listen offline.
- Move playback between devices, host a listen party or share a link.
  Anyone with a public song, album or playlist link can listen and
  download available files.

## Join an existing server

Ask the administrator for the server address and an account. Open the
address in a browser or [install an app](https://certainhuman.github.io/modulo-music/start/apps/)
from the [latest release](https://github.com/certainhuman/modulo-music/releases/latest).

## Run your own server

You'll need Git and Docker Compose on an x86-64 machine. For 64-bit ARM,
[build the image from source](https://certainhuman.github.io/modulo-music/start/server/#build-it-yourself).

**Start on a trusted network.** Anyone who can reach a new server can
create its first administrator account.

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
```

Modulo looks for music in `./music` by default. To use an existing folder,
create `.env` beside `compose.yaml` and add `MODULO_MUSIC_FOLDER=/srv/music`.
Replace `/srv/music` with the path on this machine. Keep `.env` out of
version control.

```bash
docker compose up -d
docker compose ps
```

When the server is healthy, open <http://localhost:4650> on that computer
and create your account. On another device, use the server's network
address, for example `http://192.168.1.20:4650`.

The image includes the web app, yt-dlp and ffmpeg. Check that you have
permission to download and share music before using external sources.

## Documentation

[User guide](https://certainhuman.github.io/modulo-music/) ·
[Remote access](https://certainhuman.github.io/modulo-music/start/outside/) ·
[Backups](https://certainhuman.github.io/modulo-music/server/backups/) ·
[Contributing and technical reference](AGENTS.md)

## License

[MIT](LICENSE). Bundled fonts and vendored packages have their own licenses.
