-- The album a song added on its own comes from, as MusicBrainz knows it: a
-- song played from a search or the radio before its album was added. Its
-- rows show that album's cover and name, and lead to the album, until the
-- album itself is in the catalog.
CREATE TABLE track_release_group (
    track_id            BLOB PRIMARY KEY NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    mb_release_group_id BLOB NOT NULL,
    title               TEXT NOT NULL
) STRICT, WITHOUT ROWID;

-- Artist photos not found before are looked for again, now that the picture
-- leading an artist's Wikipedia article counts too.
DELETE FROM artwork WHERE kind = 'artist' AND file IS NULL;
