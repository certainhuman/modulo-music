-- Renditions: the audio that is actually available for a track.
--
-- A track can have several, from different providers and at different
-- qualities. Requesting an "upgrade" means finding a better rendition.

CREATE TABLE rendition (
    id             BLOB PRIMARY KEY NOT NULL,
    track_id       BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    -- Which provider supplies the audio. 'local' is a file in the music folder.
    provider       TEXT NOT NULL,
    -- The provider's own identifier for the audio. For 'local' it is the
    -- file's path relative to the music folder, with forward slashes.
    provider_ref   TEXT NOT NULL,
    -- flac, mp3, aac, ... as named by modulo-core.
    codec          TEXT NOT NULL,
    lossless       INTEGER NOT NULL CHECK (lossless IN (0, 1)),
    bitrate_kbps   INTEGER,
    sample_rate_hz INTEGER,
    bit_depth      INTEGER,
    channels       INTEGER,
    duration_ms    INTEGER,
    -- Size and modification time (Unix milliseconds) of a stored file. A
    -- rescan skips files where neither has changed.
    size_bytes     INTEGER,
    modified_at    INTEGER,
    UNIQUE (provider, provider_ref)
) STRICT;

CREATE INDEX rendition_by_track ON rendition (track_id);
