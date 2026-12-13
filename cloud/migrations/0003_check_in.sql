-- Check-in rhythm of a run in minutes; NULL means the app default (10).
ALTER TABLE tasks ADD COLUMN check_in_minutes INTEGER;
