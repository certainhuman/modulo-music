# The app in detail

How the app behaves, screen by screen. Playing on other devices and listen
parties are in [devices.md](devices.md), statistics and the year in
[listening.md](listening.md), and offline use in [offline.md](offline.md).

## Signing in

It browses and plays what a Modulo server has, on a computer, a phone, or
in a web browser (see [Web app](server.md#web-app)). On first launch it asks for
the server's address and a sign-in; the address defaults to
`http://127.0.0.1:4650`, a server on the same machine. From an Android
emulator, the host machine is `http://10.0.2.2:4650`. If the address is
plain `http://` and outside the local network (anything but loopback,
private and link-local addresses, single-word and `.local` or `.lan` names,
and Tailscale), the sign-in page warns that the password would cross the
internet unencrypted.

The app keeps the sign-in token, never the password. On Windows, macOS and
Linux the token goes into the system's credential store (Credential Manager,
Keychain, Secret Service) through the Rust bridge. On iOS it goes into the
Keychain too, readable from the first unlock after the phone starts, and
never into a backup; if the Keychain refuses it, as it may for an app run
inside LiveContainer, it goes into the app's own preferences instead, so
the sign-in still lasts. On Android it goes into the app's private storage,
which other apps cannot read and which is excluded from backups.

## Layout

In a window 840 wide or more, the app has a sidebar at the left: Home and
Search, then **Your library**, a list of your playlists, albums and the
artists you follow, with chips to show one kind, a filter and an order, and
what is playing marked. The library icon opens the Library's page, folded or
not. Dragging the sidebar's edge makes it 240 to 440 wide, the edge staying
under the pointer; dragged in past halfway to covers, it folds down to covers
alone, which scroll with no scroll bar, and back out it unfolds, as the
chevron beside Your library does. It folds itself below 1000; the app
remembers its width and whether it is folded. The page is beside it, and the
player bar along the foot. Narrower, on a phone, there are three tabs at the
foot (Home, Search, Library) with the mini player above them. Where a phone
has the system's buttons for back, home and recent apps along its foot, they
sit on the app's own background rather than on a strip of their own.

The round button with your initial, at the top right of the page in a
window and at the top of Home, Search and the Library on a phone, opens
**Settings**, for administrators **Administration** too, or signs you out.
Settings has six parts: **Playback** (how loud tracks play and how good
the stream is), **Visualizer** (what moves with the music in the players),
**This device** (what is saved on it, and its name), **Account** (its
password can be changed, which signs it out on every other device),
**Server** (with a way to Administration for administrators) and, on a
computer, **Keyboard** (the shortcuts). In a window wide enough they are
listed at the left, with the one chosen beside them, and Settings opens on
the one shown last; on a phone they follow one another in cards. A
setting chosen from a few has its choices beside its name where there is
room, and under it where not.

## How it looks

The app is dark, always, so that covers carry the color. An album's,
artist's or playlist's page takes its color from the cover or photo,
fading down from behind it; so do the player and, on a phone, the mini
player. The color is worked out once from a small copy of the picture and
kept on the device, so it shows at once next time, offline too. Text is
set in Figtree, bundled with the app (under the SIL Open Font License, in
`app/assets/fonts/`), and is readable, at 4.5 to 1 or more, on every color
a cover can give.

While something loads, gray shapes stand where it will be, shaped like
rows, covers or lines of lyrics. A page with nothing on it says what would
be there and, where it can, offers the way to it: an empty library has a
**Find music** button, and a filter that matches nothing a button that
clears it. Where the system asks for less movement, nothing moves that
need not: the bars by the playing track, the light passing over what loads,
and what moves with the music in the players, which is not drawn at all.

What is playing is marked the same wherever it shows: three bars that
bounce while it plays and the pause sign while it is paused, by its row in
a list (on its cover, for a row with one), and on the cover of the album or
playlist it plays from in the sidebar, folded or not.

Everything fits a phone 360 wide with text 1.3 times its usual size, and
every button that is only an icon says what it does when pointed at, and
to screen readers.

On Windows, Linux and macOS the app draws the window's title bar itself,
as part of the page rather than a strip above it: the panels reach the top
of the window, and the window's buttons are round, like the app's own, in
the top row of the panel at the top right (or of the full player), the
account button moving to the top of the sidebar, by the app's name. Each
side panel is hidden from the start of its heading, so the only cross in
the corner is the window's. The gaps around the panels and the empty parts
of their top rows move the window as the system's caption would (drag
them, snap the window to an edge, double-click to maximize, right-click
for the window's menu). Maximized, the buttons reach the top of the screen
and the close button its corner. Over signing in, and a phone's layout in
a narrow window, a plain strip along the top holds the buttons instead.
The Windows runner (`app/windows/runner/window_frame.cpp`) takes the
system's caption away only once the app asks, so a runner built before it
keeps the system's title bar.

On Linux the buttons are the desktop's: which there are, in what order and
at which end, as GTK's decoration layout says (KDE's own keeps it in step
with its title bars; GNOME's has a close button alone), with their glyphs
from the desktop's icon theme, as its title bars draw them (Breeze's
chevrons and diamond on KDE), but a close icon drawn as a badge, which the
app draws as a cross. Those at the start sit small in the middle of the
folded sidebar's top row, folded or not, the app's name after them. The
runner (`app/linux/runner/window_frame.cc`) has GTK draw the window's
frame from the start, so that no desktop draws a title bar over it, KDE's
included, on Wayland and X11: the edges resize the window, and where the
desktop composites windows there is a shadow round it and its corners are
rounded, as Windows 11 rounds them. Started with
`MODULO_TITLE_BAR=system`, it keeps the desktop's title bar.

