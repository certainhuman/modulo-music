-- Lyrics kept from LRCLIB now say when each word is sung, where LRCLIB
-- does: `synced` is then enhanced LRC, `<mm:ss.xxx>` before each word.
--
-- Whether LRCLIB was asked for word times when the row was kept. Rows kept
-- before then say 0, and are asked about again, gently, as the server
-- starts. See src/lyrics.rs.

ALTER TABLE lyrics ADD COLUMN words_asked INTEGER NOT NULL DEFAULT 0
    CHECK (words_asked IN (0, 1));
