import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../features/attendance_tracking_feature.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class ProviderVisitsHandler {
  static int _resolveProviderUserId(Database db, int idOrProviderId) {
    final sp = db.select(
      'SELECT user_id FROM ServiceProviders WHERE provider_id = ? LIMIT 1;',
      [idOrProviderId],
    );
    if (sp.isNotEmpty) return sp.first['user_id'] as int;
    return idOrProviderId;
  }

  static Set<int> _getProviderOfferingIds(Database db, int providerUserId) {
    final rows = db.select(
      'SELECT provider_id FROM ServiceProviders WHERE user_id = ?;',
      [providerUserId],
    );
    return {
      providerUserId,
      ...rows.map((r) => r['provider_id'] as int),
    };
  }

  static List<Map<String, dynamic>> _buildVisitsForDate(
    Database db, {
    required int providerUserId,
    required String targetDateStr,
  }) {
    final offeringIds = _getProviderOfferingIds(db, providerUserId);
    final rows = db.select(
      '''
      SELECT
        sr.request_id,
        sr.resident_id,
        sr.provider_id,
        sr.sub_service_id,
        sr.status AS request_status,
        substr(sr.start_date, 1, 10) AS start_date,
        sr.selected_days,
        sr.service_price,
        sr.price_unit,
        u_res.user_name AS resident_name,
        u_res.contact_no AS resident_phone,
        a_res.area AS resident_address,
        a_res.latitude AS resident_lat,
        a_res.longitude AS resident_lon,
        u_res.user_image AS resident_image,
        s.name AS sub_service_name,
        s.service_name,
        s.unit,
        sp.provider_id AS sp_provider_id,
        sp.user_id AS sp_user_id,
        sp.unit_price AS sp_unit_price
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
    );

    final dayName = ExtraDatesHelper.getDayNameFromYmd(targetDateStr);
    final visits = <Map<String, dynamic>>[];

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw);
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
      final srProviderId = row['provider_id'] as int?;
      final spUserId = row['sp_user_id'] as int?;

      final isOriginal = (spUserId == providerUserId) ||
          (srProviderId != null && offeringIds.contains(srProviderId));

      final visitStatuses = parsed['visit_statuses'] is Map
          ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
          : <String, dynamic>{};
      final v = visitStatuses[targetDateStr] is Map
          ? Map<String, dynamic>.from(visitStatuses[targetDateStr] as Map)
          : null;

      bool isAssignedAlt = false;
      if (v != null) {
        final altUserId = int.tryParse(
          (v['actual_provider_id'] ?? v['alternative_user_id'] ?? '').toString(),
        );
        if (altUserId != null && offeringIds.contains(altUserId)) {
          if (v['status'] != 'Alternative Proposed' &&
              v['status'] != 'Alternative Rejected') {
            isAssignedAlt = true;
          }
        }
      }

      if (!isOriginal && !isAssignedAlt) continue;
      final altInfo = AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
        parsed,
        targetDateStr,
        row['resident_id'] as int?,
        spUserId,
      );
      if (isOriginal &&
          !isAssignedAlt &&
          altInfo.isProviderSubstituted &&
          altInfo.alternateProviderUserId != providerUserId) {
        continue;
      }

      final startDate = JsonScheduleHelper.formatSqlDate(row['start_date']);
      if (startDate != null && startDate.compareTo(targetDateStr) > 0) continue;

      final cancelled = parsed['cancelled_dates'];
      if (cancelled is List && cancelled.contains(targetDateStr)) continue;

      if (JsonScheduleHelper.shouldSkipDeliveryForLifecycle(parsed, targetDateStr, v)) {
        continue;
      }

      if (OneTimeSubscriptionHelper.isOneTimeSubscription(parsed)) {
        final oneTimeDate =
            OneTimeSubscriptionHelper.getOneTimeScheduledDate(parsed, startDate);
        if (oneTimeDate != null && oneTimeDate != targetDateStr) continue;
      }

      // Check scheduled match for targetDateStr
      var matchedShifts = <Map<String, dynamic>>[];
      dynamic dayQuantity;
      var scheduledForDate = false;

      if ((parsed['request_kind'] ?? '').toString() == 'Extra' &&
          parsed['selected_dates'] is List) {
        final normalizedExtras = ExtraDatesHelper.normalizeExtraDates(
          parsed['selected_dates'],
          row['request_status']?.toString() ?? 'Pending',
        );
        final ed = normalizedExtras.where((e) => e['date'] == targetDateStr).firstOrNull;
        if (ed != null) {
          scheduledForDate = true;
          dayQuantity = ed['quantity'];
          if (ed['shifts'] is List) {
            matchedShifts = (ed['shifts'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          }
        }
      } else if (parsed['days'] is List) {
        for (final d in parsed['days'] as List) {
          if (d is Map &&
              (d['day_title'] ?? d['day'] ?? '').toString().trim().toLowerCase() ==
                  dayName.toLowerCase()) {
            scheduledForDate = true;
            dayQuantity = d['quantity'];
            if (d['shifts'] is List) {
              matchedShifts = (d['shifts'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList();
            }
            break;
          }
        }
      }

      if (!scheduledForDate && !isAssignedAlt) continue;

      final attRows = db.select(
        '''
        SELECT attendance_id, attendance_status, provider_confirmed_at, resident_confirmed_at,
               confirmation_deadline, dispute_reason, payment_id
        FROM DeliveryAttendances
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        LIMIT 1;
        ''',
        [row['request_id'], targetDateStr],
      );
      final att = attRows.isNotEmpty ? Map<String, dynamic>.from(attRows.first) : null;

      visits.add({
        'request_id': row['request_id'],
        'resident_id': row['resident_id'],
        'provider_id': row['provider_id'],
        'sub_service_id': row['sub_service_id'],
        'resident_name': row['resident_name'],
        'resident_phone': row['resident_phone'],
        'resident_address': row['resident_address'],
        'resident_latitude': row['resident_lat'],
        'resident_longitude': row['resident_lon'],
        'resident_image': row['resident_image'],
        'sub_service_name': row['sub_service_name'],
        'service_name': row['service_name'],
        'unit': row['unit'],
        'service_price': row['service_price'] ?? row['sp_unit_price'],
        'price_unit': row['price_unit'] ?? row['unit'],
        'delivery_date': targetDateStr,
        'day_title': dayName,
        'quantity': dayQuantity ?? 1,
        'shifts': matchedShifts,
        'visit_status': v?['status'] ?? 'Scheduled',
        'status': v?['status'] ?? 'Scheduled',
        'attendance_status': att?['attendance_status'] ?? v?['attendance_status'],
        'attendance_id': att?['attendance_id'],
        'arrived_at': v?['arrived_at'],
        'is_alternative': isAssignedAlt,
        'alternative_info': v != null &&
                (v['proposed_provider_id'] != null ||
                    v['alternative_user_id'] != null ||
                    v['actual_provider_id'] != null)
            ? {
                'status': v['status'],
                'proposed_provider_id': v['proposed_provider_id'],
                'alternative_user_id': v['alternative_user_id'],
                'actual_provider_id': v['actual_provider_id'],
              }
            : null,
      });
    }

    return visits;
  }

  static LocalResponse getTodayVisits(
    Database db, {
    int? pathUserId,
    Map<String, String> query = const {},
  }) {
    final rawId = pathUserId ??
        int.tryParse(query['user_id'] ?? query['provider_id'] ?? '');
    if (rawId == null || rawId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user_id is required',
      });
    }
    final providerUserId = _resolveProviderUserId(db, rawId);
    final dateStr = JsonScheduleHelper.formatSqlDate(query['date']) ??
        AppClockHelper.getAppDateStr(db);

    final visits = _buildVisitsForDate(
      db,
      providerUserId: providerUserId,
      targetDateStr: dateStr,
    );

    return LocalResponse(200, {
      'success': true,
      'date': dateStr,
      'visits': visits,
    });
  }

  static LocalResponse getWeeklyVisits(
    Database db, {
    int? pathUserId,
    Map<String, String> query = const {},
  }) {
    final rawId = pathUserId ??
        int.tryParse(query['user_id'] ?? query['provider_id'] ?? '');
    if (rawId == null || rawId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider user_id is required',
      });
    }
    final providerUserId = _resolveProviderUserId(db, rawId);
    final startStr = JsonScheduleHelper.formatSqlDate(query['start_date']) ??
        AppClockHelper.getAppDateStr(db);
    final startDt = DateTime.tryParse(startStr) ?? AppClockHelper.getAppNow(db);

    final days = <Map<String, dynamic>>[];
    final allVisits = <Map<String, dynamic>>[];

    for (var i = 0; i < 7; i++) {
      final d = startDt.add(Duration(days: i));
      final dStr =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final dayVisits = _buildVisitsForDate(
        db,
        providerUserId: providerUserId,
        targetDateStr: dStr,
      );
      days.add({
        'date': dStr,
        'day_title': ExtraDatesHelper.getDayNameFromYmd(dStr),
        'visits': dayVisits,
      });
      allVisits.addAll(dayVisits);
    }

    return LocalResponse(200, {
      'success': true,
      'start_date': startStr,
      'days': days,
      'visits': allVisits,
    });
  }

  static LocalResponse updateVisitStatus(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final status = (body['status'] ?? '').toString().trim();
    if (status.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'status is required',
      });
    }

    final providerUserId = int.tryParse(
      (body['provider_user_id'] ?? body['user_id'] ?? body['provider_id'] ?? '')
          .toString(),
    );

    if (status.toLowerCase() == 'completed' && providerUserId != null && providerUserId > 0) {
      final result = AttendanceService.markProviderCompleted(
        db,
        requestId: requestId,
        deliveryDate: cleanDate,
        providerUserId: _resolveProviderUserId(db, providerUserId),
        reason: body['reason']?.toString(),
        deadlineSeconds: int.tryParse((body['deadline_seconds'] ?? '').toString()),
      );
      if (result['ok'] != true) {
        return LocalResponse(
          (result['statusCode'] as int?) ?? 400,
          {'success': false, 'message': result['message'] ?? 'Failed to complete delivery'},
        );
      }
      return LocalResponse(200, {
        'success': true,
        'message': result['message'] ?? 'Delivery marked completed',
        'attendance': result['attendance'],
        'status': 'Completed',
      });
    }

    final reqRows = db.select(
      'SELECT request_id, resident_id, provider_id, selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = status;
    current['updated_at'] = nowIso;
    if (body['reason'] != null) {
      current['reason'] = body['reason'].toString();
    }
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    db.execute(
      'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
      [jsonEncode(parsed), requestId],
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Visit status updated to $status',
      'status': status,
      'date': cleanDate,
    });
  }

  static LocalResponse markVisitArrived(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days,
             s.name AS sub_service_name,
             u_prov.user_id AS provider_user_id, u_prov.user_name AS provider_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = 'Arrived';
    current['arrived_at'] = nowIso;
    current['updated_at'] = nowIso;
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, 'ServiceArrived', ?, ?, 0, ?, ?, ?);
        ''',
        [
          row['resident_id'],
          requestId,
          'Provider Arrived (${row['sub_service_name']})',
          '${row['provider_name']} has arrived for your ${row['sub_service_name']} delivery on $cleanDate.',
          nowIso,
          cleanDate,
          body['provider_user_id'] ?? row['provider_user_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Arrival recorded and resident notified',
      'arrived_at': nowIso,
    });
  }

  static LocalResponse getVisitMessages(
    Database db, {
    required int requestId,
    required String dateStr,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final rows = db.select(
      '''
      SELECT vm.message_id, vm.request_id, vm.sender_id AS sender_user_id,
             vm.receiver_id AS recipient_user_id, vm.message_text AS message, vm.created_at,
             substr(vm.service_date, 1, 10) AS service_date,
             u.user_name AS sender_name, u.role AS sender_role
      FROM VisitMessages vm
      LEFT JOIN Users u ON vm.sender_id = u.user_id
      WHERE vm.request_id = ? AND substr(vm.service_date, 1, 10) = ?
      ORDER BY vm.message_id ASC;
      ''',
      [requestId, cleanDate],
    );

    return LocalResponse(200, {
      'success': true,
      'messages': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  static LocalResponse sendVisitMessage(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    final senderId = int.tryParse((body['sender_user_id'] ?? body['user_id'] ?? '').toString());
    final message = (body['message'] ?? body['message_text'] ?? '').toString().trim();

    if (requestId <= 0 || cleanDate == null || senderId == null || message.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId, date, sender_user_id, and message are required',
      });
    }

    final reqRows = db.select(
      '''
      SELECT sr.resident_id, sp.user_id AS provider_user_id
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final recipientId = (senderId == row['resident_id'])
        ? row['provider_user_id'] as int
        : row['resident_id'] as int;
    final nowIso = AppClockHelper.getAppNowIso(db);

    final ins = db.select(
      '''
      INSERT INTO VisitMessages (
        request_id, service_date, sender_id, receiver_id, message_text, created_at
      ) VALUES (?, ?, ?, ?, ?, ?)
      RETURNING message_id, request_id, sender_id AS sender_user_id, receiver_id AS recipient_user_id, message_text AS message, created_at, service_date;
      ''',
      [requestId, cleanDate, senderId, recipientId, message, nowIso],
    );

    return LocalResponse(201, {
      'success': true,
      'message': Map<String, dynamic>.from(ins.first),
    });
  }

  static LocalResponse getAlternativeRequestsForProvider(
    Database db,
    int providerIdOrUserId,
  ) {
    final providerUserId = _resolveProviderUserId(db, providerIdOrUserId);
    final rows = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.sub_service_id, sr.selected_days,
        u_res.user_name AS resident_name, a_res.area AS resident_address,
        u_orig.user_id AS original_provider_user_id, u_orig.user_name AS original_provider_name,
        s.name AS sub_service_name, s.service_name
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_orig ON sp.user_id = u_orig.user_id
      WHERE UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE');
      ''',
    );

    final requests = <Map<String, dynamic>>[];
    for (final r in rows) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(r['selected_days']);
      final visitStatuses = parsed['visit_statuses'];
      if (visitStatuses is! Map) continue;
      for (final entry in visitStatuses.entries) {
        if (entry.value is! Map) continue;
        final v = entry.value as Map;
        final proposed = int.tryParse((v['proposed_provider_id'] ?? '').toString());
        final altUser = int.tryParse((v['alternative_user_id'] ?? '').toString());
        if (proposed == providerUserId || altUser == providerUserId) {
          requests.add({
            'request_id': r['request_id'],
            'date': entry.key,
            'status': v['status'],
            'resident_id': r['resident_id'],
            'resident_name': r['resident_name'],
            'resident_address': r['resident_address'],
            'original_provider_user_id': r['original_provider_user_id'],
            'original_provider_name': r['original_provider_name'],
            'sub_service_name': r['sub_service_name'],
            'service_name': r['service_name'],
            'reason': v['alternative_reason'],
          });
        }
      }
    }

    return LocalResponse(200, {
      'success': true,
      'requests': requests,
    });
  }

  static LocalResponse getEligibleAlternativeProviders(
    Database db, {
    required int requestId,
    Map<String, String> query = const {},
  }) {
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.sub_service_id, sr.resident_id,
             sp.user_id AS current_provider_user_id,
             a_res.latitude AS res_lat, a_res.longitude AS res_lon
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }
    final req = reqRows.first;
    final subServiceId = req['sub_service_id'] as int;
    final currentProvUserId = req['current_provider_user_id'] as int;
    final resLat = (req['res_lat'] as num?)?.toDouble();
    final resLon = (req['res_lon'] as num?)?.toDouble();

    final candidates = db.select(
      '''
      SELECT sp.provider_id, sp.user_id, sp.unit_price,
             u.user_name, u.contact_no AS phone_num, a.area AS address, a.latitude, a.longitude, u.user_image
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE sp.subservice_id = ?
        AND sp.is_active = 1
        AND sp.user_id != ?
        AND LOWER(u.role) = 'provider';
      ''',
      [subServiceId, currentProvUserId],
    );

    final providers = candidates.map((c) {
      final pLat = (c['latitude'] as num?)?.toDouble();
      final pLon = (c['longitude'] as num?)?.toDouble();
      final dist = GeoHelper.calculateDistanceKm(resLat, resLon, pLat, pLon);
      return {
        'provider_id': c['provider_id'],
        'user_id': c['user_id'],
        'user_name': c['user_name'],
        'phone_num': c['phone_num'],
        'address': c['address'],
        'unit_price': c['unit_price'],
        'user_image': c['user_image'],
        'distance_km': dist != null ? double.parse(dist.toStringAsFixed(2)) : null,
      };
    }).toList();

    providers.sort((a, b) {
      final da = a['distance_km'] as double?;
      final db = b['distance_km'] as double?;
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    });

    return LocalResponse(200, {
      'success': true,
      'providers': providers,
    });
  }

  static LocalResponse proposeAlternativeProvider(
    Database db, {
    required int requestId,
    required Map<String, dynamic> body,
  }) {
    final dateStr = JsonScheduleHelper.formatSqlDate(body['date'] ?? body['delivery_date']);
    final altIdRaw = int.tryParse(
      (body['alternative_provider_id'] ?? body['proposed_provider_id'] ?? body['provider_user_id'] ?? '')
          .toString(),
    );
    if (requestId <= 0 || dateStr == null || altIdRaw == null || altIdRaw <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'requestId, date, and alternative_provider_id are required',
      });
    }

    final altUserId = _resolveProviderUserId(db, altIdRaw);
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days, s.name AS sub_service_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[dateStr] is Map
        ? Map<String, dynamic>.from(visitStatuses[dateStr] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    current['status'] = 'Alternative Proposed';
    current['proposed_provider_id'] = altUserId;
    current['alternative_reason'] = body['reason']?.toString();
    current['updated_at'] = nowIso;
    visitStatuses[dateStr] = current;
    parsed['visit_statuses'] = visitStatuses;

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date
        ) VALUES (?, ?, 'AlternativeProposed', ?, ?, 0, ?, ?);
        ''',
        [
          altUserId,
          requestId,
          'Alternative Delivery Request',
          'You have been requested as an alternative provider for ${row['sub_service_name']} on $dateStr.',
          nowIso,
          dateStr,
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Alternative provider proposed successfully',
      'date': dateStr,
      'proposed_provider_id': altUserId,
    });
  }

  static LocalResponse respondToAlternative(
    Database db, {
    required int requestId,
    required String dateStr,
    required Map<String, dynamic> body,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    final action = (body['action'] ?? body['decision'] ?? '').toString().trim().toLowerCase();
    if (requestId <= 0 ||
        cleanDate == null ||
        (action != 'accept' && action != 'reject' && action != 'accepted' && action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId, date, and action (accept/reject) are required',
      });
    }

    final isAccept = action == 'accept' || action == 'accepted';
    final reqRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.selected_days,
             sp.user_id AS original_provider_user_id,
             s.name AS sub_service_name
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final row = reqRows.first;
    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    final nowIso = AppClockHelper.getAppNowIso(db);
    final altId = current['proposed_provider_id'] ?? current['alternative_user_id'];
    current['status'] = isAccept ? 'Alternative Accepted' : 'Alternative Rejected';
    if (isAccept && altId != null) {
      current['alternative_user_id'] = altId;
      current['actual_provider_id'] = altId;
    }
    current['updated_at'] = nowIso;
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), requestId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?);
        ''',
        [
          row['original_provider_user_id'],
          requestId,
          isAccept ? 'AlternativeAccepted' : 'AlternativeRejected',
          isAccept ? 'Alternative Request Accepted' : 'Alternative Request Rejected',
          isAccept
              ? 'Alternative provider accepted ${row['sub_service_name']} delivery for $cleanDate.'
              : 'Alternative provider declined ${row['sub_service_name']} delivery for $cleanDate.',
          nowIso,
          cleanDate,
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'message': isAccept
          ? 'Alternative request accepted'
          : 'Alternative request rejected',
      'status': current['status'],
    });
  }

  static LocalResponse cancelAlternative(
    Database db, {
    required int requestId,
    required String dateStr,
  }) {
    final cleanDate = JsonScheduleHelper.formatSqlDate(dateStr);
    if (requestId <= 0 || cleanDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and date are required',
      });
    }

    final reqRows = db.select(
      'SELECT request_id, selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
      [requestId],
    );
    if (reqRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found',
      });
    }

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(reqRows.first['selected_days']);
    final visitStatuses = parsed['visit_statuses'] is Map
        ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
        : <String, dynamic>{};
    final current = visitStatuses[cleanDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[cleanDate] as Map)
        : <String, dynamic>{};

    current.remove('proposed_provider_id');
    current.remove('alternative_user_id');
    current.remove('actual_provider_id');
    current['status'] = 'Scheduled';
    current['updated_at'] = AppClockHelper.getAppNowIso(db);
    visitStatuses[cleanDate] = current;
    parsed['visit_statuses'] = visitStatuses;

    db.execute(
      'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
      [jsonEncode(parsed), requestId],
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Alternative assignment cancelled',
    });
  }
}