On macOS (`app/macos/Runner/MainFlutterWindow.swift`) the title bar draws
nothing once the app asks, and the page runs up under it. The system's
red, yellow and green buttons stay, moved into the sidebar's top row, in
line with the page's, the app's name after them, or to the start of the
full player's top row, before its way back; the account stays over the
page's corner. Double-clicking what is empty at the top does what the
system's setting for a title bar says. Over signing in, a strip as tall as
the title bar holds the buttons where the system has them; in full screen
the system hides them. The window can be made no smaller than 360 by 560
on Windows and Linux.

## Covers

Albums show their covers wherever they appear: the library, search
results, Home, the album's own page (large), favorites and playlists,
and the player. The app keeps the pictures it has shown on the device, up
to about 300 MB (50 MB in a web browser, which holds them in memory),
dropping those not shown for longest, so they show offline too.
Downloading an album keeps its cover for good, beside its audio, until the
download is removed.

## Keyboard

On a computer, these work anywhere in the app, over the full player too:

| Keys | What they do |
|---|---|
| Space | Play or pause |
| Ctrl+K | Search your library, over the page; again to close |
| Ctrl+F | Go to Search, ready to type |
| Alt+← | Back a page, or close the full player |
| Ctrl+←, Ctrl+→ | The previous or the next track |
| Esc | Close the full player |

And in the full player, in a window:

| Keys | What they do |
|---|---|
| F11 | Over the whole screen, and back into the window, as Esc is (on Windows and Linux) |
| L, Q, D | The lyrics, what is up next, and the devices: on or off |
| ←, → | Five seconds back, or on |
| ↓, ↑ | Quieter, or louder |

