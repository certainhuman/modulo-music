-- More about each play than that it happened, for statistics and a look
-- back at the year. The app says it, and need not: a play from an older
-- app, or made before this, has none of it.
--
-- The app reports a play once it counts, as before, and again when the
-- song ends or is left. The second report is folded into the first's row:
-- `listened_ms` is then how much was heard in all, not only how much had
-- been when the play counted. See src/plays.rs.

-- How far the device's clock was from UTC when the song began, in minutes,
-- east positive: which hour and day, and so which year, it was for the
-- listener.
ALTER TABLE play ADD COLUMN utc_offset_min INTEGER;

-- How it ended: it ran to its end, was left for another song, or playback
-- stopped during it.
ALTER TABLE play ADD COLUMN ended TEXT
    CHECK (ended IN ('finished', 'skipped', 'stopped'));

-- What it was played from, as the app names it: album, playlist,
-- collection, favorites, artist, link, radio. Not checked, so an app can
-- name a new one without a migration.
ALTER TABLE play ADD COLUMN source TEXT;

-- Which one, where there are several: the playlist's ID, the artist's, the
-- link.
ALTER TABLE play ADD COLUMN source_id TEXT;

-- The album it was played as part of; a track can be on several. Gone
-- with the album.
ALTER TABLE play ADD COLUMN album_id BLOB REFERENCES album (id) ON DELETE SET NULL;

-- The device that played it, as its session was named and as it said what
-- kind it is (see 0018) when the play arrived. Written here because a
-- session goes when its device signs out, and plays outlast it.
ALTER TABLE play ADD COLUMN platform TEXT;
ALTER TABLE play ADD COLUMN device_name TEXT;

-- Played in a listen party, by its host or by someone listening along.
ALTER TABLE play ADD COLUMN party TEXT CHECK (party IN ('host', 'member'));

-- A song left before it counted as played. Kept apart from `play`, so that
-- nothing that counts plays miscounts, and so that a skip does not hold a
-- song in the catalog as a play does: it goes with the song.
CREATE TABLE skip (
    id             BLOB PRIMARY KEY NOT NULL,
    account_id     BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    track_id       BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- Unix milliseconds, when the song began.
    started_at     INTEGER NOT NULL,
    -- How much of it was heard before it was left.
    listened_ms    INTEGER NOT NULL CHECK (listened_ms >= 0),
    -- As on `play`.
    utc_offset_min INTEGER,
    source         TEXT,
    source_id      TEXT,
    -- The same skip sent twice is kept once.
    UNIQUE (account_id, track_id, started_at)
) STRICT;

CREATE INDEX skip_by_account ON skip (account_id, started_at);
