-- The catalog: every artist, album and track the server knows about,
-- whether or not any audio for it is available yet.
--
-- IDs are UUIDs stored as 16-byte blobs. MusicBrainz IDs are nullable, so an
-- entry without a MusicBrainz match can exist, and unique, so importing the
-- same entity twice updates it instead of duplicating it.

CREATE TABLE artist (
    id             BLOB PRIMARY KEY NOT NULL,
    mb_artist_id   BLOB UNIQUE,
    name           TEXT NOT NULL,
    sort_name      TEXT NOT NULL,
    disambiguation TEXT
) STRICT;

CREATE TABLE album (
    id                  BLOB PRIMARY KEY NOT NULL,
    mb_release_group_id BLOB UNIQUE,
    -- The specific edition whose track list was imported.
    mb_release_id       BLOB,
    title               TEXT NOT NULL,
    -- MusicBrainz primary type: Album, Single, EP, ...
    kind                TEXT,
    -- As given by MusicBrainz: YYYY, YYYY-MM or YYYY-MM-DD.
    first_release_date  TEXT
) STRICT;

CREATE TABLE track (
    id              BLOB PRIMARY KEY NOT NULL,
    mb_recording_id BLOB UNIQUE,
    title           TEXT NOT NULL,
    duration_ms     INTEGER
) STRICT;

-- Artist credits keep the name as credited and the text that joins it to the
-- next credit, so "A feat. B" can be rebuilt exactly.
CREATE TABLE album_artist (
    album_id      BLOB NOT NULL REFERENCES album (id) ON DELETE CASCADE,
    position      INTEGER NOT NULL,
    artist_id     BLOB NOT NULL REFERENCES artist (id),
    credited_name TEXT NOT NULL,
    join_phrase   TEXT NOT NULL,
    PRIMARY KEY (album_id, position)
) STRICT, WITHOUT ROWID;

CREATE INDEX album_artist_by_artist ON album_artist (artist_id);

CREATE TABLE track_artist (
    track_id      BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    position      INTEGER NOT NULL,
    artist_id     BLOB NOT NULL REFERENCES artist (id),
    credited_name TEXT NOT NULL,
    join_phrase   TEXT NOT NULL,
    PRIMARY KEY (track_id, position)
) STRICT, WITHOUT ROWID;

CREATE INDEX track_artist_by_artist ON track_artist (artist_id);

-- A track is a recording, so the same track can sit on several albums.
CREATE TABLE album_track (
    album_id BLOB NOT NULL REFERENCES album (id) ON DELETE CASCADE,
    disc     INTEGER NOT NULL,
    position INTEGER NOT NULL,
    track_id BLOB NOT NULL REFERENCES track (id),
    PRIMARY KEY (album_id, disc, position)
) STRICT, WITHOUT ROWID;

CREATE INDEX album_track_by_track ON album_track (track_id);
