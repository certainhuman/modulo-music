# Working without the server

The app keeps a copy of what the server tells it about the library, and
albums can be downloaded to the device from their page. When the server
cannot be reached, the app opens anyway, lists the albums that have audio
downloaded to the device, and plays them from there. A strip across the top of
the page says it is offline and offers to try again. Search, and an album
not in the library, say they need the server, and Search leads to the
library instead.

- Downloaded audio is always played from the device, online or not.
- Tracks the server streams cannot be played offline, unless they were
  downloaded after the server kept a copy.
- Albums and playlists download from their page. A track the server has no
  audio for yet is asked of it, and downloads once it arrives, whether or
  not the page is still open; one added to a downloaded playlist later
  downloads too, one taken out goes unless something else downloaded has
  it, and a deleted playlist takes its download with it.
- Downloads are the server's best rendition as it is, so lossless albums take
  lossless space. Each download remembers which rendition it is. When the
  server later has a better one, as after an upgrade, opening the album
  downloads that too, and it replaces the old file once it is complete.
- A download cut short keeps what arrived, and continues from there with a
  `Range` request. If the server cannot be reached, downloading pauses and
  the album says so; it carries on by itself once the server is back. What
  was queued is saved, so it also carries on after the app is closed and
  opened again.
- On Android and iOS, downloads are handed to the system (WorkManager on
  Android, a background URLSession on iOS, through the background_downloader
  plugin), so an album keeps downloading with the app in the background or
  closed, on Android with a notification showing progress. The system may
  fetch a few tracks at once. The files are moved into the app's own folder
  when the app next runs. Signing out stops them.
- Everything saved lives under the app's own data folder, in `offline/`:
  `documents/` holds the server's JSON and `audio/` one file per track.
- Settings, under This device, shows how many tracks are downloaded and how
  much room they take up, with a bar of how full a limit is, and can remove
  them all. It can also set a limit (2, 5, 10, 20 or
  50 GB; off at first): past it, new downloads wait, and Settings and the
  album say so, until a limit is raised or something is removed. With a
  limit set, a phone hands the system one track at a time, so downloads
  no longer carry on while the app is closed.
- Removing a download removes its lyrics and its kept cover too, unless
  another download still needs them, as a downloaded favorite on the same
  album does.
- Pages looked at but not saved (albums outside the library, playlists not
  listed, lyrics) are kept a week for use offline, then removed: at start-up
  and once a day. The library's albums, the playlists listed and what
  downloads need stay. Online, every page is asked for again when it opens.
- Signing out keeps the downloads for 30 days, for the same account to find
  again, and removes everything else saved for the account; another account
  signing in on the device has them removed first.
- The queue is saved a moment after each change, and comes back paused,
  where it was, when the app starts, before the account's other devices
  are told what this one plays. It goes when the account signs out.
- The first sign-in on a device needs the server. After that the app
  remembers who was signed in and trusts that while offline.
- Favorites and the playlists you have opened are shown from the saved
  copy, and play as far as their audio is saved. Hearts still work: a
  change is shown at once, kept on the device, and sent when the server is
  back. Changing playlists needs the server, so their menus are switched
  off while offline.
- The app looks for the server again 2 seconds after losing it, then after
  5, 10 and 30 seconds, then every minute, and at once when it comes back
  to the foreground or "Try again" is pressed. Once it finds the server it
  refreshes what is on screen and sends whatever waited. If the server no
  longer accepts this device's sign-in, as after a password change
  elsewhere, the app signs out.
