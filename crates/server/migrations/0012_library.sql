-- Each person's own library: the albums they have saved, and the artists
-- they follow. The catalog behind it is shared: an album is in the catalog
-- once, however many libraries have it, and its audio is kept once.
--
-- All of it goes with the account, and an album or artist that leaves the
-- catalog leaves every library with it.

CREATE TABLE library_album (
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    album_id   BLOB NOT NULL REFERENCES album (id) ON DELETE CASCADE,
    -- Unix seconds.
    added_at   INTEGER NOT NULL,
    PRIMARY KEY (account_id, album_id)
) STRICT;

CREATE INDEX library_album_by_album ON library_album (album_id);

CREATE TABLE library_artist (
    account_id BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    artist_id  BLOB NOT NULL REFERENCES artist (id) ON DELETE CASCADE,
    -- Unix seconds.
    added_at   INTEGER NOT NULL,
    PRIMARY KEY (account_id, artist_id)
) STRICT;

CREATE INDEX library_artist_by_artist ON library_artist (artist_id);

-- Until now everyone saw every album, so nobody loses one: each account
-- starts with all of them.
INSERT INTO library_album (account_id, album_id, added_at)
SELECT account.id, album.id, CAST(strftime('%s', 'now') AS INTEGER)
FROM account, album;
