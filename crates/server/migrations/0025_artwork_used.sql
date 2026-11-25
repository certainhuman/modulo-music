-- When a kept picture was last served, at most a day out: pictures nothing
-- saved needs go least recently used first once they take more room than
-- the administrator allows (see docs/persistence.md). Unix seconds; NULL
-- until first served after this, when the time it was fetched stands in.
ALTER TABLE artwork ADD COLUMN used_at INTEGER;
