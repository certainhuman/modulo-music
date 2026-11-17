-- Where audio is fetched from, as the administrator has set it up, and
-- requests that are of two kinds.

-- One row per source the administrator has touched. A source without a row
-- has its defaults: on if it can be, after the others.
CREATE TABLE source_setting (
    -- The source's key, such as 'youtube' or 'soulseek'.
    key      TEXT PRIMARY KEY NOT NULL,
    enabled  INTEGER NOT NULL CHECK (enabled IN (0, 1)),
    -- Sources are asked in this order, lowest first.
    position INTEGER NOT NULL,
    -- A JSON object of the source's settings, secrets such as API keys
    -- among them. The API never gives secrets back.
    settings TEXT NOT NULL DEFAULT '{}'
) STRICT;

-- 'fill' finds audio for a track that has none, from sources that answer
-- at once. 'upgrade' finds better audio, from sources that may take hours.
-- Each kind has its own queue, so one does not hold up the other.
ALTER TABLE fetch_job ADD COLUMN kind TEXT NOT NULL DEFAULT 'fill'
    CHECK (kind IN ('fill', 'upgrade'));
-- The source working on it, and that source's own note of where it has got
-- to (JSON), so a long download is picked up again after a restart.
ALTER TABLE fetch_job ADD COLUMN source TEXT;
ALTER TABLE fetch_job ADD COLUMN progress TEXT;
-- For an upgrade: what the sources offered (JSON), and which was taken.
ALTER TABLE fetch_job ADD COLUMN candidates TEXT;
ALTER TABLE fetch_job ADD COLUMN chosen TEXT;

-- A track is waited for or worked on at most once at a time, per kind.
DROP INDEX fetch_job_active;
CREATE UNIQUE INDEX fetch_job_active ON fetch_job (track_id, kind)
    WHERE state IN ('queued', 'running');
