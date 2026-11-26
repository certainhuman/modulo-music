-- Favorites are spelled the American way, as the rest of Modulo is: the
-- table 0005 made as favourite_track, and its index, take that spelling.
-- What is in them stays as it is.
ALTER TABLE favourite_track RENAME TO favorite_track;

DROP INDEX favourite_track_by_track;
CREATE INDEX favorite_track_by_track ON favorite_track (track_id);
