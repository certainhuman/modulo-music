-- What each person has listened to, for recommendations.
--
-- A play is recorded by the app once enough of a track has been heard,
-- which may be long after the fact for one played offline, so the time is
-- the app's.

CREATE TABLE play (
    id          BLOB PRIMARY KEY NOT NULL,
    account_id  BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    track_id    BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- Unix milliseconds, when listening began.
    played_at   INTEGER NOT NULL,
    -- How much of the track was heard.
    listened_ms INTEGER NOT NULL CHECK (listened_ms >= 0),
    -- The same play sent twice, as after a lost answer, is kept once.
    UNIQUE (account_id, track_id, played_at)
) STRICT;

CREATE INDEX play_by_account ON play (account_id, played_at);
CREATE INDEX play_by_track ON play (track_id);
