# Your music folder

Modulo needs one folder it can read and write. The supplied Compose file
mounts `./music` at `/music`. New library downloads go there.

The server scans this folder at startup. After adding, changing or
removing files, select **Administration → Library → Scan now**. Check the
scan report for unreadable files. Modulo skips hidden files and folders.

Albums scanned from your own files appear in everyone's library.
Removing an album from your library leaves the files and other accounts'
libraries intact. If you delete a file, the next scan removes that audio
copy. A song can still appear in favorites, playlists or history even
when its audio is gone.

## File types and tags

The scanner recognizes `.aac`, `.aif`, `.aiff`, `.ape`, `.flac`, `.m4a`,
`.mp3`, `.mp4`, `.mpc`, `.oga`, `.ogg`, `.opus`, `.wav` and `.wv`.

- **Duplicate or split albums** — check the MusicBrainz recording ID,
  album title, album artist, song title, disc and track numbers.
  [MusicBrainz Picard](https://picard.musicbrainz.org) can edit these tags.
  Untagged songs use the filename and “Unknown Artist.”
- **Cover art** — embed artwork in the files or place `cover.jpg`,
  `folder.jpg`, `front.jpg` or `album.jpg` beside them. The same names
  work with `.jpeg` or `.png`.
- **Lyrics** — place a matching `.lrc` file beside the song, for example
  `03 Night Drive.lrc` for `03 Night Drive.flac`. Modulo reads that file
  first, then embedded lyrics, then [online lyrics](../use/player.md#lyrics).

## Read-only access

To include a collection without giving Modulo permission to change it,
mount it in a subfolder of `/music` with `:ro`. Use a different subfolder
for each collection. Pick names that don't hide existing folders.

For example, add this entry to the service's existing `volumes` list.

```yaml
- /srv/archive:/music/archive:ro
```

Modulo scans the archive along with the rest of `/music`.

## Saved downloads

Modulo tags new downloads and organizes them by artist and album, for
example `Album Artist/Album/01 Title.opus`. If a name is taken, Modulo
adds a number. Anyone with access to the folder can read these files.

Temporary streams stay in the data folder. If a download fails, check
free space and write permissions on the music folder before retrying.

Cache cleanup skips the music folder. An [audio upgrade](better-audio.md)
can replace a file Modulo saved. Files you supplied stay in place.
