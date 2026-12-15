# Where audio comes from

The sources the server fetches and upgrades audio from, and how it uses each.
Songs it has no copy of can still play by streaming: see
[playback.md](playback.md#streaming).

Administrators choose, in the app's Administration, which sources of audio are
enabled and in what order they are asked, and set up each source's
addresses and keys. The server starts using a change at once.

Sources work in one of two queues, so a slow one never holds up a quick
one:

- **Fill** sources answer within seconds and fill in audio for tracks that
  have none. YouTube Music is one.
- **Upgrade** sources may take hours, and are asked for better audio than a
  track has.

What the server runs as a program is only ever set by environment variable
(`MODULO_YTDLP`, `MODULO_FFMPEG`), never from the app, so a stolen
administrator's token cannot make the server run something else. The YouTube
Music source is enabled until an administrator turns it off, and can only
be used with `MODULO_YTDLP` set.

## Fetching audio

With `MODULO_YTDLP` set, the server can fetch audio for catalog tracks that
have none, from YouTube Music, by running
[yt-dlp](https://github.com/yt-dlp/yt-dlp). It needs:

- yt-dlp itself, kept up to date: YouTube changes often, and an old yt-dlp
  stops working. Its documentation also recommends installing a JavaScript
  runtime such as Deno for YouTube.
- ffmpeg and ffprobe on `PATH`, which yt-dlp uses to turn what YouTube sends
  into a plain audio file.

What you fetch is your responsibility. Check that you are allowed to, for
the music in question and where you live.

A fetch is asked for per album or per playlist and worked through in the
background, one track at a time, about ten seconds each. For each track the
server:

1. Searches YouTube Music's songs for the artist and title, and looks at the
   first four results. The search is asked of YouTube Music directly (see
   [below](#asking-youtube-music-directly)), and of yt-dlp if that fails.
2. Takes one that is as long as the track, to within four seconds or two
   percent, preferring one whose title has all the words of the track's.
   That is what tells the album recording from a live version or an edit. A
   track whose length the catalog does not know must match by title.
3. Where no song fits both ways, looks at the first eight of YouTube
   Music's videos too: much music, game soundtracks among it, is there
   only as uploads. Anyone can upload a video, so one must fit more
   closely than a song: as long as the track, with all the words of its
   title, no other take ("Piano Cover", "Extended", "sped up") unless the
   track or its album is one or the artist's own channel put it up, and
   something besides the title that says it is this song, the artist's
   name or a word of the album's, in its title or its channel's name. So "Katawa
   Shoujo OST - Lullaby of Open Eyes" stands for the song on "Katawa Shoujo
   Enigmatic Box of Sound". A video that fits comes before a song that fits
   only by length. The track needs a known length for this.
4. Fetches its best audio as it is, usually Opus at around 130 kbps, without
   re-encoding, into `audio/youtube/` under the data folder, and records it
   as a rendition. From then on the track plays like any other.

A track that nothing matches, or that could not be fetched, is marked failed
with the reason, and is tried again the next time the album is asked for.
Requests survive a restart of the server.

Not there yet: choosing a different YouTube match by hand.

## Asking YouTube Music directly

yt-dlp takes a few seconds to start and answer each time it is run, and
longer while it runs more than once. So searching, and finding where a
song's audio can be read, are first asked of YouTube Music directly, over
the API its own apps use: the search as YouTube Music's website, the audio
as YouTube's visionOS app, the client yt-dlp itself uses for that today.
Each is one request of a fraction of a second, and the addresses work as
they are, for whole files. Fetching a copy is still left to yt-dlp.

YouTube changes what its clients may do without notice, so:

- A request that fails asking directly is asked of yt-dlp, that request
  only. The next is asked directly again.
- A song YouTube will not give this way, as one with an age limit, or whose
  address YouTube refused when it was read, is asked of yt-dlp for the next
  30 minutes. That song only.
- Only when YouTube refuses three times in a row, with no answer between,
  does the server ask only yt-dlp, for the next 10 minutes. A refusal is a
  check for robots, a request turned away (HTTP 403 or 429), an answer no
  longer understood, or an address refused when read. Not getting through
  at all does not count.
- `MODULO_YOUTUBE_DIRECT=off` asks only yt-dlp.

The requests carry a visitor ID that YouTube hands out with every answer,
as it does to anyone visiting signed out, and which YouTube may use to tell
the server's requests apart. No account is used.

## Soulseek

The Soulseek source works through [slskd](https://github.com/slskd/slskd),
a Soulseek client that runs separately, signed in with its own Soulseek
account and sharing its own files, as the Soulseek network expects of
everyone. It is an upgrade source, off until an administrator sets it up
with:

- slskd's address, such as `http://localhost:5030`;
- an API key from slskd's configuration (`web.authentication.api_keys`).
  `role: ReadWrite` is enough: the server only searches, downloads and asks
  slskd whether it is signed in, none of which slskd keeps for
  Administrator keys;
- slskd's downloads folder as the server sees it, which must be readable by
  the server: on the same machine, or a shared or mounted folder;
- optionally, how long a download may go with nothing arriving from
  whoever shares it before it is given up (an hour by default);
- optionally, how many people are downloaded from at once (4 by default, at
  most 10);
- optionally, how many files it asks slskd for at once: 1 (the default) or
  2.

For a track on an album, the server searches Soulseek for the artist and
album, and takes from each folder found the audio file whose name has every
word of the track's title (the shortest such name, so not "Victory
(Reprise)" for "Victory"). What that search found serves the album's other
tracks for ten minutes, so an album upgraded together is searched for once,
and while it is under way the other tracks wait for it. A track none of
those folders has, or one on no album, is searched for by artist and title.
A search goes on until peers have been quiet for 15 seconds, and is stopped
after 25 if they keep answering; the server reads what it found once slskd
has saved it, and ranks the audio files offered: lossless first, then by bit
depth, sample rate and bitrate, then people with a free upload slot, a short
queue and a fast connection. It asks slskd to download its choice, waits
for it, and copies the finished file out of slskd's folder; slskd keeps its
copy and goes on sharing it. A download slskd already has, as after the
server restarted, is waited for rather than asked for again. The file is
only looked for inside slskd's folder, by its name and size, and is thrown
away unless it is audio the server can read. slskd says a download is done
before it has moved the file out of its incomplete folder, a copy that takes
a few seconds when the two folders are separate mounts, so the server keeps
looking for up to two minutes, and takes the file once it is whole and has
stopped changing.

slskd starts one search at a time and takes two requests to queue a
download at a time, for everyone using it, and turns away more (HTTP 429)
rather than have them wait. So the server starts its searches one at a
time, and asks for one file at a time unless the administrator says two;
1 leaves room for someone queuing from slskd's own page, and 2 gets past
someone slow to answer. A request slskd turns away as busy all the same is
sent again every three seconds for up to a minute. Once queued, downloads
run side by side.

Someone sharing on Soulseek sends one file at a time to each person, and
queues the rest. So the tracks of an album are spread over the people who
share a copy as good (as many as the server downloads from at once), each
track waiting in one person's queue, rather than all wait for one person.
A download is given up once nothing has arrived from that person for the
time limit: waiting behind another of the server's files they are sending
does not count.

The server's tests check this against stand-ins for slskd's API, written
from its documentation and its source (version 0.26.2).

## Prowlarr and qBittorrent

The Prowlarr source finds torrents through [Prowlarr](https://prowlarr.com)
and downloads them with [qBittorrent](https://www.qbittorrent.org). It is an
upgrade source, off until an administrator sets it up with Prowlarr's address
and API key, qBittorrent's Web UI address, username and password,
qBittorrent's downloads folder as the server sees it, and optionally how long
a torrent may go with nothing of it arriving (three hours by default) and how
many torrents download at once (2 by default, at most 10).

A torrent is usually a whole album, so for a track the server asks Prowlarr
for the artist and the album the track is best known from, in the Audio
categories. It leaves out Usenet results, torrents nobody seeds, and titles
that name no audio format, and ranks the rest by what their titles say:
FLAC or ALAC first, then 24-bit and higher sample rates, then MP3 bitrate,
then the number of seeders.

The chosen torrent is added to qBittorrent under the category `modulo`, with
every file turned off except the track's, which is the audio file whose name
has every word of the track's title. Once that file is complete it is copied
out of qBittorrent's folder, waiting up to a few minutes for it to be whole
there if qBittorrent is still moving or renaming it. The torrent stays in
qBittorrent and seeds under qBittorrent's own rules; give the `modulo`
category a ratio or time limit there if it should not seed for ever. When
another track of the same album is wanted later, that file of the same torrent
is turned on. A download is given up, but left in qBittorrent, once nothing of
its torrent has arrived for the time limit.

Prowlarr's links may lead to a `.torrent` file or to a magnet link; either
works. The server's tests check all this against stand-ins for both
programs' APIs, written from their documentation.

## Upgrades

Anyone can ask for better audio for a track, or a whole album. The upgrade
sources (Soulseek, Prowlarr) are each asked what they have, and what they
offer is kept with the request so the app can show it. The server picks the
best offer that is better than the track's best audio (lossless before
lossy, then resolution, then bitrate) and, when the source says how long it
is, about as long as the track. It fetches that and checks the file itself:
if it is not as long as the track, or not better after all, it is thrown
away and the next offer is tried, up to three. If nothing is better, the
request fails and says so.

A person can also choose any of the offers themselves; that one is fetched
and kept even if the server would not have ranked it best, or it is not as
long as the track.

Asking the sources takes seconds and downloading can take hours, so the two
are done apart. Requests are searched for three at a time as soon as they
are made, so a track with nothing better hears so at once, and downloads run
side by side, as many at a time as each source is set to: a copy sitting in
someone's Soulseek queue holds up nothing else. Downloads a source does
together count as one: files of one torrent (the tracks of an album
upgraded together usually pick the same torrent, and are added to
qBittorrent once, each turning its own file on), or files one person shares
on Soulseek, where an album is spread over the people with a copy as good.
Prowlarr's answer to a search is used again for ten minutes, as each track
of an album searches for the album.

Where an upgrade has got to is its `stage`, while it waits or is under way:

| `step` | Means | With |
|---|---|---|
| `waiting` | Waiting for the sources to be asked | `ahead`: how many wait before it |
| `searching` | Asking them | `since` |
| `found` | Something better was found; waiting its turn to download | `ahead` |
| `fetching` | A source is downloading a copy | `copy`, `attempt` of `attempts` (at most three), `since`, `gives_up_at`, `transfer` |
| `checking` | Reading what arrived, and putting it in place of the old audio | `copy`, `since` |

`transfer` is what the source last said, once it has: `starting`; `queued`,
with its `place` where known and whether it waits in the sharer's queue
(`remote`, Soulseek) or the source's own (qBittorrent's queue, slskd's
slots); `metadata`, a torrent finding out what it holds; `stalled`, nobody
sharing it reachable, with `done_bytes` and `total_bytes`; or `downloading`,
with `done_bytes`, `total_bytes`, `bytes_per_second` and, for torrents,
`peers`. slskd is asked every three seconds and qBittorrent every five.
`gives_up_at` moves later each time something arrives.
These are held in memory only: after a restart an upgrade begins its step
again, from where slskd or qBittorrent left it. A torrent qBittorrent says
has an error or missing files fails that copy at once.

Whoever asked for an upgrade, or an administrator, can stop it.

Once better audio has arrived, audio fetched for the track before is deleted
along with its file. Files in the music folder are never touched. When the
server starts it also deletes fetched files that no rendition refers to any
more, such as those of tracks that left the catalog. An upgrade cut short by
a restart is taken up again with the copy it had chosen, which slskd or
qBittorrent may have half done already.

### In the app

The menu at the end of a track's row (held, on a phone) has **Find better
audio**, which asks the server to look there and then: the row marks how it
is going from then on. An album's own menu asks for better audio for all of
its tracks.

While an upgrade waits or is under way, the track's row shows it in place
of the mark for where its audio is, as an icon for each step: an hourglass
waiting its turn to search, a magnifier searching, an arrow in a dotted
ring once a copy is chosen and waits (in the sharer's queue, for a free
slot, for a torrent's metadata), an arrow in a ring that fills as it
downloads, a pause where it stalled, and a waveform while it is checked and
put in place. The rings turn while it is at it, unless the device asks for
less motion. Pointed at, or to a screen reader, the mark says it in words:
"Waiting to search · 3rd in line", "In the sharer's queue · #12",
"Downloading · 42% · 1.2 MB/s". Where there is room (not on a phone), a
download also says how fast it comes in place of the audio's format. For an
hour after better audio arrives, the mark is a sparkle; an
upgrade that found nothing better leaves the row as it was, as the track
plays as before. On an album's page that is anyone's upgrade; elsewhere
(favorites, playlists), the ones you asked for.

**Upgrades**, a page like Settings, lists the upgrades you asked for: those
under way and waiting, in the order they will be dealt with, then those that
ended today, with the rest of the week folded under **Earlier this week**. The
account menu leads to it, and so does the menu of a track you asked about
lately, which has **See how the upgrade is going**, or **went**, in place of
Find better audio, and opens the page with that track's row unfolded. A row is
the track, its artist and the same mark; where there is room, a word or two
beside it ("Searching", "3rd in line", "MP3 → FLAC", "Not upgraded"), or how
far along a download is and how fast ("42% · 1.2 MB/s"). Pressed, it unfolds
where it is, one at a time: its three steps as icons (search, download,
check), colored by how each stands, then in a line the copy on its way, as
"FLAC · 24-bit, 96 kHz · 42 MB · Soulseek", or once done what it replaced and
when. On a phone it also says where it has got to in words. An upgrade that
found nothing better says why, or lists the copies given up on with why.
**Stop** stops it, for whoever asked or an administrator, and **Look again**
asks once more. **Copies** lists what the sources offered; once the server is
done, any other can be chosen with **Use**.

While any upgrade you asked for waits or is under way, the account button is
marked with how many there are, in a ring that fills as the one furthest along
downloads; nothing is laid over the page. Its menu's **Upgrades** says the
same in a word or two ("4 · 42%"), and to a screen reader the button says it
in full: "Upgrading 4 · Airbag 42%". When they have all ended, the ring is
whole, with a tick where any got better audio and a cross where none did,
until you open Upgrades; the menu says "2 upgraded, 1 not", and a screen
reader hears one by name or several counted. One you stopped yourself is not
marked. The app asks the server every three seconds while any is under way,
and every minute otherwise. A copy saved on the device is replaced too, the
next time the album is opened.
