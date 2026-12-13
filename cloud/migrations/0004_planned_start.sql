-- Time a queued task is pinned to on the day timeline (ISO8601 UTC ms); NULL means it flows into the first free gap.
ALTER TABLE tasks ADD COLUMN planned_start TEXT;
