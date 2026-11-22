-- Accounts an administrator has turned off.
--
-- A disabled account cannot sign in and has no sessions. Everything that is
-- its own (library, favourites, playlists, plays) is kept for when it is
-- enabled again.
ALTER TABLE account ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0
    CHECK (disabled IN (0, 1));
