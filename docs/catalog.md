# Search, the catalog and metadata

How the server finds music, brings it into the catalog, and fills in pictures,
lyrics, recommendations and radio.

## Search

Album and track searches take words in any order: a title, an artist, or
both. MusicBrainz ranks only by how well the text matches, so a famous album
and an obscure single of the same name tie, and it returns 100 results at a
time. The server works around both:

- It asks for things with an official release that have every word in their
  title or their artist's name. If nothing has, it falls back to
  MusicBrainz's own looser matching.
- When no more than 300 things match, it fetches them all, which takes up to
  three requests a second apart.
- It ranks what it fetched by how much of the title (or of the artist's name)
  the words account for, plus how many releases the thing has or appears on,
  which stands in for how well known it is.

So `karma police` and `radiohead karma police` both put Radiohead's recording
first. When more than 300 match, as for a bare `love`, only the first 100 are
ranked and the answer says `"partial": true`: the best match may be missing,
and adding the artist's name is the way to reach it. Misspellings are not
corrected.

A track result names one album to import: the earliest official studio album
the recording is on, or failing that an EP, a single, or a compilation.

### Songs from YouTube Music

MusicBrainz lacks much: game soundtracks, songs only their artist has put up.
So where the server can read links (see [Adding from a
link](#adding-from-a-link)) and asks YouTube Music directly, a song search
also asks YouTube Music, at the same time, for its songs and its videos, and
offers up to eight that MusicBrainz did not find. YouTube Music lists the same
song many times over, under names made for videos, so what it says is tidied
first:

- **Names are cleaned.** What says what an upload is rather than what the
  song is called goes: "(Official Video)", "[HD]", "| Lyrics", "out now".
  "Artist - Song" and "Artist // Song" give up their artist, "Game OST #01
  - Song" and "Song - Game (OST)" their game, and a channel's name gives its
  artist: "Radiohead - Topic", "RadioheadVEVO" and "Radiohead Official" are
  all Radiohead. Brackets that say something about the song, "(Live)" or
  "(feat. Someone)", stay, and artists listed twice are listed once.
- **Each song is offered once.** Songs are told apart by artist and title,
  compared in lower case, without accents or featured artists. A video's
  channel is often not the artist, so a video of the same title and length
  as another result is the same song, whoever put it up. Of the same song
  twice, the song as released wins over a video of it. A different
  take, live, a remix, acoustic, sped up, is a different song.
- **What MusicBrainz found is left out**: the same title by the same artist
  within ten seconds of the same length, or a video of the same title and
  length by anyone. Its own result has the album.
- **Ranking is by** how many of the words asked for the song's title,
  artist and album have (more than half of them, with at least one in the
  title, or it is not offered at all), then a title that is exactly the
  words, a song as released over a video, and how often it has been played.
  Takes rarely meant, sped up, slowed, nightcore, karaoke, an hour on loop,
  are pushed down unless the search names them, as are uploads over a
  quarter of an hour (unless it asks for a "full" album, an "OST" or a
  "mix") and under thirty seconds.

So "bookworm DEMISE", which MusicBrainz knows nothing of, offers DEMISE by
bookworm once, from its album A New Beginning, rather than its song, its
video and its lyric video.

### Albums and playlists from YouTube Music

An album search asks YouTube Music for its albums, singles and EPs too, at
the same time and on the same terms as a song search, and offers up to
eight. That finds what MusicBrainz has not got, and what it names
otherwise, such as a soundtrack MusicBrainz has only by its Japanese name.

- **What MusicBrainz found is left out**: the same title by the same artist.
  The same album twice is offered once.
- **What YouTube Music plays only for its Premium members is left out**,
  albums and playlists alike: its search says so, and neither YouTube Music
  nor yt-dlp gives the server any of it. Studio Ghibli's soundtracks are
  such, Joe Hisaishi's The Wind Rises Soundtrack among them.
- **YouTube Music's order mostly stands**, as it knows what is listened to,
  with more than half the words asked for in the title or the artist (one
  in the title) or the album is not offered. An album comes before a single
  sharing its words, and takes rarely meant, nightcore, sped up, karaoke,
  go to the end.

Playlists are searched for on their own (`GET /metadata/playlists`), only
when asked for, as anyone may make one and most of what YouTube Music
offers is not what was meant. Both YouTube Music's own playlists and those
people made are asked for, and up to twenty offered:

- **Only those named for the search**: more than half its words in the
  title or the maker's name, one in the title. Playlists of a film rather
  than its music, named "full movie", "dubbed", "explained", "trailer",
  "reaction" or "episode", are left out unless the search says the same.
- **Ranking is by** how many of the words it has, then YouTube Music's
  order, YouTube Music's own before people's, and how often it has been
  played.

## Adding from a link

A link to a song, an album or a playlist on YouTube, YouTube Music, Bandcamp
or SoundCloud can be added as it is, for music MusicBrainz has not got. Only
links to those sites are read: yt-dlp would follow any address, and the
server must not be made to visit others, such as the machines beside it.
This needs yt-dlp (see [Fetching audio](sources.md#fetching-audio)).

The server has yt-dlp list what the page has, without downloading
anything, which takes two or three seconds:

- A song is added as a single of its own name, or, where YouTube Music
  names its album, on that album, with its year.
- An album or a playlist is added as an album of its songs, up to 200, in
  their order, credited to its uploader. "Album - " before a YouTube
  album's name goes. Where the quick listing leaves out the artist or
  the cover, as Bandcamp's does, the first song is read in full for them.
- Names are cleaned as YouTube Music's search results are (see [Songs from
  YouTube Music](#songs-from-youtube-music)).

What is added has no MusicBrainz IDs, like what the music folder brings in.
Each song remembers the page it came from, and its audio comes from there,
to be streamed or kept, rather than from a search for its name. The album's
cover is the page's own picture, fetched from the site it is on. Adding a
link again adds nothing more. A song the catalog has from the same page is
that song, as a MusicBrainz ID would say: one added on its own and then
with its album takes its place on the album rather than coming twice.

An album or playlist page added is remembered, to refresh the album from.

### Saving a playlist

A playlist is not an album: its songs are each from somewhere else. A
playlist found in Search (or any playlist link, through
`POST /links/playlist`) is brought in song by song instead:

- A song the catalog has from the same page stays where it is, on its
  album. The rest come in each on its own, as a song from a link does, with
  its video's picture for a cover, and none joins your library.
- They are saved as a new playlist of yours, in the page's order, named as
  the page names it, or "Name (2)" and so on where you have one so named.
  A song listed twice is in it twice.
- Their audio comes from their own pages, as they play.

The same, with `"save": false`, plays a playlist without saving it.

### Adding a share link

A share link of this server's (see [Share links](sharing.md)), pasted into
Search or "Add from a link", shows what it shares from the catalog, without
yt-dlp, read nowhere:

- An album goes into your library.
- A song can be made a favorite or put in a playlist, and its album, if it
  is on one, added to your library.
- A playlist is put among yours as if its owner had shared it with you to
  listen to, not change: it follows the owner's changes, and stays once
  the link has ended. The owner sees you among those it is shared with and
  can stop it; you can leave it. Your own, or one shared with you already,
  is left as it is.

A link works at the public address or at any address of this server's. One
that has ended says so; one that works on no server here and is not at
this server's address is taken for another server's, and said to be.

## Refreshing an album

Any album can be refreshed (`POST /catalog/albums/{id}/refresh`, or
Refresh in its menu): read again from wherever it came from, one or more
of these:

- **MusicBrainz**, for an album added from it: its edition is asked for
  again, and the titles, artists and track list brought up to date. A song
  added on its own, with an album of one song named after its release
  group, gets the rest of that album.
- **The music folder**, for an album with files there: those changed since
  they were last read are read again, as a scan would, without scanning the
  whole folder, so retagged files show, and a new `cover.jpg` too. A
  changed file is matched afresh, as a scan matches it. A file that has
  gone loses its audio. Refused while a scan of the folder is running.
- **A link's page**, for an album added from one: the album's page is read
  again and what it has put on this album, whatever the page now calls it.
  An album that began as one song from YouTube has no album page
  remembered; YouTube Music is asked which album that song is on, and its
  page is remembered from then on. New songs on an album in someone's
  library have their audio fetched from the page.

Its cover is looked for afresh too, wherever it came from. Refreshing adds and
updates; from MusicBrainz and links it takes nothing away that people have
made of the album: plays, favorites, playlists and kept audio stay. It answers
what the album is now, where it was read from again (`refreshed`), what could
not be and why (`problems`), and how many songs it gained (`added`); 503
`refresh_failed` when nothing it came from could be read, and 409
`nothing_to_refresh` for an album that came from nowhere it can be read from
again.

## Pictures

Albums have covers and artists have photos, fetched once by the server,
kept in the data folder's `art/` folder, and sent from there:

- **Album covers** come from the [Cover Art Archive](https://coverartarchive.org/),
  which has them for about seven albums in ten: the cover it picks for the
  album, or failing that the one of the edition the catalog has. An album
  from the music folder can also have a `cover.jpg`, `folder.jpg`,
  `front.jpg` or `album.jpg` beside its files (or `.jpeg`, `.png`), or a
  picture inside one of them. An album added from a link has the page's
  own picture. The Cover Art Archive makes them 250, 500 and 1200 pixels
  wide, and the server makes the music folder's and links' pictures the
  same sizes: one larger than the size asked for is averaged down to fit
  inside a square that wide, so thin lines survive, and kept. A video's
  thumbnail that is a square cover between plain bars is cropped to the
  cover. A picture that fits already is sent as it is.
- **Artist photos** come from Wikimedia Commons: the image of the artist's
  Wikidata entry, which MusicBrainz names, or, where that has none, the
  freely licensed picture leading the artist's Wikipedia article, as
  MusicBrainz or Wikidata links it. Many artists have an article with a
  photo and an entry without one. Photos are fetched 250, 500 or 960 pixels
  wide. Their licenses ask for their authors to be named,
  so each comes with a credit, such as "Photo: Raph_PH, CC BY 4.0, via
  Wikimedia Commons", which the app shows beside it. Requests carry the
  server's contact in the User-Agent, as Wikimedia asks (see
  [Administration](server.md#administration)).

Asking is gentle: at most four requests to the Cover Art Archive and two
to Wikimedia at once, and one artist lookup waiting in MusicBrainz's queue
at a time, so photos never hold up searches for long. That there is no
picture is remembered for a month, and that a service could not be reached
for five minutes. Adding an album fetches its cover at once.

## Lyrics

Tracks' lyrics come from, in order:

1. An `.lrc` file beside the track's file in the music folder, with the same
   name: `03 Night Drive.lrc` for `03 Night Drive.flac`.
2. Lyrics in the file's own tags (`LYRICS`, `UNSYNCEDLYRICS`, ID3's
   `USLT`), timed if they are written as LRC.
3. [LRCLIB](https://lrclib.net), a free, open database of lyrics, many of
   them timed line by line, and many word by word. It is asked for the
   track by title, artist, album and length, and failing that searched by
   title and artist for a match within three seconds of the track's length,
   word-timed ones first, then line-timed. Requests carry the server's
   contact in the User-Agent, two at most at once.

Where lyrics say when each word is sung, each line carries its words with
their times, and the app lights them up as they are sung. In a file that is
enhanced LRC, a `<mm:ss.xx>` before each word (`[00:12.00]<00:12.00>Night
<00:12.40>drive`); from LRCLIB it is the word-timed lyrics it keeps as a
Lyricsfile. A line without word times is followed line by line, as before.

Lyrics that are only "[Instrumental]", as taggers and some of LRCLIB's
write for a song without words, mark it instrumental, and in a file or
beside it, a last line saying where they were found
("Source: https://lrclib.net/api/get/…", as beets adds) is left out.

What LRCLIB says is kept in the database: lyrics for good, that there are
none for two weeks, and that it could not be reached for five minutes.
Lyrics kept before word times were are asked for again once, one track
every two seconds after the server starts, those played most lately first;
lyrics that now have word times take the place of those kept.
Lyrics in the music folder are read afresh each time, so editing an `.lrc`
file shows at once.

## Recommendations

Recommendations, which the app's Home shows, are in these sections, each
left out when it has nothing:

- **Jump back in:** the albums you played most lately.
- **New from artists you follow:** what the artists you follow (from their
  pages) released in the last 90 days, newest first. Only releases with a
  day of release count: a year alone could be any time in it.
- **More from artists you play:** albums of theirs in the library that you
  have not played.
- **Others here are playing:** albums other people on the server have played
  in the last month and you have not. An album only shows once at least two
  other people have played it, so it never gives away what one particular
  person listens to.
- **Artists like ...:** for your three most-played artists, artists like
  them according to [ListenBrainz](https://listenbrainz.org), with albums of
  theirs from the library, or their best-known studio albums from
  MusicBrainz to add.
- **Artists you might like:** artists like the ones you play, best match
  first, that are not in your library already.

"Your artists" are the ones you listen to most: your plays over the last 90
days, recent ones counting for more (a play a month ago counts half as much
as one today), and your favorites, each counting as three plays.

Some sections need things the server fetches in the background, when the
server starts and then every ten minutes, at most 20 MusicBrainz lookups a
round as its pace allows: artists like those played here, from ListenBrainz,
and their albums, from MusicBrainz, both kept for a week; and what followed
artists have released in the last year, from MusicBrainz, fetched again daily.
Only artists' MusicBrainz IDs are sent to ListenBrainz, never anything about
who listens. The similar-artists data comes from ListenBrainz Labs, which is
not an officially documented API; if it stops answering, that kind of
recommendation is simply left out.

## Radio

`POST /api/v1/radio` gives the next songs of a station built around a
song, an album, an artist, a playlist, or what was just played, a batch
at a time, leaving out what the app says is queued or played already, and
what the person played in the last three hours. The songs come from:

- ListenBrainz's artist radio (`/1/lb-radio/artist`): songs by the seed's
  artists, at most three, and by artists like them, among the better known
  of each artist's songs. Live takes, remixes, demos and recordings of
  concerts are left out by their titles and releases. What each song is,
  ListenBrainz says too (`/1/metadata/recording`), in one request, so
  starting one asks MusicBrainz nothing. ListenBrainz picks the artists
  like an artist afresh each time it is asked, so the server asks again
  for each batch, using an answer again only within ten minutes and while
  most of its songs are still unheard. An older answer, up to six hours
  old, serves while ListenBrainz cannot be reached. Once a station has
  queued a few dozen songs it reaches further: to artists less like the
  seed's, and to their less known songs.
- The person's own library: songs on albums in it, and favorites, by the
  same artists and artists like them, about one song in three. Never
  anyone else's.

No artist plays twice running, or more than their share of a batch. A song the
catalog has comes as it is there; one it has not comes to stream (where
the server can stream), and joins the catalog as a song on its own when it
starts to play. Nothing is added to anyone's library. Only artists' and
recordings' MusicBrainz IDs are sent to ListenBrainz. Its other radio
endpoints now want an account's token, and are not used. If ListenBrainz
cannot be reached, radio plays from the library alone, and says so when
that finds nothing.

The server keeps its own copy of a song it streams, except one radio
plays (`?radio=true` on the stream), which it keeps only if someone has it
among their favorites or on an album in their library. Hearting a song
that has no copy has the server fetch one.
