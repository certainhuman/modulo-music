-- Audio the server fetches for itself, and the queue of requests for it.
--
-- Fetched audio is kept in the server's own audio folder and recorded as a
-- rendition like any other. Its `provider` names the source it came from
-- ('youtube'), and its `provider_ref` is the file's path relative to the
-- audio folder, with forward slashes.

-- Where fetched audio came from, in the source's own terms: for 'youtube',
-- the video's ID. NULL for files in the music folder.
ALTER TABLE rendition ADD COLUMN origin TEXT;

-- One row per request to find audio for a track. Rows are kept after they
-- finish, so that a failure can be shown to whoever asks next.
CREATE TABLE fetch_job (
    id           BLOB PRIMARY KEY NOT NULL,
    track_id     BLOB NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    state        TEXT NOT NULL CHECK (state IN ('queued', 'running', 'done', 'failed')),
    -- Why it failed, in words fit to show a person.
    error        TEXT,
    requested_by BLOB REFERENCES account (id) ON DELETE SET NULL,
    -- Unix seconds.
    created_at   INTEGER NOT NULL,
    finished_at  INTEGER
) STRICT;

CREATE INDEX fetch_job_by_track ON fetch_job (track_id);

-- A track is waited for or worked on at most once at a time.
CREATE UNIQUE INDEX fetch_job_active ON fetch_job (track_id)
    WHERE state IN ('queued', 'running');
