-- Songs, albums and playlists one person sends another. The recipient sees
-- them until dismissing them; the server lets them go after 30 days (see
-- docs/persistence.md). While one is kept, so is the album or song it is
-- of. A playlist sent is also shared with the recipient.

CREATE TABLE send (
    id           BLOB PRIMARY KEY NOT NULL,
    from_account BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    to_account   BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    kind         TEXT NOT NULL CHECK (kind IN ('track', 'album', 'playlist')),
    -- The track's, album's or playlist's ID.
    item_id      BLOB NOT NULL,
    -- Unix seconds.
    created_at   INTEGER NOT NULL,
    -- When the recipient first opened it, in Unix seconds.
    seen_at      INTEGER
) STRICT;

CREATE INDEX send_to_account ON send (to_account, created_at);
CREATE INDEX send_item ON send (kind, item_id);
