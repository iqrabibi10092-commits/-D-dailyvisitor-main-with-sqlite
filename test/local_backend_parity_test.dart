import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/services/api_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Database db;
  final router = LocalBackendRouter.instance;

  Future<Map<String, dynamic>> callApi(
    String method,
    String endpoint, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Map<String, dynamic>? body,
  }) async {
    final res = await router.dispatchWithDb(
      db,
      method,
      endpoint,
      queryParameters: query,
      headers: headers,
      body: body,
    );
    if (res.statusCode >= 500) {
      // ignore: avoid_print
      print('500 on $method $endpoint -> ${res.body}');
    }
    return {
      'status': res.statusCode,
      'headers': res.headers,
      'body': res.body,
    };
  }

  setUp(() {
    LocalMediaHelper.setCustomRootDirForTest(Directory.systemTemp.path);
    db = LocalDatabaseManager.instance.openInMemory();
  });

  tearDown(() {
    LocalDatabaseManager.instance.close();
  });

  test('Full end-to-end Node.js parity across all Daily Visitor modules', () async {
    // 1. Catalog seeded
    final catRes = await callApi('GET', '/api/resident/services');
    expect(catRes['status'], 200);
    final catBody = catRes['body'] as Map<String, dynamic>;
    final servicesList = catBody['services'] as List;
    expect(servicesList.isNotEmpty, true);
    final firstSvc = servicesList.first as Map;
    final subServiceId = (firstSvc['id'] ?? firstSvc['sub_service_id']) as int;

    // 2. Signup Provider & Resident
    final provSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Ali Milkman',
      'email': 'ali@example.com',
      'password': 'password123',
      'phone_num': '03001234567',
      'role': 'Provider',
      'address': 'Lahore Block A',
      'latitude': '31.5204',
      'longitude': '74.3587',
    });
    expect(provSignup['status'], 201);
    final provUserId = ((provSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    final resSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Sara Resident',
      'email': 'sara@example.com',
      'password': 'password123',
      'phone_num': '03007654321',
      'role': 'Resident',
      'address': 'Lahore House 12',
      'latitude': '31.5210',
      'longitude': '74.3590',
    });
    expect(resSignup['status'], 201);
    final resUserId = ((resSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    // Login check
    final loginRes = await callApi('POST', '/api/auth/login', body: {
      'email': 'sara@example.com',
      'password': 'password123',
    });
    expect(loginRes['status'], 200);
    expect(((loginRes['body'] as Map)['user'] as Map)['user_id'], resUserId);

    // 3. App Clock set & header propagation
    final setClock = await callApi(
      'PUT',
      '/api/settings/app-datetime',
      headers: {'x-user-id': provUserId.toString()},
      body: {'app_datetime': '2026-04-13T07:30:00'}, // Monday
    );
    expect(setClock['status'], 200);
    expect((setClock['headers'] as Map)['x-app-datetime'].toString(), startsWith('2026-04-13T07:30:00'));

    // 4. Provider shifts & overlap rejection
    final overlapShift = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
        {'title': 'Afternoon', 'from_time': '09:30', 'to_time': '13:00'},
      ],
    });
    expect(overlapShift['status'], 400);

    final saveShifts = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
        {'title': 'Evening', 'from_time': '17:00', 'to_time': '21:00'},
      ],
    });
    expect(saveShifts['status'], 200);
    final shifts = (saveShifts['body'] as Map)['shifts'] as List;
    expect(shifts.length, 2);
    final morningShiftId = (shifts.first as Map)['shift_id'] as int;
    final eveningShiftId = (shifts.last as Map)['shift_id'] as int;

    // Update shift times using ONLY shift_id + from_time + to_time (like provider_shift_settings.dart)
    final updateByIdOnly = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'shift_id': morningShiftId, 'from_time': '05:30', 'to_time': '09:30'},
        {'shift_id': eveningShiftId, 'from_time': '17:30', 'to_time': '21:30'},
      ],
    });
    expect(updateByIdOnly['status'], 200);
    final updatedShifts = (updateByIdOnly['body'] as Map)['shifts'] as List;
    expect((updatedShifts.first as Map)['from_time'], '05:30');
    expect((updatedShifts.last as Map)['from_time'], '17:30');

    // 5. Provider add service + deactivate/reactivate
    final addSvc = await callApi('POST', '/api/provider/service', body: {
      'user_id': provUserId,
      'sub_service_id': subServiceId,
      'unit_price': 220,
      'schedule': [
        {
          'day_title': 'Monday',
          'shifts': [
            {'shift_id': morningShiftId}
          ],
        },
        {
          'day_title': 'Tuesday',
          'shifts': [
            {'shift_id': morningShiftId}
          ],
        },
      ],
    });
    expect(addSvc['status'], 201);
    final providerOfferingId = (addSvc['body'] as Map)['provider_id'] as int;

    final deact = await callApi('PATCH', '/api/provider/service/$providerOfferingId/deactivate');
    expect(deact['status'], 200);
    expect((deact['body'] as Map)['is_active'], false);

    final react = await callApi('PATCH', '/api/provider/service/$providerOfferingId/reactivate');
    expect(react['status'], 200);
    expect((react['body'] as Map)['is_active'], true);

    // 6. Resident searches providers & creates subscription request
    final searchRes = await callApi('POST', '/api/resident/providers/search', body: {
      'resident_id': resUserId,
      'subservice_id': subServiceId,
    });
    expect(searchRes['status'], 200);
    final foundProviders = (searchRes['body'] as Map)['providers'] as List;
    expect(foundProviders.isNotEmpty, true);
    final foundSchedule = (foundProviders.first as Map)['schedule'] as List;
    expect(foundSchedule.isNotEmpty, true);

    final reqCreate = await callApi('POST', '/api/resident/requests', body: {
      'resident_id': resUserId,
      'provider_id': providerOfferingId,
      'sub_service_id': subServiceId,
      'start_date': '2026-04-13',
      'service_type': 'Monthly',
      'schedule': [
        {
          'day_title': 'Monday',
          'quantity': 2,
          'shifts': [
            {'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}
          ],
        },
        {
          'day_title': 'Tuesday',
          'quantity': 2,
          'shifts': [
            {'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}
          ],
        },
      ],
    });
    expect(reqCreate['status'], 201);
    final requestId = (reqCreate['body'] as Map)['request_id'] as int;

    // Provider accepts request
    final acceptRes = await callApi('POST', '/api/provider-requests/$requestId/accept', body: {
      'provider_user_id': provUserId,
    });
    expect(acceptRes['status'], 200);

    // Resident sees it in My Services
    final mySvcs = await callApi('GET', '/api/resident/my-services/$resUserId');
    expect(mySvcs['status'], 200);
    expect(((mySvcs['body'] as Map)['services'] as List).isNotEmpty, true);

    // 7. Provider Today Visits, Arrival, Chat
    final todayVisits = await callApi('GET', '/api/provider-visits/today/$provUserId');
    expect(todayVisits['status'], 200);
    expect(((todayVisits['body'] as Map)['visits'] as List).isNotEmpty, true);

    final arriveRes = await callApi(
      'POST',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/arrive',
      body: {'provider_user_id': provUserId},
    );
    expect(arriveRes['status'], 200);

    final msgPost = await callApi(
      'POST',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/messages',
      body: {'sender_user_id': provUserId, 'message': 'At your gate!'},
    );
    expect(msgPost['status'], 201);

    final msgGet = await callApi(
      'GET',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/messages',
    );
    expect(msgGet['status'], 200);
    expect(((msgGet['body'] as Map)['messages'] as List).length, 1);

    // 8. Attendance completion & confirmation + Payment generation
    final provComplete = await callApi('POST', '/api/attendance/provider-complete', body: {
      'request_id': requestId,
      'delivery_date': '2026-04-13',
      'provider_user_id': provUserId,
    });
    expect(provComplete['status'], 200);
    final attId = ((provComplete['body'] as Map)['attendance'] as Map)['attendance_id'] as int;

    final resConfirm = await callApi('POST', '/api/attendance/resident-confirm', body: {
      'request_id': requestId,
      'delivery_date': '2026-04-13',
      'resident_user_id': resUserId,
      'delivered': true,
    });
    expect(resConfirm['status'], 200);

    final resPayments = await callApi('GET', '/api/payments/resident/$resUserId');
    expect(resPayments['status'], 200);
    final payments = (resPayments['body'] as Map)['payments'] as List;
    expect(payments.isNotEmpty, true);
    expect((payments.first as Map)['amount'], 440.0); // 2 * 220

    // 9. Two-way rating
    final rateRes = await callApi(
      'POST',
      '/api/ratings',
      headers: {'x-user-id': resUserId.toString()},
      body: {'attendance_id': attId, 'stars': 5, 'comment': 'Fresh and on time!'},
    );
    expect(rateRes['status'], 201);

    final repRes = await callApi('GET', '/api/ratings/user/$provUserId');
    expect(repRes['status'], 200);
    expect(((repRes['body'] as Map)['reputation'] as Map)['average_rating'], 5.0);

    // 10. Friends & service sharing
    final friendSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Hina Neighbor',
      'email': 'hina@example.com',
      'password': 'password123',
      'phone_num': '03009998877',
      'role': 'Resident',
      'address': 'Lahore House 14',
      'latitude': '31.5212',
      'longitude': '74.3591',
    });
    expect(friendSignup['status'], 201);
    final friendUserId = ((friendSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    final frReq = await callApi('POST', '/api/friends/request', body: {
      'user_id': resUserId,
      'friend_user_id': friendUserId,
    });
    expect(frReq['status'], 201);
    final friendId = (frReq['body'] as Map)['friend_id'] as int;

    final frResp = await callApi('POST', '/api/friends/respond', body: {
      'friend_id': friendId,
      'action': 'accept',
    });
    expect(frResp['status'], 200);

    final shareRes = await callApi('POST', '/api/friends/share-service', body: {
      'request_id': requestId,
      'owner_user_id': resUserId,
      'helper_friend_id': friendUserId,
      'service_date': '2026-04-14',
    });
    expect(shareRes['status'], 201);
    final arrangementId = (shareRes['body'] as Map)['arrangement_id'] as int;

    final shareResp = await callApi('POST', '/api/friends/respond-service', body: {
      'arrangement_id': arrangementId,
      'action': 'accept',
    });
    expect(shareResp['status'], 200);

    final arrReceived = await callApi('POST', '/api/friends/arrangement/$arrangementId/received');
    expect(arrReceived['status'], 200);

    // 11. Payments mark Paid & Attendance Calendar
    final paymentId = (payments.first as Map)['payment_id'] as int;
    final markPaid = await callApi('PUT', '/api/payments/$paymentId/status', body: {
      'status': 'Paid',
      'payment_method': 'Cash',
    });
    expect(markPaid['status'], 200);

    final calRes = await callApi(
      'GET',
      '/api/attendance/calendar',
      headers: {'x-user-id': resUserId.toString()},
      query: {'request_id': requestId.toString(), 'month': '2026-04'},
    );
    expect(calRes['status'], 200);

    // 12. Temporary Pause & Resume
    final pauseRes = await callApi(
      'POST',
      '/api/temporary-pause/resident/pause',
      headers: {'x-user-id': resUserId.toString()},
      body: {
        'user_id': resUserId,
        'request_id': requestId,
        'from_date': '2026-04-20',
        'to_date': '2026-04-22',
        'reason': 'Out of station',
      },
    );
    expect(pauseRes['status'], 201);

    // 13. Notifications fetch & mark read
    final notifRes = await callApi('GET', '/api/notifications/user/$resUserId');
    expect(notifRes['status'], 200);
    final notifsList = (notifRes['body'] as Map)['notifications'] as List;
    expect(notifsList.isNotEmpty, true);
    final firstNotifId = (notifsList.first as Map)['notification_id'] as int;
    final markRead = await callApi('POST', '/api/notifications/$firstNotifId/read', body: {
      'user_id': resUserId,
    });
    expect(markRead['status'], 200);

    // 14. Subscription Termination Request, Approve & Monthly History
    final termReq = await callApi(
      'POST',
      '/api/subscriptions/$requestId/terminate-request',
      headers: {'x-user-id': resUserId.toString()},
      body: {
        'user_id': resUserId,
        'reason': 'Moving to another sector',
        'comment': 'Thank you for the service',
      },
    );
    expect(termReq['status'], 201);
    final termBody = termReq['body'] as Map;
    final termId = (termBody['termination_id'] ??
        (termBody['termination_request'] as Map?)?['termination_id'] ??
        (termBody['termination'] as Map?)?['termination_id']) as int;

    final termResp = await callApi(
      'POST',
      '/api/subscriptions/termination-requests/$termId/respond',
      headers: {'x-user-id': provUserId.toString()},
      body: {'user_id': provUserId, 'action': 'approve'},
    );
    expect(termResp['status'], 200);

    final termHist = await callApi(
      'GET',
      '/api/subscriptions/$requestId/monthly-history',
      headers: {'x-user-id': resUserId.toString()},
      query: {'month': '2026-04'},
    );
    expect(termHist['status'], 200);

    // 15. Backup & Restore + SQLite Integrity & Foreign Key Check
    final backupJsonStr = LocalDatabaseManager.instance.exportBackupJson();
    expect(backupJsonStr.contains('daily_visitor_sqlite_backup'), true);
    final restoredDb = LocalDatabaseManager.instance.openInMemory();
    LocalDatabaseManager.instance.restoreBackupJson(backupJsonStr);
    expect(restoredDb.select('PRAGMA integrity_check;').first.values.first, 'ok');
    expect(restoredDb.select('PRAGMA foreign_key_check;').isEmpty, true);
    final tablesCount = restoredDb
        .select("SELECT COUNT(*) AS c FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';")
        .first['c'] as int;
    expect(tablesCount, 23);
    final userCount = (restoredDb.select('SELECT COUNT(*) AS c FROM Users;').first['c'] as num).toInt();
    final reqCount = (restoredDb.select('SELECT COUNT(*) AS c FROM ServiceRequests;').first['c'] as num).toInt();
    final attCount = (restoredDb.select('SELECT COUNT(*) AS c FROM DeliveryAttendances;').first['c'] as num).toInt();
    final payCount = (restoredDb.select('SELECT COUNT(*) AS c FROM Payments;').first['c'] as num).toInt();
    expect(userCount >= 3, true);
    expect(reqCount >= 1, true);
    expect(attCount >= 1, true);
    expect(payCount >= 1, true);
  });

  test('Disk persistence across restart, file backup/restore, and ApiService offline flow', () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_persistence_test_');
    try {
      final dbPath = p.join(tempDir.path, 'daily_visitor.db');
      final backupPath = p.join(tempDir.path, 'backup.json');
      LocalMediaHelper.setCustomRootDirForTest(tempDir.path);

      // 1. Open persistent DB on disk and run real workflow via ApiService
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final cat = await ApiService.get('/api/resident/services') as Map<String, dynamic>;
      final catServices = (cat['services'] as List).cast<Map>();
      final subServiceId = catServices.first['id'] as int;

      final prov = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Persist Provider',
        'email': 'persist_prov@example.com',
        'password': 'secret',
        'phone_num': '03001112233',
        'role': 'Provider',
        'address': 'Sector G-11',
        'latitude': '33.6689',
        'longitude': '72.9985',
      }) as Map<String, dynamic>;
      final provId = (prov['user'] as Map)['user_id'] as int;

      final res = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Persist Resident',
        'email': 'persist_res@example.com',
        'password': 'secret',
        'phone_num': '03004445566',
        'role': 'Resident',
        'address': 'Street 4 G-11',
        'latitude': '33.6695',
        'longitude': '72.9990',
      }) as Map<String, dynamic>;
      final resId = (res['user'] as Map)['user_id'] as int;

      final svc = await ApiService.post('/api/provider/service', body: {
        'user_id': provId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 150,
        'day_shifts': [
          {'day_title': 'Monday', 'shift_id': 1},
          {'day_title': 'Wednesday', 'shift_id': 1},
        ],
      }) as Map<String, dynamic>;
      final offeringId = svc['provider_id'] as int;

      // 2. Simulate app restart (close DB & reopen same file)
      LocalDatabaseManager.instance.close();
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final loginAfterRestart = await ApiService.post('/api/auth/login', body: {
        'email': 'persist_res@example.com',
        'password': 'secret',
      }) as Map<String, dynamic>;
      expect((loginAfterRestart['user'] as Map)['user_id'], resId);

      final provSvcsAfterRestart =
          await ApiService.get('/api/provider/$provId') as Map<String, dynamic>;
      expect((provSvcsAfterRestart['active_services'] as List).length, 1);
      expect(((provSvcsAfterRestart['active_services'] as List).first as Map)['provider_id'], offeringId);

      // Regression checks for all 7 phone-diagnosis fixes:
      // 1. /api/notifications/:userId/unread-count
      final unread = await ApiService.get('/api/notifications/$resId/unread-count') as Map<String, dynamic>;
      expect(unread['success'], true);

      // 2. /api/provider/visits/today
      final provVisits = await ApiService.get(
        '/api/provider/visits/today',
        queryParameters: {'user_id': provId.toString()},
      ) as Map<String, dynamic>;
      expect(provVisits['success'], true);

      // 3. /api/provider/:userId vs /api/provider/profile/:userId
      final provProfile = await ApiService.get('/api/provider/profile/$provId') as Map<String, dynamic>;
      expect((provProfile['provider'] as Map)['user_id'], provId);

      // 4. /api/provider/services/:userId returns SubService catalog + categories
      final provCatalog = await ApiService.get('/api/provider/services/$provId') as Map<String, dynamic>;
      expect(provCatalog['categories'], isA<List>());
      expect((provCatalog['services'] as List).isNotEmpty, true);
      expect(((provCatalog['services'] as List).first as Map).containsKey('id'), true);

      // 5. /api/location/search via ApiService.get (no local://scheme error)
      final locSearch = await ApiService.get(
        '/api/location/search',
        queryParameters: {'q': 'Lahore', 'limit': '5'},
      ) as Map<String, dynamic>;
      expect(locSearch['success'], true);

      // 6. /api/pause/* aliases used by OutOfStationScreen
      final reqRes = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': offeringId,
        'sub_service_id': subServiceId,
        'start_date': '2026-12-21',
        'service_type': 'Monthly',
        'schedule': [
          {
            'day_title': 'Monday',
            'quantity': 1,
            'shifts': [{'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}],
          }
        ],
      }) as Map<String, dynamic>;
      final newReqId = reqRes['request_id'] as int;
      await ApiService.post('/api/provider-requests/$newReqId/accept', body: {'provider_user_id': provId});

      final pauseResAlias = await ApiService.post(
        '/api/pause/resident',
        headers: {'x-user-id': resId.toString()},
        body: {
          'user_id': resId,
          'request_id': newReqId,
          'from_date': '2026-12-22',
          'to_date': '2026-12-23',
          'reason': 'Trip',
        },
      ) as Map<String, dynamic>;
      expect(pauseResAlias['success'], true);
      final pauseId = (pauseResAlias['pause'] as Map)['pause_id'] as int;

      final resumeAlias = await ApiService.post(
        '/api/pause/resident/$pauseId/resume',
        headers: {'x-user-id': resId.toString()},
        body: {'user_id': resId},
      ) as Map<String, dynamic>;
      expect(resumeAlias['success'], true);

      final pauseCustAlias = await ApiService.get(
        '/api/pause/provider/services/$subServiceId/customers',
        headers: {'x-user-id': provId.toString()},
      ) as Map<String, dynamic>;
      expect(pauseCustAlias['success'], true);

      // 7. POST /api/resident/requests/:id/extra-dates/:date/cancel alias
      final extraReq = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': offeringId,
        'sub_service_id': subServiceId,
        'request_kind': 'Extra',
        'parent_request_id': newReqId,
        'selected_dates': [
          {
            'date': '2026-12-24',
            'quantity': 1,
            'shifts': [{'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}],
          }
        ],
      }) as Map<String, dynamic>;
      final extraReqId = extraReq['request_id'] as int;
      final cancelExtra = await ApiService.post(
        '/api/resident/requests/$extraReqId/extra-dates/2026-12-24/cancel',
        headers: {'x-user-id': resId.toString()},
        body: {'resident_id': resId},
      ) as Map<String, dynamic>;
      expect(cancelExtra['success'], true);

      // 3. Export external JSON backup to file on disk
      final exportedPath = await LocalBackupService.instance.exportBackup(customFilePath: backupPath);
      expect(File(exportedPath).existsSync(), true);

      // 4. Simulate uninstall/reinstall (new empty DB file on disk) and restore from JSON backup
      final freshDbPath = p.join(tempDir.path, 'fresh_after_reinstall.db');
      LocalDatabaseManager.instance.openAtPath(freshDbPath);
      final counts = await LocalBackupService.instance.restoreBackup(exportedPath);
      expect((counts['Users'] ?? 0) >= 2, true);
      expect((counts['ServiceProviders'] ?? 0) >= 1, true);

      final loginAfterRestore = await ApiService.post('/api/auth/login', body: {
        'email': 'persist_prov@example.com',
        'password': 'secret',
      }) as Map<String, dynamic>;
      expect((loginAfterRestore['user'] as Map)['user_id'], provId);
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('Multi-provider shift saving, SQLite ProviderShift verification, Resident Search & restart persistence', () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_shifts_test_');
    try {
      final dbPath = p.join(tempDir.path, 'daily_visitor.db');
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final cat = await ApiService.get('/api/resident/services') as Map<String, dynamic>;
      final catServices = (cat['services'] as List).cast<Map>();
      final subServiceId = catServices.first['id'] as int;
      final subServiceId2 = catServices[1]['id'] as int;

      // Signup Provider A, Provider B, and Resident
      final provA = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Provider Alpha',
        'email': 'alpha@example.com',
        'password': 'pass',
        'phone_num': '03001000001',
        'role': 'Provider',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>;
      final provAId = (provA['user'] as Map)['user_id'] as int;

      final provB = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Provider Beta',
        'email': 'beta@example.com',
        'password': 'pass',
        'phone_num': '03001000002',
        'role': 'Provider',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>;
      final provBId = (provB['user'] as Map)['user_id'] as int;

      final res = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Search Resident',
        'email': 'search_res@example.com',
        'password': 'pass',
        'phone_num': '03001000003',
        'role': 'Resident',
      }) as Map<String, dynamic>;
      final resId = (res['user'] as Map)['user_id'] as int;

      // Load default shifts for Provider A and update Morning shift via {shift_id, from_time, to_time}
      final shiftsARes = await ApiService.get('/api/provider/shifts/$provAId') as Map<String, dynamic>;
      final shiftsA = (shiftsARes['shifts'] as List).cast<Map>();
      expect(shiftsA.length, 3);
      final morningAId = shiftsA.firstWhere((s) => s['title'] == 'Morning')['shift_id'] as int;

      await ApiService.post('/api/provider/shifts/$provAId', body: {
        'shifts': shiftsA.map((s) {
          if (s['shift_id'] == morningAId) {
            return {'shift_id': morningAId, 'from_time': '05:15', 'to_time': '09:15'};
          }
          return {
            'shift_id': s['shift_id'],
            'from_time': s['from_time'],
            'to_time': s['to_time'],
          };
        }).toList(),
      });

      // Load default shifts for Provider B and update Evening shift
      final shiftsBRes = await ApiService.get('/api/provider/shifts/$provBId') as Map<String, dynamic>;
      final shiftsB = (shiftsBRes['shifts'] as List).cast<Map>();
      final eveningBId = shiftsB.firstWhere((s) => s['title'] == 'Evening')['shift_id'] as int;

      await ApiService.post('/api/provider/shifts/$provBId', body: {
        'shifts': shiftsB.map((s) {
          if (s['shift_id'] == eveningBId) {
            return {'shift_id': eveningBId, 'from_time': '17:45', 'to_time': '21:45'};
          }
          return {
            'shift_id': s['shift_id'],
            'from_time': s['from_time'],
            'to_time': s['to_time'],
          };
        }).toList(),
      });

      // Both providers add the same subservice with distinct day_shifts (Alpha: Mon/Wed/Fri)
      final addAlpha1 = await ApiService.post('/api/provider/service', body: {
        'user_id': provAId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 200,
        'day_shifts': [
          {'day_title': 'Monday', 'shift_id': morningAId},
          {'day_title': 'Wednesday', 'shift_id': morningAId},
          {'day_title': 'Friday', 'shift_id': morningAId},
        ],
      }) as Map<String, dynamic>;
      expect((addAlpha1['schedule'] as List).length, 3);

      // Provider Alpha adds a SECOND service with DIFFERENT days/timings (Tue/Thu Evening)
      final eveningAId = shiftsA.firstWhere((s) => s['title'] == 'Evening')['shift_id'] as int;
      final addAlpha2 = await ApiService.post('/api/provider/service', body: {
        'user_id': provAId,
        'subservice_id': subServiceId2,
        'service_radius_km': 10,
        'unit_price': 350,
        'day_shifts': [
          {'day_title': 'Tuesday', 'shift_id': eveningAId},
          {'day_title': 'Thursday', 'shift_id': eveningAId},
        ],
      }) as Map<String, dynamic>;
      expect((addAlpha2['schedule'] as List).length, 2);

      await ApiService.post('/api/provider/service', body: {
        'user_id': provBId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 210,
        'day_shifts': [
          {'day_title': 'Friday', 'shift_id': eveningBId},
        ],
      });

      // Verify records directly in SQLite ProviderShift & ServiceProviderDetail
      final activeDb = LocalDatabaseManager.instance.database;
      final psRowA = activeDb.select(
        'SELECT from_time, to_time FROM ProviderShift WHERE provider_id = ? AND shift_id = ?;',
        [provAId, morningAId],
      ).first;
      expect(psRowA['from_time'], '05:15');
      expect(psRowA['to_time'], '09:15');

      final psRowB = activeDb.select(
        'SELECT from_time, to_time FROM ProviderShift WHERE provider_id = ? AND shift_id = ?;',
        [provBId, eveningBId],
      ).first;
      expect(psRowB['from_time'], '17:45');
      expect(psRowB['to_time'], '21:45');

      // Resident searches providers -> sees exact days and timings for both without mix-up
      final search1 = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId,
      }) as Map<String, dynamic>;
      final provs1 = (search1['providers'] as List).cast<Map>();
      expect(provs1.length, 2);

      final resA = provs1.firstWhere((p) => p['user_id'] == provAId);
      final schedA = (resA['schedule'] as List).cast<Map>();
      expect(schedA.map((s) => s['day_title']).toSet(), {'Monday', 'Wednesday', 'Friday'});
      expect(schedA.first['from_time'], '05:15');
      expect(schedA.first['to_time'], '09:15');

      final resB = provs1.firstWhere((p) => p['user_id'] == provBId);
      final schedB = (resB['schedule'] as List).cast<Map>();
      expect(schedB.map((s) => s['day_title']).toSet(), {'Friday'});
      expect(schedB.first['from_time'], '17:45');
      expect(schedB.first['to_time'], '21:45');

      // Resident searches Alpha's SECOND service -> retains its own separate Tue/Thu Evening schedule
      final searchSvc2 = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId2,
      }) as Map<String, dynamic>;
      final provsSvc2 = (searchSvc2['providers'] as List).cast<Map>();
      expect(provsSvc2.length, 1);
      final schedSvc2 = (provsSvc2.first['schedule'] as List).cast<Map>();
      expect(schedSvc2.map((s) => s['day_title']).toSet(), {'Tuesday', 'Thursday'});
      expect(schedSvc2.first['from_time'], '18:00');
      expect(schedSvc2.first['to_time'], '22:00');

      // Simulate app restart (close & reopen DB) and confirm Resident Search still shows exact shifts
      LocalDatabaseManager.instance.close();
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final searchAfterRestart = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId,
      }) as Map<String, dynamic>;
      final provs2 = (searchAfterRestart['providers'] as List).cast<Map>();
      final resAAfter = provs2.firstWhere((p) => p['user_id'] == provAId);
      final schedAAfter = (resAAfter['schedule'] as List).cast<Map>();
      expect(schedAAfter.first['from_time'], '05:15');
      expect(schedAAfter.first['to_time'], '09:15');
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