On a Mac, ⌘ takes the place of Ctrl, and ⌘[ also goes back. None of them
takes a key from a text field with the cursor in it, and Space still
presses whatever Tab has moved to, which is ringed if it is a button and
lit up if it is a row or a cover.

## The player and the queue

The bar at the foot of the window has what is playing at its left, with its
heart; shuffle, previous, play, next and repeat, over the seek bar, in the
middle; and at its right, buttons for the panels beside the page (**Lyrics**;
**Up next**; the **Listen party**, where there is room; and **Devices**), the
volume, and the full-screen player. Several panels can be open at once: they
stack in one column, in the order of their buttons. Devices and the listen
party keep the height they need, and Lyrics and Up next share the rest; drag
the gap between those two to give one more of it. Which are open, and how they
share, is kept for next time. Resting the pointer on the seek bar shows, over
it, the time there and the line of lyrics being sung then (the time alone
where none is: before the first line, between lines and after the last, and
without timed lyrics), following the pointer until it leaves; a click plays
from that moment, and dragging it shows where it is dragged to. On a phone,
the mini player has the cover, the title, the heart and play, with how far
along it is along its foot, and with other devices to play on, **Devices**
(which on a screen narrower than 360 takes the heart's place); tapping it
anywhere else opens the player, which the mini player grows into: its card to
fill the screen, its cover into the large one with the title and artist
staying beside it as it grows, and then, as the rest fades in around them, the
title and artist going under the cover where the player has them. Dragged up,
the mini player grows with the finger, as far as the finger takes it, up or
back down; let go, it goes on to where it was heading, or the way it was
flicked. Swiped sideways, it goes on to the next track or back to the one
before.

Something moves with the music wherever it plays from: behind the mini
player, behind the bar along the foot of a window, under the cover in the
phone's full player, and along the foot of the full player in a window.
**Visualizer** in Settings turns it off, and chooses its look:

- **Bars**: each band its own bar, bass at the left, up at once and
  falling as if dropped. Under the phone's cover they are a row of pills
  that open about their middle, and at rest a row of dots. Along the foot
  of the full player in a window, as behind the bar, the bass is in the
  middle; every bar there has the same height to rise through, is brighter
  the higher it reaches, and leaves a marker floating at its peak.
- **Ridges**: the song's next two seconds as ridges, one behind another,
  coming nearer as their time comes; the one in front is what sounds now.

Behind the mini player and the bar, where names are over it, it is drawn
in a deeper shade of the cover's color, never a lighter one, so the names
stay as readable as anywhere, with light along the foot, under the names,
that swells on a kick (**Flash on beats** in Settings turns that light off,
here and in the full player). It moves only while something plays, settles
when it pauses, and goes with the card as it grows into the player. Under
the phone's cover it has what room there is to spare, the cover moving up
for it; on a phone too short to spare any, it is not drawn there.

The levels it follows come from the server (see
[Loudness](playback.md#loudness-and-levels)): for a song played from the
server's own copy, its file's, worked out in the background; for one streamed
from a source, the stream's, a few seconds into its first play; and for a song
saved on the device, the copy saved with it, so it moves offline too. Levels
saved from a server made before the richer ones are drawn from as they are,
and replaced once the server has richer ones. Between the player's reports of
where it is, the app works out the position itself, so it moves smoothly, at
the screen's own rate.

In a window, the full player fills it, over the cover blurred: the cover,
large, with the title, the artist and album under it (each opening its page,
the player making way; a right click on them has the track's menu), and the
lyrics beside it, set large, a line of them played from when it is pressed,
which the pointer over it says. At the right, for as long as one is asked for,
is what is up next, or the devices or the listen party: a column set large, as
the lyrics are, on the backdrop itself with nothing drawn around it, larger
and wider in a larger window, and fading at its foot. Its heading names it,
and for what is up next says how many songs and minutes wait, with **Clear**
beside it; a song there is its cover and names until the pointer is on it, and
then has what takes it out and what it is dragged by. A party's code is the
largest thing in its column, and those in it are their pictures in a row,
names under them. What moves with the music has a band of its own along the
foot, which the cover, its names, the lyrics and the column at the right all
keep above, and it stays within it. At rest there is nothing else but a line
along the foot for how far the song is, and what plays next, with its cover.
One line of controls comes with the pointer, or a key, and goes three seconds
after it rests, with the pointer and the window's own buttons; it stays while
the pointer is on it or the keyboard's focus in it. It is in three: at its
start, under the track's names, what is done with the track (the heart, "Add
to playlist" and its menu); apart from that, playing, with the seek bar and,
in a wider window, shuffle and repeat; and at its end the player's own, the
buttons that turn the lyrics and the column on and off (as L, Q and D do), the
volume, and the one that closes the player, as the arrow at the top left and
Esc do. Whatever is lit in it is lit in the cover's color. The cover takes the
room of what is off, and a song with no lyrics has the cover in the middle,
its lyrics button saying why. Whether the lyrics show is kept for next time.
In a window too narrow for both, the column has the lyrics' room. On Windows
and Linux, F11 has it over the whole screen, with nothing of the window, the
taskbar or the desktop's panels around it; F11 or Esc brings the window back
where it was, the player still in it, and closing the player does too. On a
phone, it says what it is playing from and takes the cover's color; the cover
is swiped sideways to go on a track or back one, the next cover coming with
the finger; the title and heart, seek bar and controls are under it, and while
a finger drags the seek bar the lyrics come into the cover's place, following
it (**Lyrics while seeking** in Settings turns that off); and the **Listen
party**, **Devices**, **Lyrics** and **Up next** buttons at the foot, by the
thumb, each show theirs in the cover's place, the rest of the player folding
under it to make the room: the track's names on a line, play and next, and a
line for how far along it is, with the buttons still at the foot. Dragged
down, anywhere that does not scroll, it goes back into the mini player the way
it came, with the finger, as the button at its top left and the system's back
do; Android's back gesture shows it on its way before it is let go. A finger
can catch it while it is still on its way up or down, and take it the other
way. With the system set to reduce motion it fades in and out where it is
instead, and the gestures still open and close it.

The queue:

- **Now playing**, then **Up next**: everything after it, in order. Drag a
  track by its handle to move it, swipe it away or press its ✕ to take it
  out, tap it to play it now, or **Clear** the lot.
- **Shuffle up next** puts what comes after the current track in a random
  order; pressed again, back in the order it was, with anything added
  meanwhile after it.
- **Repeat** goes from off, to everything (from the last track back to the
  first), to this track, and stays as set from one album to the next.
- **Lyrics**, beside Up next. Timed lyrics follow the song in large type, the
  line being sung bright and the rest dimmed, and tapping a line plays from
  it. Where it is known when each word is sung, the line's words light up one
  by one as they are (at once where the system asks for less movement);
  scrolling by hand leaves them where they are for a few seconds. Lyrics
  without times are shown as they are. Each says where it came from (see
  [Lyrics](catalog.md#lyrics)). Lyrics once shown are kept on the device, and
  downloading an album keeps the lyrics of each of its tracks, so they show
  offline.

**Start radio**, in the menu of a song, an album, an artist or a playlist,
and of what is playing in the full player (a song found by a search has it
on a right click or a long press), plays it, or what is in it, and then
songs like it, more coming as the queue runs low. The player says it plays
from radio, and the queue says what the station is based on, with a button
that stops it; what it queued stays. Songs added to the queue while it
plays go in before radio's. With **Keep playing similar music** on in
Settings, as it is unless turned off, songs like the last few played
follow once the queue is done, unless repeating. Radio needs the server.

The menu of a track, and of an album (on its cover, in its row, or on its
page), has **Play next**, which puts it right after what is playing, and
**Add to queue**, which puts it at the end. With nothing playing, either
starts it. What cannot be played now, such as a track that is not on the
device while offline, is left out, and if that is all of it, a message says
so.

## Getting around

Each section (Home, Search, Library) keeps its own trail of pages: an
album, an artist, another album of theirs. The back button at the top of
each page, the system's back gesture, and Alt+← go back one page at a time;
choosing the section you are already in goes back to its top. Going to
another section and back finds each trail as it was left, each page
scrolled where it was. What the sidebar's list of your library opens goes
on the Library's trail.

On a phone, a page slides in from the side over the one before, the cover
that was tapped growing into the one at its top, and a finger dragging it
to the right, from anywhere on it that does not itself scroll sideways,
takes it back. Android's back gesture shows the page underneath before it
is let go. The library's lists (albums, artists, songs, playlists) are
side by side, and a swipe goes from one to the next. Everything a gesture
does, a button does too, but for one thing: rows and covers have no button
for their menu on a phone, where holding a finger on one opens it, and a
screen reader offers that as the row's own long press. With the system set
to reduce motion, pages change without moving. In a window, pages fade,
and a mouse drags nothing.

An album's, artist's or playlist's page starts with its picture, what it
is, its name as large as fits and who made it, over its color; then a
round play button and what else can be done with it. While the player is
on a song played from that page (on an album's, any of its songs), the
button pauses it, and paused, it plays on from there rather than from the
start. As the page scrolls, the name moves into the bar at the top.

Wherever a song or an album shows, the names in it lead somewhere: each
credited artist opens their page, and an album's title opens the album, on
top of the section you are in. That goes for album pages, search results,
favorites and playlists, and the player; on a phone, the full player gets
out of the way first. The menu at the end of a track's row also has "Go to
album" and "Go to artist" (or one entry per artist, by name, when there are
several), which work offline too.

An artist's page has their photo, with the credit its license asks for; what
they are, where from and since when; their songs most played on the server,
under "Popular here", five at first; and everything they have released, from
MusicBrainz, as a shelf of covers with chips for albums, singles and EPs, and
live albums and compilations, each newest first, or all of a kind at once with
"Show all". What the library has is marked with a tick. Any of them opens like
an album found in Search. An artist some of whose songs came from YouTube
Music, whom MusicBrainz does not know or lists nothing of, has the same page
from their page on YouTube Music: its picture, and its albums, singles and EPs
as their discography, opening like an album from YouTube Music found in
Search, or as the library has it once added. Under an album's tracks come the
day it came out and "More by" its artist. An artist known only from the
server's music folder, or any artist while the server cannot be reached, has a
page of the library's albums of theirs.

## Your library

Each person has their own library: the albums they have added, and the
artists they follow. Everyone on a server shares one catalog behind it, so
an album someone else added, or the server's music folder has, is added to
yours at once, without asking MusicBrainz, and its audio is shared. Albums
in the music folder are in everyone's library from the start.

The Library has six lists:

- **All**, the first until another is chosen (remembered): shelves of
  collections, playlists, albums and artists, and your top songs (those you play
  most, where the server counts plays; otherwise the first songs), each
  with **Show all**.
- **Albums**, as covers or as a list (remembered), most recently added first,
  or by title, artist or year. A cover's menu, from its button (not on a
  phone), a long press or a right click, plays the album, shuffles it,
  downloads it, goes to its artist, refreshes it (see [Refreshing an
  album](catalog.md#refreshing-an-album)), or removes it from the library;
  removing it also takes its download off the device, and can be undone from
  the message that says so. A row's menu has the same.
- **Artists**: those credited on your albums and those you follow, with
  their photos, by name or by how many albums.
- **Songs**: every track of your albums, most recently added first, or by
  title, artist or album. Tapping one plays the list as it is shown.
- **Playlists**, as a list or as covers (remembered), with your favorite
  songs first.
- **Collections**: **New collection**, then each collection as a shelf of
  its albums and playlists, under its name and what it holds (or whose it
  is), with **Open**.

Pointed at, an album's or a playlist's cover shows a button that plays it
without opening it.

One line at the top holds it all. Chips choose the list, scrolling
sideways where they do not fit. The search button opens a filter in their
place, which keeps what matches every word typed, in its title, artist,
album or name; its **✕** or Escape clears it and gives the line back to
the chips, as leaving it empty does. At the end, **Only downloads** keeps
only what is downloaded to the device, as the Library always does without
the server, then the order and covers or rows, where the list has them.
On a phone those three are under one button, lit while only downloads
show. In a wide window, lists of songs show each song's album in a
column, under the heads of the columns.

Ctrl+K searches the whole library from anywhere, over the page: up to a
few collections, playlists, albums, artists and songs whose names have the
words typed (a collection's by whose it is too), the best answers first.
The arrow keys choose, Enter opens the one chosen (or plays a song), and
the button at the end of a collection, playlist or album plays
it. While the server is there, the last choice searches for the words
under Search, beyond the library.

An album's page and a playlist's have the same row under the title,
whether or not the album or playlist is yours: Play (Pause while one of
its songs plays), Shuffle, a plus that adds it to your library or saves it
among your playlists and a tick that takes it out again (asking first for
a playlist), Download, and a menu with Play next, Add to queue, Start
radio and "Keep on server" (or "Get audio" where the server cannot
stream). An album's menu also finds better audio for it, refreshes it,
saying what it gained and what could not be read again, and removes it; a
playlist's renames, shares or deletes it, or, shared with you, saves a
copy or stops showing it. None of it needs the album added first; what
keeps audio (downloading, keeping on the server, finding better audio)
adds it, so the server keeps it too. Favorite songs have the row too,
without the plus; their Download is the setting that downloads every
favorite. A refreshed album's cover changes where it is shown at once,
on the device too for an album downloaded. An artist's page has Follow,
and the ticks on their releases mark what is in your library.

## Finding and adding music

The Search section looks albums, songs and artists up on MusicBrainz,
and albums, songs and playlists on YouTube Music, through the server. It
searches as you type, once typing pauses for 0.6 seconds: no sooner,
because the server may ask MusicBrainz only one question a second and an
answer can take several. A single letter waits for Enter, which searches
at once. Clearing the field clears the results, and leaving Search's own
page for another section ends the search, so it starts afresh on the way
back (left from something opened from the results, going back to them
still works). With the field empty, it offers what you searched for
lately: words searched for with Enter, or whose results you opened
something from. They are kept with your other things on the device and
go when you sign out.

**All**, the first chip, shows everything at once: the likeliest match
large (an artist of just the name typed, or else the first album), four
songs, and shelves of albums, of albums on YouTube Music, and of artists.
The other chips show all of one kind; **Playlists**, the last, is the only
place playlists are, and YouTube Music is only asked for them there. An album
in your library has a quiet icon to open it, and the rest
one to add it. An album the catalog has opens as the catalog has it, with
its audio. Artists open their page; the first three found have photos,
which each cost the server a lookup.

Tapping an album that is not in the catalog opens it in Search, as adding
it would bring it in, without adding it: the same edition, with its tracks.
Where the server can stream, its tracks play from the one tapped, each
added to the library as a song on its own as it starts, as songs from a
search are. "Add to library" adds the whole album, and the page becomes the
library's page for it. Going back returns to the results as they were.

On a server that can stream (see [Streaming](playback.md#streaming)), tapping
a song plays it at once, with a spinner on its row until it starts, and the
rest of its album follows it. The song is added to the library as a song on
its own; the ones after it are added as each starts to play. The icon at the
end of the row still adds or opens the whole album. Without streaming, tapping
a song opens its album, in the library or as above, and a song is added by
adding its album.

Under the songs MusicBrainz found, the Songs chip lists those it did not, from
YouTube Music, and All shows four of them. They are named, deduplicated and
ranked as [Songs from YouTube Music](catalog.md#songs-from-youtube-music)
says, and behave as the songs MusicBrainz found do:

- Tapping one plays it at once, and the rest of its album after it, all
  added to the catalog as the album YouTube Music has, but not to your
  library. A video, or a song YouTube Music names no album for, plays on
  its own.
- Its "+" adds its album to your library, the server keeping the audio,
  and then opens it instead.
- The row shows when it is playing.

Every song a search finds, from MusicBrainz or YouTube Music, has a heart.
Hearting one the catalog has not got adds it first, as playing it would,
and the server keeps a copy, as of every favorite.

Under the albums MusicBrainz found, the Albums chip lists those it did not,
from YouTube Music. Tapping one opens it as YouTube Music has it, its songs
read from its page by the server, a few seconds the first time. A song
tapped there plays the album from that song, and the round play button
from the first, each song coming into the catalog on its own as it starts
to play, and nothing into your library. Its "+", or "Add to
library" on its page, adds it, the server keeping the audio, and then
opens it.

The Playlists chip lists YouTube Music's playlists, who made each, and how
many songs it has or plays it has had. Tapping one opens it, each song
with its own picture, to play from any of them without saving it. Its
save button, or "Save as playlist" on its page, saves it as a playlist of
yours (see [Saving a playlist](catalog.md#saving-a-playlist)), once: then it
opens it.

A link to YouTube, YouTube Music, Bandcamp or SoundCloud typed or pasted
into Search is read rather than searched for, and what the page has is
shown, its cover, name, artist and songs, with "Add to your library". The
library's "+" has "Add from a link" too.

Before a song tapped in Search, or on an album looked at, starts, the
server makes sure it can be played (`GET /listen/{recording}/ready`). A
song nothing on YouTube Music matches says so, and whatever is playing
carries on. When a track further down the queue cannot be streamed, the
player says why, as the server tells it, until another track plays.

Adding brings in what an album is: its artists, tracks and their order. It
does not bring audio. Where the server can stream, every track plays all the
same, marked as streaming until the server has kept a copy. Otherwise a
track plays once the server has audio for it, which comes one of two ways:

- On a server set up to fetch audio, an album with tracks that have none
  shows a "Keep on server" button ("Get audio" where the server cannot
  stream). The server then fetches them in the background, and the album's
  page shows each track waiting, being fetched, and becoming playable. A
  track it could not get says why.
- A file in the server's music folder that matches the track (see
  [The music folder](server.md#the-music-folder)), after a scan.

## Where the audio is

Every track says where its audio is, with one mark at the end of its row,
the same in every list. The words are the same everywhere too:

| Mark | Says | Means |
|---|---|---|
| Waves | Streams | Neither the server nor this device has a copy. It plays by streaming, where the server can. |
| Cloud with a tick | On your server | The server has its audio, fetched or from the music folder; its format follows, as "FLAC" (on a phone, only in what the mark says when held). |
| Tick over a line, in color | Downloaded | This device has its audio too, and plays it without the server. |

While audio is on its way, a track is marked as the server getting it, or
upgrading it, or as downloading. Offline, a track that is not downloaded is
marked so and grayed out. A track nothing can play says "No audio".

An album's page sums its tracks up beside the year: "On your server", "10 of
12 on your server" or "Streams", then "Downloaded" or "Partly downloaded".
In the library, a cover is marked only where it differs from the usual, on
the server and not downloaded: downloaded (in color), partly downloaded,
or only streaming. The server lists with each album how many of its tracks
it has audio for (`track_count`, `tracks_with_audio` in
`GET /api/v1/me/albums`).

## Home

The app opens on **Home**, with a greeting for the time of day and up to
eight shortcuts, two to four across: your favorite songs, the albums you
played and added lately, and your playlists, each once. In a window, an
album's shortcut has a play button that comes up when pointed at. Then
rows of covers, each scrolling sideways: **New from artists you follow**,
**Jump back in** (albums you played lately), **Recently added** (to your
library), and the server's other recommendations (see
[Recommendations](catalog.md#recommendations)), with **Artists you might
like** as round photos. An album opens in Home: as the catalog has it,
with a tick if it is in your library, or else as adding it would bring it
in, as in Search. An artist opens their page. Recently added comes from the
copy of your library on the device, and the rest is what the server last
said, so Home shows offline too. Pull down to refresh it.

## Favorites and playlists

- **Favorites.** Every track has a heart: on its row in an album, a playlist
  or the favorites (in a window, it shows when the row is pointed at, or when
  the track is a favorite), and beside whatever is playing. On a phone the
  heart is on the mini player and beside the title in the full player, within
  reach of the thumb. "Favorite songs", first among the playlists, lists them
  newest first, and tapping one plays them all from there.
- **Playlists.** The menu at the end of a track's row adds it to a playlist,
  or to a new one made on the spot; the full player has the same button on a
  phone, and in a window it is in the track's menu there. A playlist plays
  from the track tapped, can hold a track more than once, and is reordered by
  dragging a track by its handle. Its own menu renames, shares or deletes it.
  **Share…** lists everyone else on the server, each "Not shared", "Can
  listen" or "Can change".
- **How a playlist looks.** Wherever it is listed (the sidebar, folded or
  not, the library, Home, the sheet that adds to one) and on its own page,
  a playlist is pictured by the covers of its first four albums, four to a
  square. Two or three fill the square again across its diagonal; one
  alone has a playlist mark in its corner, so it is not taken for that
  album; none shows the playlist icon.
- **Shared with you.** Playlists others share with you are listed apart,
  with who they are from. One shared to listen to plays but cannot be
  changed; its menu can save a copy of your own, or stop showing it.

Both are kept on the server, so they are the same on every device you sign
in on. Tracks without audio can be favorites and in playlists; they are
skipped when playing.

## Collections

A collection gathers albums and playlists under a name, to share: a road
trip, Sunday mornings, the children's music.

- **Adding.** The menu of an album or a playlist (its cover, row or page)
  has **Add to collection**: in a window, a chooser beside the menu, to
  find a collection or name a new one; on a phone, a sheet with the new
  one last, nearest the thumb. Only the collections you can change, and
  that do not have it already, are offered. The sidebar's **+** makes one,
  too.
- **Its page.** Its albums and playlists in its order, as covers or as
  rows (the last button of the row under its name; remembered), each
  opening its own page. Play and Shuffle play all of them, in its order.
  Each one's menu, from its **⋯**, a right click or a long press, is the
  album's or the playlist's own, with **Remove from this collection** at
  its end for whoever can change the collection. As rows, they are moved
  by dragging their handles.
- **Sharing.** Its owner's menu has **Share**, which opens **Who can see
  it** in place under the header: Not shared, Listen or Change for
  everyone, and each person under that, their own level in the accent. A
  choice the same as everyone's goes back to everyone's. See [Sharing
  collections](accounts.md).
- **How it looks.** The covers of its first four albums and playlists, set
  a little apart, so it is not taken for one playlist's square; one alone
  has a collection mark.
- **Downloads.** **Download** keeps every album and playlist in it on the
  device, and follows it: what is put in later downloads, and what is taken
  out goes, unless you downloaded it yourself or another downloaded
  collection has it. Removing the download does the same for all of it.
  Its page, as last seen, opens without the server.
