-- Collections: named groups of albums and playlists that one person makes
-- and shares with others on the server. See src/groups.rs.
--
-- What each person may do with a collection is its owner's choice: one
-- level for everyone, and any person's own over it. 0 is nothing, 1 is to
-- listen, 2 is also to change what is in it. Only the owner renames or
-- deletes it, or says who may do what.
--
-- A collection goes with its owner's account. Taking an album or playlist
-- out of the catalog takes it out of every collection.

CREATE TABLE collection (
    id         BLOB PRIMARY KEY NOT NULL,
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- Compared without regard to case, as playlists' names are.
    name       TEXT NOT NULL COLLATE NOCASE,
    -- What everyone on the server but the owner may do with it.
    everyone   INTEGER NOT NULL DEFAULT 0 CHECK (everyone IN (0, 1, 2)),
    -- Unix seconds.
    created_at INTEGER NOT NULL,
    UNIQUE (account_id, name)
) STRICT;

-- One person's own level, over everyone's. A level of 0 keeps someone out
-- of a collection shared with everyone, as when they remove it themselves.
CREATE TABLE collection_share (
    collection_id BLOB NOT NULL REFERENCES collection (id) ON DELETE CASCADE,
    account_id    BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    level         INTEGER NOT NULL CHECK (level IN (0, 1, 2)),
    -- Unix seconds.
    created_at    INTEGER NOT NULL,
    PRIMARY KEY (collection_id, account_id)
) STRICT;

CREATE INDEX collection_share_by_account ON collection_share (account_id);

-- What is in a collection, each once, in its order.
CREATE TABLE collection_item (
    id            BLOB PRIMARY KEY NOT NULL,
    collection_id BLOB NOT NULL REFERENCES collection (id) ON DELETE CASCADE,
    -- Exactly one of these.
    album_id      BLOB REFERENCES album (id) ON DELETE CASCADE,
    playlist_id   BLOB REFERENCES playlist (id) ON DELETE CASCADE,
    -- Who put it in. A playlist put in by its own owner may be listened to
    -- by whoever can see the collection; one put in by anyone else only by
    -- those it is shared with.
    added_by      BLOB REFERENCES account (id) ON DELETE SET NULL,
    -- Orders the collection. Rises down the list, with gaps where items
    -- have been taken out.
    position      INTEGER NOT NULL,
    -- Unix seconds.
    added_at      INTEGER NOT NULL,
    CHECK ((album_id IS NOT NULL) + (playlist_id IS NOT NULL) = 1),
    UNIQUE (collection_id, album_id),
    UNIQUE (collection_id, playlist_id)
) STRICT;

CREATE INDEX collection_item_by_collection ON collection_item (collection_id, position);
-- An album in a collection is kept, as one in a library is: this finds it.
CREATE INDEX collection_item_by_album ON collection_item (album_id) WHERE album_id IS NOT NULL;
CREATE INDEX collection_item_by_playlist ON collection_item (playlist_id) WHERE playlist_id IS NOT NULL;
