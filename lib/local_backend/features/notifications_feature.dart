import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../features/attendance_tracking_feature.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class NotificationsHandler {
  static String mapNotificationType(String? rawType) {
    if (rawType == null) return 'general';
    final type = rawType.trim();
    switch (type) {
      case 'RequestPending':
        return 'request';
      case 'RequestAccepted':
        return 'accepted';
      case 'RequestRejected':
        return 'rejected';
      case 'FriendRequest':
        return 'friend_request';
      case 'FriendAccepted':
        return 'friend_accepted';
      case 'AlternativeAssigned':
        return 'alternative_assigned';
      case 'AlternativeProposed':
        return 'alternative_proposed';
      case 'AlternativeAccepted':
        return 'alternative_accepted';
      case 'AlternativeRejected':
        return 'alternative_rejected';
      case 'AlternativeCancelled':
        return 'alternative_cancelled';
      case 'AlternativeExpired':
        return 'alternative_expired';
      case 'ExtraCancelled':
        return 'extra_cancelled';
      case 'DeliveryStarted':
      case 'ServiceStarted':
        return 'delivery_started';
      case 'ProviderNear':
      case 'ServiceNear':
        return 'provider_near';
      case 'ProviderLeft':
      case 'ServiceLeft':
        return 'provider_left';
      case 'ProviderArrived':
      case 'ServiceArrived':
        return 'provider_arrived';
      case 'ServiceCompleted':
        return 'service_completed';
      case 'ServiceUnable':
        return 'service_unable';
      case 'ServicePaused':
        return 'service_paused';
      case 'ServiceResumed':
        return 'service_resumed';
      case 'ResidentInstruction':
      case 'ResidentMessage':
      case 'ResidentMessageSent':
        return 'resident_instruction';
      case 'TerminationRequested':
        return 'termination_requested';
      case 'TerminationApproved':
        return 'termination_approved';
      case 'TerminationRejected':
        return 'termination_rejected';
      case 'AttendanceConfirmed':
        return 'attendance_confirmed';
      case 'AttendanceDisputed':
        return 'attendance_disputed';
      case 'AttendanceAutoConfirmed':
        return 'attendance_auto_confirmed';
      default:
        return type.toLowerCase();
    }
  }

  static String _formatDisplayTimestamp(dynamic raw) {
    if (raw == null) return '';
    final dt = DateTime.tryParse(raw.toString())?.toUtc();
    if (dt == null) return raw.toString();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final ampm = h24 >= 12 ? 'PM' : 'AM';
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year}, $h12:$mm $ampm';
  }

  static LocalResponse getNotifications(
    Database db, {
    required int userId,
    required Map<String, String> query,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'A valid numeric userId is required.',
      });
    }

    AttendanceService.processExpiredConfirmations(db);

    final userCheck = db.select(
      'SELECT user_id, role FROM Users WHERE user_id = ?;',
      [userId],
    );
    if (userCheck.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }

    final userRole = (userCheck.first['role'] ?? '').toString().trim().toUpperCase();
    final requestedRole = (query['role'] ?? '').trim().toUpperCase();
    if (requestedRole.isNotEmpty && userRole.isNotEmpty && requestedRole != userRole) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'User role mismatch for notifications.',
      });
    }

    final rows = db.select(
      '''
      SELECT
        n.notification_id, n.user_id, n.request_id, n.friend_request_id,
        n.notification_type, n.title, n.message, n.is_read, n.created_at,
        substr(n.service_date, 1, 10) AS service_date,
        n.sender_user_id, n.related_notification_id,
        rna.status AS arrangement_status,
        strq.termination_id AS term_id, strq.status AS term_status, strq.reason AS term_reason,
        strq.initiator_user_id AS term_initiator_user_id, strq.initiator_role AS term_initiator_role,
        strq.recipient_user_id AS term_recipient_user_id, strq.recipient_role AS term_recipient_role,
        substr(strq.paused_from_date, 1, 10) AS term_paused_from_date,
        strq.created_at AS term_created_at, strq.responded_at AS term_responded_at,
        sr.status AS request_status, sr.resident_id AS request_resident_id,
        sr.selected_days AS request_selected_days,
        s.name AS service_name,
        da.attendance_id AS da_attendance_id, da.attendance_status AS da_attendance_status,
        da.confirmation_deadline AS da_confirmation_deadline,
        da.billable_quantity AS da_billable_quantity, da.unit_price AS da_unit_price,
        da.price_unit AS da_price_unit,
        da.resident_confirmed AS da_resident_confirmed, da.resident_confirmed_at AS da_resident_confirmed_at,
        da.provider_confirmed AS da_provider_confirmed, da.provider_confirmed_at AS da_provider_confirmed_at,
        da.auto_confirmed_at AS da_auto_confirmed_at, da.dispute_reason AS da_dispute_reason,
        u_sender.user_name AS sender_user_name, u_sender.user_image AS sender_user_image,
        u_prov.user_image AS provider_user_image,
        u_res.user_name AS resident_user_name, u_res.user_image AS resident_user_image,
        addr_res.title AS resident_house_name, addr_res.area AS resident_area, addr_res.city AS resident_city,
        addr_res.latitude AS resident_lat, addr_res.longitude AS resident_lon,
        prov_live.latitude AS prov_live_lat, prov_live.longitude AS prov_live_lon,
        prov_live.updated_at AS prov_live_updated_at,
        prov_hist.latitude AS prov_hist_lat, prov_hist.longitude AS prov_hist_lon,
        prov_hist.created_at AS prov_hist_updated_at
      FROM Notifications n
      LEFT JOIN ServiceRequests sr ON n.request_id = sr.request_id
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN Users u_sender ON n.sender_user_id = u_sender.user_id
      LEFT JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
      LEFT JOIN Users u_prov ON sp.user_id = u_prov.user_id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN DeliveryAttendances da ON n.request_id = da.request_id AND n.service_date = da.delivery_date
      LEFT JOIN ResidentNeighbourArrangements rna ON n.related_notification_id = rna.arrangement_id
      LEFT JOIN SubscriptionTerminationRequests strq
        ON n.related_notification_id = strq.termination_id
       AND n.notification_type IN ('TerminationRequested', 'TerminationApproved', 'TerminationRejected')
      LEFT JOIN Addresses addr_res ON addr_res.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = COALESCE(sr.resident_id, n.user_id)
          AND a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL
        ORDER BY a2.address_id DESC LIMIT 1
      )
      LEFT JOIN ProviderLiveLocation prov_live ON prov_live.provider_user_id = COALESCE(n.sender_user_id, sp.user_id)
        AND prov_live.latitude IS NOT NULL AND prov_live.longitude IS NOT NULL
      LEFT JOIN CurrentLocation prov_hist ON prov_hist.id = (
        SELECT c2.id FROM CurrentLocation c2
        WHERE c2.provider_user_id = COALESCE(n.sender_user_id, sp.user_id)
          AND c2.latitude IS NOT NULL AND c2.longitude IS NOT NULL
        ORDER BY c2.id DESC LIMIT 1
      )
      WHERE n.user_id = ?
      ORDER BY n.created_at DESC, n.notification_id DESC;
      ''',
      [userId],
    );

    final senderIds = rows
        .map((r) => (r['sender_user_id'] ?? r['request_resident_id']) as int?)
        .whereType<int>()
        .where((id) => id > 0)
        .toSet()
        .toList();

    final senderRatingsMap = <int, Map<String, dynamic>>{};
    if (senderIds.isNotEmpty) {
      final ph = List.filled(senderIds.length, '?').join(',');
      final srRes = db.select(
        '''
        SELECT ratee_user_id, COUNT(*) AS total_ratings, ROUND(AVG(CAST(stars AS REAL)), 1) AS average_rating
        FROM DeliveryRatings
        WHERE ratee_user_id IN ($ph)
        GROUP BY ratee_user_id;
        ''',
        senderIds,
      );
      for (final rr in srRes) {
        senderRatingsMap[rr['ratee_user_id'] as int] = {
          'average_rating': rr['average_rating'] != null
              ? (rr['average_rating'] as num).toDouble()
              : 0.0,
          'total_ratings': ((rr['total_ratings'] as num?) ?? 0).toInt(),
        };
      }
    }

    final nowUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final formattedNotifications = rows.map((raw) {
      final row = Map<String, dynamic>.from(raw);
      var requestKind = 'Regular';
      var selectedDates = <dynamic>[];
      var extraDetails = '';
      var scheduledDays = <String>[];
      var quantity = '';
      var shift = '';

      final rawSel = row['request_selected_days']?.toString();
      if (rawSel != null && (rawSel.startsWith('{') || rawSel.startsWith('['))) {
        try {
          final parsed = jsonDecode(rawSel);
          if (parsed is Map) {
            if (parsed['request_kind'] != null) {
              requestKind = parsed['request_kind'].toString();
            }
            if (parsed['selected_dates'] is List) {
              selectedDates = parsed['selected_dates'] as List;
            }
            if (parsed['extra_details'] != null) {
              extraDetails = parsed['extra_details'].toString();
            }
            if (parsed['days'] is List && (parsed['days'] as List).isNotEmpty) {
              final daysList = parsed['days'] as List;
              scheduledDays = daysList
                  .map((d) => d is String
                      ? d
                      : (d is Map
                          ? (d['day_title'] ?? d['day'] ?? d['name'] ?? '').toString()
                          : ''))
                  .where((s) => s.isNotEmpty)
                  .toList();
              final firstDay = daysList.first;
              if (firstDay is Map) {
                if (firstDay['quantity'] != null) {
                  quantity = firstDay['quantity'].toString();
                }
                if (firstDay['shifts'] is List &&
                    (firstDay['shifts'] as List).isNotEmpty) {
                  final sh = (firstDay['shifts'] as List).first;
                  shift = (sh is Map && sh['title'] != null)
                      ? sh['title'].toString()
                      : sh.toString();
                }
              }
            }
          }
        } catch (_) {}
      }

      var parsedDaysStr = scheduledDays.join(', ');
      var parsedQty = quantity;
      var parsedAddr = [
        row['resident_house_name'],
        row['resident_area'],
        row['resident_city'],
      ].where((v) => v != null && v.toString().isNotEmpty).join(', ');
      var parsedNotes = extraDetails;

      final msg = row['message']?.toString() ?? '';
      if (msg.isNotEmpty) {
        final daysMatch = RegExp(r'Days:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
        if (daysMatch != null) parsedDaysStr = daysMatch.group(1)!.trim();
        final qtyMatch = RegExp(r'Qty:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
        if (qtyMatch != null) parsedQty = qtyMatch.group(1)!.trim();
        final addrMatch = RegExp(r'Addr:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
        if (addrMatch != null) parsedAddr = addrMatch.group(1)!.trim();
        final notesMatch = RegExp(r'Notes:\s*([^|\]]+)', caseSensitive: false).firstMatch(msg);
        if (notesMatch != null) parsedNotes = notesMatch.group(1)!.trim();
      }

      final mappedType = mapNotificationType(row['notification_type']?.toString());
      final hasResCoords = (userRole == 'RESIDENT' || row['request_id'] != null) &&
          row['resident_lat'] != null &&
          row['resident_lon'] != null;
      final residentCoordinates = hasResCoords
          ? {
              'latitude': (row['resident_lat'] as num).toDouble(),
              'longitude': (row['resident_lon'] as num).toDouble(),
            }
          : null;

      Map<String, dynamic>? providerCoordinates;
      if (userRole == 'RESIDENT' &&
          (mappedType == 'provider_near' || mappedType == 'provider_arrived')) {
        final liveLat = (row['prov_live_lat'] as num?)?.toDouble();
        final liveLon = (row['prov_live_lon'] as num?)?.toDouble();
        final liveTs = row['prov_live_updated_at'] != null
            ? (DateTime.tryParse(row['prov_live_updated_at'].toString())
                    ?.millisecondsSinceEpoch ??
                0)
            : 0;
        final histLat = (row['prov_hist_lat'] as num?)?.toDouble();
        final histLon = (row['prov_hist_lon'] as num?)?.toDouble();
        final histTs = row['prov_hist_updated_at'] != null
            ? (DateTime.tryParse(row['prov_hist_updated_at'].toString())
                    ?.millisecondsSinceEpoch ??
                0)
            : 0;

        if (liveLat != null && liveLon != null && (histLat == null || liveTs >= histTs)) {
          providerCoordinates = {
            'latitude': liveLat,
            'longitude': liveLon,
            'updated_at': row['prov_live_updated_at']?.toString(),
          };
        } else if (histLat != null && histLon != null) {
          providerCoordinates = {
            'latitude': histLat,
            'longitude': histLon,
            'updated_at': row['prov_hist_updated_at']?.toString(),
          };
        }
      }

      int? distanceMeters;
      if (residentCoordinates != null && providerCoordinates != null) {
        distanceMeters = GeoHelper.calculateDistanceMeters(
          providerCoordinates['latitude'],
          providerCoordinates['longitude'],
          residentCoordinates['latitude'],
          residentCoordinates['longitude'],
        );
      } else if (msg.isNotEmpty &&
          (mappedType == 'provider_near' || mappedType == 'provider_left')) {
        final distMatch = RegExp(r'(\d+)\s*(?:m|meters)\b', caseSensitive: false).firstMatch(msg);
        if (distMatch != null) {
          distanceMeters = int.tryParse(distMatch.group(1)!);
        }
      }

      final isExtraReq = requestKind == 'Extra';
      final normalizedSelectedDates = isExtraReq
          ? ExtraDatesHelper.normalizeExtraDates(
              selectedDates,
              (row['request_status'] ?? 'Pending').toString(),
            )
          : selectedDates;
      final extraSummary = isExtraReq
          ? ExtraDatesHelper.computeExtraGroupSummary(
              normalizedSelectedDates.cast<Map<String, dynamic>>(),
            )
          : null;
      final effectiveRequestStatus = (isExtraReq &&
              row['notification_type'] == 'RequestPending' &&
              extraSummary != null &&
              (extraSummary['pending_count'] as int) > 0)
          ? 'Pending'
          : row['request_status'];

      final effectiveSenderId =
          row['sender_user_id'] ??
          (row['notification_type'] == 'RequestPending' ? row['request_resident_id'] : null);
      final ratingKey = (row['sender_user_id'] ?? row['request_resident_id']) as int?;
      final ratingInfo = ratingKey != null ? senderRatingsMap[ratingKey] : null;
      final serviceDateStr = JsonScheduleHelper.formatSqlDate(row['service_date']);

      int? daSecondsRemaining;
      if (row['da_attendance_status'] == 'Awaiting Resident' &&
          row['da_confirmation_deadline'] != null) {
        final dl = DateTime.tryParse(row['da_confirmation_deadline'].toString())?.toUtc();
        if (dl != null) {
          final diff = ((dl.millisecondsSinceEpoch - nowUtcMs) / 1000).floor();
          daSecondsRemaining = diff < 0 ? 0 : diff;
        }
      }

      return {
        'notification_id': row['notification_id'],
        'user_id': row['user_id'],
        'request_id': row['friend_request_id'] ?? row['request_id'],
        'friend_request_id': row['friend_request_id'],
        'notification_type': row['notification_type'],
        'type': mappedType,
        'title': row['title'] ?? '',
        'message': msg,
        'is_read': row['is_read'] == 1 || row['is_read'] == true,
        'resident_coordinates': residentCoordinates,
        'provider_coordinates': providerCoordinates,
        'distance_meters': distanceMeters,
        'created_at': _formatDisplayTimestamp(row['created_at']),
        'proposal_date': serviceDateStr,
        'service_date': serviceDateStr,
        'sender_user_id': effectiveSenderId,
        'sender_name': row['sender_user_name'] ??
            (row['notification_type'] == 'RequestPending'
                ? row['resident_user_name']
                : null),
        'sender_image': row['sender_user_image'] ??
            (row['notification_type'] == 'RequestPending'
                ? row['resident_user_image']
                : null),
        'sender_average_rating': ratingInfo?['average_rating'] ?? 0.0,
        'sender_total_ratings': ratingInfo?['total_ratings'] ?? 0,
        'provider_image': row['provider_user_image'],
        'resident_image': row['resident_user_image'],
        'proposed_provider_id': row['sender_user_id'],
        'proposed_provider_name': row['sender_user_name'],
        'proposed_provider_image': row['sender_user_image'],
        'service_name': row['service_name'],
        'quantity': parsedQty.isNotEmpty ? parsedQty : null,
        'delivery_days': parsedDaysStr.isNotEmpty ? parsedDaysStr : null,
        'delivery_address': parsedAddr.isNotEmpty ? parsedAddr : null,
        'notes': parsedNotes.isNotEmpty ? parsedNotes : null,
        'shift': shift.isNotEmpty ? shift : null,
        'request_status': effectiveRequestStatus,
        'request_kind': requestKind,
        'selected_dates': normalizedSelectedDates,
        'extra_group_status': extraSummary?['group_status'],
        'extra_counts': extraSummary != null
            ? {
                'total': extraSummary['total_count'],
                'pending': extraSummary['pending_count'],
                'accepted': extraSummary['accepted_count'],
                'rejected': extraSummary['rejected_count'],
              }
            : null,
        'extra_summary_lines': isExtraReq
            ? ExtraDatesHelper.buildExtraSummaryLines(
                normalizedSelectedDates.cast<Map<String, dynamic>>(),
              )
            : const [],
        'extra_details': extraDetails,
        'related_notification_id': row['related_notification_id'],
        'arrangement_status': row['arrangement_status'],
        'termination_id': row['term_id'],
        'termination_status': row['term_status'],
        'termination_reason': row['term_reason'],
        'termination_initiator_id': row['term_initiator_user_id'],
        'termination_initiator_role': row['term_initiator_role'],
        'termination_recipient_id': row['term_recipient_user_id'],
        'termination_recipient_role': row['term_recipient_role'],
        'is_termination_recipient':
            row['term_recipient_user_id'] != null && row['term_recipient_user_id'] == userId,
        'attendance_id': row['da_attendance_id'],
        'attendance_status': row['da_attendance_status'],
        'confirmation_deadline': row['da_confirmation_deadline']?.toString(),
        'seconds_remaining': daSecondsRemaining,
        'billable_quantity': (row['da_billable_quantity'] as num?)?.toDouble(),
        'unit_price': (row['da_unit_price'] as num?)?.toDouble(),
        'price_unit': row['da_price_unit'],
        'provider_confirmed': row['da_provider_confirmed'] == null
            ? null
            : (row['da_provider_confirmed'] == 1 || row['da_provider_confirmed'] == true),
        'provider_confirmed_at': row['da_provider_confirmed_at']?.toString(),
        'resident_confirmed': row['da_resident_confirmed'] == null
            ? null
            : (row['da_resident_confirmed'] == 1 || row['da_resident_confirmed'] == true),
        'resident_confirmed_at': row['da_resident_confirmed_at']?.toString(),
        'auto_confirmed_at': row['da_auto_confirmed_at']?.toString(),
        'dispute_reason': row['da_dispute_reason'],
        'termination_request_date': row['term_created_at'] != null
            ? _formatDisplayTimestamp(row['term_created_at'])
            : null,
        'termination_responded_at': row['term_responded_at']?.toString(),
      };
    }).toList();

    final unreadCount =
        formattedNotifications.where((n) => n['is_read'] != true).length;

    return LocalResponse(200, {
      'success': true,
      'message': 'Notifications retrieved successfully.',
      'role': userRole,
      'count': formattedNotifications.length,
      'unread_count': unreadCount,
      'notifications': formattedNotifications,
    });
  }

  static LocalResponse markRead(
    Database db, {
    required int notificationId,
    required Map<String, dynamic> body,
  }) {
    if (notificationId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'A valid numeric notificationId is required in URL.',
      });
    }

    final notifCheck = db.select(
      'SELECT notification_id, user_id, is_read FROM Notifications WHERE notification_id = ?;',
      [notificationId],
    );
    if (notifCheck.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Notification not found.',
      });
    }

    final notifRecord = notifCheck.first;
    final userId = int.tryParse((body['user_id'] ?? '').toString());
    if (userId != null && userId != notifRecord['user_id']) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'You are not authorized to update this notification.',
      });
    }

    db.execute(
      'UPDATE Notifications SET is_read = 1 WHERE notification_id = ?;',
      [notificationId],
    );

    final unreadRes = db.select(
      'SELECT COUNT(*) AS unread_count FROM Notifications WHERE user_id = ? AND (is_read = 0 OR is_read IS NULL);',
      [notifRecord['user_id']],
    );
    final unreadCount = ((unreadRes.first['unread_count'] as num?) ?? 0).toInt();

    return LocalResponse(200, {
      'success': true,
      'message': 'Notification marked as read successfully.',
      'notification_id': notificationId,
      'unread_count': unreadCount,
    });
  }

  static LocalResponse getUnreadCount(
    Database db, {
    required int userId,
    required Map<String, String> query,
  }) {
    if (userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'unread_count': 0,
        'message': 'Valid numeric userId is required.',
      });
    }

    final userCheck = db.select(
      'SELECT user_id, role FROM Users WHERE user_id = ?;',
      [userId],
    );
    if (userCheck.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'unread_count': 0,
        'message': 'User not found.',
      });
    }

    final userRole = (userCheck.first['role'] ?? '').toString().trim().toUpperCase();
    final requestedRole = (query['role'] ?? '').trim().toUpperCase();
    if (requestedRole.isNotEmpty && userRole.isNotEmpty && requestedRole != userRole) {
      return const LocalResponse(403, {
        'success': false,
        'unread_count': 0,
        'message': 'User role mismatch for unread notifications.',
      });
    }

    final result = db.select(
      'SELECT COUNT(*) AS unread_count FROM Notifications WHERE user_id = ? AND (is_read = 0 OR is_read IS NULL);',
      [userId],
    );
    final unreadCount = ((result.first['unread_count'] as num?) ?? 0).toInt();

    return LocalResponse(200, {
      'success': true,
      'user_id': userId,
      'role': userRole,
      'unread_count': unreadCount,
    });
  }
}
