# Search, the catalog and metadata

The catalog contains shared records for artists, albums and tracks.
Your library records which albums you saved. A track can exist in the
catalog before the server has its audio. See [audio sources](sources.md).

## Search

| Step | Album and track searches |
|---|---|
| Candidate selection | Ask MusicBrainz for official releases matching every query word in the title or artist, in any order. If none match, try MusicBrainz's broader search. Spelling errors are left unchanged. |
| Deduplication | Group albums by release group and songs by recording. Compare additional YouTube Music results with these matches. |
| Ranking | Score title or artist coverage and the number of releases associated with the result. A recording points to its earliest official studio album, then an EP, single or compilation if needed. |
| Limits | Fetch up to 300 matches in pages of 100, asking for the second and third pages together. If more than 300 match, rank only the first 100 and return `partial: true`. Add the artist's name to narrow the search. |

The server asks MusicBrainz one question at a time, at the pace it allows
(once a second for the public service). Questions people wait on, such as
searches, album previews and adding an album, go first. Artist photo
lookups, imported listening history, recommendations, followed artists'
releases and finding the albums of songs added on their own wait until
none of those is waiting. When MusicBrainz is busy it turns many questions
away; the server asks again up to nine times for what people wait on, and
four for the rest, keeping each question's place in line meanwhile. A
search the app drops, as when typing goes on to other words, leaves the
line at once.

### Songs from YouTube Music

