<img src="app/assets/icon/modulo.svg" width="88" alt="">

# Modulo

Your own music server, with an app for every screen.

Modulo keeps your music on a server you run and plays it on Windows, macOS,
Linux, Android, iPhone and iPad, and in any web browser. Bring your own files,
or search for what you don't have and play it at once.

<p>
  <img src="docs/images/player-desktop.webp" height="400" alt="The player on a computer: the cover, lyrics following the song, and what's up next">
  <img src="docs/images/player-phone.webp" height="400" alt="The player on a phone">
</p>

## What it does

- **Your music folder, and more.** Modulo serves the files you have, and
  searches MusicBrainz and YouTube Music for the rest. Anything found plays
  right away, streamed until the server has kept a copy.
- **Better copies.** Ask for better audio for a song or an album, and the
  server looks on Soulseek or through Prowlarr and qBittorrent, and swaps in
  a lossless copy when it finds one.
- **Every device in step.** Move what's playing from your phone to your
  computer, control one from the other, or start a listen party that others
  on the server join with a code, and anyone with its link in a browser.
- **Offline.** Download albums and playlists and play them without the
  server. Plays and hearts are sent once it's back.
- **Share links.** Send a song, an album or a playlist that anyone can play
  in a browser, without an account.
- **Made for listening.** Lyrics that follow the song, word by word where
  known, a visualizer that moves with the music, and every track at the same
  volume.
- **Your history.** Play counts, your last weeks and months, a look back at
  each year, and your history brought in from Spotify, Apple Music or
  YouTube Music.
- **For everyone you know.** Each account has its own library, favorites and
  playlists, private unless shared.

## Quick start

Run the server with Docker Compose, which builds an image with yt-dlp,
ffmpeg and the web app inside:

```bash
git clone https://github.com/certainhuman/modulo-music.git
cd modulo-music
echo "MODULO_MUSIC_FOLDER=/path/to/your/music" > .env
docker compose up -d --build
```

Then open `http://<your server>:4650` in a browser or an app, and **create
the first account right away**: it becomes the administrator, and until it
exists anyone who can reach the server can claim it.

Get the apps from the [latest
release](https://github.com/certainhuman/modulo-music/releases/latest):

| Platform | Download |
|---|---|
| Windows | `Modulo-<version>-windows-x64.zip`: unpack it and run `modulo.exe` |
| macOS 12 or later | `Modulo-<version>-macos.zip` |
| Linux | `Modulo-<version>-linux-x64.tar.gz` (needs GTK 3, libmpv and libsecret) |
| Android | `Modulo-<version>-android-arm64.apk` (`arm32` for older phones) |
| iPhone and iPad | Through [SideStore](https://sidestore.io), from the source `https://github.com/certainhuman/modulo-music/releases/latest/download/sidestore.json` |
| Web | Served by the server, at its own address |

[Installing the apps](docs/install.md) has the steps for iOS and for the
Mac's first launch.

To reach the server from outside your network, put HTTPS in front of it:
[docker.md](docs/docker.md#behind-a-reverse-proxy) shows how, Cloudflare
Tunnel included.

What you fetch from YouTube, Soulseek or torrents is your responsibility:
check that you're allowed to, for the music and where you live.

## Learn more

- [Running the server in Docker](docs/docker.md): settings, upgrading,
  backups, NAS setups.
- [Running a server](docs/server.md): every setting, HTTPS without Docker,
  the music folder, Administration.
- [Where audio comes from](docs/sources.md): YouTube Music, Soulseek,
  Prowlarr and qBittorrent, and upgrades.
- [Accounts and privacy](docs/accounts.md): who can see what.
- [What Modulo keeps](docs/persistence.md), and for how long.
- [AGENTS.md](AGENTS.md): building, testing and working on the code, and
  the rest of the docs.

## License

MIT: see [LICENSE](LICENSE). Bundled fonts and vendored packages keep
their own licenses, alongside them.
