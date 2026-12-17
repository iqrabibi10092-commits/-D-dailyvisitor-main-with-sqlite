-- =============================================================================
-- 01_all_tables.sql
-- Lists all application tables and indexes in daily_visitor.db
-- =============================================================================

SELECT
  type,
  name,
  tbl_name
FROM sqlite_master
WHERE type IN ('table', 'index')
  AND name NOT LIKE 'sqlite_%'
ORDER BY type, name;
