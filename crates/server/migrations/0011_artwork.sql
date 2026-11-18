-- Pictures of albums and artists, kept in the data folder's art/ folder once
-- fetched. A row without a file records that none could be found; that is
-- asked about again after a while.

CREATE TABLE artwork (
    -- 'release_group' and 'release': from the Cover Art Archive. 'album': a
    -- catalog album's own pictures, from the music folder. 'artist': a photo
    -- from Wikimedia Commons.
    kind       TEXT NOT NULL CHECK (kind IN ('release_group', 'release', 'album', 'artist')),
    -- The MusicBrainz ID, or for 'album' the catalog album's ID.
    key        BLOB NOT NULL,
    -- The width asked for: 250, 500, 960 or 1200. 0 for a picture kept as
    -- it was found.
    size       INTEGER NOT NULL,
    -- Relative to the art folder. NULL when there was no picture.
    file       TEXT,
    mime_type  TEXT,
    -- Who to thank, where the picture's licence asks for it.
    credit     TEXT,
    -- Unix seconds.
    fetched_at INTEGER NOT NULL,
    PRIMARY KEY (kind, key, size)
) STRICT;
