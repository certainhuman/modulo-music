# The player

On desktop, use the player bar at the bottom of the window. You can
open **Lyrics**, **Up next** and [Devices](devices.md) beside the page.
Drag the edge between the page and these panels to make them wider or
narrower, and double-click it to reset.
On a phone, tap the mini player above the tabs or drag it up. Swipe
sideways to change songs and drag down to collapse the player.

<div class="shots" markdown>
![Desktop player with the current lyric highlighted and Up next on the right](../images/player-desktop.webp){ loading=lazy }
![Phone player with shuffle on and Lyrics and Up next below the controls](../images/player-phone.webp){ loading=lazy }
</div>

## Lyrics

Select a timed line to jump to that point. Lyrics follow the song line
by line or word by word when word timings are available. Plain lyrics
don't scroll automatically. On desktop, hover over the seek bar to preview
the lyric at that point.

Modulo checks the [music folder](../music/music-folder.md) for a matching
`.lrc` file, then embedded lyrics, then [LRCLIB](https://lrclib.net).

## Up next

**Play next** inserts songs after the current one. **Add to queue**
appends them. With an empty queue, either starts playback.

Open **Up next** to reorder songs by dragging. Swipe or select **×** to
remove a song. **Clear** removes upcoming songs. **Shuffle** randomizes
the remaining queue. **Repeat** cycles through the queue, one song and off.

## Radio

Choose **Start radio** from a song, album, artist or playlist menu.
Modulo adds similar songs as the queue runs low. It uses ListenBrainz and
your library. When the service is unavailable, Modulo can use cached
recommendations or eligible songs from your library.

Stop radio in **Up next** to stop adding songs. Songs already queued stay
there. To stop automatic recommendations when a queue ends, turn off
**Settings → Playback → Autoplay**.

## Playback settings

Select your account picture and open **Settings → Playback**.

- **Even out volume** reduces jumps in loudness. Choose **Quieter**,
  **Standard** or **Louder**. The first play may sound different while
  the server measures a new song.
- **Streaming quality** defaults to **Auto**, which adjusts to the
  connection in installed apps. In a browser, Auto uses High. **Original**
  requests the server file unchanged. **High** and **Low** target 192 and
  96 kbps when converting. Some files still play at their original bitrate.
- **Skip silences** skips at least three seconds of silence at the start
  or end of a song.
- On phones, **Lyrics while seeking** shows lyrics as you drag the seek bar.

Under **Settings → Visualizer**, choose **Bars** or **Ridges**, switch
off **Flash on beats**, or disable the visualizer. Reduced motion also
turns it off.

Use media keys, headset buttons or lock screen controls where supported.
