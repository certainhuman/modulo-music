# Storage and retention

Open **Administration → Storage** to see disk usage by category.
**Cache** controls how much space temporary audio and pictures can use.
These limits apply to specific caches. Total disk usage can be much higher.

## Server data

Accounts, settings, library entries, favorites, playlists, collections,
sidebar pins and plays remain until removed. Removing an import removes
its listening history. [Public links](../use/share-links.md) expire or can
be revoked.

The server protects audio referenced by a library, favorite, playlist,
collection or active share link from cache cleanup. A play alone preserves
the song's catalog entry, but its audio can expire. Normal cache cleanup
excludes the [music folder](../music/music-folder.md).

| Temporary data | Default retention |
|---|---|
| Unsaved streamed audio | 6 hours since last play, or 30 days for songs played at least 3 times in 30 days. The cache has a 20 GB limit. |
| Pictures unrelated to saved music | Up to 2 GB |
| Converted audio | A week since last use, up to 5 GB |
| Finished fetches and upgrades | 30 days |
| Inactive sign-in sessions | 180 days |

Adjust the first two rows under **Administration → Cache**. The server
runs cleanup hourly. A restart ends listen parties and guest links and
clears cached search results and live transfer progress. Pending jobs resume.

## Files under `/data`

| Path | Contents |
|---|---|
| `modulo.db` | Database, including account data, settings and catalog records |
| `audio/` | Fetched audio unless saved in the music folder |
| `art/` | Album covers and artist photos |
| `streaming/` | Temporary stream files |
| `transcodes/` | Audio converted for slower connections |

See [Backups](backups.md) for what to copy.

## On your devices

Installed apps keep [downloads and a temporary song cache](../use/offline.md).
They also cache pictures (about 300 MB), recently viewed pages and library
lists. Your queue reopens paused. Search history clears on sign-out.
Pending plays and favorite changes can sync when the same account returns.
Switching accounts discards unsent changes.

The web app can store pages, the queue and pending changes between visits.
It holds pictures in memory (about 50 MB). It needs the server to play music.

Apps save a sign-in token. Windows uses Credential Manager, macOS and iOS
use Keychain, and Linux uses Secret Service. If iOS refuses Keychain access,
the app uses its preferences. Android uses private app storage. The web app
uses a session cookie.
