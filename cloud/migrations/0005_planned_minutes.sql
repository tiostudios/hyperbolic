-- The original plan in minutes; estimated_minutes is the current timebox and grows with +30. Existing rows: plan = timebox.
ALTER TABLE tasks ADD COLUMN planned_minutes INTEGER;
UPDATE tasks SET planned_minutes = estimated_minutes;
