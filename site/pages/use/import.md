# Import from Spotify, Apple Music or YouTube Music

Import playlists, liked songs, saved albums, followed artists and
listening history from an export. Modulo looks up the music separately.
An import doesn't transfer audio files or stay connected to the service.

## Get your export

=== "Spotify"

    Request your account data on [Spotify's privacy page](https://www.spotify.com/account/privacy/).
    Request **Extended streaming history** as well for your full play history.

=== "Apple Music"

    At [Apple Data and Privacy](https://privacy.apple.com), request a copy
    of your data and choose **Apple Media Services**. If you select files
    individually and playlists refer to songs by number, include
    `Apple Music Library Tracks.json`.

=== "YouTube Music"

    In [Google Takeout](https://takeout.google.com), select **YouTube and
    YouTube Music**. Choose JSON for history, especially if the HTML export
    failed to load. Ordinary YouTube views don't count as music plays.

Download the export when the service says it's ready.

## Import the files

1. Open **Settings → Account → Import → Choose an export**. You can also
   choose **Import listening history** on the [Listening stats page](statistics.md).
2. Select one or more ZIP files or the extracted files.
3. Modulo reads the files on your device. Review the lists and plays and
   clear the checkboxes for anything you want to leave out.
4. Select **Import**. Only the selected data goes to your server.
   The export file stays on your device.

Use **Try again** if sending stops. After the upload, the server matches
songs in the background and resumes after a restart. YouTube Music
history uses the song details in your Takeout export. Playlist entries
with only a video ID may need a YouTube lookup. Large Spotify and Apple
Music imports can take hours. Open the import to check progress.
**Find** opens a search for a missing item.

## Check the results

- Playlists contain matched songs in their original order.
- Liked songs become favorites. Modulo fetches missing audio on first play.
- Matched albums go into your library. Modulo follows artists it can
  identify from matched songs or albums. YouTube subscriptions can also
  match artists in your imported YouTube Music history. If you already
  imported that history, you can import just **Artists** to try those
  matches.
- Even unmatched plays can count toward your statistics. Imported plays
  can also shape your Home recommendations. With YouTube playback
  enabled, songs from your YouTube Music history appear alongside other
  recently played music on Home.

Importing again skips duplicate plays and appends missing songs to
playlists previously imported from the same service under the same name.
**Remove** deletes the import record and its plays. Playlists, favorites,
albums and follows remain.
