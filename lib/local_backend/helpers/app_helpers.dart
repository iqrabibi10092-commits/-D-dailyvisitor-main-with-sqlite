import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

class AppClockStateData {
  final int settingId;
  final int referenceAppUtcMs;
  final int serverUpdatedAtUtcMs;
  final String timezone;
  final int version;
  final int? updatedByUserId;
  final String? updatedByRole;
  final String? updatedAtIso;

  const AppClockStateData({
    required this.settingId,
    required this.referenceAppUtcMs,
    required this.serverUpdatedAtUtcMs,
    required this.timezone,
    required this.version,
    this.updatedByUserId,
    this.updatedByRole,
    this.updatedAtIso,
  });
}

class AppClockHelper {
  static const String appTimezone = 'Asia/Karachi';
  static const int pktOffsetMs = 5 * 60 * 60 * 1000;

  static AppClockStateData? _cachedState;

  static void resetCache() {
    _cachedState = null;
  }

  static String toPktIsoString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final y = pkt.year.toString().padLeft(4, '0');
    final m = pkt.month.toString().padLeft(2, '0');
    final d = pkt.day.toString().padLeft(2, '0');
    final hh = pkt.hour.toString().padLeft(2, '0');
    final mm = pkt.minute.toString().padLeft(2, '0');
    final ss = pkt.second.toString().padLeft(2, '0');
    return '$y-$m-${d}T$hh:$mm:$ss+05:00';
  }

  static String toPktDateString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final y = pkt.year.toString().padLeft(4, '0');
    final m = pkt.month.toString().padLeft(2, '0');
    final d = pkt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String toPktTimeString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final hh = pkt.hour.toString().padLeft(2, '0');
    final mm = pkt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  static int? parseAppDateTimeToUtcMs(dynamic input) {
    if (input is DateTime) {
      return input.toUtc().millisecondsSinceEpoch;
    }
    if (input is num && input.isFinite) {
      return input.toInt();
    }
    if (input is! String) return null;
    final raw = input.trim();
    if (raw.isEmpty) return null;

    if (RegExp(r'[zZ]$|[+-]\d{2}:?\d{2}$').hasMatch(raw)) {
      final dt = DateTime.tryParse(raw);
      return dt?.toUtc().millisecondsSinceEpoch;
    }

    final m = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?:[T\s](\d{2}):(\d{2})(?::(\d{2}))?)?$',
    ).firstMatch(raw);
    if (m == null) {
      final dt = DateTime.tryParse(raw);
      return dt?.toUtc().millisecondsSinceEpoch;
    }

    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    final hour = m.group(4) != null ? int.parse(m.group(4)!) : 0;
    final minute = m.group(5) != null ? int.parse(m.group(5)!) : 0;
    final second = m.group(6) != null ? int.parse(m.group(6)!) : 0;

    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }

    final check = DateTime.utc(year, month, day, hour, minute, second);
    if (check.year != year || check.month != month || check.day != day) {
      return null;
    }
    return check.millisecondsSinceEpoch - pktOffsetMs;
  }

  static AppClockStateData _normalizeRowToState(Map<String, dynamic> row) {
    final refDt = DateTime.parse(row['reference_app_datetime_utc'].toString()).toUtc();
    final srvDt = DateTime.parse(row['server_updated_at_utc'].toString()).toUtc();
    return AppClockStateData(
      settingId: (row['setting_id'] as int?) ?? 1,
      referenceAppUtcMs: refDt.millisecondsSinceEpoch,
      serverUpdatedAtUtcMs: srvDt.millisecondsSinceEpoch,
      timezone: (row['timezone'] as String?) ?? appTimezone,
      version: (row['version'] as int?) ?? 1,
      updatedByUserId: row['updated_by_user_id'] as int?,
      updatedByRole: row['updated_by_role'] as String?,
      updatedAtIso: row['updated_at']?.toString(),
    );
  }

  static Map<String, dynamic> _computeEffectiveSnapshot(AppClockStateData? state) {
    final serverNowUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final activeState = state ??
        AppClockStateData(
          settingId: 1,
          referenceAppUtcMs: serverNowUtcMs,
          serverUpdatedAtUtcMs: serverNowUtcMs,
          timezone: appTimezone,
          version: 0,
          updatedAtIso: DateTime.fromMillisecondsSinceEpoch(serverNowUtcMs, isUtc: true).toIso8601String(),
        );

    final elapsedMs = (serverNowUtcMs - activeState.serverUpdatedAtUtcMs).clamp(0, 1 << 62);
    final effectiveAppUtcMs = activeState.referenceAppUtcMs + elapsedMs;

    return {
      'setting_id': activeState.settingId,
      'timezone': activeState.timezone,
      'version': activeState.version,
      'reference_app_utc_ms': activeState.referenceAppUtcMs,
      'reference_app_datetime': toPktIsoString(activeState.referenceAppUtcMs),
      'server_updated_at_utc_ms': activeState.serverUpdatedAtUtcMs,
      'server_now_utc_ms': serverNowUtcMs,
      'effective_app_utc_ms': effectiveAppUtcMs,
      'effective_app_datetime': toPktIsoString(effectiveAppUtcMs),
      'app_date': toPktDateString(effectiveAppUtcMs),
      'app_time': toPktTimeString(effectiveAppUtcMs),
      'updated_by_user_id': activeState.updatedByUserId,
      'updated_by_role': activeState.updatedByRole,
      'updated_at': activeState.updatedAtIso,
    };
  }

  static Map<String, dynamic> getAppClockSnapshot(Database? db) {
    if (db != null) {
      final res = db.select(
        '''
        SELECT setting_id, reference_app_datetime_utc, server_updated_at_utc,
               timezone, version, updated_by_user_id, updated_by_role, updated_at
        FROM AppSettings WHERE setting_id = 1 LIMIT 1;
        ''',
      );
      if (res.isNotEmpty) {
        _cachedState = _normalizeRowToState(res.first);
      } else {
        final nowIso = DateTime.now().toUtc().toIso8601String();
        db.execute(
          '''
          INSERT INTO AppSettings (
            setting_id, reference_app_datetime_utc, server_updated_at_utc,
            timezone, version, updated_by_user_id, updated_by_role, updated_at
          ) VALUES (1, ?, ?, 'Asia/Karachi', 1, NULL, 'SYSTEM', ?);
          ''',
          [nowIso, nowIso, nowIso],
        );
        final inserted = db.select('SELECT * FROM AppSettings WHERE setting_id = 1 LIMIT 1;');
        if (inserted.isNotEmpty) {
          _cachedState = _normalizeRowToState(inserted.first);
        }
      }
    }
    return _computeEffectiveSnapshot(_cachedState);
  }

  static Map<String, dynamic> getCachedClockSnapshot() {
    return _computeEffectiveSnapshot(_cachedState);
  }

  static DateTime getAppNow([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return DateTime.fromMillisecondsSinceEpoch(snap['effective_app_utc_ms'] as int, isUtc: true);
  }

  static String getAppTodayDateString([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['app_date'] as String;
  }

  static String getAppTimeString([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['app_time'] as String;
  }

  static String getAppDateStr([Database? db]) => getAppTodayDateString(db);

  static String getAppNowIso([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['effective_app_datetime'] as String;
  }

  static Map<String, dynamic> updateAppDateTime(
    Database db, {
    required int targetUtcMs,
    int? userId,
    String? role,
  }) {
    final serverNowIso = DateTime.now().toUtc().toIso8601String();
    final refIso = DateTime.fromMillisecondsSinceEpoch(targetUtcMs, isUtc: true).toIso8601String();
    final normRole = role?.toString().toUpperCase().trim();

    db.execute(
      '''
      UPDATE AppSettings
      SET reference_app_datetime_utc = ?,
          server_updated_at_utc = ?,
          timezone = ?,
          version = version + 1,
          updated_by_user_id = ?,
          updated_by_role = ?,
          updated_at = ?
      WHERE setting_id = 1;
      ''',
      [refIso, serverNowIso, appTimezone, userId, normRole, serverNowIso],
    );

    final res = db.select('SELECT * FROM AppSettings WHERE setting_id = 1 LIMIT 1;');
    if (res.isNotEmpty) {
      _cachedState = _normalizeRowToState(res.first);
    }
    return _computeEffectiveSnapshot(_cachedState);
  }
}

class GeoHelper {
  static double? calculateDistanceKm(
    dynamic lat1,
    dynamic lon1,
    dynamic lat2,
    dynamic lon2,
  ) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
      return null;
    }
    final nLat1 = double.tryParse(lat1.toString());
    final nLon1 = double.tryParse(lon1.toString());
    final nLat2 = double.tryParse(lat2.toString());
    final nLon2 = double.tryParse(lon2.toString());
    if (nLat1 == null || nLon1 == null || nLat2 == null || nLon2 == null) {
      return null;
    }

    const earthRadiusKm = 6371.0;
    final dLat = _toRad(nLat2 - nLat1);
    final dLon = _toRad(nLon2 - nLon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(nLat1)) *
            math.cos(_toRad(nLat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return double.parse((earthRadiusKm * c).toStringAsFixed(1));
  }

  static int? calculateDistanceMeters(
    dynamic lat1,
    dynamic lon1,
    dynamic lat2,
    dynamic lon2,
  ) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
      return null;
    }
    final nLat1 = double.tryParse(lat1.toString());
    final nLon1 = double.tryParse(lon1.toString());
    final nLat2 = double.tryParse(lat2.toString());
    final nLon2 = double.tryParse(lon2.toString());
    if (nLat1 == null || nLon1 == null || nLat2 == null || nLon2 == null) {
      return null;
    }

    const earthRadiusMeters = 6371000.0;
    final dLat = _toRad(nLat2 - nLat1);
    final dLon = _toRad(nLon2 - nLon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(nLat1)) *
            math.cos(_toRad(nLat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return (earthRadiusMeters * c).round();
  }

  static double _toRad(double deg) => (deg * math.pi) / 180.0;

  static String getDayNameFromDateString(String dateStr) {
    final clean = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    final parts = clean.split('-').map(int.tryParse).toList();
    if (parts.length < 3 || parts.any((e) => e == null)) return '';
    final dt = DateTime.utc(parts[0]!, parts[1]!, parts[2]!);
    const days = [
      'Sunday',
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
    ];
    return days[dt.weekday % 7];
  }

  static String getPakistanDateString([DateTime? date]) {
    if (date != null) {
      return AppClockHelper.toPktDateString(date.toUtc().millisecondsSinceEpoch);
    }
    return AppClockHelper.getAppTodayDateString();
  }

  static String getPakistanTimeString([DateTime? date]) {
    if (date != null) {
      return AppClockHelper.toPktTimeString(date.toUtc().millisecondsSinceEpoch);
    }
    return AppClockHelper.getAppTimeString();
  }

  static String normalizeTimeHHmm(dynamic val, String fallback) {
    if (val == null) return fallback;
    if (val is DateTime) {
      final u = val.toUtc();
      return '${u.hour.toString().padLeft(2, '0')}:${u.minute.toString().padLeft(2, '0')}';
    }
    final s = val.toString().trim();
    final match = RegExp(r'(\d{1,2}):(\d{2})').firstMatch(s);
    if (match == null) return fallback;
    return '${match.group(1)!.padLeft(2, '0')}:${match.group(2)!}';
  }

  static bool isCurrentTimeInWindow(
    String? currentTimeStr,
    String? fromTime,
    String? toTime,
  ) {
    if (currentTimeStr == null || fromTime == null || toTime == null) {
      return false;
    }
    final fromHHmm = normalizeTimeHHmm(fromTime, '06:00');
    final toHHmm = normalizeTimeHHmm(toTime, '10:00');
    final crossesMidnight = toHHmm.compareTo(fromHHmm) < 0;
    if (!crossesMidnight) {
      return currentTimeStr.compareTo(fromHHmm) >= 0 &&
          currentTimeStr.compareTo(toHHmm) <= 0;
    }
    return currentTimeStr.compareTo(fromHHmm) >= 0 ||
        currentTimeStr.compareTo(toHHmm) <= 0;
  }
}

class LocalMediaHelper {
  static const int maxProfileImageBytes = 5 * 1024 * 1024;
  static const Set<String> allowedExtensions = {'.jpg', '.jpeg', '.png'};

  static String? _customRootDir;
  static String? _cachedDocsDir;

  /// Allows tests to override the local media storage root directory.
  static void setCustomRootDirForTest(String? dirPath) {
    _customRootDir = dirPath;
  }

  /// Caches the app documents directory path for synchronous URL resolution.
  static void setCachedDocsDir(String? dirPath) {
    _cachedDocsDir = dirPath;
  }

  /// Synchronously resolves a `/uploads/profiles/...` path to a local filesystem path
  /// when the documents directory has been cached.
  static String? resolveLocalPathSync(String? publicOrRelativePath) {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final root = _customRootDir ?? _cachedDocsDir;
    if (root == null) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty) return null;
    return p.join(root, 'uploads', 'profiles', fileName);
  }

  static Future<Directory> _getProfilesDir() async {
    final String basePath;
    if (_customRootDir != null) {
      basePath = _customRootDir!;
    } else {
      final docs = await getApplicationDocumentsDirectory();
      basePath = docs.path;
    }
    final dir = Directory(p.join(basePath, 'uploads', 'profiles'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  static bool isValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final isJpeg = bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff;
    final isPng = bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0d &&
        bytes[5] == 0x0a &&
        bytes[6] == 0x1a &&
        bytes[7] == 0x0a;
    return isJpeg || isPng;
  }

  static String? normalizeExtension(String? filename, Uint8List bytes) {
    final ext = p.extension(filename ?? '').toLowerCase();
    if (allowedExtensions.contains(ext)) {
      return ext == '.jpeg' ? '.jpg' : ext;
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return '.png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) {
      return '.jpg';
    }
    return null;
  }

  /// Validates and saves a profile image locally, returning the public relative
  /// path `/uploads/profiles/<filename>`.
  static Future<String> saveProfileImage({
    required String tag,
    required Uint8List bytes,
    String? originalFilename,
  }) async {
    if (bytes.length > maxProfileImageBytes) {
      throw const FormatException('Profile picture exceeds the maximum size limit of 5 MB.');
    }
    if (!isValidImageMagicBytes(bytes)) {
      throw const FormatException('Invalid image file. Only valid JPG, JPEG, and PNG images are allowed.');
    }
    final ext = normalizeExtension(originalFilename, bytes) ?? '.jpg';
    final safeTag = tag.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final fileName = 'user_${safeTag.isEmpty ? 'new' : safeTag}_${DateTime.now().millisecondsSinceEpoch}$ext';
    final dir = await _getProfilesDir();
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return '/uploads/profiles/$fileName';
  }

  static Future<void> safeDeleteProfileImage(String? publicOrRelativePath) async {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    if (!normalized.startsWith('/uploads/profiles/')) return;
    final filename = p.basename(normalized);
    if (filename.isEmpty || filename == '.' || filename == '..') return;
    try {
      final dir = await _getProfilesDir();
      final target = File(p.join(dir.path, filename));
      if (target.existsSync()) {
        await target.delete();
      }
    } catch (_) {}
  }

  /// Resolves a `/uploads/profiles/...` path to a local [File] if it exists.
  static Future<File?> resolveLocalFile(String? publicOrRelativePath) async {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty) return null;
    final dir = await _getProfilesDir();
    final f = File(p.join(dir.path, fileName));
    return f.existsSync() ? f : null;
  }
}
