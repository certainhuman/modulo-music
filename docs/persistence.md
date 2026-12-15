# What Modulo keeps

Everything the server and the apps store is one of three kinds. This is
the policy both are held to; "Where it stands" at the end says how much of
it is done.

| Kind | What | How long |
|---|---|---|
| **Kept** | What people made or chose: accounts, settings, the library's albums and artists, followed artists, favorites, playlists and their shares, collections and their albums, share links while they last, play history, the music folder's own files, and the audio of anything in someone's library, favorites, a playlist or a collection, or shared by a link | Until someone removes it |
| **Cached** | What can be had again: catalog entries for what was looked at or streamed but not saved, the audio of those, pictures, lyrics, artist pages, discovery | Until unused for a while, or past a size limit, least recently used first |
| **Passing** | What is under way or soon stale: searches, stream buffers, upgrade progress, rate limits | In memory, for minutes or until a restart |

These rules follow from that:

- **Only what is played or saved comes into the catalog.** Looking at an
  album or a page reads it; playing it brings in each song as it starts;
  adding or saving it brings it in whole.
- **A play keeps the song's catalog entry, not its audio.** History stays
  whole; the audio of a song nobody saved may go. A skip, a song left
  before it counted as played, keeps nothing: it goes with the song.
- **A play brought in from elsewhere keeps nothing.** It is kept apart,
  on the song as its export names it; a song found for one comes into the
  catalog only when a playlist or a favorite of the same import needs it,
  and is held meanwhile, until that list is made, as a song a job waits
  on is.
- **An album is kept or removed whole.** A song is never taken out of an
  album that stays, as if the album were shorter than it is. (An album
  from the music folder is the folder's files: a file deleted there takes
  its song with it.)
- **One cleanup, on the server, every hour** (and soon after something is
  no longer saved), decides what cached things go, whether or not there is
  a music folder. It keeps anything kept, played, in a device's queue,
  waited on by a job, or added in the last hour, and removes the rest.

## On the server

| What | Kind | How long |
|---|---|---|
| Accounts, settings, library, follows, favorites, playlists, collections, shares, plays | Kept | Until removed |
| Skips: songs left before they counted as played | Kept | Until the account is removed, or the song leaves the catalog |
| Plays brought in from another service's export, and the songs they name | Kept | Until their import or the account is removed. They are kept by name, not on a catalog song, so they hold nothing in the catalog and outlast any song there |
| What an import makes: playlists, favorites, library albums, follows | Kept | As anything saved is: they are the person's own, and stay when the import is removed |
| A person's look back at a year: its summary, whether they have opened it, and which playlist they made of it | Kept | A year runs from 1 December to 30 November and is over on its 1 December, so that nothing is left out of it and it arrives in December. The summary from 14 days after that, 15 December, worked out afresh each time until then; all of it until the account is removed. Kept as made, whatever the catalog or later plays become; made again only when an import with plays in that year arrives, has more of its songs found, or is removed. It holds nothing in the catalog: the songs it names are held by their plays, and its playlist's as any playlist's are |
| How often a song, an album or an artist was played, and what the last weeks held | Passing | Worked out from the plays each time asked for; nothing of it is stored |
| Audio of anything in a library, favorites, a playlist or a collection; the music folder's files | Kept | Until removed there |
| Share links, and what each shares: its song, or its album whole, and their audio | Kept | Until the link ends, is taken back, or its owner's account is disabled or deleted. Ended links are removed at the next hourly cleanup, and what only they held goes with them |
| A shared song's video for Discord (`share-video/`) | Cached | While its link lasts; removed at the next cleanup after |
| Songs converted to lower bitrates (`transcodes/`) | Cached | A week after last sent, or once their audio goes; within 5 GB, the least lately sent going first |
| Audio streamed but not saved | Cached | 6 hours after it was last played; 30 days after its last play for a song played 3 times or more in 30 days; within a size limit, 20 GB by default. All three are set in Administration. |
| Catalog entries (songs, albums, artists) of what was neither saved nor played | Not made | A song comes into the catalog as it starts to play, whether from MusicBrainz, YouTube Music or a link; an album or playlist comes in whole only when added or saved |
| Catalog entries of what was saved, and is not any more, and was never played | Cached | Removed soon after it is no longer saved (out of every library, favorites and playlist), whole albums at a time |
| Pictures | Kept for saved albums and artists; otherwise cached | Within a size limit, 2 GB by default, set in Administration |
| Lyrics | Cached with their song | As long as the song is |
| Discovery (similar artists, their albums, new releases) | Cached | As now: refreshed weekly, new releases daily, a year of them |
| Ended upgrades and fetches | Cached | 30 days (the Upgrades page shows a week) |
| Listen parties, their codes and their links | Passing | In memory, until the host ends one (or takes its link back), signs out or is away a minute, or the server restarts |
| Sign-in sessions, and the queue each device keeps | Kept while used | 180 days unused |
| What slskd and qBittorrent downloaded | Theirs | Left to them: slskd shares it back, a torrent goes on seeding |
| Searches, artist pages, stream addresses, upgrade progress, share links' allowances and lately made covers | Passing | Minutes to an hour, each with a cap |

## On devices

| What | Kind | How long |
|---|---|---|
| Downloads, with all a song needs to play and show as it does online: how loud it is, its levels, its lyrics with their timings, its cover at 500 and 1200 px, its artist's photo | Kept | Until removed, which takes all of it; their size shows in Settings, with a limit if set. What the server did not have yet when a song was downloaded is filled in whenever the app finds the server. Downloading an album adds it to the library, so the server keeps it too; a playlist is kept already; a song downloaded on its own is not added |
| The library, favorites and playlists, as last seen | Cached | Asked again whenever online; kept for offline |
| Pages looked at but not saved (albums, playlists, lyrics) | Cached | 7 days. Online, every page is asked for again when it opens, so this copy only serves offline. |
| Pictures | Cached | 300 MB on desktop and Android; about 50 MB in a browser, which holds them in memory |
| Plays and favorite changes not yet sent | Kept | Until the server has them, sign-out or not |
| The queue | Kept | Restored, paused, when the app starts |
| Settings, sign-in | Kept | Until changed or signed out |

## Where it stands

- [x] The music-folder scan's cleanup no longer removes songs that stream
      from a link or YouTube Music, or that are someone's favorite, in a
      playlist or played (0.3.1).
- [x] Songs from YouTube Music or a link come into the catalog one by one
      as they play, not their whole album or playlist.
- [x] What is no longer saved is removed; the hourly cleanup, the audio
      and picture limits, and their settings in Administration.
- [x] Ended jobs, sessions and passing caches given their limits.
- [x] The devices' side: pages looked at kept a week, pictures within
      300 MB (50 MB in a browser), the downloads' size and an optional
      limit in Settings, a removed download taking its lyrics and cover,
      unsent plays and favorites kept through sign-out for the same
      account, and the queue restored, paused, at start.
