-- Playlists shared with other people on the server. The owner decides who
-- may listen, and who may also change the tracks; only the owner can rename
-- or delete a playlist, or change whom it is shared with.

CREATE TABLE playlist_share (
    playlist_id BLOB NOT NULL REFERENCES playlist (id) ON DELETE CASCADE,
    account_id  BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    can_edit    INTEGER NOT NULL CHECK (can_edit IN (0, 1)),
    -- Unix seconds.
    created_at  INTEGER NOT NULL,
    PRIMARY KEY (playlist_id, account_id)
) STRICT;

CREATE INDEX playlist_share_by_account ON playlist_share (account_id);
