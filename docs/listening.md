# Plays, statistics and imports

## Plays

For tracks at least 30 seconds long, a play counts after you hear half
the track or four minutes, whichever comes first. Seeking ahead adds no
listening time. The timestamp records the first audio heard. Each repeat
can count separately. Leaving after at least two seconds but before the
threshold records a skip.

The app sends a play when it counts. With `play_details` it updates the
same record on completion, skip or stop, or on pausing after another ten
seconds of listening. Closing the app can leave the last reported duration
on the server. See [play updates](api.md#record-and-update-a-play).

Offline reports wait on the device. If the server rejects a batch, the
app retries records individually. Sign-out allows up to three seconds to
send pending plays and favorites. Signing back into the same account
resumes pending work. Signing into another account discards it.
See [offline storage](offline.md).

## Listening statistics

Select your account picture and open **Listening stats**. Choose four weeks
for daily totals or six months for weekly totals. Both end today. Select
a bar for details. **About** means the server estimated some listening
time from imported history. These summaries are private to your account.

| Measure | Rule |
|---|---|
| Time listened | Includes counted plays, skips and short imported listens. |
| Imported plays | Use half the duration or four minutes, whichever is shorter. Prefer the export's track length, then the catalog's. Require 30 seconds when length is unknown. Records without a listening duration count as plays. |
| Estimated time | For missing listening duration, estimate from the next play in the export, capped at the track's length or four minutes if unknown. |
| Local day and hour | Use the play's recorded UTC offset. Fall back to the request's `utc_offset_min` for records without one. |
| Song | Match catalog tracks and, for Spotify and Apple Music, MusicBrainz recordings. Plays without a match still count by exported title and artist, even without a cover. |
| Album | Use the playback context, then catalog album or standalone song's release group. For unmatched imports use the exported album. |
| Artist | Rankings use the first credited artist. An artist's own play count includes all credits. |
| Device | Group reported devices into phone, computer, tablet, web and other. |

Album and artist pages show play totals. Their line keeps its place while
they load, empty for something never played, so the header never moves.
From 900 pixels wide, an album's **Plays** column keeps its width the same
way, headed once a song has a count. An artist's **Your most played**
appears after five distinct songs. Sort library songs by **Most played**
to compare counts. Imported plays count in personal statistics and can
shape your Home recommendations. Server-wide popularity, radio and
retention use Modulo plays.

### Annual reviews

**Your 2027** covers December 1, 2026 through November 30, 2027. It appears
on December 1, 2027 with at least 20 plays. The latest review appears on
Home in December. Find eligible years under **Listening stats → Years**.

The server recalculates through December 14 to include late offline
plays. Starting December 15 it saves the summary. Later native plays and
catalog changes leave the totals unchanged. Adding or removing imported
history for that year or matching more imported songs can rebuild the
summary. Seen status and an existing playlist survive recalculation.
Playback uses current catalog entries.

Cards depend on available data. Discoveries need earlier listening
history. Device and source summaries need plays with those details.
See [annual review fields](api.md#annual-reviews). Cards advance after
eight seconds unless reduced motion is on. Tap left or right to navigate
and hold to pause. On desktop use the arrow keys, Space and Esc.

**Save as a playlist** creates an editable playlist of up to 50 top
catalog songs, ordered by first play that year. **Play it** creates the
playlist if necessary. The same playlist opens until you delete it.

## Bringing in from another service

Imports transfer selected lists and history once. Modulo looks up audio
separately. For [export instructions](../site/pages/use/import.md), open
**Settings → Account → Import** or **Listening stats → Import listening history**.

1. Download the export when the service says it's ready. Select **Choose
   an export** and choose ZIP files or extracted files.
2. Review the recognized service, lists and counts. The app reads the
   files locally. **Import** sends selected records to your server,
   including identifiers, titles, times, durations and available device
   details. The archive stays on your device.
3. **Try again** resumes interrupted sending. The server accepts up to
   1,000 plays or 2,000 list items per request. If sending never finishes,
   the server processes received records after a day.
4. Check **Brought in** for progress. The page polls every five seconds.
   Completed imports can include missing songs. Expand a list and select
   **Find** to search for one. See the [API sequence](api.md#imports).

### Reading exports

- **Spotify** records can identify songs by URI. Include extended
  streaming history for play details.
- **Apple Music** playlists can refer to tracks by number. Include
  `Apple Music Library Tracks.json` to resolve those references.
- **Google Takeout** supports JSON and English HTML history with
  unambiguous zones or explicit GMT offsets. Request JSON if HTML
  parsing fails. Only entries labeled YouTube Music count as plays.
  Regular YouTube history can still identify playlist videos.

Takeout can contain all YouTube playlists. A music play, library song
or artist Topic channel can identify a music video. Keep a playlist in
full if any entry qualifies. Keep only songs from Liked videos and skip
Watch later. Without history or library evidence, the importer retains
playlists it cannot classify.

### Matching and completion

Matching starts when the upload finishes. The server resumes unfinished
matching after a restart and checks for existing catalog tracks first.

- **YouTube Music:** Check the video ID, then the title and artist. For
  history, use the export's metadata for plays without a catalog track.
  For playlists and likes, add new tracks by video ID and use yt-dlp to
  read the source page if the export lacks a title. Direct YouTube Music
  search can find a playlist or liked song by title and artist if there
  is no usable video ID.
- **Spotify and Apple Music:** Search MusicBrainz one song at a time,
  using half the configured request rate. Ignore edition labels like
  “Remastered 2011” but compare performance versions, artist and known
  durations. For history, keep the matched recording ID. For playlists
  and likes, also check the named album or matching duration before
  importing a track. Direct YouTube Music search can supply a title and
  artist match if MusicBrainz has none.

History alone creates no catalog tracks. Matching by name can miss a
song or pick another recording with similar metadata.

Once matching finishes for a list, the server creates it from found
items in order. It preserves available added dates and numbers duplicate
names. Likes become favorites and wait until first playback for audio.
Saved albums enter the library. Songs and albums in an import can
identify artists to follow. For YouTube Music, a subscription can also
match an artist named in the account's imported YouTube Music history,
including earlier imports. If the catalog has no matching artist, Modulo
adds the artist using the export's name. Channels without a match are
left for manual search.

Reimporting the same play from the same service counts it once. For
a previously imported playlist with the same service and name, Modulo
appends missing songs. **Remove** deletes the import record and its
plays. Playlists, favorites, albums and follows remain.
