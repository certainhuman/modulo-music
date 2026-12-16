# YouTube Music and links

MusicBrainz provides song and album details. When the server needs audio,
it looks for a match on YouTube Music. Some search results have no
playable match. YouTube Music is enabled by default in the Docker image,
which includes yt-dlp.

Check that you have permission to download the music you play this way.

## Find and save music

**Search** also shows songs and albums found only on YouTube Music.
Choose **Playlists** to search YouTube Music playlists. Open one to play
it or choose **Save as playlist** to make your own copy.

When you stream a song, the server normally saves a temporary copy.
Saving an album protects existing audio from [cache cleanup](../server/storage.md).
Choose **Keep on server** to request missing songs in the background.
Radio normally skips saving audio unless you've favorited the song or
saved its album. See [what each action does](../use/library.md#play-save-or-download).

YouTube Music typically provides Opus audio around 130 kbps. To look
for a higher-quality copy, see [Better audio](better-audio.md).

## Add music from a link

Paste a YouTube, YouTube Music, Bandcamp or SoundCloud link into **Search**.
On desktop you can also choose **Your library → + → Add from a link**.
Review the preview (up to 200 songs), then play the music or save it.
Audio comes from the linked page. If a search matched the wrong recording,
try a link to the specific version you want.

A [Modulo share link](../use/share-links.md) from your server works
differently. Adding a shared playlist follows the owner's changes.

## Keeping yt-dlp current

If a single song fails, try another result or a link. If local music
plays but many online songs fail, check **Administration → Needs attention**
and **Audio sources → YouTube Music → Check**. Check the installed
version and any temporary service errors.

When the error points to yt-dlp, update it in the running container.
Use `server` in place of `modulo` with the repository's Compose file.

```bash
docker compose exec modulo yt-dlp -U
```

Repeat **Check** and try playback again. The update survives a restart
but disappears when you replace the container. For a lasting update,
[upgrade the image](../server/upgrading.md) or rebuild it.

If yt-dlp reports a missing JavaScript runtime, follow the
[local build instructions](../start/server.md#build-it-yourself) to set
`image: modulo-server:local`, then build with Deno.

```bash
docker compose build --build-arg DENO=on
docker compose up -d
```

## Disable YouTube Music

Turn off YouTube Music under **Administration → Audio sources**.
Existing server copies and local files remain playable.
