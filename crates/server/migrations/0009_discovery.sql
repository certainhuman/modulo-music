-- What is known about music beyond the catalog, for recommendations: artists
-- like the ones people here listen to (from ListenBrainz), and those
-- artists' best-known albums (from MusicBrainz). Filled in the background
-- and kept for a week before being asked for again.

CREATE TABLE similar_artist (
    artist_mbid  BLOB NOT NULL,
    similar_mbid BLOB NOT NULL,
    name         TEXT NOT NULL,
    -- ListenBrainz's own measure: higher is more alike.
    score        INTEGER NOT NULL,
    PRIMARY KEY (artist_mbid, similar_mbid)
) STRICT;

CREATE TABLE artist_album (
    artist_mbid        BLOB NOT NULL,
    release_group_mbid BLOB NOT NULL,
    title              TEXT NOT NULL,
    first_release_date TEXT,
    -- How many editions it has: how well known it is, roughly.
    release_count      INTEGER NOT NULL,
    PRIMARY KEY (artist_mbid, release_group_mbid)
) STRICT;

-- When each was last asked for, and why that failed if it did. kind is
-- 'similar' or 'albums'.
CREATE TABLE discovery_fetch (
    kind        TEXT NOT NULL CHECK (kind IN ('similar', 'albums')),
    artist_mbid BLOB NOT NULL,
    -- Unix seconds.
    fetched_at  INTEGER NOT NULL,
    error       TEXT,
    PRIMARY KEY (kind, artist_mbid)
) STRICT;
