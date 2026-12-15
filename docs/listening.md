# Plays, statistics and imports

What the app records of what is played, what the server tells each person of
it, and bringing in history from other services.

## Plays

- A track counts as played once half of it, or four minutes, has been
  heard, not counting what was skipped by seeking; tracks under 30 seconds
  never count. A play is dated from when the song is first heard, not
  from when it was queued, and a song on repeat counts each time it comes
  round. Plays are sent to the server for recommendations, and wait on
  the device while it is out of reach.
- The server hears of a play when it counts, and again when the song ends
  or is left, or playing pauses after ten more seconds of it: with how
  much was heard in all, and whether it ran to its end, was left for
  another song, or stopped. A song left after two seconds or more, before
  it counted, is sent as a skip. If the app is closed while a song plays,
  the server keeps what it was last told. A server too old to keep these
  is told of each play once, as before.
- One play the server refuses no longer costs the others sent with it:
  the app sends them again one by one.
- Plays and favorite changes still waiting belong to the account that made
  them. Signing out gives them a last try of up to three seconds; whatever
  is left stays on the device and is sent when the same account signs in
  there again. Another account signing in drops them unsent.

## Listening statistics

The server tells each person what they have listened to: how often a song, an
album or an artist (`.../heard` in [api.md](api.md)), what the last four weeks
or the last six months held (`GET /me/listening`), and, once a year is over, a
look back at it (`/me/years`). All of it is worked out from that person's own
plays, for them alone.

- **Day to day, only stretches ending today are counted.** A year is
  counted up nowhere but in its summary, so nothing seen through the year
  tells what the look back at it will say.
