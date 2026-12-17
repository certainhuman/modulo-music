-- Lyrics kept from LRCLIB are asked for once more, gently, as the server
-- starts. A search's matches are now chosen by the timing most of them
-- share, and a song on no album is looked up with the album it comes from,
-- so some were kept timed for another cut of the song, or badly.
--
-- `words_asked` (0030) becomes `asked_again`: whether LRCLIB was asked
-- again since the way lyrics are chosen last changed. See src/lyrics.rs.

ALTER TABLE lyrics RENAME COLUMN words_asked TO asked_again;

UPDATE lyrics SET asked_again = 0 WHERE source = 'lrclib';
