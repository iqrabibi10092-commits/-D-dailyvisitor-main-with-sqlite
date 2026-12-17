-- =============================================================================
-- 04_table_schema.sql
-- Inspect columns, data types, primary keys, and foreign keys
-- =============================================================================

-- 1. Full CREATE TABLE statements
SELECT name AS table_name, sql AS create_statement
FROM sqlite_master
WHERE type = 'table'
  AND name NOT LIKE 'sqlite_%'
ORDER BY name;

-- 2. Column definitions (cid, name, type, notnull, dflt_value, pk)
PRAGMA table_info('Users');
PRAGMA table_info('Addresses');
PRAGMA table_info('Services');
PRAGMA table_info('SubService');
PRAGMA table_info('ServiceProviders');
PRAGMA table_info('ProviderShift');
PRAGMA table_info('ServiceProviderDetail');
PRAGMA table_info('ServiceRequests');
PRAGMA table_info('Notifications');
PRAGMA table_info('Payments');
PRAGMA table_info('DeliveryAttendances');
PRAGMA table_info('DeliveryRatings');
PRAGMA table_info('SubscriptionTerminationRequests');
PRAGMA table_info('TemporaryServicePauses');
PRAGMA table_info('ResidentFriendRequests');
PRAGMA table_info('ResidentNeighbourArrangements');
PRAGMA table_info('VisitMessages');
PRAGMA table_info('CurrentLocation');
PRAGMA table_info('ProviderLiveLocation');
PRAGMA table_info('ProviderGeofenceState');
PRAGMA table_info('AppSettings');
PRAGMA table_info('ResidentOutOfStation');
PRAGMA table_info('ResidentGarbageSkipRequests');

-- 3. Foreign key relationships
PRAGMA foreign_key_list('Addresses');
PRAGMA foreign_key_list('ServiceProviders');
PRAGMA foreign_key_list('ProviderShift');
PRAGMA foreign_key_list('ServiceProviderDetail');
PRAGMA foreign_key_list('ServiceRequests');
PRAGMA foreign_key_list('Notifications');
PRAGMA foreign_key_list('Payments');
PRAGMA foreign_key_list('DeliveryAttendances');
PRAGMA foreign_key_list('DeliveryRatings');
PRAGMA foreign_key_list('SubscriptionTerminationRequests');
PRAGMA foreign_key_list('TemporaryServicePauses');
PRAGMA foreign_key_list('ResidentFriendRequests');
PRAGMA foreign_key_list('ResidentNeighbourArrangements');
PRAGMA foreign_key_list('VisitMessages');
PRAGMA foreign_key_list('CurrentLocation');
PRAGMA foreign_key_list('ProviderLiveLocation');
PRAGMA foreign_key_list('ProviderGeofenceState');
PRAGMA foreign_key_list('ResidentOutOfStation');
PRAGMA foreign_key_list('ResidentGarbageSkipRequests');
