# App behavior

## Signing in

Installed apps default to `http://127.0.0.1:4650`, which reaches a server
on the same machine. From an Android emulator use `http://10.0.2.2:4650`.
The [web app](server.md#web-app) connects to its own origin.

Plain HTTP sends credentials unencrypted. The sign-in page warns for
external HTTP addresses. It treats loopback, private and link-local
addresses, single-word names, `.local` and `.lan` names and Tailscale
addresses as local for this warning.

The app stores a session token. Windows, macOS and Linux use Credential
Manager, Keychain and Secret Service through the Rust bridge. iOS uses
Keychain after the first unlock and excludes the token from backups. If
Keychain access fails, as it can in LiveContainer, the app uses preferences.
Android uses private storage excluded from backups. Browsers use a cookie.
See [account changes](accounts.md#account-changes) and [offline sign-in](offline.md).

## Layout and navigation

At 840 logical pixels or wider, Home, Search and Your library appear in
a sidebar. Drag its edge to resize it between 240 and 440 pixels or
collapse it to icons. It collapses automatically below 1,000 pixels.
The app remembers the width and collapse preference. On macOS the
window's buttons sit at the top of the sidebar, before the app's name,
which moves to their place in full screen. Narrow layouts use bottom tabs
and a mini player.

Each section remembers its page stack and scroll position. Back returns
one page. Selecting the current tab again returns to its first page.
On touchscreens, swipe right on a non-scrolling area to go back.
Right-click on desktop or press and hold on a phone to open an item menu.
Artist credits and album titles link to their pages.

On desktop, the account picture grows slightly as the menu opens around
it. Click the picture again to close the menu. With reduced motion, the
menu opens and closes instantly. An administrator's role appears under
their name or as a shield beside it on short screens.

Select the picture for Upgrades, Listening stats, Shared links, Settings or
Sign out. Administrators also see Administration. Narrow layouts include
Devices and Listen party, which appear in the player bar on desktop.
Some items depend on server capabilities.

| Settings section | Controls |
|---|---|
| Playback | Volume leveling, streaming quality, Autoplay, Skip silences and, on phones, Lyrics while seeking |
| Visualizer | On/off, appearance and Flash on beats |
| This device | Download settings, upcoming-song cache and device name |
| Account | Password and [Import](listening.md#bringing-in-from-another-service) |
| Server | Connection status, version and Administration for administrators |
| Keyboard | Desktop shortcuts |

### Appearance and accessibility

Modulo uses a dark theme, bundled Figtree fonts and accent colors derived
from artwork. Reduced motion disables the visualizer and loading animations
and simplifies page transitions. Playing and paused markers identify the
active track and its source in lists.

Design targets include 4.5:1 text contrast, a 360-wide phone at 1.3× text
scale and accessible labels and tooltips for icon buttons. See the
[semantics contract](../app/test/support/semantics_contract.dart) and
[platform checks](platform-checks.md) for desktop window controls.
Linux users can select the system title bar with `MODULO_TITLE_BAR=system`.

## Keyboard

| Keys | Action |
|---|---|
| Space | Play or pause, or activate the focused button |
| Ctrl+K | Open or close library search |
| Ctrl+F | Open online Search |
| Alt+Left | Go back or close the full player |
| Ctrl+Left / Ctrl+Right | Previous / next track |
| Esc | Exit full screen first, then close the full player |
| F11 | Toggle full screen in the Windows or Linux full player |
| L / Q / D | Toggle Lyrics / Up next / Devices in the full player |
| Left / Right | Seek five seconds in the full player |
| Down / Up | Lower / raise volume in the full player |

On macOS use Command in place of Ctrl. Command+[ also goes back.
Text entry takes precedence over playback shortcuts.

## The player and the queue

### Desktop player

Open Lyrics, Up next, Listen party or Devices from the player bar.
Panels stack beside the page. Drag their left edge to resize them
between 280 and 560 pixels, or focus it and press Left or Right.
Double-click it to return to 340. In a narrow window they narrow to leave
the page 400 pixels, down to 280. Drag the divider between Lyrics and Up
next to resize them. Modulo remembers open panels, their width and their
proportions.
Hover over the seek bar to preview the time and matching timed lyric.
Click or drag to seek.

### Phone gestures

Tap the mini player or drag it up to expand. Swipe sideways on the mini
player or full cover to change tracks. Drag down outside scrolling content
to collapse. Lyrics, Up next, Devices and Listen party replace the cover
while open. Dragging the seek bar can preview lyrics in the same space.

### Full screen

Move the pointer or use the keyboard to reveal desktop controls. After
three seconds of inactivity they hide unless hovered or focused. In
narrow windows the side panel takes the space otherwise used for lyrics.
The player remembers lyric visibility. On Windows and Linux F11 or Esc
returns to the window while keeping the full player open.

### Visualizer and lyrics

**Bars** displays frequency bands. **Ridges** previews the next two
seconds. Switch off **Flash on beats** independently of the visualizer.
The player uses server [levels](playback.md#loudness-and-levels), including
measurements from a live stream or a downloaded copy.

Timed lyrics follow the current line and highlight individual words
when available. Selecting a timed line seeks to it. Manual scrolling
temporarily suspends automatic scrolling. Plain lyrics display without
timing. See [lyric sources](catalog.md#lyrics).

### Queue behavior

| Action | Result |
|---|---|
| Play next / Add to queue | Insert after the current song / append. Either starts an empty player. Unavailable tracks are skipped. |
| Up next | Drag handles to reorder, select to jump, swipe or use × to remove. Clear removes upcoming tracks. |
| Shuffle up next | Randomizes remaining tracks. Turning it off restores the original order followed by later additions. |
| Repeat | Cycles through all tracks, current track and off. The choice carries over between albums. |
| Start radio | Starts with the selected music and adds recommendations as the queue runs low. Manual additions precede radio suggestions. Stopping radio leaves queued tracks. |
| Autoplay | Enabled by default. When the queue ends without repeat, request songs similar to recent plays. Requires the server. |

See [radio](catalog.md#radio), [remote control and parties](devices.md)
and [playback settings](playback.md).

## Your library

The catalog is shared across accounts. Your library consists of the albums
you add and the artists you follow. Adding an existing catalog album
reuses metadata and audio. A [music folder scan](server.md#the-music-folder)
adds albums from user-supplied files to everyone's library.

### Sidebar pins

The desktop sidebar shows pinned items. Favorite songs is pinned initially.
Use **Pin to sidebar** or **Unpin from sidebar** on albums, playlists,
artists and collections. Drag pins to reorder them. The app syncs pin order
across devices and queues offline changes. The sidebar **+** menu creates
playlists and collections or adds music from a link.

### Lists and filters

| List | Contents |
|---|---|
| All | Collections, playlists, albums, artists and top songs with links to full lists |
| Albums | Covers or rows sorted by addition date, title, artist or year |
| Artists | Album artists and followed artists, sorted by name or album count |
| Songs | Tracks on saved albums, sorted by addition date, title, artist, album or play count. Selecting a track plays the displayed list from there. |
| Playlists | Favorite songs first, then playlists in list or cover view |
| Collections | Groups of albums and playlists, including shared collections |

The app remembers the active list. The library filter matches every typed
word against item names, artists and albums. **Only downloads** restricts
the results to device downloads. Ctrl+K searches across lists. Arrow keys
select a result and Enter opens or plays it. Online, the last option
continues in Search.

### Albums and artists

The album and playlist pages share playback, queue, radio, save and
download controls. A page's play button resumes the current selection
if paused. Downloading an album, keeping it on the server or requesting
better audio adds it to the library. Removing a saved album also removes
its download from this device and offers Undo. [Refresh](catalog.md#refreshing-an-album)
updates the album's details and artwork.

An artist page shows credits, popular songs, personal play counts and
releases grouped by type. A check mark identifies saved releases. A
Wikimedia photo's credit keeps one line under the header while the photo
loads; hover or long-press a credit cut short to read it whole.
When MusicBrainz lacks a discography, an artist with YouTube Music tracks
can use that service's page. Local-only and offline views use library albums.

## Finding and adding music

Search waits 600 ms after typing stops. A single letter requires Enter.
Enter also starts longer searches immediately. Typing on to other words
calls off what is still being found for the earlier ones; what was found
is kept. **All** asks for artists, then songs, then albums. Opening a
result preserves the search when returning. Recent queries come from
submitted searches and selected results. They clear on sign-out.

**All** shows a top match, songs, albums and artists. Select **Playlists**
to search YouTube Music playlists. See [search ranking](catalog.md#search).

| Action | Catalog and library effect |
|---|---|
| Preview an album | Shows the selected edition and track list without saving it. |
| Play a result | When streaming is available, checks for playable audio. A failed match leaves current playback running. Songs enter the catalog individually as playback starts. The album can follow if known. Without streaming, selecting a song opens its album. |
| Add to library | Saves the album for this account. Importing MusicBrainz metadata alone doesn't fetch every file. Linked albums can request audio from the original page. |
| Keep on server / Get audio | Queues missing audio for an album or playlist. Each track reports progress or failure. |
| Find better audio | Requests a [server-wide upgrade](sources.md#upgrades) for a song or album. |
| Download | Saves audio on this device. See [offline playback](offline.md). |
| Paste a link | Opens an [external preview](catalog.md#adding-from-a-link) or [a share from this server](catalog.md#adding-a-share-link). |

## Where the audio is

**Streams** means playback needs an online source. **On your server**
means the server has a file. **Downloaded** means this device has a copy.
A pending transfer or upgrade replaces the usual indicator. **No audio**
means no playable source is available. Offline, unavailable tracks are
disabled. Album summaries use `track_count` and `tracks_with_audio` from
`GET /api/v1/me/albums` and distinguish partial downloads.

## Home

Home shows up to eight shortcuts drawn from favorites, recently played
albums and imported YouTube Music songs, playlists, and recently added
albums. Home looks up artwork and song details on YouTube for the imported
songs it shows. Recently added uses local library data.
Other [recommendations](catalog.md#recommendations) use the latest server
response, including offline. Pull down to refresh.

## Favorites and playlists

Toggle the heart to add or remove a favorite. **Favorite songs** lists
the newest first. Favorites, playlists, collections, the library and pins
changed on another device, or by someone a playlist is shared with, update
in place within a moment (see [library changes](devices.md#library-changes)). Favoriting a song requests missing audio, except for
[imported likes](listening.md#bringing-in-from-another-service).

**Add to playlist** adds a song to an existing or new playlist. Duplicate
entries are allowed. Drag a handle to reorder. Playback skips unavailable
songs without removing their entries.

| Playlist | Available actions |
|---|---|
| Your own | Edit tracks, rename, delete and manage access. |
| Shared with edit access | Add, move or remove tracks. The owner manages permissions. |
| Shared for listening | Play, save a separate copy or leave a direct share. |
| Available through a collection only | Play or copy while access lasts. There is no direct share to remove. |
| External search result | Play or save an independent playlist. |

Any listener with access to a server playlist can create a [public link](sharing.md).
See [playlist permissions](accounts.md#sharing-playlists).

## Collections

Create a collection in Library or choose **Add to collection** on an album
or playlist. The chooser lists editable collections that don't already
contain the item. Play follows collection order. Shuffle randomizes
playback. Switch to rows to drag handles and reorder. Removing an item
from the collection leaves the original album or playlist intact.

**Share** opens [collection permissions](accounts.md#sharing-collections).
Downloading a collection follows membership changes and preserves files
needed by other downloads. The last viewed collection page opens offline.
