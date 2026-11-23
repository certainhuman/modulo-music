-- What an upgrade went through, kept so people can see it after it ends.
--
-- Where a running upgrade has got to (searching, in a sharer's queue,
-- downloading and how far) is only held in memory: an upgrade cut short by
-- a restart starts that part again anyway.

-- JSON: the copies given up on, in order, each with why.
ALTER TABLE fetch_job ADD COLUMN tries TEXT;
-- JSON: how good the audio was that an upgrade replaced.
ALTER TABLE fetch_job ADD COLUMN replaced TEXT;
-- Someone stopped it. Its state is then 'failed', so that it no longer
-- counts as waiting or under way.
ALTER TABLE fetch_job ADD COLUMN stopped INTEGER NOT NULL DEFAULT 0
    CHECK (stopped IN (0, 1));

-- The upgrades someone asked for. Within each person's, the index is in
-- the order they were asked for, as every index ends with the rowid.
CREATE INDEX fetch_job_upgrades_by_requester ON fetch_job (requested_by)
    WHERE kind = 'upgrade';
