# Audio sources

In **Administration → Audio sources**, configure providers, change their
order and test connections. **Check** saves edited fields before testing.
Changes take effect immediately. Set executable paths in the
[server environment](server.md#environment).

| Queue | Purpose | Providers |
|---|---|---|
| Fill | Fetch missing audio for a catalog track. | YouTube Music |
| Upgrade | Look for a higher-quality copy. | Soulseek, Prowlarr with qBittorrent |

The queues run independently. Only YouTube Music supports [on-demand streaming](playback.md#streaming).
Check that you have permission to download and share the files you use.

## Fetching audio

YouTube Music is enabled by default. Configure `MODULO_YTDLP` and put
ffmpeg and ffprobe on `PATH` for yt-dlp. The Docker image includes these
tools. For JavaScript runtime errors and updates, see [yt-dlp maintenance](../site/pages/music/youtube-music.md#keeping-yt-dlp-current).

Album and playlist fetches process missing tracks one at a time. A track
from an [imported link](catalog.md#adding-from-a-link) uses its saved
source. For other tracks, the server searches in this order.

1. Check the first four YouTube Music song results for artist and title.
   Match duration within four seconds or 2%. Prefer titles containing
   every word of the track title. Unknown durations require a title match.
2. If no song meets both tests and duration is known, check the first
   eight videos. Require matching duration, all title words and an artist
   or album clue in the title or channel. Reject alternate versions such
   as covers or speed edits unless the track or album indicates that
   version or the upload comes from the artist's channel.
3. Prefer a matching video over a song matching only by duration.
   Download the best audio without re-encoding, typically Opus around
   130 kbps. [Save library downloads in the music folder](server.md#saving-into-the-music-folder).
   Cache temporary streams under `audio/youtube/` in the data directory.

When no song is that close in step 1, take the artist's own song with
every title word within 10% of the duration, nearest first: a MusicBrainz
length can be one release's, seconds off.

No step accepts another take of the song than the track's, however well
it fits: an instrumental, a cappella or karaoke upload, or a live
recording, which can be as long as the song and carry its title. A live
recording's name says "live" more often than the track's title and
artist do, so "Song (Live at Brixton)" is not "Song" and "Live Forever
(Live)" is not "Live Forever". Live takes are allowed on an album whose
name marks a concert ("Live", "Unplugged", "Concert") or is a date, as
concert recordings are named. A track on no catalog album, as radio adds
them, goes by the album MusicBrainz lists it from, in every source's
search.

Pending requests survive restarts. A failed track records an error.
Request the album again to retry. You can't manually select a different
YouTube match. To specify a recording, try its page URL.

## Asking YouTube Music directly

The server tries direct search and stream address lookups before
yt-dlp. Requests use a signed-out visitor ID. yt-dlp handles ordinary
file fetches. Set `MODULO_YOUTUBE_DIRECT=off` to skip direct lookups.

| Event | Result |
|---|---|
| Individual request fails | Fall back to yt-dlp for the lookup. |
| A particular song or its audio address is refused | Use yt-dlp for that song for 30 minutes. |
| Three consecutive refusals | Pause direct requests for ten minutes. Search and streaming have separate cooldowns. |

Bot checks, HTTP 403 or 429, unrecognized responses and rejected audio
addresses count as refusals. Connection failures alone do not.

## Soulseek

Run [slskd](https://github.com/slskd/slskd) separately with its own
Soulseek account and shares. Both upgrade providers are off until
configured. Use addresses reachable **from the server**. In Docker,
`localhost` refers to the Modulo container. On a shared Compose network,
use the service name. Mount the provider's download directory where
Modulo can read it.

| Setting | Value |
|---|---|
| Address | For example, `http://slskd:5030` on a shared network. |
| API key | Set in slskd's `web.authentication.api_keys`. `ReadWrite` is sufficient. |
| Downloads | Path to completed downloads as seen by Modulo. slskd retains its copy for sharing. |
| Inactivity timeout | One hour by default per peer. Waiting behind another active transfer from that peer does not count. |
| Concurrent peers | Default 4, maximum 10. |
| Concurrent enqueue requests | 1 (default) or 2. One leaves capacity for slskd's own interface. |

1. Search by artist and album. Reuse the results across tracks for ten
   minutes. In each folder choose the shortest audio filename containing
   all title words. If no match or album exists, search by artist and title.
2. Run one search at a time. Stop after 15 seconds without replies or
   25 seconds total. Rank lossless files first, then bit depth, sample rate,
   bitrate, free slots, queue length and connection speed.
3. Distribute equivalent copies across peers. Reuse pending downloads.
   Retry HTTP 429 every three seconds for up to one minute.
4. After slskd reports completion, wait up to two minutes for a stable
   file matching name and size inside the downloads folder. Copy and
   validate the audio. slskd can still be moving the file between mounts.

## Prowlarr and qBittorrent

[Prowlarr](https://prowlarr.com) finds torrents.
[qBittorrent](https://www.qbittorrent.org) downloads and seeds them.

| Setting | Value |
|---|---|
| Prowlarr | Server-reachable address and API key. |
| qBittorrent | Web UI address, username and password. |
| Downloads | Completed files as seen by Modulo. qBittorrent retains the torrent and its files. |
| Inactivity timeout | Three hours by default without incoming torrent data. |
| Concurrent torrents | Default 2, maximum 10. |

Search the Audio categories by artist and album, reusing results for
ten minutes. Exclude Usenet, unseeded torrents and releases without a
recognized format. Rank FLAC and ALAC first, then bit depth, sample
rate, MP3 bitrate and seed count.

The server accepts torrent files and magnet links. It uses the `modulo`
category and selects the audio file containing all track title words.
Later requests can enable more files in the same torrent. After completion,
Modulo waits for moves or renames before copying. Missing files or a
qBittorrent error fail the attempt. Configure seeding limits in qBittorrent.
Timeouts leave the torrent in that client.

## Upgrades

Any signed-in user can choose **Find better audio** for a track or album.
The server searches up to three requests concurrently. Downloads run
separately according to provider limits. Files from one peer or one
torrent share a slot.

Automatic selection compares lossless status, resolution, bitrate and
available durations, and skips offers named as another take, as
[fetching](#fetching-audio) does. Soulseek checks the file's folder too,
and Prowlarr the release's name. The server checks the downloaded file
itself and tries up to three offers if the quality or length fails
validation. If no better copy qualifies, playback continues with the
existing file.

**Copies → Use** selects an offer after processing finishes. This bypasses
both quality and duration checks. A successful replacement can delete
the previous file Modulo saved, including one in the music folder.
User-supplied files remain. The app updates a downloaded copy when the
album next opens.

### Progress

Open **Upgrades** from the account menu for your pending jobs and the
last week of results. Expand a track for offers, retries and failures.
**Look again** starts a new search. The requester or an administrator can
select **Stop**. slskd drops the transfer. qBittorrent stops fetching that
file and retains the torrent.

| `stage.step` | Meaning | Other fields |
|---|---|---|
| `waiting` | Queued for search | `ahead` |
| `searching` | Querying providers | `since` |
| `found` | Waiting for a download slot | `ahead` |
| `fetching` | Provider transfer | `copy`, `attempt`, `attempts`, `since`, `gives_up_at`, `transfer` |
| `checking` | Validating and installing the file | `copy`, `since` |

| Transfer state | Meaning |
|---|---|
| `starting` | Waiting for the first provider update. |
| `queued` | Waiting for a slot. `remote` distinguishes a peer queue. `place` is optional. |
| `metadata` | Retrieving the torrent file list. |
| `stalled` | No active source. Progress includes `done_bytes` and `total_bytes`. |
| `downloading` | Byte counts, `bytes_per_second` and torrent `peers`. |

Modulo polls slskd every three seconds and qBittorrent every five.
New data extends `gives_up_at`. Live progress resets on restart. Pending
jobs resume with the selected copy and any progress the provider retained.
The server also removes orphaned fetched files at startup.
