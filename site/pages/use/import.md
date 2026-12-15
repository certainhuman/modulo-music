# Import from Spotify, Apple Music or YouTube Music

Bring in your playlists, liked songs, saved albums, followed artists and
listening history from the export each service gives you.

## Get your export

=== "Spotify"

    At [spotify.com/account/privacy](https://www.spotify.com/account/privacy/),
    under **Download your data**. Playlists and library come in a few days.
    Ask for **Extended streaming history** too, for every play: that takes
    up to 30 days.

=== "Apple Music"

    At [privacy.apple.com](https://privacy.apple.com), **Request a copy of
    your data**, choosing **Apple Media Services**.

=== "YouTube Music"

    At [takeout.google.com](https://takeout.google.com), choose only
    **YouTube and YouTube Music**, with history set to **JSON**.

The service emails you a zip when it's ready.

## Bring it in

1. Open **Settings** → **Import**.
2. **Choose an export**: the zip, or files from it.
3. Modulo reads it on your device and shows what's in it: playlists, liked
   songs, albums, artists and plays. Untick what you don't want.
4. **Import**.

Only what you ticked is sent, never the file itself. Then the server finds
each song, in the background: a large history can take hours. The page
shows how far along each import is.

## What you get

- **Playlists** of the songs found, in their order.
- **Liked songs** become favorites.
- **Saved albums** go into your library, and **artists** are followed.
- **Plays** count toward your [statistics and years](statistics.md), and
  nothing else: they don't change what's popular on the server, or radio.

Modulo only takes a song it's sure is the same: same title, artist and
version. What it couldn't find is listed under the import, each with
**Find** to search for it yourself.

Importing the same export again adds nothing twice. **Remove** takes away an
import's plays; the playlists, favorites and albums it made stay yours.
