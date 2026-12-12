-- A person's look back at one of their years (see src/listening/year.rs),
-- and what they have done with it. A year runs from 1 December to 30
-- November by the listener's own days and goes by the number of its
-- January: 2027 is 1 December 2026 to 30 November 2027.
--
-- The summary itself is worked out afresh each time it is asked for until
-- the year has been over a fortnight, so plays made offline at its end
-- still land. From then it is kept here as made: later changes to the
-- catalog, a song retagged or an album gone, do not change what the year
-- was. It is made again only when what the account has brought in from
-- another service (0032) that touches the year has changed since, which
-- `imports` tells.
CREATE TABLE year_summary (
    account_id      BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    year            INTEGER NOT NULL,
    -- When the person first opened it, Unix seconds: NULL until then.
    seen_at         INTEGER,
    -- The playlist made of the year's most played songs, while it exists.
    playlist_id     BLOB REFERENCES playlist (id) ON DELETE SET NULL,
    -- The summary as the API gives it, JSON: NULL while it is still worked
    -- out afresh.
    summary         TEXT,
    -- The tracks of its playlist, in order, a JSON array of IDs.
    playlist_tracks TEXT,
    -- When the summary was made, Unix seconds.
    made_at         INTEGER,
    -- How much the account had brought in of the year when it was made:
    -- how many plays, and how many of them of songs that were found.
    imports         TEXT,
    PRIMARY KEY (account_id, year)
) STRICT, WITHOUT ROWID;

-- A track's plays brought in from elsewhere are found through the songs
-- that are it.
CREATE INDEX imported_song_by_track ON imported_song (track_id);

-- The album MusicBrainz has a found song on, as its release group: what
-- its cover is found by where the catalog has no track of it, as it has
-- none of a song only history names. The album's title goes in `album`
-- where the export named none, as YouTube Music's does not.
ALTER TABLE imported_song ADD COLUMN mb_release_group_id BLOB;
