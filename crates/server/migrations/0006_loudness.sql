-- How loud each rendition is, so players can even out the volume between
-- tracks. Measured in the background after a rendition is recorded, as
-- EBU R 128 describes: integrated loudness in LUFS, true peak in dBTP.
--
-- Both are NULL until measured. `loudness_error` says why a rendition could
-- not be measured (silent, undecodable), so it is not tried again until its
-- file changes.

ALTER TABLE rendition ADD COLUMN loudness_lufs REAL;
ALTER TABLE rendition ADD COLUMN true_peak_dbtp REAL;
ALTER TABLE rendition ADD COLUMN loudness_error TEXT;

-- What the background measurement works through.
CREATE INDEX rendition_unmeasured ON rendition (id)
    WHERE loudness_lufs IS NULL AND loudness_error IS NULL;
