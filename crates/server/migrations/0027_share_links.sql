-- Links anyone may open, without an account, to listen to a song, an album
-- or a playlist and download its songs: what someone shares outside the
-- server. See src/share.
--
-- A link works only while it has not ended, its owner's account is enabled,
-- a link that does not end still belongs to an administrator, and a
-- playlist's owner can still see the playlist. Taking a link back deletes
-- its row; so does disabling its owner's account, and deleting the account
-- or what the link is to.

CREATE TABLE share_link (
    id             BLOB PRIMARY KEY NOT NULL,
    -- SHA-256 of the token in the link. Only whoever has the link holds the
    -- token, so a copy of this database opens none of them.
    token_hash     BLOB NOT NULL UNIQUE,
    account_id     BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- What it is to: exactly one of these.
    track_id       BLOB REFERENCES track (id) ON DELETE CASCADE,
    album_id       BLOB REFERENCES album (id) ON DELETE CASCADE,
    playlist_id    BLOB REFERENCES playlist (id) ON DELETE CASCADE,
    -- Unix seconds.
    created_at     INTEGER NOT NULL,
    -- Unix seconds. NULL for a link that does not end, which only an
    -- administrator can make.
    expires_at     INTEGER,
    -- How often its page has been opened, by people rather than by the
    -- services that read it to show a preview.
    opened_count   INTEGER NOT NULL DEFAULT 0,
    -- Unix seconds.
    last_opened_at INTEGER,
    CHECK ((track_id IS NOT NULL) + (album_id IS NOT NULL) + (playlist_id IS NOT NULL) = 1)
) STRICT;

CREATE INDEX share_link_by_account ON share_link (account_id);
-- What a link holds is kept while it lasts: these find it.
CREATE INDEX share_link_by_track ON share_link (track_id) WHERE track_id IS NOT NULL;
CREATE INDEX share_link_by_album ON share_link (album_id) WHERE album_id IS NOT NULL;
CREATE INDEX share_link_by_playlist ON share_link (playlist_id) WHERE playlist_id IS NOT NULL;