With [direct searches](sources.md#asking-youtube-music-directly) and link
support, Modulo searches songs and videos alongside MusicBrainz and
returns up to eight additional matches.

1. Clean upload labels and channel suffixes. For example,
   `Example Band - East Road (Live) [HD]` becomes `East Road (Live)`
   by Example Band. Keep version and featured artist credits.
2. Compare artist and title ignoring case, accents and featured artists.
   A video with matching title and duration can match across channels.
   Prefer the released track. Keep live, acoustic, remixed and sped-up
   versions distinct.
3. Exclude MusicBrainz matches with the same artist and title within
   ten seconds of the duration, or videos matching title and duration.
4. Require more than half the query words across title, artist and album,
   including one in the title. Rank by word coverage, exact title, song
   over video and play count. Lower the rank of unrequested speed edits,
   nightcore, karaoke, loops and clips under 30 seconds. Results over
   15 minutes rank lower unless the query includes “full”, “OST” or “mix”.

### Albums and playlists from YouTube Music

Exclude Premium-only albums and playlists. Require more than half the
query words in the title or artist (playlist creator for lists), including
at least one title word.

- **Albums** include singles and EPs. Remove duplicate artist and title
  pairs, including MusicBrainz results. Preserve source order with albums
  ahead of matching singles and uncommon edits lower. Return up to eight.
- **Playlists** use a separate search and return up to 20 results.
  Exclude unrequested film, trailer, episode and reaction results.
  Rank by coverage, source order, featured status and popularity.

## Adding from a link

`POST /links/preview` uses yt-dlp to read up to 200 songs from YouTube,
YouTube Music, Bandcamp or SoundCloud without downloading audio. The
server restricts external URLs to supported sites. It can inspect the
first track for missing artist or cover details. Names use the same
cleanup as search results.

| Route | Result for an external page |
|---|---|
| `POST /links` | Creates or reuses an album. A song uses its known album or becomes a single. A multi-track page becomes an album in page order. `library: false` skips saving it to your library. |
| `POST /links/playlist` | Resolves each song separately and creates a playlist you own. `save: false` resolves songs for playback only. |

Imported links use source pages as identifiers. Local files can carry
MusicBrainz IDs in their tags. A song imported alone can later join
its album without a duplicate. The server fetches audio from the
original page and uses its picture for the cover.

### Saving a playlist

**Save as playlist** preserves the external page's name, order and repeated
songs. Name collisions get a numeric suffix. Existing songs keep their
albums. New songs use their individual pages and pictures. Their albums
stay out of your library. This playlist is an independent copy.

### Adding a share link

Paste a [share link](sharing.md) from this server into **Search**.
Modulo looks it up locally without yt-dlp. Expired links, links to another
server and party links have separate [errors](api.md#import-from-a-link).

- Save an album, favorite a song, add it to a playlist or save its album.
- Adding a playlist grants listen access and follows the owner's edits.
  Access continues after link expiration until you leave or the owner
  removes you. Existing ownership and permissions stay unchanged.

## Which edition an album brings in

A MusicBrainz album has editions, each with its own track list. Adding
the album, previewing it or playing it from MusicBrainz uses one edition,
picked in this order:

1. Official editions over bootlegs and promos.
2. The album itself over an edition whose title or note says
   instrumental, a cappella, karaoke, clean, edited or censored, unless
   every edition says it.
3. The most common track count, so a deluxe reissue or box set gives way.
   A tie goes to the shorter.
4. An edition credited as the album is. A reissue under the artist's
   later name has its own recordings, credited by that name.
5. The earliest, an exact date before a vaguer one.

[Refreshing](#refreshing-an-album) picks again, so an album brought in
as another edition changes to this one. Plays stay with the songs played.

## Refreshing an album

**Refresh** (`POST /catalog/albums/{id}/refresh`) checks the cover and
each applicable source.

| Source | Changes |
|---|---|
| MusicBrainz | Updates the edition, titles, credits and track list. A single imported recording can gain the rest of its album. |
| Music folder | Rereads changed files and cover art for this album. Rematches tags and drops missing renditions. Wait for any full scan to finish. |
| External page | Rereads the saved album page even if renamed. For a standalone YouTube song, looks up and saves its album page when available. Fetches newly listed songs for saved albums. |

MusicBrainz and link refreshes preserve plays, favorites, playlist entries
and saved audio. The response includes `album`, successful sources in
`refreshed`, failures in `problems` and the number of tracks `added`.
No readable source returns 503 `refresh_failed`. No applicable source
returns 409 `nothing_to_refresh`.

## Pictures

The server stores pictures in `art/` under the data folder. Adding an
album starts a cover lookup.

1. For MusicBrainz albums, check the Cover Art Archive for the release
   group, then the selected edition.
2. For local files, check `cover`, `folder`, `front` or `album` beside
   the tracks with a `.jpg`, `.jpeg` or `.png` extension, then embedded art.
3. For link imports, use the page image. Crop plain bars around square
   video covers. Downscale larger images to fit 250, 500 or 1200 pixels.

Artist photos use the Wikidata image linked through MusicBrainz, then
a freely licensed lead photo on the associated Wikipedia page. Sizes are
250, 500 and 960 pixels. Display the Wikimedia credit supplied in
[the response header](api.md#pictures).

Allow eight concurrent Cover Art Archive requests, two Wikimedia requests
and one queued MusicBrainz artist lookup for photos. Cache missing art
for a month and temporary errors for five minutes.

## Lyrics

The server rereads local lyrics on each request. It checks these sources in order.

1. Matching `.lrc` file beside the audio, such as `03 Night Drive.lrc`
   beside `03 Night Drive.flac`.
2. Embedded `LYRICS`, `UNSYNCEDLYRICS` or ID3 `USLT` tags.
3. LRCLIB lookup by title, artist, album and length, then title and
   artist within three seconds of the track duration. A song on no
   catalog album uses the album MusicBrainz lists for it. Among search
   matches, prefer the timing most matches share: first and last sung
   lines within two seconds. Then prefer word timings over line timings.
   Limit concurrent requests to two.

Enhanced LRC uses word timestamps such as
`[00:12.00]<00:12.00>Night <00:12.40>drive`. A lone `[Instrumental]`
marks an instrumental. Local lyrics omit a trailing source attribution
line added by taggers.

The database retains LRCLIB lyrics indefinitely, misses for two weeks
and service failures for five minutes. After an upgrade that changes how
lyrics are chosen, the server asks LRCLIB once more for each stored
entry, most recently played first, at one track every two seconds. A
different answer replaces the entry. An entry LRCLIB no longer has stays.

## Recommendations

Home omits empty sections.

| Section | Selection |
|---|---|
| Jump back in | Recently played albums and replayable YouTube Music songs from imported history, newest listens first. |
| New from artists you follow | Releases in the past 90 days with a known day, newest first. |
| More from artists you play | Unplayed library albums by frequently played artists. |
| Artists like … | Similar artists for your top three, with library albums or popular studio albums from MusicBrainz. |
| Artists you might like | Similar artists outside your library, strongest matches first. |

Personal artist scores use 90 days of plays, including imported plays
linked to catalog tracks, with weight decreasing with age.
A favorite counts as three plays. The server refreshes recommendations
at startup and every ten minutes, with up to 20 MusicBrainz lookups per
round. Similar artists from ListenBrainz Labs and their albums are cached
for a week. The server checks the previous year's releases by followed
artists daily. Labs receives artist MusicBrainz IDs. Sections that lack
usable data are omitted.

## Radio

[Radio requests](api.md#recommendations-and-radio) start from a song,
album, artist, playlist or recent queue. Exclude queued songs, explicit
exclusions and songs the account played in the last three hours.
The server limits repetition by artist and broadens the selection
as the station continues.

A batch holds each song once and leaves out songs already queued or
played, on any recording. Two songs are one song when they are the same
recording, or have the same title and an ISRC in common, as one
recording issued again under another of its artist's names does. Where
either has no ISRC, as a file from the music folder, they are one song
when they have the same title, an artist in common and lengths within a
second. Songs of one name with other ISRCs or lengths, and live or other
takes, are different songs. ISRCs come from ListenBrainz with the
recordings it describes; others are asked for, 25 a request, only for
songs whose titles match, and kept in memory. Queued songs outside the
catalog are matched by what searches and earlier batches found.

- ListenBrainz artist radio uses up to three seed artists, similar artists
  and their popular songs. Title and release filters remove live takes,
  concerts, remixes and demos. Recording metadata comes from a batch
  request. Only artist and recording IDs go to ListenBrainz.
- The listener's saved albums and favorites supply roughly a third of a
  mixed batch. Other users' libraries do not supply this portion.

Reuse recent results for up to ten minutes while most songs remain
unheard. If ListenBrainz is unavailable, the server can use cached
results up to six hours old. Otherwise it uses eligible library songs.

Upcoming songs enter the catalog when playback starts. Radio leaves
library membership unchanged. With `?radio=true` the server saves a
streamed copy only for favorites or tracks on a saved album. Marking a
track as a favorite requests missing audio.
