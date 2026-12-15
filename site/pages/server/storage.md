# What Modulo keeps

Modulo keeps what people made or chose, for as long as they want it, and
lets go of the rest over time.

## Kept until someone removes it

- Accounts, settings, libraries, followed artists, favorites, playlists,
  collections and share links.
- Your plays, and plays you [imported](../use/import.md).
- The audio of anything in someone's library, favorites, a playlist, a
  collection, or a share link.
- Your music folder's files. Modulo never deletes a file it didn't save.

## Kept for a while

| What | For how long |
|---|---|
| Songs streamed but not saved | 6 hours after last played, or 30 days if played 3 times in a month; within 20 GB |
| Pictures nothing saved needs | Within 2 GB |
| Songs converted for slow connections | A week, within 5 GB |
| Finished fetches and upgrades | 30 days |
| Signed-in devices | 180 days unused |

Change the first two in **Administration** → **Cache**. The server tidies up
every hour.

## Only in memory

Listen parties and their links, searches, and how far upgrades have got.
They go when the server restarts.

## On your devices

- **Downloads**, until you remove them.
- **What you last saw** of your library, playlists and pages, so they show
  offline.
- **Pictures**, up to about 300 MB.
- **Plays and hearts** not yet sent, until the server has them.
- **Your queue**, back where it was, paused, when the app starts.

The apps keep a sign-in token, never your password: in the system's own
store on computers and Apple devices (Credential Manager, Keychain, Secret
Service), and in Modulo's private storage on Android. A browser keeps it in
a cookie.

## Where `/data` goes

| Folder | What |
|---|---|
| `modulo.db` | The database: everything but audio and pictures. |
| `audio/` | Music Modulo fetched, unless saved into your music folder. |
| `art/` | Covers and artist photos. |
| `streaming/` | Songs being streamed. |
| `transcodes/` | Songs converted for slow connections. |
