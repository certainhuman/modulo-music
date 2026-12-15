# Playback

How a song gets from the server to the speaker: streaming, lower bitrates,
loudness and levels, and the app's audio engine.

## Streaming

Where the server can fetch from YouTube Music, it can also stream from it,
so a track it has no audio for plays all the same, as soon as it is asked
for. It finds the match the way a fetch does, asks where that video's audio
can be read, and passes the audio on to the app, `Range` requests and all,
so seeking works. It has to pass it on rather than send the app there: the
address YouTube gives only works for the machine that asked for it.

Each song is downloaded from YouTube once, whoever asks for it, into a file
under `streaming/` in the data folder:

- Every client playing it, a phone, a browser and a computer at once, is
  answered from that download as it arrives, waiting for a part it asks
  for until that part is there.
- A client that jumps more than 2 MB past what has arrived is answered
  straight from YouTube, so it does not wait for the rest.
- The download is decoded once, for the song's loudness and levels (see
  [Loudness](#loudness-and-levels)).
- When the server keeps the song, the copy kept is that download, taken
  out of its video wrapping without re-encoding, as a fetch would have it.
- It asks YouTube for 4 MB at a time, as YouTube sends a whole file asked
  for without a range at a crawl. If YouTube refuses an address part way,
  the server looks the song up again and carries on.
- The file goes once nobody has used it for ten minutes. Whatever a server
  stopped part way through leaves there is deleted when it starts again.
- Until it goes, it is what the song plays from, also once the server has
  kept its copy (below). The copy is another file, and a player fetches a
  song a part at a time: a part of the copy after a part of the download is
  noise to it, at which it gave the song up and went on to the next.

Asked directly (see [Asking YouTube Music
directly](sources.md#asking-youtube-music-directly)), YouTube Music finds a
song and its address in under a second. yt-dlp, when it has to be asked
instead, takes about five seconds, and longer while it is busy with other
lookups or fetches. The app waits up to 30 seconds for a track to start. So
that a song starts at once:

- What was found is kept in memory until five minutes before its address
  expires, which is some hours. If YouTube refuses an address all the same,
  the server looks the track up once more.
- A song search readies its first three results in the background. Playing
  a song from a search readies the song after it on its album, and the app
  asks for the next track a little before the current one ends.
- At most three lookups run at once. Requests for a track already being
  looked up wait for that lookup rather than start another.
- A lookup that failed is remembered for two minutes, so the player
  opening a track early and again when it is reached, or the app asking
  why, get the answer at once. A failed stream answers 503 `stream_failed`
  with the reason, as "Nothing on YouTube Music matches this track."

The first time a track streams, the server also keeps a copy of it, as a
fetch would, made from the download it streamed from, with the loudness and
levels worked out from that download. The track plays from that copy once
the download has gone, ten minutes after it was last read, and at once for
whoever asks for the copy by its rendition, as a download to a device does.
Until its loudness is known it plays at the gain assumed for audio not
yet measured. A copy asked for after the download has gone, as after the
server restarts, is fetched from YouTube again, the same video.

A song played from a search is added to the catalog as a song on its own
(`POST /listen`), not with its album, using what the search found, so
without asking MusicBrainz again. The songs after it on its album are added
only as each starts to play (`GET /listen/{recording}/stream`). Songs from
YouTube Music or a link are the same (`GET /listen/link/stream`): played
from a search, an album's page or a playlist's, each comes in on its own as
it starts, and an album or playlist comes in whole only when it is added or
saved. So the catalog holds only what was played or kept (see
[persistence.md](persistence.md)).

A song added on its own, from a search or the radio, remembers the album
it comes from: of the releases MusicBrainz lists it on, the official studio
album before an EP, a single, or a compilation or live album, the earliest
first. Lists of songs give it as `release_group` (`musicbrainz_id`,
`title`) where the song is on no album of the catalog, and the app shows
that album's cover and name, leading to the album. At start-up, the server
asks MusicBrainz once about songs added on their own before their albums
were remembered.

Without yt-dlp, or with YouTube Music turned off, nothing streams, and
`GET /capabilities` says so. Soulseek and torrents take too long to start to
stream from.

## Lower bitrates

A lossless file is 1.4 to 1.9 Mbit/s, more for high-resolution audio: more
than a connection through a slow upload, or a weak phone signal, carries as it
plays. Asked with `?max_kbps=` (see [api.md](api.md)), the server sends such a
song converted to Opus, which sounds the same as lossless to nearly anyone at
192 kbps and holds up at 96:

- Of the two bitrates it converts to, 192 and 96 kbps, a song gets the
  highest under the ceiling asked for, or 96 under that. A file no more
  than a quarter over the ceiling, or over what it would be converted to,
  is sent as it is: converting lossy audio again for so little would only
  make it worse. So YouTube Music's Opus, about 130 kbps, is converted only
  for 96.
- A song is converted whole, once, into `transcodes/` in the data folder,
  and sent from there like any file, `Range` requests and all. A song of a
  few minutes takes a second or two, and a player that opens the next song
  early finds it ready. Whoever asks for a song being converted waits for
  that conversion, up to 20 seconds; past that, or if it fails, the song is
  sent as it is, and goes on being sent so until nobody has asked for it
  for two minutes, as a player part way through one file must not be sent
  parts of another. Two songs are converted at once.
- The conversion leaves out the cover, tags and chapters a file carries: a
  cover of several megabytes comes before the sound, and the app shows the
  server's own.
- Songs streamed from a source as they come are sent as they are. Songs
  saved for offline are always as they are.
- Share links' audio plays at most at 192 kbps whatever asks, so a link
  passed around costs the server's upload no more than that; a shared
  song's download sends the file as it is.
- Conversions go a week after they were last sent, or once the audio they
  were made from has, and the least lately sent past 5 GB in all.
- It needs ffmpeg with libopus, as the Docker image's has; ffmpeg's own
  Opus encoder is too poor at these bitrates. Without it, songs are sent as
  they are whatever is asked, and the server says so once in its log.

In the app, **Streaming quality** in Settings chooses: **Auto** (the
default), **Original**, **High** (at most 192 kbps) or **Low** (at most 96).
Auto asks, song by song as each starts, for at most a third of how fast the
server's audio has been arriving, which the app measures as it fetches;
until it has measured, it asks for High. A song that waits six seconds for
more of it, once it has begun to arrive, is opened again a step lower, to
High and then Low, from where it had got to; what was arriving of it stops,
and the lower step lasts until ten minutes after the last stall. A song is
never switched part way through otherwise. In a browser Auto is High, and a
browser that cannot play Opus (Safari before 17.4) is sent songs as they
are.

## Loudness and levels

Every rendition's loudness is measured in the background, as EBU R 128
describes: its integrated loudness in LUFS and its true peak in dBTP. Each
rendition in the API carries them as `loudness_lufs` and `true_peak_dbtp`,
which are `null` until measured. The app uses them to play every track at
about the same volume.

- Measuring starts when the server starts, after each scan of the music
  folder that finds something new or changed, after each fetch, and every
  five minutes besides. It goes one file at a time and decodes all of it, so
  a large music folder takes a while the first time.
- The server decodes FLAC, ALAC, WAV, AIFF, MP3, AAC and Vorbis itself.
  Anything else, Opus from YouTube Music among it, is decoded by ffmpeg. If
  ffmpeg is missing, those renditions wait, and are measured once it is
  there.
- A file that is silent, or that nothing can decode, is not tried again
  until it changes. A changed file is measured again.
- A mono file is measured as heard from both speakers.
- In the same decode, the server works out each rendition's levels: fifty
  times a second, how loud it is in 32 bands from 40 Hz to 16 kHz, in
  decibels below full scale. A frame's value is the loudest the band got
  within it, from a few short looks, so a drum hit lands in the frame it
  sounds in at its full height. Nothing is scaled to the track: the app
  sets each band against the track's own loud passages as it draws, so
  quiet and loud recordings move alike, as they sound alike once their
  volume is evened out, while a quiet passage still looks quieter. They
  take about 95 KB for each minute of a song, 380 KB for four minutes, and
  two thirds of that on the way to a player.
- AAC files are decoded with ffmpeg where it is there: an AAC file begins
  with samples its encoder put there, which players and ffmpeg skip, and
  the server's own decoder does not, so what it measured came out 14 to
  23 ms late.
- Renditions whose levels are from the analysis before (16 bands, twenty
  times a second, scaled to the track), or that have none, are gone through
  again in the background, one at a time, which takes a while for a large
  library; `GET /library/loudness` shows how far it has got, as
  Administration does. One that someone starts to play meanwhile is
  measured first. Until a rendition's turn comes, its old levels are sent
  as they are, and the app draws from those. Apps made before the richer
  levels are sent what they read, made from the new.
- A song streamed from a source has its levels from its first play: the
  download it streams from (see [Streaming](#streaming)) is decoded with
  ffmpeg once it has arrived, a few seconds in. They are kept in memory for
  the 32 songs streamed last. The copy the server keeps of the song is given
  the same loudness and levels, rather than decoded again.

## The app's audio engine

Playback goes through media_kit (libmpv). Windows, macOS, Android and iOS
builds bundle it. On Linux, install it first, for example
`sudo apt install libmpv-dev mpv`.

The Linux app loads the system's unwinder, `libgcc_s`, before Flutter's
engine, which exports an unwinder of its own
(`app/linux/runner/CMakeLists.txt`). A distribution's libmpv may run its
built-in Lua scripts on LuaJIT, and LuaJIT crashes in Flutter's unwinder the
first time a script raises an error: on Arch, the app crashed at random, at
start or after signing in.

Outside a web browser, libmpv fetches the server's audio through a small proxy
inside the app, on the device's loopback
(`app/lib/playback/stream_proxy.dart`). libmpv opens a new connection for
every jump within a file, and opening one takes several jumps: an Ogg file is
read at its start, at its end for its length, and twice more near the start;
an MP3's tags are at its end too. Through HTTPS and a proxy such as Cloudflare
each new connection costs several round trips, which on a phone added up to
seconds before a song began. The app's proxy keeps its connections to the
server open and asks for bounded parts of a file, so each connection can be
used again. It fetches the start and end of a song the server keeps a file of
as soon as it is chosen, and keeps the starts and ends of recent songs. Songs
streamed from a source are only fetched where libmpv asks, and then all of
what follows in one go, up to 24 MB: the server keeps its own copy of such a
song seconds after it starts, another file at the same address, and one answer
is of one file. In tests with a 200 ms round trip, a song started in 0.8 s
instead of 2.7 s, and skipping to another in 0.3 s. The proxy only answers at
a random path on the loopback, and only for the songs it was given, so other
apps on the device cannot fetch through the person's sign-in. A web browser
keeps its connections open by itself and is left to fetch directly.

## Even out volume

Settings has **Even out volume**, on by default, which shows the gain the
song playing on this device gets once the song is measured. It plays each
track at a gain that brings it to one loudness: Standard is −18 LUFS, the
ReplayGain 2.0 reference, with Quieter (−23) and Louder (−14) to choose
from. A quiet track is raised only as far as keeps its peaks below −1 dBTP,
and no track is raised or lowered by more than 12 dB. A track the server
has not measured yet is assumed to be a typical modern master and lowered
by 6 dB. The gain changes as each track starts, so the first instant of a
track can play at the previous one's level.

## Media controls

The app also tells the operating system what is playing, with its album's
cover, and obeys its media controls: media keys, the lock screen, headset
buttons. The cover is the copy the app keeps on the device, fetched as each
track starts if the app has not shown it already.

| Platform | How |
|---|---|
| Windows | System Media Transport Controls, driven from the Rust bridge (`app/rust/src/windows_media.rs`). |
| Android | The audio_service plugin. Its foreground service is also what keeps music playing in the background, and the app pauses for phone calls and when headphones are unplugged. |
| iOS | The audio_service plugin: the lock screen and Control Center. The audio session's playback category and the audio background mode keep music playing in the background, and the app pauses for phone calls and when headphones are unplugged. |
| macOS, Linux | The audio_service plugin (Now Playing on macOS, MPRIS on Linux). |

If the system's controls cannot be set up, the app still plays, without them.
