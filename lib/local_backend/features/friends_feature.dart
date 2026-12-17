import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

class FriendsHandler {
  static void expirePendingArrangements(Database db) {
    final todayStr = AppClockHelper.getAppTodayDateString(db);
    final nowIso = AppClockHelper.getAppNowIso(db);
    db.execute(
      '''
      UPDATE ResidentNeighbourArrangements
      SET status = 'Expired', responded_at = COALESCE(responded_at, ?)
      WHERE status = 'Pending'
        AND substr(service_date, 1, 10) < ?;
      ''',
      [nowIso, todayStr],
    );
  }

  static LocalResponse getNearbyResidents(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final meRows = db.select(
      '''
      SELECT u.user_id, a.latitude, a.longitude
      FROM Users u
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE u.user_id = ?
      ORDER BY a.address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    if (meRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found',
      });
    }

    final me = meRows.first;
    final myLat = (me['latitude'] as num?)?.toDouble();
    final myLon = (me['longitude'] as num?)?.toDouble();
    final maxRadiusKm = double.tryParse(query['radius'] ?? '') ?? 5.0;

    final friendsRows = db.select(
      '''
      SELECT friend_request_id, requester_user_id, recipient_user_id, status
      FROM ResidentFriendRequests
      WHERE requester_user_id = ? OR recipient_user_id = ?;
      ''',
      [userId, userId],
    );
    final relationByUser = <int, Map<String, dynamic>>{};
    for (final f in friendsRows) {
      final otherId = f['requester_user_id'] == userId
          ? f['recipient_user_id'] as int
          : f['requester_user_id'] as int;
      relationByUser[otherId] = Map<String, dynamic>.from(f);
    }

    final residents = db.select(
      '''
      SELECT u.user_id, u.user_name, u.user_email AS email, u.contact_no AS phone_num,
             u.user_image, a.area AS address, a.latitude, a.longitude
      FROM Users u
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE LOWER(u.role) = 'resident'
        AND u.user_id != ?;
      ''',
      [userId],
    );

    final nearby = <Map<String, dynamic>>[];
    for (final r in residents) {
      final otherId = r['user_id'] as int;
      final rLat = (r['latitude'] as num?)?.toDouble();
      final rLon = (r['longitude'] as num?)?.toDouble();

      double? distKm;
      if (myLat != null && myLon != null && rLat != null && rLon != null) {
        distKm = GeoHelper.calculateDistanceKm(myLat, myLon, rLat, rLon);
        if (distKm != null && distKm > maxRadiusKm) continue;
      }

      final rel = relationByUser[otherId];
      nearby.add({
        'user_id': otherId,
        'user_name': r['user_name'],
        'email': r['email'],
        'phone_num': r['phone_num'],
        'address': r['address'],
        'latitude': r['latitude'],
        'longitude': r['longitude'],
        'user_image': r['user_image'],
        'distance_km': distKm != null ? double.parse(distKm.toStringAsFixed(2)) : null,
        'friendship_status': rel?['status'],
        'friend_id': rel?['friend_request_id'],
        'friend_request_id': rel?['friend_request_id'],
        'is_requester': rel != null ? rel['requester_user_id'] == userId : false,
      });
    }

    nearby.sort((a, b) {
      final da = a['distance_km'] as double?;
      final db = b['distance_km'] as double?;
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    });

    return LocalResponse(200, {
      'success': true,
      'residents': nearby,
      'nearby': nearby,
    });
  }

  static LocalResponse getAcceptedFriends(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final rows = db.select(
      '''
      SELECT f.friend_request_id AS friend_id, f.friend_request_id, f.status, f.created_at,
             u.user_id, u.user_name, u.user_email AS email, u.contact_no AS phone_num,
             u.user_image, a.area AS address, a.latitude, a.longitude
      FROM ResidentFriendRequests f
      INNER JOIN Users u
        ON u.user_id = CASE WHEN f.requester_user_id = ? THEN f.recipient_user_id ELSE f.requester_user_id END
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE (f.requester_user_id = ? OR f.recipient_user_id = ?)
        AND f.status = 'Accepted'
      ORDER BY u.user_name ASC;
      ''',
      [userId, userId, userId],
    );

    final pendingReceived = db.select(
      '''
      SELECT f.friend_request_id AS friend_id, f.friend_request_id, f.status, f.created_at,
             u.user_id, u.user_name, u.user_email AS email, u.contact_no AS phone_num,
             u.user_image, a.area AS address
      FROM ResidentFriendRequests f
      INNER JOIN Users u ON u.user_id = f.requester_user_id
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE f.recipient_user_id = ? AND f.status = 'Pending'
      ORDER BY f.friend_request_id DESC;
      ''',
      [userId],
    );

    final friends = rows.map((r) => Map<String, dynamic>.from(r)).toList();
    final pending = pendingReceived.map((r) => Map<String, dynamic>.from(r)).toList();

    return LocalResponse(200, {
      'success': true,
      'friends': friends,
      'pending_requests': pending,
    });
  }

  static LocalResponse sendFriendRequest(
    Database db,
    Map<String, dynamic> body,
  ) {
    final userId = int.tryParse(
      (body['user_id'] ?? body['requester_user_id'] ?? '').toString(),
    );
    final friendUserId = int.tryParse(
      (body['friend_user_id'] ?? body['recipient_user_id'] ?? '').toString(),
    );
    if (userId == null || friendUserId == null || userId <= 0 || friendUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id and friend_user_id are required',
      });
    }
    if (userId == friendUserId) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot send friend request to yourself',
      });
    }

    final existing = db.select(
      '''
      SELECT friend_request_id, status
      FROM ResidentFriendRequests
      WHERE (requester_user_id = ? AND recipient_user_id = ?)
         OR (requester_user_id = ? AND recipient_user_id = ?)
      LIMIT 1;
      ''',
      [userId, friendUserId, friendUserId, userId],
    );
    if (existing.isNotEmpty) {
      return LocalResponse(409, {
        'success': false,
        'message': 'Friend relationship already exists (${existing.first['status']})',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final senderRows = db.select(
      'SELECT user_name FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    final senderName =
        senderRows.isNotEmpty ? senderRows.first['user_name'].toString() : 'Resident';

    final friendId = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status, created_at)
        VALUES (?, ?, 'Pending', ?)
        RETURNING friend_request_id;
        ''',
        [userId, friendUserId, nowIso],
      );
      final fid = ins.first['friend_request_id'] as int;

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, notification_type, title, message, is_read, created_at, sender_user_id
        ) VALUES (?, 'FriendRequest', 'New Friend Request', ?, 0, ?, ?);
        ''',
        [friendUserId, '$senderName sent you a friend request.', nowIso, userId],
      );
      return fid;
    });

    return LocalResponse(201, {
      'success': true,
      'friend_id': friendId,
      'friend_request_id': friendId,
      'status': 'Pending',
      'message': 'Friend request sent',
    });
  }

  static LocalResponse respondToFriendRequest(
    Database db,
    Map<String, dynamic> body,
  ) {
    final friendId = int.tryParse(
      (body['friend_id'] ?? body['friend_request_id'] ?? '').toString(),
    );
    final action = (body['action'] ?? body['status'] ?? '').toString().trim().toLowerCase();
    if (friendId == null ||
        friendId <= 0 ||
        (action != 'accept' &&
            action != 'accepted' &&
            action != 'reject' &&
            action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid friend_id and action (accept/reject) are required',
      });
    }

    final newStatus =
        (action == 'accept' || action == 'accepted') ? 'Accepted' : 'Rejected';
    final rows = db.select(
      '''
      SELECT friend_request_id, requester_user_id, recipient_user_id
      FROM ResidentFriendRequests
      WHERE friend_request_id = ?
      LIMIT 1;
      ''',
      [friendId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Friend request not found',
      });
    }

    final row = rows.first;
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ResidentFriendRequests SET status = ?, responded_at = ? WHERE friend_request_id = ?;',
        [newStatus, nowIso, friendId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, notification_type, title, message, is_read, created_at, sender_user_id
        ) VALUES (?, ?, ?, ?, 0, ?, ?);
        ''',
        [
          row['requester_user_id'],
          newStatus == 'Accepted' ? 'FriendAccepted' : 'RequestRejected',
          newStatus == 'Accepted' ? 'Friend Request Accepted' : 'Friend Request Declined',
          'Your friend request was ${newStatus.toLowerCase()}.',
          nowIso,
          row['recipient_user_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'friend_id': friendId,
      'friend_request_id': friendId,
      'status': newStatus,
      'message': 'Friend request $newStatus',
    });
  }

  static LocalResponse shareService(Database db, Map<String, dynamic> body) {
    final requestId = int.tryParse(
      (body['request_id'] ?? body['service_request_id'] ?? '').toString(),
    );
    final ownerUserId = int.tryParse(
      (body['owner_user_id'] ?? body['requester_user_id'] ?? body['user_id'] ?? '').toString(),
    );
    final helperFriendId = int.tryParse(
      (body['helper_friend_id'] ??
              body['recipient_user_id'] ??
              body['friend_user_id'] ??
              body['friend_id'] ??
              '')
          .toString(),
    );
    final serviceDate = JsonScheduleHelper.formatSqlDate(
      body['service_date'] ?? body['date'],
    );
    final shiftTitle = (body['shift_title'] ?? '').toString().trim();

    if (requestId == null ||
        ownerUserId == null ||
        helperFriendId == null ||
        serviceDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'request_id, owner_user_id, helper_friend_id, and service_date are required',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final arrangementId = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO ResidentNeighbourArrangements (
          requester_user_id, recipient_user_id, service_request_id, service_date, shift_title,
          status, created_at
        ) VALUES (?, ?, ?, ?, ?, 'Pending', ?)
        RETURNING arrangement_id;
        ''',
        [
          ownerUserId,
          helperFriendId,
          requestId,
          serviceDate,
          shiftTitle.isNotEmpty ? shiftTitle : null,
          nowIso,
        ],
      );
      final arrId = ins.first['arrangement_id'] as int;

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, 'RequestPending', 'Service Receive Help Request', ?, 0, ?, ?, ?);
        ''',
        [
          helperFriendId,
          requestId,
          'Your friend asked if you can receive their delivery on $serviceDate.',
          nowIso,
          serviceDate,
          ownerUserId,
        ],
      );
      return arrId;
    });

    return LocalResponse(201, {
      'success': true,
      'arrangement_id': arrangementId,
      'status': 'Pending',
      'message': 'Service sharing request sent',
    });
  }

  static LocalResponse respondToSharedService(
    Database db,
    Map<String, dynamic> body,
  ) {
    final arrangementId = int.tryParse((body['arrangement_id'] ?? '').toString());
    final action = (body['action'] ?? body['status'] ?? '').toString().trim().toLowerCase();
    if (arrangementId == null ||
        (action != 'accept' &&
            action != 'accepted' &&
            action != 'reject' &&
            action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid arrangement_id and action (accept/reject) are required',
      });
    }

    final newStatus =
        (action == 'accept' || action == 'accepted') ? 'Accepted' : 'Rejected';
    final rows = db.select(
      '''
      SELECT a.arrangement_id, a.service_request_id AS request_id,
             a.requester_user_id AS owner_user_id, a.recipient_user_id AS helper_friend_id,
             substr(a.service_date, 1, 10) AS service_date,
             u_helper.user_name AS helper_name, addr_helper.area AS helper_address
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN Addresses addr_helper ON u_helper.user_id = addr_helper.user_id
      WHERE a.arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Shared service arrangement not found',
      });
    }

    final arr = rows.first;
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ResidentNeighbourArrangements SET status = ?, responded_at = ? WHERE arrangement_id = ?;',
        [newStatus, nowIso, arrangementId],
      );

      if (newStatus == 'Accepted') {
        final srRows = txDb.select(
          'SELECT selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
          [arr['request_id']],
        );
        if (srRows.isNotEmpty) {
          final parsed =
              JsonScheduleHelper.parseSelectedDaysSafe(srRows.first['selected_days']);
          final sharedArrs = parsed['shared_arrangements'] is Map
              ? Map<String, dynamic>.from(parsed['shared_arrangements'] as Map)
              : <String, dynamic>{};
          final dateStr = arr['service_date'].toString();
          sharedArrs[arrangementId.toString()] = {
            'arrangement_id': arrangementId,
            'service_date': dateStr,
            'status': 'Accepted',
            'recipient_user_id': arr['helper_friend_id'],
            'recipient_name': arr['helper_name'],
            'recipient_address': arr['helper_address'],
          };
          parsed['shared_arrangements'] = sharedArrs;
          txDb.execute(
            'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
            [jsonEncode(parsed), arr['request_id']],
          );
        }
      }

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?);
        ''',
        [
          arr['owner_user_id'],
          arr['request_id'],
          newStatus == 'Accepted' ? 'RequestAccepted' : 'RequestRejected',
          newStatus == 'Accepted' ? 'Friend Agreed to Receive' : 'Friend Declined Request',
          'Your friend ${newStatus.toLowerCase()} receiving your delivery on ${arr['service_date']}.',
          nowIso,
          arr['service_date'],
          arr['helper_friend_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'arrangement_id': arrangementId,
      'status': newStatus,
    });
  }

  static LocalResponse markArrangementReceived(
    Database db,
    int arrangementId,
  ) {
    final rows = db.select(
      '''
      SELECT arrangement_id, service_request_id AS request_id,
             requester_user_id AS owner_user_id, recipient_user_id AS helper_friend_id,
             substr(service_date, 1, 10) AS service_date
      FROM ResidentNeighbourArrangements
      WHERE arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Arrangement not found',
      });
    }

    final arr = rows.first;
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        "UPDATE ResidentNeighbourArrangements SET status = 'Completed', responded_at = COALESCE(responded_at, ?) WHERE arrangement_id = ?;",
        [nowIso, arrangementId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, 'ServiceCompleted', 'Delivery Received by Friend', ?, 0, ?, ?, ?);
        ''',
        [
          arr['owner_user_id'],
          arr['request_id'],
          'Your friend marked your delivery for ${arr['service_date']} as received.',
          nowIso,
          arr['service_date'],
          arr['helper_friend_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'arrangement_id': arrangementId,
      'is_received': true,
      'received_at': nowIso,
    });
  }

  static LocalResponse getSharedArrangementDetails(
    Database db,
    int arrangementId,
  ) {
    final rows = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id,
             a.requester_user_id AS owner_user_id, a.recipient_user_id AS helper_friend_id,
             substr(a.service_date, 1, 10) AS service_date,
             u_owner.user_name AS owner_name, u_owner.contact_no AS owner_phone, addr_owner.area AS owner_address,
             u_helper.user_name AS helper_name, u_helper.contact_no AS helper_phone, addr_helper.area AS helper_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name, u_prov.contact_no AS provider_phone
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_owner ON a.requester_user_id = u_owner.user_id
      LEFT JOIN Addresses addr_owner ON u_owner.user_id = addr_owner.user_id
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN Addresses addr_helper ON u_helper.user_id = addr_helper.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Arrangement not found',
      });
    }
    return LocalResponse(200, {
      'success': true,
      'arrangement': Map<String, dynamic>.from(rows.first),
    });
  }

  static LocalResponse getUserServicesForSharing(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final rows = db.select(
      '''
      SELECT sr.request_id, sr.status, substr(sr.start_date, 1, 10) AS start_date,
             sr.selected_days, s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.resident_id = ? AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
      [userId],
    );

    return LocalResponse(200, {
      'success': true,
      'services': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  static LocalResponse getSharedServices(
    Database db,
    Map<String, String> query,
  ) {
    expirePendingArrangements(db);
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final incoming = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id, substr(a.service_date, 1, 10) AS service_date,
             u_owner.user_name AS owner_name, addr_owner.area AS owner_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_owner ON a.requester_user_id = u_owner.user_id
      LEFT JOIN Addresses addr_owner ON u_owner.user_id = addr_owner.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.recipient_user_id = ?
      ORDER BY a.arrangement_id DESC;
      ''',
      [userId],
    );

    final outgoing = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id, substr(a.service_date, 1, 10) AS service_date,
             u_helper.user_name AS helper_name, addr_helper.area AS helper_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN Addresses addr_helper ON u_helper.user_id = addr_helper.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.requester_user_id = ?
      ORDER BY a.arrangement_id DESC;
      ''',
      [userId],
    );

    return LocalResponse(200, {
      'success': true,
      'incoming': incoming.map((r) => Map<String, dynamic>.from(r)).toList(),
      'outgoing': outgoing.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }
}
