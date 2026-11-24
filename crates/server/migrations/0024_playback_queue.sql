-- Each device's queue, apart from the rest of what it plays (0018). A queue
-- can be up to a megabyte and changes now and then, while how far into it
-- the device is changes all the time. Kept in a row of its own, it is only
-- written when it changes, not each time the device says how far in it is.
-- Rows are large, so this table keeps its rowid.
CREATE TABLE playback_queue (
    session_id BLOB PRIMARY KEY NOT NULL REFERENCES session (id) ON DELETE CASCADE,
    -- JSON: the queue's entries, as the app sent them.
    queue      TEXT NOT NULL
) STRICT;

INSERT INTO playback_queue (session_id, queue)
SELECT session_id, json_extract(state, '$.queue')
FROM playback_state
WHERE json_type(state, '$.queue') = 'array';

UPDATE playback_state
SET state = json_remove(state, '$.queue')
WHERE json_type(state, '$.queue') IS NOT NULL;
