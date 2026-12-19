# Playback

## Streaming

The server can play stored files without yt-dlp. Online streaming requires
yt-dlp and an enabled YouTube Music source. Check `GET /capabilities` for
`streaming`. Soulseek and torrents supply [upgrades](sources.md#upgrades).

### Finding audio

For a track without audio, the server [matches a recording](sources.md#fetching-audio)
and proxies its stream. The source URL may work only for the requesting
machine. The app waits up to 30 seconds for playback to start.

- Keep resolved addresses in memory until five minutes before expiration.
  Retry a refused address with a fresh lookup.
- Prepare the first three search results and the next song on the album
  when playing a search result. Installed clients can prepare the next
  track before the current one ends.
- Limit concurrent lookups to three and share a pending lookup for the
  same track. Cache failures for two minutes. A failed stream returns
  503 `stream_failed` with a reason.

Playing a search result can create a standalone track from the result.
Subsequent recordings and link tracks enter the catalog as they play.
A standalone song can retain a `release_group` ID and title for the
album link and cover. See [album selection](catalog.md#search).

### Shared downloads and storage

Clients share an active download under `streaming/`. The server requests
4 MB ranges and resumes with a fresh URL if needed. A client seeking
more than 2 MB ahead of available data can trigger a separate upstream
range request. Smaller jumps wait for the shared download.

The server keeps serving the same file during playback so byte ranges
stay consistent. After ten minutes without reads it removes the buffer.
A restart clears incomplete buffers.

The server normally saves a rendition from the download without
re-encoding. An explicit rendition request, including a device download,
can use this copy immediately. Normal playback switches after buffer
expiry. A later save without the buffer can require another fetch.
[Radio](catalog.md#radio) skips saving unless someone favorited the
track or saved its album. See [cache limits](persistence.md).

## Lower bitrates

Large files can stall on slow connections. **Settings → Playback →
Streaming quality** controls whether Modulo asks for a smaller stream.

| Setting | Behavior |
|---|---|
| Original | Requests the original file. |
| High | Targets 192 kbps. |
| Low | Targets 96 kbps. |
| Auto | Installed apps start at High and request roughly one third of measured throughput per track. Browser Auto uses High. |

After a six-second stall following initial data, the native player can
reopen at the same position one step lower, first High and then Low. The
reduced setting lasts ten minutes after the last stall.

### Conversion and fallback

- `max_kbps` selects 192 kbps for requests of 192 or more, otherwise 96.
  Skip conversion if the file is within 25% above either the request or
  the target. Active source streams and app downloads use original audio.
  [Public playback](sharing.md#downloads) requests High. These are targets,
  so actual traffic can exceed them.
- ffmpeg with libopus converts stored files to Opus in WebM, omitting
  art, tags and chapters. Two conversions can run concurrently. Requests
  for the same output share the conversion. Completed files in `transcodes/`
  support byte ranges.
- After a failure or a 20-second wait, serve the original until two
  minutes pass without requests. This keeps ranges consistent. Missing
  libopus and browsers without Opus playback also use the original.
- Delete conversions when the source disappears or after a week without
  use. Above 5 GB remove least recently served files first.

## Loudness and levels

The server measures integrated loudness (`loudness_lufs`) and true peak
(`true_peak_dbtp`) following EBU R 128. Both fields are null until
measured. Mono uses dual-speaker playback.

Analysis runs one file at a time at startup, after scans with changes,
after fetches and every five minutes. Changed files get a fresh measurement.
Silent or undecodable files wait for a change. Files needing a missing
ffmpeg wait for its installation.

Built-in decoders support FLAC, ALAC, WAV, AIFF, MP3, AAC and Vorbis.
ffmpeg handles other formats including Opus. Prefer ffmpeg for AAC to
skip encoder padding consistently with playback.

The same decode measures peaks in 32 bands from 40 Hz to 16 kHz every
20 ms. The visualizer scales them against loud passages in the track.
See [binary formats and partial results](api.md#levels). The server
prioritizes playing tracks when updating older measurements.
`GET /library/loudness` and **Administration → Library** report progress.

For online streams, ffmpeg analyzes the download. The server keeps
measurements for the last 32 streams in memory and reuses them for
saved renditions.

## The app's audio engine

### Installed apps

media_kit uses libmpv. Windows, macOS, Android and iOS bundle it. On
Linux media_kit uses the system's, so the release brings its own in
`lib/libmpv.so.2`, built by [`ci/libmpv-linux.sh`](../ci/libmpv-linux.sh):
mpv with FFmpeg cut down to audio decoders, demuxers and plain HTTP (it
reads from the local proxy below), and its other libraries linked in. It needs nothing beyond what the app does
(glibc 2.34, libstdc++ and GTK 3's libraries) but PulseAudio's and ALSA's
client libraries. The app passes its
path to media_kit; `LIBMPV_LIBRARY_PATH` overrides it, and a build without
it, such as `flutter run`, uses the system's.

If libmpv fails to load, the app still opens. Anything asked to play
waits, paused, and the player says libmpv did not load and why, such as a
missing library. The Linux runner loads `libgcc_s` before Flutter to avoid
unwinder conflicts with LuaJIT in system libmpv builds.

The [local proxy](../app/lib/playback/stream_proxy.dart) reuses server
connections across libmpv seeks. It binds to loopback at a random path
and accepts only registered songs. It prefetches and caches the start
and end of stored tracks. For source streams it waits for libmpv and
requests the remaining data up to 24 MB in one response.

### Browser

The browser requests media directly using the session cookie. It loads
online tracks as playback reaches them and uses Web Audio for volume
and loudness leveling. See [browser storage](server.md#web-app).

## Even out volume

**Even out volume** defaults to Standard (−18 LUFS). Quieter targets
−23 LUFS and Louder targets −14 LUFS. Gain changes by at most 12 dB
in either direction. Boosts respect a −1 dBTP peak ceiling. Unmeasured
tracks receive −6 dB. Gain updates at track start, so the opening can
briefly use the previous track's level.

## Media controls

| Platform | Integration |
|---|---|
| Windows | System Media Transport Controls through the Rust bridge. |
| Android | audio_service foreground service for background playback. See [in the background](#in-the-background). |
| iOS | audio_service, playback audio session and background mode for lock screen and Control Center. |
| macOS and Linux | audio_service with Now Playing or MPRIS. |
| Browser | Media Session when supported. |

Mobile playback pauses for calls and headphone disconnection. Playback
can continue if system controls fail to initialize.

On Android the Play and Pause media keys, which Bluetooth headsets and
cars send, only play or only pause. The play-pause key and a wired
headset's button pause what plays and play what doesn't. Playing a queue
that has run out starts it again from its first song; pausing it leaves it.

### In the background

On Android the playback service stays in the foreground while music is
paused, so the notification and other devices can start it again. It
holds a wake lock, which keeps the phone awake with the screen off, only
while music plays; the app releases it 5 seconds after playback pauses or
stops, which passes over the gap between songs. When the queue runs out,
the app reopens libmpv's audio output, which otherwise stays started with
nothing to play and keeps Android's audio wake lock. Swiping the app away
from Recents while paused stops playback and the service.

While the app is out of sight, or paused, it stops asking the engine
where the sound is 20 times a second for the seek bar, lyrics and
visualizer. Out of sight it also stops reading the network's addresses
every 3 seconds while offline. The server is still checked on the usual
schedule. On a phone with the screen off and nothing playing for 2
seconds, the devices channel closes
([platform limits](devices.md#platform-limits)).
