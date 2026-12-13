-- Server-side sync cursor: set on every applied write, independent of client clocks.
ALTER TABLE tasks ADD COLUMN synced_at TEXT NOT NULL DEFAULT '';
UPDATE tasks SET synced_at = updated_at;
CREATE INDEX idx_tasks_synced_at ON tasks(synced_at);
