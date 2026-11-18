-- What artists people follow have released in the last year, from
-- MusicBrainz, for "New from artists you follow". Fetched in the background
-- with the rest of what recommendations draw on, and fetched again daily.

CREATE TABLE artist_release (
    artist_mbid        BLOB NOT NULL,
    release_group_mbid BLOB NOT NULL,
    title              TEXT NOT NULL,
    -- MusicBrainz primary type: Album, Single, EP, ...
    kind               TEXT,
    -- As given by MusicBrainz: YYYY, YYYY-MM or YYYY-MM-DD.
    first_release_date TEXT,
    PRIMARY KEY (artist_mbid, release_group_mbid)
) STRICT;

CREATE TABLE artist_release_fetch (
    artist_mbid BLOB PRIMARY KEY NOT NULL,
    -- Unix seconds.
    fetched_at  INTEGER NOT NULL,
    error       TEXT
) STRICT;
