# Offline playback and sync

## What works offline

The first sign-in requires the server. After that the app can open with
the remembered account and display cached library data. Installed apps
play downloaded or temporarily cached songs. Online Search and playlist
editing need the server. The [web app](server.md#web-app) can remember
pages but needs the server for audio.

An offline banner offers **Try again**. The library filters for downloads.
Favorites and previously opened playlists show their last saved contents.
Playback skips unavailable songs. Favorite changes appear immediately and
wait for synchronization.

## Download lifecycle

- **Download** on an album adds the album to the library. A playlist,
  collection or **Favorite songs** download follows membership changes.
  Removing an item deletes its copy unless another download needs it.
- An album taken out of the library elsewhere, such as on another
  device, is removed from this device's downloads as the app learns of
  it online, unless a downloaded collection holds it. An album
  downloaded without being in the library stays. One taken out here
  while offline keeps its download until the change is sent.
- The app asks the server for missing audio. A request remains queued
  after the page closes. The app saves the queue and partial files,
  resuming interrupted transfers with HTTP `Range` requests.
- Downloads use the best available server rendition at its original
  quality. Playback prefers this device's copy even online. Opening an
  album after an upgrade fetches the new rendition and replaces the old
  one only after the transfer completes.
- Downloads include available cover art, lyrics, loudness and visualizer
  data. Missing details can arrive later. Removing a download also
  removes associated files that no other download needs.
- Installed apps store documents under `offline/documents/` and audio
  under `offline/audio/` in the app data directory.

On Android and iOS, the background_downloader plugin schedules transfers
through WorkManager or a background URLSession. Android shows progress in
a notification. The app collects completed files when it next runs.
Signing out stops transfers.

## Limits

Under **Settings → This device**, **Downloads** shows the song count,
storage use and pending work. **Download limit** defaults to off, with
2, 5, 10, 20 and 50 GB options. At the limit, new downloads wait until
space becomes available or the limit increases. With a limit, mobile
clients schedule one track at a time. The app must run to schedule the
next one. **Download only on Wi-Fi** delays phone downloads without
restricting streaming.

**Keep upcoming songs** caches upcoming and recently played audio.
Options are off, 1 GB (default), 2 GB and 5 GB. Explicit downloads take
priority when sharing a storage limit. Use downloads for music you need
to keep. See [device retention](persistence.md#on-devices).

## Sign-out

The app tries for up to three seconds to send pending plays and favorite
changes. Remaining changes wait for the same account on the same server.
Downloads can remain for 30 days. Signing in with another account removes
the previous downloads and discards unsent changes. Signing out clears
the playback queue. Otherwise the app restores it paused on startup.

## Reconnect

The app retries after 2, 5, 10 and 30 seconds, then once a minute. It
also retries when it returns to the foreground, when the device's network
changes while the app is in sight, or when you choose **Try again**.
On reconnection it refreshes the current view and sends pending changes.
If the session is no longer valid, the app signs out. While connected,
changes made on other devices appear as they happen, and a device back
from being disconnected catches up on those it missed: see
[library changes](devices.md#library-changes).
