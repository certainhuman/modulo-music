-- Songs and albums added from a link, as to a song on YouTube or an album
-- on Bandcamp, for music MusicBrainz does not have.

-- Where a song's audio is: a YouTube video's ID, or the address of its page.
-- Its audio is fetched and streamed from there, never searched for.
CREATE TABLE track_source (
    track_id BLOB PRIMARY KEY NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    source   TEXT NOT NULL
) STRICT, WITHOUT ROWID;

-- The address of an album's cover on the site it came from.
CREATE TABLE album_cover_source (
    album_id BLOB PRIMARY KEY NOT NULL REFERENCES album (id) ON DELETE CASCADE,
    url      TEXT NOT NULL
) STRICT, WITHOUT ROWID;
