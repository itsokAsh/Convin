-- Make event_id unique so the database rejects duplicate deliveries even
-- when two concurrent requests bypass the application-level check.
-- The old plain index is replaced by the unique constraint's index.
DROP INDEX IF EXISTS idx_events_event_id;
ALTER TABLE events ADD CONSTRAINT uq_events_event_id UNIQUE (event_id);
