-- What each person has gathered for themselves: favourite tracks and
-- playlists. Nobody sees anybody else's.
--
-- All of it goes with the account when the account is deleted, and a track
-- that leaves the catalog leaves these with it.

CREATE TABLE favourite_track (
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    track_id   BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- Unix seconds. Favourites are listed newest first.
    created_at INTEGER NOT NULL,
    PRIMARY KEY (account_id, track_id)
) STRICT;

CREATE INDEX favourite_track_by_track ON favourite_track (track_id);

CREATE TABLE playlist (
    id         BLOB PRIMARY KEY NOT NULL,
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- Compared without regard to case, so one person cannot have both
    -- "Running" and "running".
    name       TEXT NOT NULL COLLATE NOCASE,
    -- Unix seconds.
    created_at INTEGER NOT NULL,
    UNIQUE (account_id, name)
) STRICT;

-- One row per place in a playlist. A track can be in a playlist more than
-- once, so a place has an ID of its own.
CREATE TABLE playlist_entry (
    id          BLOB PRIMARY KEY NOT NULL,
    playlist_id BLOB NOT NULL REFERENCES playlist (id) ON DELETE CASCADE,
    track_id    BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- Orders the playlist. Rises down the list, with gaps where entries
    -- have been removed.
    position    INTEGER NOT NULL,
    -- Unix seconds.
    added_at    INTEGER NOT NULL
) STRICT;

CREATE INDEX playlist_entry_by_playlist ON playlist_entry (playlist_id, position);
CREATE INDEX playlist_entry_by_track ON playlist_entry (track_id);
