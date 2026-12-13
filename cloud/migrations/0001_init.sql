CREATE TABLE tasks (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  estimated_minutes INTEGER NOT NULL,
  actual_seconds INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL CHECK (status IN ('queued','running','paused','done','not_done')),
  comments TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  started_at TEXT,
  finished_at TEXT,
  deleted_at TEXT,
  updated_at TEXT NOT NULL
);
CREATE INDEX idx_tasks_updated_at ON tasks(updated_at);
