-- What each person has pinned to the sidebar of the desktop and web apps,
-- in their order, kept here so that it is the same wherever they sign in.
-- See src/pins.rs.
--
-- A pin is of an album, a playlist, an artist or a collection, or, with
-- none of them, of the person's favorite songs. It goes when what it is of
-- goes, or the account does.

CREATE TABLE pin (
    account_id    BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- From 0, in the order shown.
    position      INTEGER NOT NULL,
    -- What it is of: at most one of these; none for the favorite songs.
    album_id      BLOB REFERENCES album (id) ON DELETE CASCADE,
    playlist_id   BLOB REFERENCES playlist (id) ON DELETE CASCADE,
    artist_id     BLOB REFERENCES artist (id) ON DELETE CASCADE,
    collection_id BLOB REFERENCES collection (id) ON DELETE CASCADE,
    PRIMARY KEY (account_id, position)
);

-- Whose pins are their own choice. Until someone first changes theirs,
-- their favorite songs alone are pinned.
CREATE TABLE pins_chosen (
    account_id BLOB PRIMARY KEY NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- Unix seconds.
    chosen_at  INTEGER NOT NULL
);
