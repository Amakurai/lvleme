import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../geo/stay_clusterer.dart';
import '../models/lv_models.dart';
import '../sync/sync_outbox.dart';

/// Persists non-secret local state via [SharedPreferences] JSON so restarting
/// the app NEVER wipes today's footprints, network switch intervals, unlock
/// count, geofences, user profile (including local avatar photo), or wizard state.
///
/// Supports `inMemoryOnly: true` and graceful in-memory fallback for headless
/// unit/widget tests where platform channels are unavailable.
class LvLocalStore {
  LvLocalStore({this.inMemoryOnly = false});

  final bool inMemoryOnly;
  final Map<String, Object> _memory = {};
  final StayClusterer _clusterer = const StayClusterer();
  bool _prefsUnavailable = false;

  static const _kUserProfile = 'lv_local_user_profile_v1';
  static const _kPartnerProfileCache = 'lv_local_partner_profile_v1';
  static const _kPreferredMode = 'lv_local_preferred_mode_v1';
  static const _kSoloTimeline = 'lv_local_solo_timeline_v1';
  static const _kGeofences = 'lv_local_geofences_v1';
  static const _kDailyReports = 'lv_local_daily_reports_v1';
  static const _kPermWizardDismissed = 'lv_local_perm_wizard_dismissed_v1';
  static const _kMapEngine = 'lv_local_map_engine_v1';
  static const _kLocationPowerMode = 'lv_local_location_power_mode_v1';
  static const _kMyMoodId = 'lv_local_my_mood_id_v1';
  static const _kAnniversaryDate = 'lv_local_anniversary_date_v1';
  static const _kCareReminders = 'lv_local_care_reminders_v1';
  static const _kCareFiredSlots = 'lv_local_care_fired_slots_v1';
  static const _kEncryptedOutbox = 'lv_local_encrypted_outbox_v1';

  static const int _maxTrackPointsPerDay = 360;
  static const int _maxNetworkIntervalsPerDay = 120;
  static const int _maxSoloTimelineItems = 100;

  Future<SharedPreferences?> _getPrefs() async {
    if (inMemoryOnly || _prefsUnavailable) return null;
    try {
      return await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      _prefsUnavailable = true;
      return null;
    }
  }

  Future<String?> _readString(String key) async {
    final prefs = await _getPrefs();
    if (prefs == null) return _memory[key] as String?;
    try {
      final val = prefs.getString(key);
      if (val != null) {
        _memory[key] = val;
        return val;
      }
      return _memory[key] as String?;
    } catch (_) {
      return _memory[key] as String?;
    }
  }

