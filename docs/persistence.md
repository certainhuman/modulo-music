# Storage and retention

The server tracks catalog records and audio files separately. Playing a
song can preserve its title, artist and history after the audio cache
expires. Imported history remains available even without a catalog match.

## On the server

| Data | Retention |
|---|---|
| Accounts, settings, libraries, follows, pins, favorites, playlists, collections and sharing permissions | Until removed or the owning account is deleted. |
| Plays and skips | Plays stay with the account and retain the catalog song. Skips also disappear if the song leaves the catalog. |
| Imported records | Until the import or account is deleted. Matched playlists, favorites, albums and follows survive import removal. Imported plays alone retain no catalog entries. |
| [Year summaries](listening.md#listening-statistics) | Stored from December 15 until account deletion. Changes to imports for that year can trigger recalculation. Seen status and the saved playlist persist. |
| Counts and recent listening statistics | Calculated from records on request. |
| Saved audio | Protected from cache eviction while referenced by a library, favorite, playlist, collection or active share link. |
| [Music folder](server.md#saving-into-the-music-folder) | Holds new saved downloads. Cache cleanup skips this folder. An audio upgrade can replace a file Modulo saved. |
| [Share links](sharing.md) | Until expiration, revocation or loss of access. A link protects its song, album or current playlist contents. Cleanup removes expired records. |
| Streamed audio outside the music folder | By default 6 hours after use, or 30 days for tracks played at least 3 times in 30 days. The 20 GB cache budget can evict older audio sooner. |
| Stream buffers (`streaming/`) | Temporary files expire after 10 minutes of inactivity. Startup removes leftovers. |
| Converted audio (`transcodes/`) | Up to a week after last use or until source removal, within 5 GB. Least recently used files go first. |
| Pictures | Saved album and artist artwork is protected. Other pictures share a 2 GB cache by default. |
| Lyrics | Cached with the song. See [lyrics](catalog.md#lyrics) for retry intervals. |
| Discovery data | Similar artists and albums refresh weekly. New releases refresh daily and cover the last year. |
| Completed fetch and upgrade jobs | 30 days. The Upgrades page lists the past week. |
| Sessions and device playback state | Sessions expire after 180 inactive days. Sign-out ends the session. Removing an offline device forgets playback state. |
| Parties, codes and guest links | In memory until [the party ends](devices.md#listen-parties) or the host revokes the link. |
| Recent library changes | The last 1,000, in memory, for devices that [catch up](devices.md#library-changes) as they reconnect. A restart clears them. |
| Server search cache, artist responses, source addresses, live progress and request limits | In memory. A restart clears transient state and pending jobs resume. |
| slskd and qBittorrent downloads | Managed separately by the external clients under their own storage and sharing rules. |

### Cleanup

Housekeeping runs shortly after startup, every hour and after changes such
as removing saved items or adjusting cache limits. Administrators can
change both audio retention periods and the audio and picture budgets
under **Cache**. These limits do not cap total disk usage.

Browsing a remote album doesn't import it. During playback, songs normally
enter the catalog one at a time. Saving an album imports its tracks.
Catalog cleanup protects saved and played tracks, queued tracks, current
jobs and recent additions for the first hour. It preserves an album's
track list while the album remains. [Local scans](server.md#the-music-folder)
also reconcile missing files.

## On devices

| Data | Retention |
|---|---|
| Explicit downloads | Until removed, subject to [sign-out rules](offline.md#sign-out). Available metadata includes loudness, levels, timed lyrics, covers and artist artwork. |
| Upcoming and recently played songs | Temporary audio cache, 1 GB by default on installed apps. |
| Library, favorites and playlists | Last saved lists for offline use. Online views request fresh data. |
| Other viewed pages | Seven days. Cleanup runs at startup and daily. Downloaded content retains the pages it needs. |
| Pictures | About 300 MB on installed apps, separate from downloaded covers. Browsers hold about 50 MB in memory. |
| Pending plays and favorite changes | Until sent, unless another account signs in. |
| Queue | Restored paused on startup. Cleared on sign-out. |
| Search history | Cleared on sign-out. |
| Preferences and session credentials | Until changed or signed out. See [sign-in storage](app.md#signing-in). |

The browser uses IndexedDB for documents, the queue and pending changes
when available. If storage fails, changes held only in memory can disappear
when the tab closes. The web app has no persistent audio downloads.
