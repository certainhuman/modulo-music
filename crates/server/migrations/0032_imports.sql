-- What a person brings in from another service's export: what they played
-- there, and their playlists, liked songs, saved albums and followed
-- artists. The app reads the export and sends only this; the file itself
-- never reaches the server. See src/imports.

-- Each export brought in. Removing one removes its plays and its record of
-- what it was to make, not what it made: a playlist or a favorite made
-- from it is the person's own by then.
CREATE TABLE account_import (
    id         BLOB PRIMARY KEY NOT NULL,
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    service    TEXT NOT NULL CHECK (service IN ('spotify', 'apple_music', 'youtube_music')),
    -- receiving: the app is still sending it. matching: all of it is here,
    -- and its songs are being found. done: every song is settled and
    -- everything it was to make is made.
    state      TEXT NOT NULL CHECK (state IN ('receiving', 'matching', 'done')),
    created_at INTEGER NOT NULL    -- Unix seconds
) STRICT;

CREATE INDEX account_import_by_account ON account_import (account_id, created_at);

-- Each distinct song an account's imports from one service name, as the
-- export names it. Imported plays are kept on these, never in `play`:
-- nothing that reads `play` (what is popular here, what others are shown,
-- which audio is kept) is changed by an import, and a song nobody could
-- find still counts toward hours and days.
--
-- A song is found in the background. One that only plays name is given its
-- MusicBrainz recording and nothing more: the catalog gains no track for
-- it, and it is joined to a track there through that recording if the
-- catalog has one. One that a list names must be in the catalog to be on a
-- playlist or a favorite, so it is brought in, and `track_id` says where.
CREATE TABLE imported_song (
    id              BLOB PRIMARY KEY NOT NULL,
    account_id      BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    service         TEXT NOT NULL,
    -- What tells it from the account's other songs from that service: the
    -- service's own ID for it, a Spotify URI or a YouTube video's ID, and
    -- where the export gives none, its names folded for comparing.
    key             TEXT NOT NULL,
    -- NULL only for a song known so far by its ID alone, as the songs of a
    -- YouTube Music playlist are until something else names them.
    title           TEXT,
    artist          TEXT,
    album           TEXT,
    ext_id          TEXT,
    -- The song's own length, where the export says.
    duration_ms     INTEGER,
    -- Once found: its recording, and the credited artist the name matched,
    -- by which that artist may be followed.
    mb_recording_id BLOB,
    mb_artist_id    BLOB,
    -- The catalog's track for it, where it has one: gone with the track.
    track_id        BLOB REFERENCES track (id) ON DELETE SET NULL,
    -- waiting: not looked for yet. yes: it is known which song it is.
    -- no: nothing could be found for it.
    matched         TEXT NOT NULL DEFAULT 'waiting'
                    CHECK (matched IN ('waiting', 'yes', 'no')),
    -- Whether it has been looked for as a list's song must be: by the
    -- stricter rule, and to be brought into the catalog. A song found only
    -- for its plays is looked for again when a list comes to name it.
    list_tried      INTEGER NOT NULL DEFAULT 0 CHECK (list_tried IN (0, 1)),
    -- When it was last looked for, Unix seconds.
    tried_at        INTEGER,
    UNIQUE (account_id, service, key)
) STRICT;

CREATE INDEX imported_song_waiting ON imported_song (matched) WHERE matched = 'waiting';
CREATE INDEX imported_song_by_recording ON imported_song (mb_recording_id);

-- One play somewhere else. The same play brought in twice, in one import
-- or two, is kept once.
CREATE TABLE imported_play (
    id             BLOB PRIMARY KEY NOT NULL,
    import_id      BLOB NOT NULL REFERENCES account_import (id) ON DELETE CASCADE,
    account_id     BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    song_id        BLOB NOT NULL REFERENCES imported_song (id) ON DELETE CASCADE,
    -- Unix milliseconds, when it began.
    played_at      INTEGER NOT NULL,
    -- NULL where the export does not say, as YouTube Music's does not.
    listened_ms    INTEGER,
    -- As on `play` (0031): finished, skipped or stopped; minutes east of
    -- UTC; the device, as the service names it.
    ended          TEXT CHECK (ended IN ('finished', 'skipped', 'stopped')),
    utc_offset_min INTEGER,
    platform       TEXT,
    UNIQUE (account_id, song_id, played_at)
) STRICT;

CREATE INDEX imported_play_by_account ON imported_play (account_id, played_at);
CREATE INDEX imported_play_by_import ON imported_play (import_id);

-- A list an import carries: a playlist, the liked songs, the saved albums
-- or the followed artists. It is made, as a playlist of the person's, as
-- favorites, as library albums or as follows, once the import is all here
-- and every item of it is settled: whole and in order, never half-made.
CREATE TABLE imported_list (
    id          BLOB PRIMARY KEY NOT NULL,
    import_id   BLOB NOT NULL REFERENCES account_import (id) ON DELETE CASCADE,
    account_id  BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- What the app calls it within its import, by which a later piece of
    -- the same list is told.
    key         TEXT NOT NULL,
    kind        TEXT NOT NULL CHECK (kind IN ('playlist', 'liked', 'albums', 'artists')),
    -- A playlist's name.
    name        TEXT,
    -- The playlist it made, while that exists.
    playlist_id BLOB REFERENCES playlist (id) ON DELETE SET NULL,
    -- When what it makes was made, Unix seconds: NULL until then.
    made_at     INTEGER,
    UNIQUE (import_id, key)
) STRICT;

-- One place in such a list: a song, or an album or an artist by name.
CREATE TABLE imported_list_item (
    list_id  BLOB NOT NULL REFERENCES imported_list (id) ON DELETE CASCADE,
    position INTEGER NOT NULL,
    -- The song there, for a playlist's or the liked songs'.
    song_id  BLOB REFERENCES imported_song (id) ON DELETE CASCADE,
    -- An album's title and artist, or an artist's name alone.
    title    TEXT,
    artist   TEXT,
    -- When it was added there, Unix milliseconds, where the export says.
    added_at INTEGER,
    -- For an album or an artist: waiting, or whether the catalog's album
    -- or artist was found for it, and which. A song's is its song's.
    state    TEXT NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'yes', 'no')),
    found    BLOB,
    PRIMARY KEY (list_id, position)
) STRICT, WITHOUT ROWID;

CREATE INDEX imported_list_item_by_song ON imported_list_item (song_id);

-- A song from a link is found by where its audio is (0016), which an
-- import asks of every YouTube video it names.
CREATE INDEX track_source_by_source ON track_source (source);
