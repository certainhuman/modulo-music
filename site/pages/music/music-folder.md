# Your music folder

The supplied Compose file mounts `MODULO_MUSIC_FOLDER` at `/music`.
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

## Saving what Modulo fetches into the folder

By default, Modulo stores fetched audio under `/data/audio`. To make new
files available to other players, put these settings in `.env` and run
`docker compose up -d`.

```dotenv
MODULO_SAVE_TO_MUSIC_DIR=on
MODULO_MUSIC_MODE=rw
```

The server user needs write access. This setting applies to new fetches,
including copies saved after streaming. Existing files stay where they are.
The server adds tags and organizes files by artist and album, for example
`Album Artist/Album/01 Title.opus`. If a name is taken, Modulo adds a
number. If it can't write to the folder, it logs the reason and uses its
data folder instead.

Normal cache cleanup skips the music folder. An [audio upgrade](better-audio.md)
can delete the older copy **if Modulo saved it**, even in this folder.
Modulo leaves files you supplied alone.

## Read-only access

With the supplied Compose file, set `MODULO_MUSIC_MODE=ro` and leave
`MODULO_SAVE_TO_MUSIC_DIR=off`. In a custom Compose file, use `:ro` on
the music mount. Recreate the container to apply the change.
