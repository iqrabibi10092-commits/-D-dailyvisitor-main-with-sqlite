-- =============================================================================
-- 02_table_records.sql
-- View actual records from every application table.
-- Highlight any single SELECT statement -> Right-click -> "Run Selected Query"
-- =============================================================================

SELECT * FROM Users ORDER BY user_id DESC;
SELECT * FROM Addresses ORDER BY address_id DESC;
SELECT * FROM Services ORDER BY service_id;
SELECT * FROM SubService ORDER BY Id;
SELECT * FROM ServiceProviders ORDER BY provider_id DESC;
SELECT * FROM ProviderShift ORDER BY provider_id, shift_id;
SELECT * FROM ServiceProviderDetail ORDER BY detail_id DESC;
SELECT * FROM ServiceRequests ORDER BY request_id DESC;
SELECT * FROM Notifications ORDER BY notification_id DESC;
SELECT * FROM Payments ORDER BY payment_id DESC;
SELECT * FROM DeliveryAttendances ORDER BY attendance_id DESC;
SELECT * FROM DeliveryRatings ORDER BY rating_id DESC;
SELECT * FROM SubscriptionTerminationRequests ORDER BY termination_id DESC;
SELECT * FROM TemporaryServicePauses ORDER BY pause_id DESC;
SELECT * FROM ResidentFriendRequests ORDER BY friend_request_id DESC;
SELECT * FROM ResidentNeighbourArrangements ORDER BY arrangement_id DESC;
SELECT * FROM VisitMessages ORDER BY message_id DESC;
SELECT * FROM CurrentLocation ORDER BY id DESC;
SELECT * FROM ProviderLiveLocation ORDER BY updated_at DESC;
SELECT * FROM ProviderGeofenceState ORDER BY updated_at DESC;
SELECT * FROM AppSettings;
SELECT * FROM ResidentOutOfStation ORDER BY availability_id DESC;
SELECT * FROM ResidentGarbageSkipRequests ORDER BY skip_request_id DESC;
