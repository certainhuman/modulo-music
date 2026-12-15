# Your music folder

Modulo plays the audio files in the folder you gave it as
`MODULO_MUSIC_FOLDER` (mounted at `/music`). It reads the folder when it
starts, and again when an administrator presses **Administration** →
**Library** → **Scan now**.

- **Formats:** FLAC, ALAC, WAV, AIFF, APE, WavPack, MP3, AAC, Opus, Ogg
  Vorbis and Musepack.
- **Tags decide what's what.** Modulo groups files into albums by their
  album and album artist tags, and orders them by disc and track number.
  Files tagged with [MusicBrainz Picard](https://picard.musicbrainz.org)
  match best. An untagged file is named after itself, by "Unknown Artist".
- **Everyone's library** starts with the folder's albums. Anyone can take
  them out of their own.
- **Hidden files and folders** are skipped.
- **Lyrics** come from an `.lrc` file beside a song, with the same name
  (`03 Night Drive.lrc` for `03 Night Drive.flac`), or from the file's own
  tags. Editing an `.lrc` file shows at once.

When a file is deleted, its song goes at the next scan, unless someone has
it as a favorite, in a playlist, or has played it.

## Saving what Modulo fetches into the folder

Music Modulo finds elsewhere (on [YouTube Music](youtube-music.md), or
[better copies](better-audio.md)) is kept in its own data folder unless
you set:

```bash
MODULO_SAVE_TO_MUSIC_DIR=on
```

Then it goes into your music folder, where other players see it too:

- filed as `Album Artist/Album/01 Title.opus`;
- tagged with title, artist, album, track and disc number, and
  MusicBrainz IDs;
- never over a file that's there already.

The folder must be mounted read-write (`MODULO_MUSIC_MODE=rw`, the default)
and writable by the server's user. When a better copy replaces a file
Modulo saved, it deletes the old one. It never deletes files it didn't save.

## Read-only

To have Modulo never write to your music, mount it read-only:

```bash
MODULO_MUSIC_MODE=ro
```

What it fetches then stays in its data folder.
