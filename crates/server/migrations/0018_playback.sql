-- What each signed-in device last said it was playing: its queue, the
-- track, how far in, and the rest, as the app sent it. Kept so another
-- device can carry on from there, even after the server restarts. Signing
-- the device out deletes its row with the session.
CREATE TABLE playback_state (
    session_id BLOB PRIMARY KEY NOT NULL REFERENCES session (id) ON DELETE CASCADE,
    -- What kind of device it is, as the app said: windows, android, web...
    platform   TEXT,
    -- JSON, as the app sent it, checked for shape and size.
    state      TEXT NOT NULL,
    -- Unix milliseconds.
    updated_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
