-- Lyrics found online for tracks, so that each is looked up once. Lyrics in
-- the music folder (beside a file, or in its tags) are read afresh instead.
--
-- A row with neither kind and not instrumental says that none were found;
-- the track is looked up again a while later.

CREATE TABLE lyrics (
    track_id     BLOB PRIMARY KEY NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- LRC: each line with the time it is sung at.
    synced       TEXT,
    plain        TEXT,
    instrumental INTEGER NOT NULL DEFAULT 0 CHECK (instrumental IN (0, 1)),
    -- Where they came from, such as 'lrclib'.
    source       TEXT,
    -- Unix seconds.
    fetched_at   INTEGER NOT NULL
) STRICT;
