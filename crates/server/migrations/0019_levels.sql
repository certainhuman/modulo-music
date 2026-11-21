-- How loud each rendition is from moment to moment, band by band, so that
-- any player can draw bars that move with the music. Worked out in the
-- background, in the same decode as loudness (0006).
--
-- `data` holds `bands` values (0-255) for each frame of `frame_ms`
-- milliseconds, frame after frame, lowest band first. `error` says why the
-- rendition could not be measured, so it is not tried again until its file
-- changes. Exactly one of the two is set. A rendition without a row has not
-- been measured yet. `version` is the analysis that made the row; rows from
-- an older one are made again. `data` comes last, so reading the other
-- columns never walks the blob's overflow pages. Rows are large, so this
-- table keeps its rowid.
CREATE TABLE rendition_levels (
    rendition_id BLOB PRIMARY KEY NOT NULL REFERENCES rendition (id) ON DELETE CASCADE,
    version      INTEGER NOT NULL,
    frame_ms     INTEGER,
    bands        INTEGER,
    error        TEXT,
    -- Unix milliseconds.
    measured_at  INTEGER NOT NULL,
    data         BLOB,
    CHECK ((data IS NULL) != (error IS NULL)),
    CHECK (data IS NULL OR (frame_ms > 0 AND bands > 0))
) STRICT;
