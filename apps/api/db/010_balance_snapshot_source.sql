-- Balance snapshots gain a provenance column (import closing balance vs manual entry).
ALTER TABLE balance_snapshots
  ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual';
DO $$ BEGIN
  ALTER TABLE balance_snapshots ADD CONSTRAINT balance_snapshots_source_check CHECK (source IN ('import', 'manual'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO expense;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO expense;