  Future<void> _writeString(String key, String value) async {
    _memory[key] = value;
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      await prefs.setString(key, value);
    } catch (_) {
      // Keep in-memory fallback when platform SharedPreferences is unavailable.
    }
  }

  Future<bool?> _readBool(String key) async {
    final prefs = await _getPrefs();
    if (prefs == null) return _memory[key] as bool?;
    try {
      final val = prefs.getBool(key);
      if (val != null) {
        _memory[key] = val;
        return val;
      }
      return _memory[key] as bool?;
    } catch (_) {
      return _memory[key] as bool?;
    }
  }

  Future<void> _writeBool(String key, bool value) async {
    _memory[key] = value;
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      await prefs.setBool(key, value);
    } catch (_) {}
  }

  Future<void> _remove(String key) async {
    _memory.remove(key);
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      await prefs.remove(key);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // User Profile (nickname, avatarKey, avatarEmoji, avatarImageB64)
  // ---------------------------------------------------------------------------

  Future<LocalUserProfile?> loadUserProfile() async {
    final raw = await _readString(_kUserProfile);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return LocalUserProfile.fromJson(decoded);
      }
      if (decoded is Map) {
        return LocalUserProfile.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveUserProfile(LocalUserProfile profile) async {
    await _writeString(_kUserProfile, jsonEncode(profile.toJson()));
  }

  // ---------------------------------------------------------------------------
  // Cached Partner Profile (keyed by coupleId so partner's E2EE photo/avatar
  // survives cold restarts even if >150 recent events omit photo payloads)
  // ---------------------------------------------------------------------------

  Future<LocalUserProfile?> loadCachedPartnerProfile(String coupleId) async {
    if (coupleId.trim().isEmpty) return null;
    final raw = await _readString(_kPartnerProfileCache);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        if (map['couple_id'] != coupleId) return null;
        final profileMap = map['profile'];
        if (profileMap is Map) {
          return LocalUserProfile.fromJson(
            Map<String, dynamic>.from(profileMap),
          );
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveCachedPartnerProfile(
    String coupleId,
    LocalUserProfile profile,
  ) async {
    if (coupleId.trim().isEmpty) return;
    await _writeString(
      _kPartnerProfileCache,
      jsonEncode({
        'couple_id': coupleId,
        'profile': profile.toJson(),
      }),
    );
  }

  Future<void> clearCachedPartnerProfile() async {
    await _remove(_kPartnerProfileCache);
  }

  // ---------------------------------------------------------------------------
  // Preferred App Mode (`'solo'` | `'demo'` | null) & Local Solo Timeline
  // ---------------------------------------------------------------------------

  Future<String?> loadPreferredMode() async {
    final raw = await _readString(_kPreferredMode);
    if (raw == 'solo' || raw == 'demo') return raw;
    return null;
  }

  Future<void> savePreferredMode(String? mode) async {
    if (mode == null || mode.isEmpty) {
      await _remove(_kPreferredMode);
      return;
    }
    await _writeString(_kPreferredMode, mode);
  }

  Future<List<TimelineItem>> loadSoloTimeline({
    required String currentUserId,
  }) async {
    final raw = await _readString(_kSoloTimeline);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final items = <TimelineItem>[];
      for (final entry in decoded) {
        if (entry is Map) {
          try {
            items.add(
              TimelineItem.fromJson(
                Map<String, dynamic>.from(entry),
                currentUserId: currentUserId,
              ),
            );
          } catch (_) {
            // Skip malformed single item cleanly.
          }
        }
      }
      items.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      return items;
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveSoloTimeline(List<TimelineItem> items) async {
    final trimmed = items.length > _maxSoloTimelineItems
        ? items.sublist(items.length - _maxSoloTimelineItems)
        : items;
    await _writeString(
      _kSoloTimeline,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> clearSoloTimeline() async {
    await _remove(_kSoloTimeline);
  }

  // ---------------------------------------------------------------------------
  // Geofences
  // ---------------------------------------------------------------------------

  Future<List<GeofencePlace>?> loadGeofences() async {
    final raw = await _readString(_kGeofences);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => GeofencePlace.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveGeofences(List<GeofencePlace> geofences) async {
    final encoded = jsonEncode(geofences.map((e) => e.toJson()).toList());
    await _writeString(_kGeofences, encoded);
  }

  // ---------------------------------------------------------------------------
  // Daily Reports (track points, network switch intervals, unlock count, usage)
  // ---------------------------------------------------------------------------

  Future<Map<String, DailyPhoneReport>> loadDailyReports({
    int maxDays = 7,
  }) async {
    final raw = await _readString(_kDailyReports);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, DailyPhoneReport>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is Map) {
          try {
            result[key] =
                DailyPhoneReport.fromJson(Map<String, dynamic>.from(value));
          } catch (_) {
            // Skip malformed single-day record without losing other days.
          }
        }
      }
      return _pruneOldDays(result, maxDays: maxDays);
    } catch (_) {
      return {};
    }
  }

  Future<DailyPhoneReport?> loadDailyReport(String dayKey) async {
    final all = await loadDailyReports();
    return all[dayKey];
  }

  Future<void> saveDailyReport(
    DailyPhoneReport report, {
    int maxDays = 7,
  }) async {
    final all = await loadDailyReports(maxDays: maxDays);
    all[report.dayKey] = _compactReport(report);
    final pruned = _pruneOldDays(all, maxDays: maxDays);
    final jsonMap = {
      for (final entry in pruned.entries) entry.key: entry.value.toJson(),
    };
    await _writeString(_kDailyReports, jsonEncode(jsonMap));
  }

  Future<void> saveAllDailyReports(
    Map<String, DailyPhoneReport> reports, {
    int maxDays = 7,
  }) async {
    final compacted = {
      for (final entry in reports.entries)
        entry.key: _compactReport(entry.value),
    };
    final pruned = _pruneOldDays(compacted, maxDays: maxDays);
    final jsonMap = {
      for (final entry in pruned.entries) entry.key: entry.value.toJson(),
    };
    await _writeString(_kDailyReports, jsonEncode(jsonMap));
  }

  Future<List<TrackPoint>> loadTodayTrackPoints(String dayKey) async {
    final report = await loadDailyReport(dayKey);
    return report?.trackPoints ?? const [];
  }

  Future<void> saveTodayTrackPoints(
    String dayKey,
    List<TrackPoint> points,
  ) async {
    final existing =
        await loadDailyReport(dayKey) ?? DailyPhoneReport.empty(dayKey);
    await saveDailyReport(existing.copyWith(trackPoints: points));
  }

  Future<List<NetworkInterval>> loadTodayNetworkIntervals(String dayKey) async {
    final report = await loadDailyReport(dayKey);
    return report?.networkIntervals ?? const [];
  }

  Future<void> saveTodayNetworkIntervals(
    String dayKey,
    List<NetworkInterval> intervals,
  ) async {
    final existing =
        await loadDailyReport(dayKey) ?? DailyPhoneReport.empty(dayKey);
    await saveDailyReport(existing.copyWith(networkIntervals: intervals));
  }

  Future<int> loadTodayUnlockCount(String dayKey) async {
    final report = await loadDailyReport(dayKey);
    return report?.unlockCount ?? 0;
  }

  Future<void> saveTodayUnlockCount(
    String dayKey,
    int unlockCount, {
    DateTime? lastUnlockAt,
  }) async {
    final existing =
        await loadDailyReport(dayKey) ?? DailyPhoneReport.empty(dayKey);
    await saveDailyReport(
      existing.copyWith(
        unlockCount: unlockCount,
        lastUnlockAt: lastUnlockAt ?? existing.lastUnlockAt,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Permission Wizard Dismissed Flag & Map Engine Preference
  // ---------------------------------------------------------------------------

  Future<bool> isPermissionWizardDismissed() async {
    return (await _readBool(_kPermWizardDismissed)) ?? false;
  }

  Future<void> setPermissionWizardDismissed(bool dismissed) async {
    await _writeBool(_kPermWizardDismissed, dismissed);
  }

  Future<MapEngineType?> loadMapEngine() async {
    final raw = await _readString(_kMapEngine);
    if (raw == null || raw.isEmpty) return null;
    for (final engine in MapEngineType.values) {
      if (engine.name == raw) return engine;
    }
    return null;
  }

  Future<void> saveMapEngine(MapEngineType engine) async {
    await _writeString(_kMapEngine, engine.name);
  }

  Future<LocationPowerMode> loadLocationPowerMode() async {
    final raw = await _readString(_kLocationPowerMode);
    if (raw == null || raw.isEmpty) return LocationPowerMode.adaptive;
    return LocationPowerModeX.fromName(raw);
  }

  Future<void> saveLocationPowerMode(LocationPowerMode mode) async {
    await _writeString(_kLocationPowerMode, mode.name);
  }

  // ---------------------------------------------------------------------------
  // Zero-Trust Encrypted Offline Outbox & Care Reminder Deduplication Slots
  // ---------------------------------------------------------------------------

  Future<List<PendingEncryptedUpload>> loadEncryptedOutbox() async {
    final raw = await _readString(_kEncryptedOutbox);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final items = <PendingEncryptedUpload>[];
      for (final entry in decoded) {
        if (entry is Map) {
          try {
            items.add(
              PendingEncryptedUpload.fromJson(Map<String, dynamic>.from(entry)),
            );
          } catch (_) {
            // Skip malformed single entry safely.
          }
        }
      }
      return items;
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveEncryptedOutbox(List<PendingEncryptedUpload> items) async {
    if (items.isEmpty) {
      await _remove(_kEncryptedOutbox);
      return;
    }
    await _writeString(
      _kEncryptedOutbox,
      jsonEncode(items.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> clearEncryptedOutbox() async {
    await _remove(_kEncryptedOutbox);
  }

  Future<Set<String>> loadFiredCareReminderKeys() async {
    final raw = await _readString(_kCareFiredSlots);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return {};
  }

  Future<void> saveFiredCareReminderKeys(Set<String> keys) async {
    if (keys.isEmpty) {
      await _remove(_kCareFiredSlots);
      return;
    }
    await _writeString(_kCareFiredSlots, jsonEncode(keys.toList()));
  }

  // ---------------------------------------------------------------------------
  // Live Mood, Couple Anniversary Date & Care Reminders
  // ---------------------------------------------------------------------------

  Future<String?> loadMyMoodId() async {
    final raw = await _readString(_kMyMoodId);
    if (raw == null || raw.isEmpty) return null;
    return kMoodIds.contains(raw) ? raw : null;
  }

  Future<void> saveMyMoodId(String moodId) async {
    final normalized = kMoodIds.contains(moodId) ? moodId : kMoodIds.first;
    await _writeString(_kMyMoodId, normalized);
  }

  Future<DateTime?> loadAnniversaryDate() async {
    final raw = await _readString(_kAnniversaryDate);
    if (raw == null || raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  Future<void> saveAnniversaryDate(DateTime? date) async {
    if (date == null) {
      await _remove(_kAnniversaryDate);
      return;
    }
    final normalized = DateTime(date.year, date.month, date.day);
    await _writeString(_kAnniversaryDate, normalized.toIso8601String());
  }

  Future<CareReminderConfig> loadCareReminders() async {
    final raw = await _readString(_kCareReminders);
    if (raw == null || raw.isEmpty) return const CareReminderConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return CareReminderConfig.fromJson(decoded);
      }
      if (decoded is Map) {
        return CareReminderConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const CareReminderConfig();
  }

  Future<void> saveCareReminders(CareReminderConfig config) async {
    await _writeString(_kCareReminders, jsonEncode(config.toJson()));
  }

  Future<void> clearDailyData() async {
    await _remove(_kDailyReports);
  }

  DailyPhoneReport _compactReport(DailyPhoneReport report) {
    var points = report.trackPoints;
    if (points.length > _maxTrackPointsPerDay) {
      points = _clusterer.simplifyTrack(points, toleranceMeters: 15.0);
      if (points.length > _maxTrackPointsPerDay) {
        final step = (points.length - 1) / (_maxTrackPointsPerDay - 1);
        points = List.generate(
          _maxTrackPointsPerDay,
          (i) => points[(i * step).round().clamp(0, points.length - 1)],
        );
      }
    }

    var intervals = report.networkIntervals;
    if (intervals.length > _maxNetworkIntervalsPerDay) {
      intervals = intervals.sublist(
        intervals.length - _maxNetworkIntervalsPerDay,
      );
    }

    return report.copyWith(
      trackPoints: points,
      networkIntervals: intervals,
    );
  }

  Map<String, DailyPhoneReport> _pruneOldDays(
    Map<String, DailyPhoneReport> source, {
    required int maxDays,
  }) {
    if (source.length <= maxDays) return source;
    final sortedKeys = source.keys.toList()..sort();
    final keepKeys = sortedKeys.sublist(sortedKeys.length - maxDays);
    return {
      for (final k in keepKeys) k: source[k]!,
    };
  }
}
