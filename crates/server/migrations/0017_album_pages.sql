-- The page an album added from a link came from, as an album or a playlist
-- on YouTube, YouTube Music, Bandcamp or SoundCloud: what refreshing the
-- album reads again.
CREATE TABLE album_page (
    album_id BLOB PRIMARY KEY NOT NULL REFERENCES album (id) ON DELETE CASCADE,
    url      TEXT NOT NULL
) STRICT, WITHOUT ROWID;
