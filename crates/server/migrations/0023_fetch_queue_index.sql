-- The requests waiting in each lane, oldest first: what the fetcher takes
-- next. Without it, finding the next one reads every request ever made,
-- since finished ones are kept (0004). The rowid comes with the index, so
-- the oldest is found without reading the table at all.
CREATE INDEX fetch_job_queued ON fetch_job (kind) WHERE state = 'queued';
