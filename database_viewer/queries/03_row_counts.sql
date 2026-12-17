-- =============================================================================
-- 03_row_counts.sql
-- Counts total records in all 23 Daily Visitor tables
-- =============================================================================

SELECT 'Users' AS table_name, COUNT(*) AS record_count FROM Users
UNION ALL SELECT 'Addresses', COUNT(*) FROM Addresses
UNION ALL SELECT 'Services', COUNT(*) FROM Services
UNION ALL SELECT 'SubService', COUNT(*) FROM SubService
UNION ALL SELECT 'ServiceProviders', COUNT(*) FROM ServiceProviders
UNION ALL SELECT 'ProviderShift', COUNT(*) FROM ProviderShift
UNION ALL SELECT 'ServiceProviderDetail', COUNT(*) FROM ServiceProviderDetail
UNION ALL SELECT 'ServiceRequests', COUNT(*) FROM ServiceRequests
UNION ALL SELECT 'Notifications', COUNT(*) FROM Notifications
UNION ALL SELECT 'Payments', COUNT(*) FROM Payments
UNION ALL SELECT 'DeliveryAttendances', COUNT(*) FROM DeliveryAttendances
UNION ALL SELECT 'DeliveryRatings', COUNT(*) FROM DeliveryRatings
UNION ALL SELECT 'SubscriptionTerminationRequests', COUNT(*) FROM SubscriptionTerminationRequests
UNION ALL SELECT 'TemporaryServicePauses', COUNT(*) FROM TemporaryServicePauses
UNION ALL SELECT 'ResidentFriendRequests', COUNT(*) FROM ResidentFriendRequests
UNION ALL SELECT 'ResidentNeighbourArrangements', COUNT(*) FROM ResidentNeighbourArrangements
UNION ALL SELECT 'VisitMessages', COUNT(*) FROM VisitMessages
UNION ALL SELECT 'CurrentLocation', COUNT(*) FROM CurrentLocation
UNION ALL SELECT 'ProviderLiveLocation', COUNT(*) FROM ProviderLiveLocation
UNION ALL SELECT 'ProviderGeofenceState', COUNT(*) FROM ProviderGeofenceState
UNION ALL SELECT 'AppSettings', COUNT(*) FROM AppSettings
UNION ALL SELECT 'ResidentOutOfStation', COUNT(*) FROM ResidentOutOfStation
UNION ALL SELECT 'ResidentGarbageSkipRequests', COUNT(*) FROM ResidentGarbageSkipRequests;