- **Plays brought in from another service count with plays here** (see
  [Bringing in from another service](#bringing-in-from-another-service)). A
  play here is one the app recorded with `POST /plays`, which it does once
  half the song or four minutes of it has been heard. A play from elsewhere
  counts when as much of it was heard: half the song, by the length its export
  gives or else the catalog's, or four minutes if that is less; thirty seconds
  where nobody knows the song's length. One from an export that does not say
  how long it was heard, as YouTube Music's does not, counts.
- **One song is one song wherever it was played.** A play elsewhere is a
  play of the catalog's song when its song was brought into the catalog,
  or is the same MusicBrainz recording as one there. A song the catalog
  does not have is told by its recording, and one nobody found, by its
  title and artist as the export names them. It is counted and listed all
  the same, without a cover.
- **Time listened is everything heard**: plays, songs left before they
  counted, and plays elsewhere too short to count. A play from an export
  that does not say how long it lasted is taken to have lasted until the
  next play of that export began: at most the song's length, and where
  that is not known, four minutes. Whatever such a guess went into says
  `estimated`.
- **Days and hours are the listener's own.** Each play is put on the day
  and hour it was by the clock it was made on, from the offset from UTC
  kept with it. A play that has none, an older one or one from an export
  that gives none, goes by the offset the request gives
  (`utc_offset_min`). There are no time zones in it, only offsets: a play
  made on a trip is on the day it was there.
- **An album for each play.** The album the app said it was played as part
  of; else the album the song is on, or the album MusicBrainz says a song
  on its own comes from. For a play elsewhere of a song the catalog does
  not have, the album the export names, which has no cover.
- **A song counts toward the first artist it credits** in the lists of the
  Listening page and the year. `GET /catalog/artists/{id}/heard` counts
  every song that credits the artist anywhere.
- **A year runs from 1 December to 30 November**, by the listener's own
  days: 2027 is 1 December 2026 to 30 November 2027, and a play in December
  belongs to the next year. A year is over, and its look back ready, on its
  1 December. So the look back arrives in December and nothing is left out
  of it: a calendar year looked back at in December would be told without
  its last month. Its months are told in its own order, the December before
  first, and it has 365 days, or 366 with a 29 February in it.
- **A year can be looked back at** once it is over by the listener's clock,
  from its 1 December, and has at least 20 plays. Its summary tells the
  time listened and on how many days, with every day of the year by how
  much was heard; the longest run of days; the song played most, month by
  month; the top songs, artists and albums, and how often the top album was
  played right through; each month's time and album; the hours of the day
  and days of the week; the biggest day, stretch by stretch; what was new
  that year, and the new artist that stuck; and what the music was played
  from and on. A part the plays cannot tell is left out: what was new needs
  something played before the year's 1 December, and how it was played
  needs plays that say.
- **A year's summary is kept as made.** Until the year has been over 14
  days, through 14 December, it is worked out afresh each time, so plays
  made offline at the year's end and sent late still land in it. From 15
  December it is kept: a play sent later, or a song renamed or gone from
  the catalog, does not change what the year was. The songs in it are still
  given as the catalog has them now, so they can be played. It is made
  again only when what was brought in from another service for that year
  changes: an import with plays in the year arrives or is removed, or more
  of its songs are found. Having opened it, and the playlist made of it,
  stay through that.
- **The year's playlist** is made when asked for and once: up to 50 of the
  year's most played songs that the catalog has, in the order each was
  first played in the year. It is a playlist of the person's like any
  other, to rename, change, share or delete; after it is deleted, another
  can be made.
- **What a play was played on** is told as `phone`, `computer`, `tablet`,
  `web` or `other`, from the kind of device the app wrote on the play
  (`windows/laptop`, `web/android/phone`) or the export's name for it
  (`Android OS`, `web_player`).
- **Nothing else goes by any of this.** What is popular here,
  recommendations and radio read the plays made here alone, as before.

## Bringing in from another service

What a person played and kept on Spotify, Apple Music or YouTube Music can be
brought in from the export that service gives them (`/me/imports` in
[api.md](api.md)). The app reads the export on the device and sends the server
only its plays and its lists, in pieces. The file itself never reaches the
server.

- **Google's Takeout writes the history as a web page** unless it is asked
  for JSON. The app reads either. The page says when in words ("Dec 10,
  2026, 8:35:47 PM EST"), which it reads in English and for zones named
  unambiguously or as `GMT+10:30`; a page in another form is refused, with
  word to export the history as JSON. Only records headed "YouTube Music"
  are plays. Ordinary YouTube's are not, though they name a video that a
  playlist holds by its ID alone.
- **Takeout's playlists are every YouTube playlist, not only those of
  music.** A video is YouTube Music's if it was played there, is among the
  library's songs, or comes from one of YouTube's own channels for an
  artist's songs ("Artist - Topic"). A playlist with no such video is left
  out, and the app says which; one with any is brought in whole. "Liked
  videos", which is everything liked on YouTube, keeps only its songs.
  "Watch later" is never brought in. An export with no history and no
  library songs has nothing to tell by, and its playlists are all kept.
- **Plays there are kept apart from plays here**, each on the song as the
  export names it, never among the plays `POST /plays` records. Nothing that
  goes by plays reads them: not what is popular here, not recommendations, not
  radio, not which audio is kept, not what holds a song in the catalog. Only
  the person's own listening statistics count them (see [Listening
  statistics](#listening-statistics)). A play of a song nobody can find is
  kept all the same, so the hours and days of an import are whole. The same
  play brought in twice is kept once.
- **The songs named are found in the background**, one at a time, and what
  was left undone when the server stopped is gone on with when it starts.
  MusicBrainz is asked at half the pace it may be, so that searches stay
  quick: from musicbrainz.org, a song every two seconds, which for ten
  thousand songs is about five and a half hours. For each song the catalog
  comes first (a YouTube video it already has as that very video, then a
  song of that title by that artist), then MusicBrainz, asked for the
  title and the artist each in its own field.
- **A song is taken for the one named only when it surely is.** Its title
  is the same once notes of its pressing ("Remastered 2011", "Explicit")
  are left out; it is credited to the artist named; it is the same take, a
  live version never the studio one; and it is as long, where both
  lengths are known. Nothing is guessed: a song that fails any of these
  is left unfound.
- **A song only plays name** is given its MusicBrainz recording and no
  more. The catalog gains nothing by it; it is the catalog's song whenever
  the catalog has that recording.
- **A song a list names** is to go on a playlist or among the favorites,
  where a wrong song is heard, so more must agree: where the export names
  its album, the recording must be on a release of that name, or be as
  long as the export says the song is. One found is brought into the
  catalog as a song on its own. One MusicBrainz lacks is looked for on
  YouTube Music, where the server asks it directly (see [Asking YouTube
  Music directly](sources.md#asking-youtube-music-directly)), and taken only
  with the same title by the same artist.
- **YouTube Music's own lists need no finding**: each song there is a
  video, and is brought in as that video, as a song from a link is. One
  the export gives only the ID of takes its names from elsewhere in the
  export, or failing that from its page, which needs yt-dlp.
- **A list is made once the import is all here and every song of it is
  settled**, whole and in order, never half-made. A playlist gets each
  song found, added when the export says it was, and is named "Name (2)"
  where the name is taken. Liked songs become favorites, each from when
  it was liked. Saved albums go into the library as they are found.
  Artists are followed only where a song or an album found for the same
  import credits an artist of that name: a name alone is many artists'.
  What was not found is left out, and `GET /me/imports/{id}/missing`
  lists it.
- **A favorite made this way has no audio fetched for it**, as hearting a
  song does: thousands at once would hold up everything else asked for.
  It gets its copy when it is first played.
- **Bringing the same export in again makes nothing twice.** Its plays
  are kept once; a playlist an earlier import of the same service made
  from a list of that name gets only the songs it lacks, at its end.
- **Removing an import** removes its plays and its record. What it made
  is the person's own, and stays.
- An import the app began and never finished sending is taken as it is
  after a day.

### In the app

What you had on Spotify, Apple Music or YouTube Music comes in from the export
that service gives you (see [Bringing in from another
service](#bringing-in-from-another-service)), on the page "Bring in from
elsewhere": in the account menu, and under the library's "+" on a desktop with
the sidebar unfolded, where the server can do it. "How to get one" says, for
each service, what to ask it for and where; the address is copied when
pressed, since the app opens nothing outside itself.

- "Choose an export" takes the zip the service sent, or files from it.
  The app reads them on the device and says whose export it is and what is
  in it: playlists, liked songs, albums, artists and plays, each with how
  many and a tick. Only what is ticked is sent, in pieces; the file itself
  never leaves the device. Sending that stops part way goes on from there
  with "Try again".
- Everything brought in is listed under "Brought in", newest first. While
  the server finds its songs, each list says how far along it is; the page
  asks again every five seconds. Once done, an import is one line: when,
  what it brought, and how much was not found. It opens to its lists, each
  with how many were found; a list with some not found opens to them by
  name, each with "Find", which searches for it.
- "Remove" takes away an import's plays and its record. The playlists,
  favorites, albums and follows it made stay.

## What you listened to

Where the server counts what you played (see [Listening
statistics](#listening-statistics)), the app says how often, where a thing is
already named:

- **An album's page** has a line under its details: "318 plays · last
  played yesterday". In a window, from 900 wide, its songs have a **Plays**
  column, each song's own count in gray, empty for one never played. On a
  phone the rows are as they were.
- **A song** says "92 plays · first heard 14 Nov" under its credits where it
  plays: in the full player on a desktop. On a phone, a song's menu is headed
  with its cover and "92 plays · last played yesterday".
- **Songs**, in the Library, ordered **Most played**: a Plays column in a
  wide window, and on a phone "· 92 plays" on each song's second line.
- **An artist's page** says "652 plays · since Nov 2026", and once you
  have played five of their songs it has **Your most played**: five of
  them, each with how often, beside Popular here in a wide window. On a
  phone the two lists share one place, under chips **Popular here** and
  **Yours**.

Nothing is said of what was never played. A day is "today", "yesterday",
then "3 Dec", with the year once it is another.

**Listening**, a page like Upgrades, is in the account menu: what you
listened to over the last **4 weeks** or the last **6 months**, by the
switch at its top. Under how much that was ("48 h · 412 songs · 58
artists") is a bar for each day, as tall as you listened on it and in the
color of the album you played most, with the day's letter under it and the
date under each Monday. One bar is opened, today's at first; pressing
another opens that one instead, under the bars: the day, how long and how
many songs ("Friday 13 August", "3 h 6 min · 44 songs"), and its albums
with how often each was played. Over six months the bars are weeks, and a
week opens the same way. Beside the days in a wide window, and under them
on a phone, chips **Songs**, **Artists** and **Albums** choose one list of
the most played, eight of them on a desktop and five on a phone. Then
**Recently played**, each song with how long ago. A song the catalog has
plays when pressed, with its menu as elsewhere, and an album or an artist
opens; what the catalog has not got is only named. Time the server partly
guessed, as for plays brought in from a service that does not say how long
each lasted, is said with "about". A stretch with nothing in it says
"Nothing played in the last 4 weeks." Where the server can bring things
in, **Bring in history from elsewhere** at the foot of the page opens that
page.

With a server that does not count plays this way, none of it shows.

## Your year

Where the server looks back at years (see [Listening
statistics](#listening-statistics)), a year that is over can be looked back at
as a story: cards over the whole window, one at a time. A year runs from 1
December to 30 November and its story is ready on its 1 December, so "Your
2027" arrives on 1 December 2027 and tells everything from December 2026 to
November 2027: nothing is left out of it, and it comes in December.

On Home, the year just over has one wide row at the top until you open it:
"Your 2027", "A look back at your year", a fan of its covers and an arrow,
with "Ready today" over it on 1 December. Once opened, it is the first of
Home's shortcuts for the rest of that December, and from January it has left
Home. The Listening page has every year under **Years**, after Recently
played: a tile for each, the year over four of its covers, with "612 hours ·
50 songs" under its name. A year brought in from another service is there as
soon as its plays are; only the year just over is ever on Home.

The story opens as the full player does, and closes by the same arrow, by
Esc, or by going back. What is playing plays on. It has up to twelve cards,
each over a color of its own, with a tick for each along the top: the year,
with the months it runs over ("December 2026 to November 2027, everything
you played."); how long you listened, with every day of the year lit where
there was music, the longest run of days in white and the fullest day
ringed; the song you played most, with when you first heard it and its plays
month by month; your top five songs; your top artist and the next four; your
top album, with how often you played it start to finish, and the next four;
the album of each month; the hours of the day round a ring, and the days of
the week; the day you listened most, from its first song to its last; what
was new to you, with the new artist you played most; what you played from,
and on what; and the year's playlist. A card the server could not fill is
left out, as most are for a year brought in from a service that says little,
and the ticks count those that are left. Months are in the year's own order
wherever they are shown, December first. Time that is partly a guess says
"about". An album or an artist the catalog has not got has a plain tile with
its name where its picture would be.

On a phone, tap the right two thirds of the screen for the next card and
the left third for the one before, and hold a finger down to stop it. In a
wide window the cards are in two parts side by side: the arrow keys, a
click, or the round buttons at the sides move through them, Space stops it
and sets it going, and Esc leaves. Left alone, a card gives way to the next
after eight seconds; where the device asks for less motion, it waits for
you.

The last card is the year's playlist: up to 50 of the songs you played
most, in the order they arrived. **Save as a playlist** makes it, "Your
2027", among your playlists, and then says **Saved**, with **Open** beside
it; **Play it** makes it if need be and plays it.

With a server that does not look back at years, none of it shows.
