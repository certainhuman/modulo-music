# YouTube Music and links

Anything you search for in Modulo that isn't in your library can play
right away. Modulo finds it on MusicBrainz, matches it to a song on
YouTube Music, and streams it. This is on from the start: the Docker image
has yt-dlp built in.

!!! warning "What you fetch is your responsibility"
    Check that you're allowed to download the music you play this way,
    where you live.

## Streaming, then keeping

- **A song you play** streams at once, and the server keeps a copy
  afterward, so it's quick next time.
- **Songs nobody saved** are kept for 6 hours after they last played, or
  30 days if played three times in a month, within 20 GB. Change this in
  **Administration** → **Cache**.
- **Albums you add, favorites and playlists** keep their copy for good.
- **Keep on server**, in an album's menu, has the server fetch every song
  of it now, in the background.
- **Radio** songs aren't kept unless you favorite them or add their album.

The copy is the audio YouTube Music has, usually Opus at about 130 kbps.
For lossless, ask for [better audio](better-audio.md).

## Search finds more than MusicBrainz

Under the songs and albums MusicBrainz knows, Search also lists those only
YouTube Music has, such as game soundtracks and songs their artists put up
themselves. **Playlists**, the last chip in Search, finds YouTube Music's
playlists: play one as it is, or save it as yours.

## Adding from a link

Paste a link to a song, an album or a playlist on **YouTube**,
**YouTube Music**, **Bandcamp** or **SoundCloud** into Search, or use **Add
from a link** under the library's **+**. Modulo reads the page and shows
what's there, to play or add to your library. Its audio comes from that
page.

## Keeping yt-dlp current

YouTube changes often, and an old yt-dlp stops working. When songs stop
playing or fetching with an error from yt-dlp, update it:

```bash
docker compose exec server yt-dlp -U
```

That lasts until the container is replaced. To keep it, move to a newer
image, a new release's or one you build: each build takes the latest
yt-dlp.
In **Administration** → **Audio sources**, YouTube Music's **Check** says
which version the server has.

## Turning it off

An administrator can switch YouTube Music off in **Administration** →
**Audio sources**. Modulo then plays only the music folder and
what other sources fetch.
