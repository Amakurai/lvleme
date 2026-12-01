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
  LvLocalStore({
    this.inMemoryOnly = false,
    this.prefsRetryBackoff = const Duration(seconds: 30),
    DateTime Function()? clock,
    this.prefsProvider,
  }) : _clock = clock ?? DateTime.now;

  final bool inMemoryOnly;
  final Duration prefsRetryBackoff;
  final DateTime Function() _clock;
  final Future<SharedPreferences> Function()? prefsProvider;

  final Map<String, Object> _memory = {};
  final StayClusterer _clusterer = const StayClusterer();

  SharedPreferences? _cachedPrefs;
  DateTime? _prefsRetryAfter;

  final Map<String, Map<String, DailyPhoneReport>> _dailyCache = {};
  final Map<String, Set<String>> _dailyIndexCache = {};
  final Set<String> _dailyCacheHydratedScopes = {};
  bool _legacyDailyReportsMigrated = false;
  Future<void>? _legacyMigrationFuture;

  static const _kUserProfile = 'lv_local_user_profile_v1';
  static const _kPartnerProfileCache = 'lv_local_partner_profile_v1';
  static const _kPreferredMode = 'lv_local_preferred_mode_v1';
  static const _kSoloTimeline = 'lv_local_solo_timeline_v1';
  static const _kGeofences = 'lv_local_geofences_v1';
  static const _kDailyReports = 'lv_local_daily_reports_v1';
  static const _kDailyReportPrefix = 'lv_local_daily_report_v2_';
  static const _kDailyReportIndexPrefix = 'lv_local_daily_report_index_v2_';
  static const _kPermWizardDismissed = 'lv_local_perm_wizard_dismissed_v1';
  static const _kMapEngine = 'lv_local_map_engine_v1';
  static const _kLocationPowerMode = 'lv_local_location_power_mode_v1';
  static const _kMyMoodId = 'lv_local_my_mood_id_v1';
  static const _kAnniversaryDate = 'lv_local_anniversary_date_v1';
  static const _kCareReminders = 'lv_local_care_reminders_v1';
  static const _kCareFiredSlots = 'lv_local_care_fired_slots_v1';
  static const _kEncryptedOutbox = 'lv_local_encrypted_outbox_v1';
  static const _kPrivacyPreferences = 'lv_local_privacy_preferences_v1';
  static const _kDarkModePreference = 'lv_local_dark_mode_v1';

  static const int _maxTrackPointsPerDay = 360;
  static const int _maxNetworkIntervalsPerDay = 120;
  static const int _maxSoloTimelineItems = 100;

  static String _scope(bool isPartner) => isPartner ? 'partner' : 'me';

  static String _dailyReportKey(String dayKey, {bool isPartner = false}) =>
      '$_kDailyReportPrefix${_scope(isPartner)}_$dayKey';

  static String _dailyReportIndexKey({bool isPartner = false}) =>
      '$_kDailyReportIndexPrefix${_scope(isPartner)}';

  Future<SharedPreferences?> _getPrefs() async {
    if (inMemoryOnly) return null;
    if (_cachedPrefs != null) return _cachedPrefs;
    final retryAfter = _prefsRetryAfter;
    if (retryAfter != null && _clock().isBefore(retryAfter)) {
      return null;
    }
    try {
      final loader = prefsProvider ?? SharedPreferences.getInstance;
      final prefs = await loader().timeout(const Duration(seconds: 2));
      _cachedPrefs = prefs;
      _prefsRetryAfter = null;
      return prefs;
    } catch (_) {
      _prefsRetryAfter = _clock().add(prefsRetryBackoff);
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
      if (decoded is! List) return null;
      final places = <GeofencePlace>[];
      for (final entry in decoded) {
        if (entry is Map) {
          try {
            places.add(
              GeofencePlace.fromJson(Map<String, dynamic>.from(entry)),
            );
          } catch (_) {
            // Isolate corrupted single geofence without dropping valid ones.
          }
        }
      }
      if (decoded.isNotEmpty && places.isEmpty) {
        return null;
      }
      return places;
    } catch (_) {}
    return null;
  }

  Future<void> saveGeofences(List<GeofencePlace> geofences) async {
    final encoded = jsonEncode(geofences.map((e) => e.toJson()).toList());
    await _writeString(_kGeofences, encoded);
  }

  // ---------------------------------------------------------------------------
  // Daily Reports (per-day sharded storage + in-memory cache + v1 migration)
  // ---------------------------------------------------------------------------

  Future<void> _ensureLegacyDailyReportsMigrated() async {
    if (_legacyDailyReportsMigrated) return;
    final inFlight = _legacyMigrationFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }

    final future = _runLegacyDailyReportsMigration();
    _legacyMigrationFuture = future;
    try {
      await future;
    } finally {
      if (identical(_legacyMigrationFuture, future)) {
        _legacyMigrationFuture = null;
      }
    }
  }

  Future<void> _runLegacyDailyReportsMigration() async {
    if (_legacyDailyReportsMigrated) return;
    final raw = await _readString(_kDailyReports);
    if (raw == null || raw.isEmpty) {
      if (inMemoryOnly || _cachedPrefs != null) {
        _legacyDailyReportsMigrated = true;
      }
      return;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        if (inMemoryOnly || _cachedPrefs != null) {
          _legacyDailyReportsMigrated = true;
        }
        return;
      }
      final existingKeys = await _loadDayIndex(isPartner: false);
      final updatedKeys = Set<String>.of(existingKeys);
      final meCache = _dailyCache.putIfAbsent('me', () => {});

      for (final entry in decoded.entries) {
        final dayKey = entry.key.toString();
        final value = entry.value;
        if (value is! Map) continue;
        try {
          final report =
              DailyPhoneReport.fromJson(Map<String, dynamic>.from(value));
          if (!existingKeys.contains(dayKey)) {
            final compacted = _compactReport(report);
            await _writeString(
              _dailyReportKey(dayKey, isPartner: false),
              jsonEncode(compacted.toJson()),
            );
            meCache[dayKey] = compacted;
            updatedKeys.add(dayKey);
          }
        } catch (_) {
          // Skip malformed single-day legacy entry without losing other days.
        }
      }

      if (updatedKeys.length != existingKeys.length ||
          !updatedKeys.containsAll(existingKeys)) {
        await _writeDayIndex(updatedKeys, isPartner: false);
      }
      await _remove(_kDailyReports);
      if (inMemoryOnly || _cachedPrefs != null) {
        _legacyDailyReportsMigrated = true;
      }
    } catch (_) {
      // Ignore corrupt legacy JSON cleanly without crashing startup.
      if (inMemoryOnly || _cachedPrefs != null) {
        _legacyDailyReportsMigrated = true;
      }
    }
  }

  Future<Set<String>> _loadDayIndex({required bool isPartner}) async {
    final scope = _scope(isPartner);
    final cached = _dailyIndexCache[scope];
    if (cached != null) {
      return Set<String>.of(cached);
    }

    final raw = await _readString(_dailyReportIndexKey(isPartner: isPartner));
    final keys = <String>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded) {
            final dayKey = entry.toString().trim();
            if (dayKey.isNotEmpty) {
              keys.add(dayKey);
            }
          }
        }
      } catch (_) {}
    }

    if (inMemoryOnly || _cachedPrefs != null) {
      _dailyIndexCache[scope] = Set<String>.of(keys);
    }
    return keys;
  }

  Future<void> _writeDayIndex(
    Set<String> keys, {
    required bool isPartner,
  }) async {
    final scope = _scope(isPartner);
    final sorted = keys.toList()..sort();
    final indexKey = _dailyReportIndexKey(isPartner: isPartner);
    if (inMemoryOnly || _cachedPrefs != null) {
      _dailyIndexCache[scope] = Set<String>.of(sorted);
      if (sorted.isEmpty) {
        await _remove(indexKey);
        return;
      }
      await _writeString(indexKey, jsonEncode(sorted));
      return;
    }

    // SharedPreferences is transiently unavailable: keep partial keys in
    // memory fallback without poisoning `_dailyIndexCache` or overwriting disk.
    if (sorted.isEmpty) {
      _memory.remove(indexKey);
    } else {
      _memory[indexKey] = jsonEncode(sorted);
    }
  }

  Future<DailyPhoneReport?> _readSingleDailyReportFromDisk(
    String dayKey, {
    required bool isPartner,
  }) async {
    final raw = await _readString(
      _dailyReportKey(dayKey, isPartner: isPartner),
    );
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return DailyPhoneReport.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // Isolate corrupted single-day payload cleanly.
    }
    return null;
  }

  Future<Map<String, DailyPhoneReport>> loadDailyReports({
    int maxDays = 7,
    bool isPartner = false,
  }) async {
    if (maxDays <= 0) return {};
    if (!isPartner) {
      await _ensureLegacyDailyReportsMigrated();
    }

    final scope = _scope(isPartner);
    if (_dailyCacheHydratedScopes.contains(scope)) {
      return _pruneOldDays(
        Map<String, DailyPhoneReport>.of(_dailyCache[scope] ?? const {}),
        maxDays: maxDays,
      );
    }

    final keys = await _loadDayIndex(isPartner: isPartner);
    final scopeCache = _dailyCache.putIfAbsent(scope, () => {});
    for (final dayKey in keys) {
      if (scopeCache.containsKey(dayKey)) continue;
      final parsed = await _readSingleDailyReportFromDisk(
        dayKey,
        isPartner: isPartner,
      );
      if (parsed != null) {
        scopeCache[dayKey] = parsed;
      }
    }

    if (inMemoryOnly || _cachedPrefs != null) {
      _dailyCacheHydratedScopes.add(scope);
    }
    return _pruneOldDays(
      Map<String, DailyPhoneReport>.of(scopeCache),
      maxDays: maxDays,
    );
  }

  Future<DailyPhoneReport?> loadDailyReport(
    String dayKey, {
    bool isPartner = false,
  }) async {
    if (!isPartner) {
      await _ensureLegacyDailyReportsMigrated();
    }
    final scope = _scope(isPartner);
    final cached = _dailyCache[scope]?[dayKey];
    if (cached != null) return cached;

    final parsed = await _readSingleDailyReportFromDisk(
      dayKey,
      isPartner: isPartner,
    );
    if (parsed != null) {
      _dailyCache.putIfAbsent(scope, () => {})[dayKey] = parsed;
    }
    return parsed;
  }

  Future<void> saveDailyReport(
    DailyPhoneReport report, {
    int maxDays = 7,
    bool isPartner = false,
  }) async {
    if (!isPartner) {
      await _ensureLegacyDailyReportsMigrated();
    }
    final scope = _scope(isPartner);
    final compacted = _compactReport(report);

    // Serialize and persist ONLY this single day instead of rewriting all 7 days.
    await _writeString(
      _dailyReportKey(report.dayKey, isPartner: isPartner),
      jsonEncode(compacted.toJson()),
    );
    _dailyCache.putIfAbsent(scope, () => {})[report.dayKey] = compacted;

    var keys = await _loadDayIndex(isPartner: isPartner);
    var indexChanged = keys.add(report.dayKey);

    if (maxDays > 0 && keys.length > maxDays) {
      final sorted = keys.toList()..sort();
      final evicted = sorted.sublist(0, sorted.length - maxDays);
      final keep = sorted.sublist(sorted.length - maxDays).toSet();
      for (final oldKey in evicted) {
        await _remove(_dailyReportKey(oldKey, isPartner: isPartner));
        _dailyCache[scope]?.remove(oldKey);
      }
      keys = keep;
      indexChanged = true;
    }

    if (indexChanged) {
      await _writeDayIndex(keys, isPartner: isPartner);
    }
  }

  Future<void> saveAllDailyReports(
    Map<String, DailyPhoneReport> reports, {
    int maxDays = 7,
    bool isPartner = false,
  }) async {
    if (!isPartner) {
      await _ensureLegacyDailyReportsMigrated();
    }
    final scope = _scope(isPartner);
    final compacted = {
      for (final entry in reports.entries)
        entry.key: _compactReport(entry.value),
    };
    final pruned = maxDays <= 0
        ? <String, DailyPhoneReport>{}
        : _pruneOldDays(compacted, maxDays: maxDays);

    final prevKeys = await _loadDayIndex(isPartner: isPartner);
    for (final oldKey in prevKeys) {
      if (!pruned.containsKey(oldKey)) {
        await _remove(_dailyReportKey(oldKey, isPartner: isPartner));
      }
    }

    for (final entry in pruned.entries) {
      await _writeString(
        _dailyReportKey(entry.key, isPartner: isPartner),
        jsonEncode(entry.value.toJson()),
      );
    }

    await _writeDayIndex(pruned.keys.toSet(), isPartner: isPartner);
    _dailyCache[scope] = Map<String, DailyPhoneReport>.of(pruned);
    if (inMemoryOnly || _cachedPrefs != null) {
      _dailyCacheHydratedScopes.add(scope);
    }
  }

  Future<List<TrackPoint>> loadTodayTrackPoints(
    String dayKey, {
    bool isPartner = false,
  }) async {
    final report = await loadDailyReport(dayKey, isPartner: isPartner);
    return report?.trackPoints ?? const [];
  }

  Future<void> saveTodayTrackPoints(
    String dayKey,
    List<TrackPoint> points, {
    bool isPartner = false,
  }) async {
    final existing = await loadDailyReport(dayKey, isPartner: isPartner) ??
        DailyPhoneReport.empty(dayKey);
    await saveDailyReport(
      existing.copyWith(trackPoints: points),
      isPartner: isPartner,
    );
  }

  Future<List<NetworkInterval>> loadTodayNetworkIntervals(
    String dayKey, {
    bool isPartner = false,
  }) async {
    final report = await loadDailyReport(dayKey, isPartner: isPartner);
    return report?.networkIntervals ?? const [];
  }

  Future<void> saveTodayNetworkIntervals(
    String dayKey,
    List<NetworkInterval> intervals, {
    bool isPartner = false,
  }) async {
    final existing = await loadDailyReport(dayKey, isPartner: isPartner) ??
        DailyPhoneReport.empty(dayKey);
    await saveDailyReport(
      existing.copyWith(networkIntervals: intervals),
      isPartner: isPartner,
    );
  }

  Future<int> loadTodayUnlockCount(
    String dayKey, {
    bool isPartner = false,
  }) async {
    final report = await loadDailyReport(dayKey, isPartner: isPartner);
    return report?.unlockCount ?? 0;
  }

  Future<void> saveTodayUnlockCount(
    String dayKey,
    int unlockCount, {
    DateTime? lastUnlockAt,
    bool isPartner = false,
  }) async {
    final existing = await loadDailyReport(dayKey, isPartner: isPartner) ??
        DailyPhoneReport.empty(dayKey);
    await saveDailyReport(
      existing.copyWith(
        unlockCount: unlockCount,
        lastUnlockAt: lastUnlockAt ?? existing.lastUnlockAt,
      ),
      isPartner: isPartner,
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

  // ---------------------------------------------------------------------------
  // Privacy Preferences & Theme (Dark Mode) Preference
  // ---------------------------------------------------------------------------

  Future<PrivacyPreferences?> loadPrivacyPreferences() async {
    final raw = await _readString(_kPrivacyPreferences);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return PrivacyPreferences.fromJson(decoded);
      }
      if (decoded is Map) {
        return PrivacyPreferences.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<void> savePrivacyPreferences(PrivacyPreferences preferences) async {
    await _writeString(_kPrivacyPreferences, jsonEncode(preferences.toJson()));
  }

  Future<void> clearPrivacyPreferences() async {
    await _remove(_kPrivacyPreferences);
  }

  /// Loads theme mode preference (`'system'`, `'light'`, or `'dark'`).
  Future<String> loadDarkModePreference() async {
    final raw = await _readString(_kDarkModePreference);
    if (raw == 'light' || raw == 'dark' || raw == 'system') {
      return raw!;
    }
    return 'system';
  }

  /// Saves theme mode preference (`'system'`, `'light'`, or `'dark'`).
  Future<void> saveDarkModePreference(String mode) async {
    final normalized =
        (mode == 'light' || mode == 'dark' || mode == 'system')
            ? mode
            : 'system';
    await _writeString(_kDarkModePreference, normalized);
  }

  Future<void> clearDailyData({bool? isPartner}) async {
    final targets = isPartner == null ? const [false, true] : [isPartner];
    for (final partnerFlag in targets) {
      final scope = _scope(partnerFlag);
      final keys = <String>{
        ...await _loadDayIndex(isPartner: partnerFlag),
        ...?_dailyCache[scope]?.keys,
      };
      for (final dayKey in keys) {
        await _remove(_dailyReportKey(dayKey, isPartner: partnerFlag));
      }
      await _remove(_dailyReportIndexKey(isPartner: partnerFlag));
      _dailyCache.remove(scope);
      _dailyIndexCache.remove(scope);
      _dailyCacheHydratedScopes.remove(scope);
      if (!partnerFlag) {
        await _remove(_kDailyReports);
        _legacyDailyReportsMigrated = true;
      }
    }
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
