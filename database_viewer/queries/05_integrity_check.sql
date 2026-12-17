-- =============================================================================
-- 05_integrity_check.sql
-- Verify SQLite database integrity and foreign key consistency
-- =============================================================================

PRAGMA user_version;
PRAGMA foreign_keys;
PRAGMA integrity_check;
PRAGMA foreign_key_check;
