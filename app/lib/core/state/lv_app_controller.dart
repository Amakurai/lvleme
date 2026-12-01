import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../crypto/e2ee_service.dart';
import '../geo/coord_converter.dart';
import '../geo/stay_clusterer.dart';
import '../models/lv_models.dart';
import '../plugins/activity_plugin.dart';
import '../storage/lv_local_store.dart';
import '../storage/secure_key_store.dart';
import '../sync/sync_outbox.dart';
import '../sync/sync_transport.dart';
import '../../features/auto_report/auto_report_engine.dart';
import '../../native_bridge/telemetry_bridge.dart';
import 'care_reminder_scheduler.dart';

/// Immutable root application state shared across all core tabs & overlays.
class LvAppState {
  const LvAppState({
    required this.isInitialized,
    required this.config,
    required this.session,
    required this.myState,
    required this.partnerState,
    required this.timeline,
    required this.geofences,
    required this.partnerDailyReports,
    this.myDailyReports = const {},
    required this.selectedDayKey,
    required this.isPartnerTyping,
    required this.backgroundGuardRunning,
    this.hasReceivedPartnerLocation = false,
    this.hasReceivedPartnerReport = false,
    this.hasMyRealLocation = false,
    this.permissionHealth = const PermissionHealthSnapshot(),
    this.needsPermissionWizard = false,
    this.permissionWizardDismissed = false,
    this.activeEmergency,
    this.lastCiphertextPreview,
    this.statusBannerMessage,
    this.pendingTabIndex,
    this.pendingFocusPlace,
    this.pendingFocusIsPartner,
    this.unreadTimelineCount = 0,
    this.pendingOutboxCount = 0,
    this.pendingTimelineItemIds = const {},
    this.isRealtimeConnected = true,
  });

  final bool isInitialized;
  final AppConfig config;
  final CoupleSession session;
  final PartnerLiveState myState;
  final PartnerLiveState partnerState;
  final List<TimelineItem> timeline;
  final List<GeofencePlace> geofences;

  /// Partner's daily phone & footprint snapshots (last 7 days).
  final Map<String, DailyPhoneReport> partnerDailyReports;

  /// My own daily phone & footprint snapshots (last 7 days, merged with local store).
  final Map<String, DailyPhoneReport> myDailyReports;

  final String selectedDayKey;
  final bool isPartnerTyping;
  final bool backgroundGuardRunning;

  /// True in demo mode or once at least one real partner `location_live` event
  /// has been received / restored from cloud.
  final bool hasReceivedPartnerLocation;

  /// True in demo mode or once at least one non-empty partner daily report
  /// snapshot has been restored from cloud.
  final bool hasReceivedPartnerReport;

  /// True in demo mode or once local native GPS has produced a real fix.
  final bool hasMyRealLocation;

  /// Live native OS permission audit snapshot.
  final PermissionHealthSnapshot permissionHealth;

  /// True right after live cloud pairing on mobile if permissions are incomplete
  /// and the user has not dismissed the wizard.
  final bool needsPermissionWizard;
  final bool permissionWizardDismissed;

  final EmergencyAlert? activeEmergency;
  final EncryptedEnvelope? lastCiphertextPreview;
  final String? statusBannerMessage;

  /// Optional cross-tab deep-link request (e.g. tapping a report card in Chat).
  final int? pendingTabIndex;
  final String? pendingFocusPlace;
  final bool? pendingFocusIsPartner;

  /// Count of unseen incoming partner timeline events (chat, auto-report,
  /// sensitive notice, etc.) received while the user is not viewing tab 1.
  final int unreadTimelineCount;

  /// Number of pre-encrypted outbound payloads currently waiting in the local
  /// zero-trust outbox queue for network recovery.
  final int pendingOutboxCount;

  /// IDs of local [TimelineItem] entries currently queued in the offline
  /// encrypted outbox (used to display subtle delivery badges & protect from
  /// overwrite during history refresh).
  final Set<String> pendingTimelineItemIds;

  /// Whether the active sync transport's realtime link is currently healthy.
  final bool isRealtimeConnected;

  /// Backward-compatible alias returning partner's daily reports.
  Map<String, DailyPhoneReport> get dailyReports => partnerDailyReports;

  /// Couple anniversary date persisted locally (and synced E2EE when paired).
  DateTime? get anniversaryDate => session.anniversaryDate;

  /// Local gentle care reminder settings (hydration & bedtime).
  CareReminderConfig get careReminders => session.careReminders;

  /// Inclusive count of days together since [anniversaryDate].
  /// Defaults to `108` in Demo mode and `null` in Cloud mode until set.
  int? get daysTogether {
    final date = session.anniversaryDate;
    if (date != null) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final start = DateTime(date.year, date.month, date.day);
      final diff = today.difference(start).inDays + 1;
      return diff < 1 ? 1 : diff;
    }
    return session.isDemoMode ? 108 : null;
  }

  /// Up to the last 7 days of screen-time & unlock trend points sorted
  /// chronologically for either partner (`partner: true`) or self (`false`).
  List<DailyTrendPoint> weeklyTrendFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    if (source.isEmpty) return const [];
    final keys = source.keys.toList()..sort();
    final recentKeys = keys.length > 7 ? keys.sublist(keys.length - 7) : keys;
    final todayKey = LvAppController._dayKey(DateTime.now());
    return recentKeys.map((key) {
      final report = source[key]!;
      return DailyTrendPoint(
        dayKey: key,
        shortLabel: _formatTrendShortLabel(key, todayKey),
        screenTimeMinutes: report.screenTimeMinutes,
        unlockCount: report.unlockCount,
      );
    }).toList();
  }

  /// Top 3 frequently visited stayed places across all available days,
  /// clustered using [StayClusterer].
  List<FrequentPlaceStat> topPlacesFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    if (source.isEmpty) return const [];
    const clusterer = StayClusterer();
    final totals = <String, _PlaceAccumulator>{};

    for (final report in source.values) {
      if (report.trackPoints.isEmpty) continue;
      final segments = clusterer.extractSegments(report.trackPoints);
      for (final seg in segments) {
        if (seg.type != JourneySegmentType.stay) continue;
        final label = seg.placeLabel.trim();
        if (label.isEmpty ||
            label == '未知地点' ||
            label == '停留点' ||
            label == '定位更新中') {
          continue;
        }
        final mins = math.max(1, seg.duration.inMinutes);
        final cat = _inferPlaceCategory(label, seg.startPoint);
        final existing = totals[label];
        if (existing == null) {
          totals[label] = _PlaceAccumulator(
            category: cat,
            totalMinutes: mins,
            visitCount: 1,
          );
        } else {
          existing.totalMinutes += mins;
          existing.visitCount += 1;
        }
      }
    }

    final stats = totals.entries
        .map(
          (e) => FrequentPlaceStat(
            placeLabel: e.key,
            category: e.value.category,
            totalMinutes: e.value.totalMinutes,
            visitCount: e.value.visitCount,
          ),
        )
        .toList()
      ..sort((a, b) {
        final byMins = b.totalMinutes.compareTo(a.totalMinutes);
        if (byMins != 0) return byMins;
        return b.visitCount.compareTo(a.visitCount);
      });

    return stats.take(3).toList();
  }

  /// Derives a gentle sleep rhythm summary from late-night unlocks/events and
  /// earliest morning activity.
  SleepRhythmSummary sleepRhythmFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    final keys = source.keys.toList()..sort();
    final todayKey = keys.isNotEmpty ? keys.last : selectedDayKey;
    final todayReport = source[todayKey];
    final yesterdayReport =
        keys.length >= 2 ? source[keys[keys.length - 2]] : null;

    DateTime? lastNightActive;
    bool isLateNight = false;

    final userLateEvents = timeline
        .where(
          (item) =>
              item.isMe == !partner &&
              item.reportType == AutoReportType.lateNightUnlock,
        )
        .toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    if (userLateEvents.isNotEmpty) {
      final latest = userLateEvents.first.timestamp;
      if (latest.hour < 5 || latest.hour >= 23) {
        lastNightActive = latest;
        isLateNight = true;
      }
    }

    if (lastNightActive == null &&
        todayReport != null &&
        todayReport.lastUnlockAt.millisecondsSinceEpoch > 0 &&
        todayReport.lastUnlockAt.hour < 5) {
      lastNightActive = todayReport.lastUnlockAt;
      isLateNight = true;
    }
    if (lastNightActive == null &&
        yesterdayReport != null &&
        yesterdayReport.lastUnlockAt.millisecondsSinceEpoch > 0) {
      lastNightActive = yesterdayReport.lastUnlockAt;
      final h = lastNightActive.hour;
      final m = lastNightActive.minute;
      isLateNight = h < 5 || h > 23 || (h == 23 && m >= 30);
    }

    final morningCandidates = <DateTime>[];
    if (todayReport != null) {
      for (final tp in todayReport.trackPoints) {
        if (tp.timestamp.hour >= 5 && tp.timestamp.hour <= 13) {
          morningCandidates.add(tp.timestamp);
        }
      }
      for (final net in todayReport.networkIntervals) {
        if (net.startTime.hour >= 5 && net.startTime.hour <= 13) {
          morningCandidates.add(net.startTime);
        }
      }
      if (todayReport.lastUnlockAt.millisecondsSinceEpoch > 0 &&
          todayReport.lastUnlockAt.hour >= 5 &&
          todayReport.lastUnlockAt.hour <= 13) {
        morningCandidates.add(todayReport.lastUnlockAt);
      }
    }
    for (final item in timeline) {
      if (item.isMe == !partner &&
          LvAppController._dayKey(item.timestamp) == todayKey &&
          item.timestamp.hour >= 5 &&
          item.timestamp.hour <= 13) {
        morningCandidates.add(item.timestamp);
      }
    }
    morningCandidates.sort((a, b) => a.compareTo(b));
    final morningFirst =
        morningCandidates.isNotEmpty ? morningCandidates.first : null;

    String fmt(DateTime dt) =>
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

    final lastNightLabel =
        lastNightActive != null ? fmt(lastNightActive) : '暂无记录';
    final morningLabel = morningFirst != null ? fmt(morningFirst) : '暂无记录';

    final subject = partner ? 'Ta' : '你';
    final String qualityNote;
    if (lastNightActive == null && morningFirst == null) {
      qualityNote = '等待更多作息数据同步，保持规律睡眠哦';
    } else if (isLateNight && lastNightActive != null) {
      qualityNote = lastNightActive.hour < 5
          ? '昨晚 $lastNightLabel 仍在看手机，记得提醒$subject早点放下手机休息'
          : '昨晚 $lastNightLabel 才休息，有点晚哦，今晚争取早点入睡';
    } else if (lastNightActive != null) {
      qualityNote = '昨晚 $lastNightLabel 前已安睡，作息很规律，继续保持好状态';
    } else {
      qualityNote = '今天 $morningLabel 开启新的一天，元气满满';
    }

    return SleepRhythmSummary(
      lastNightActiveLabel: lastNightLabel,
      morningFirstUnlockLabel: morningLabel,
      isLateNight: isLateNight,
      sleepQualityNote: qualityNote,
    );
  }

  static String _formatTrendShortLabel(String dayKey, String todayKey) {
    if (dayKey == todayKey) return '今天';
    final parsed = DateTime.tryParse(dayKey);
    if (parsed == null) {
      return dayKey.length >= 5 ? dayKey.substring(5) : dayKey;
    }
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return weekdays[(parsed.weekday - 1).clamp(0, 6)];
  }

  String _inferPlaceCategory(String label, GeoPoint point) {
    for (final gf in geofences) {
      if (gf.name == label ||
          CoordConverter.haversineMeters(point, gf.center) <=
              gf.radiusMeters + 60) {
        return gf.category;
      }
    }
    final lower = label.toLowerCase();
    if (label.contains('家') ||
        label.contains('小区') ||
        label.contains('星城') ||
        label.contains('公寓') ||
        label.contains('苑')) {
      return 'home';
    }
    if (label.contains('公司') ||
        label.contains('中心') ||
        label.contains('大厦') ||
        label.contains('工作室') ||
        label.contains('金融城') ||
        label.contains('科技')) {
      return 'company';
    }
    if (label.contains('学校') ||
        label.contains('大学') ||
        label.contains('学院') ||
        label.contains('图书馆')) {
      return 'school';
    }
    if (label.contains('公园') ||
        label.contains('广场') ||
        label.contains('步道') ||
        label.contains('绿道')) {
      return 'park';
    }
    if (label.contains('咖啡') ||
        label.contains('茶') ||
        lower.contains('cafe') ||
        label.contains('餐厅') ||
        label.contains('美食')) {
      return 'cafe';
    }
    return 'custom';
  }

  double get distanceMeters =>
      CoordConverter.haversineMeters(myState.point, partnerState.point);

  String get formattedDistance {
    if (session.isSoloMode) {
      return '个人守护中';
    }
    if (!session.isDemoMode &&
        (!hasReceivedPartnerLocation || !hasMyRealLocation)) {
      return '等待同步';
    }
    return CoordConverter.formatDistance(distanceMeters);
  }

  /// Returns either partner's or my own [DailyPhoneReport] for [dayKey]
  /// (defaults to [selectedDayKey]), returning an empty report if none exists.
  DailyPhoneReport reportFor({required bool partner, String? dayKey}) {
    final targetKey = dayKey ?? selectedDayKey;
    final source = partner ? partnerDailyReports : myDailyReports;
    return source[targetKey] ?? DailyPhoneReport.empty(targetKey);
  }

  DailyPhoneReport get selectedDayReport =>
      partnerDailyReports[selectedDayKey] ??
      (partnerDailyReports.isNotEmpty
          ? partnerDailyReports.values.last
          : DailyPhoneReport.empty(selectedDayKey));

  /// Sorted union of available day keys across both partners (always includes
  /// [selectedDayKey] so the date bar renders cleanly in empty cloud states).
  List<String> get sortedDayKeys {
    final merged = <String>{
      ...partnerDailyReports.keys,
      ...myDailyReports.keys,
    };
    if (merged.isEmpty) {
      merged.add(selectedDayKey);
    }
    final keys = merged.toList()..sort();
    return keys;
  }

  List<String> sortedDayKeysFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    final keys = source.keys.toList()..sort();
    if (keys.isEmpty) return [selectedDayKey];
    return keys;
  }

  LvAppState copyWith({
    bool? isInitialized,
    AppConfig? config,
    CoupleSession? session,
    PartnerLiveState? myState,
    PartnerLiveState? partnerState,
    List<TimelineItem>? timeline,
    List<GeofencePlace>? geofences,
    Map<String, DailyPhoneReport>? dailyReports,
    Map<String, DailyPhoneReport>? partnerDailyReports,
    Map<String, DailyPhoneReport>? myDailyReports,
    String? selectedDayKey,
    bool? isPartnerTyping,
    bool? backgroundGuardRunning,
    bool? hasReceivedPartnerLocation,
    bool? hasReceivedPartnerReport,
    bool? hasMyRealLocation,
    PermissionHealthSnapshot? permissionHealth,
    bool? needsPermissionWizard,
    bool? permissionWizardDismissed,
    EmergencyAlert? activeEmergency,
    bool clearEmergency = false,
    EncryptedEnvelope? lastCiphertextPreview,
    String? statusBannerMessage,
    bool clearBanner = false,
    int? pendingTabIndex,
    String? pendingFocusPlace,
    bool? pendingFocusIsPartner,
    bool clearPendingNavigation = false,
    int? unreadTimelineCount,
    int? pendingOutboxCount,
    Set<String>? pendingTimelineItemIds,
    bool? isRealtimeConnected,
  }) {
    return LvAppState(
      isInitialized: isInitialized ?? this.isInitialized,
      config: config ?? this.config,
      session: session ?? this.session,
      myState: myState ?? this.myState,
      partnerState: partnerState ?? this.partnerState,
      timeline: timeline ?? this.timeline,
      geofences: geofences ?? this.geofences,
      partnerDailyReports: partnerDailyReports ??
          dailyReports ??
          this.partnerDailyReports,
      myDailyReports: myDailyReports ?? this.myDailyReports,
      selectedDayKey: selectedDayKey ?? this.selectedDayKey,
      isPartnerTyping: isPartnerTyping ?? this.isPartnerTyping,
      backgroundGuardRunning:
          backgroundGuardRunning ?? this.backgroundGuardRunning,
      hasReceivedPartnerLocation:
          hasReceivedPartnerLocation ?? this.hasReceivedPartnerLocation,
      hasReceivedPartnerReport:
          hasReceivedPartnerReport ?? this.hasReceivedPartnerReport,
      hasMyRealLocation: hasMyRealLocation ?? this.hasMyRealLocation,
      permissionHealth: permissionHealth ?? this.permissionHealth,
      needsPermissionWizard:
          needsPermissionWizard ?? this.needsPermissionWizard,
      permissionWizardDismissed:
          permissionWizardDismissed ?? this.permissionWizardDismissed,
      activeEmergency:
          clearEmergency ? null : (activeEmergency ?? this.activeEmergency),
      lastCiphertextPreview:
          lastCiphertextPreview ?? this.lastCiphertextPreview,
      statusBannerMessage: clearBanner
          ? null
          : (statusBannerMessage ?? this.statusBannerMessage),
      pendingTabIndex: clearPendingNavigation
          ? null
          : (pendingTabIndex ?? this.pendingTabIndex),
      pendingFocusPlace: clearPendingNavigation
          ? null
          : (pendingFocusPlace ?? this.pendingFocusPlace),
      pendingFocusIsPartner: clearPendingNavigation
          ? null
          : (pendingFocusIsPartner ?? this.pendingFocusIsPartner),
      unreadTimelineCount: unreadTimelineCount ?? this.unreadTimelineCount,
      pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
      pendingTimelineItemIds:
          pendingTimelineItemIds ?? this.pendingTimelineItemIds,
      isRealtimeConnected: isRealtimeConnected ?? this.isRealtimeConnected,
    );
  }
}

final e2eeServiceProvider = Provider<E2eeService>((ref) => E2eeService());
final keyStoreProvider = Provider<SecureKeyStore>((ref) => SecureKeyStore());
final localStoreProvider = Provider<LvLocalStore>((ref) {
  final keyStore = ref.watch(keyStoreProvider);
  return LvLocalStore(inMemoryOnly: keyStore.inMemoryOnly);
});
final telemetryBridgeProvider =
    Provider<TelemetryBridge>((ref) => TelemetryBridge());
final pluginRegistryProvider =
    Provider<ActivityPluginRegistry>((ref) => ActivityPluginRegistry());
final stayClustererProvider = Provider<StayClusterer>(
  (ref) => const StayClusterer(),
);

/// Optional [SyncTransport] override used in unit/integration tests to simulate
/// flaky networks, offline outbox retries, and Realtime reconnects.
final syncTransportOverrideProvider = Provider<SyncTransport?>((ref) => null);

final lvAppProvider =
    NotifierProvider<LvAppController, LvAppState>(LvAppController.new);

class LvAppController extends Notifier<LvAppState> {
  /// Hard byte ceiling for compressed avatar JPEG payloads synced via E2EE.
  static const int maxAvatarPhotoBytes = 45 * 1024;

  /// Hard byte ceiling for compressed encrypted chat photo payloads.
  static const int maxChatPhotoBytes = 160 * 1024;

  /// Hard byte ceiling for compressed encrypted AAC voice message payloads.
  static const int maxVoiceAudioBytes = 150 * 1024;

  final Uuid _uuid = const Uuid();
  final EncryptedSyncOutbox _outbox = EncryptedSyncOutbox();
  final CareReminderScheduler _careScheduler = const CareReminderScheduler();
  SyncTransport? _transport;
  SupabaseClient? _customSupabaseClient;
  String? _activeSupabaseUrl;
  String? _activeSupabaseKey;
  StreamSubscription<DecryptedIncomingEvent>? _eventSub;
  StreamSubscription<bool>? _typingSub;
  StreamSubscription<CoupleSession>? _pairingSub;
  StreamSubscription<void>? _pingSub;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<Map<String, dynamic>>? _nativeSub;
  Timer? _inactivityCheckTimer;
  Timer? _careReminderTimer;
  Timer? _outboxRetryTimer;
  AutoReportEngine? _reportEngine;
  Future<void>? _bootstrapFuture;

  Future<int>? _activeFlushFuture;
  int _outboxRetryStep = 0;
  DateTime? _lastCloudSyncAt;
  NetworkKind? _lastObservedNativeNetwork;

  GeoPoint? _lastGeocodedPoint;
  DateTime? _lastSnapshotUploadedAt;
  DateTime? _lastAvatarSyncedAt;
  String? _lastAvatarSyncedB64;
  DateTime? _partnerLastHeartbeatAt;

  String _localTodayKey = '';
  final List<TrackPoint> _todayMyTrack = [];
  final List<NetworkInterval> _todayMyNetworkIntervals = [];
  final List<String> _todayMySensitiveEvents = [];
  List<AppUsageEntry> _todayMyAppUsages = const [];
  int _todayMyUnlockCount = 0;
  int _todayMyScreenTimeMinutes = 0;
  DateTime _todayMyLastUnlockAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _demoStepIndex = 0;
  int _activeTabIndex = 0;
  bool _hasSyncedCloudTimeline = false;

  /// Index of the currently visible bottom-dock tab (0 = Map, 1 = Auto-Report,
  /// 2 = Footprints, 3 = Phone Report).
  int get activeTabIndex => _activeTabIndex;

  /// Updates the active tab index from [LvHomeShell]. Switching onto tab 1
  /// (Auto-Report & Chat) automatically clears any accumulated unread badge.
  void setActiveTabIndex(int idx) {
    if (idx < 0 || idx > 3) return;
    _activeTabIndex = idx;
    if (idx == 1 && state.unreadTimelineCount > 0) {
      markTimelineAsRead();
    }
  }

  /// Marks all partner timeline messages & auto-reports as read.
  void markTimelineAsRead() {
    if (state.unreadTimelineCount == 0) return;
    state = state.copyWith(unreadTimelineCount: 0);
  }

  @override
  LvAppState build() {
    ref.onDispose(() {
      _inactivityCheckTimer?.cancel();
      _careReminderTimer?.cancel();
      _outboxRetryTimer?.cancel();
      _eventSub?.cancel();
      _typingSub?.cancel();
      _pairingSub?.cancel();
      _pingSub?.cancel();
      _connSub?.cancel();
      _nativeSub?.cancel();
      _transport?.dispose();
      _customSupabaseClient?.dispose();
    });

    final now = DateTime.now();
    final todayKey = _dayKey(now);
    _localTodayKey = todayKey;

    // Avoid flashing fake demo data when compiled with live Supabase config.
    final initialState = AppConfig.fromEnvironment.hasSupabaseConfig
        ? _buildCleanCloudState(now, todayKey, AppConfig.fromEnvironment)
        : _buildInitialShowcaseState(now, todayKey);

    // Kick off async E2EE + persistence + transport bootstrap right after first frame.
    _bootstrapFuture = Future<void>.microtask(_bootstrap);
    return initialState;
  }

  /// Resolves once E2EE keys, local persistence, and the active sync transport are ready.
  Future<void> ensureInitialized() => _bootstrapFuture ?? Future.value();

  Future<void> _bootstrap() async {
    final keyStore = ref.read(keyStoreProvider);
    final localStore = ref.read(localStoreProvider);
    final e2ee = ref.read(e2eeServiceProvider);

    final config = await keyStore.loadRuntimeConfig();
    final savedProfile = await localStore.loadUserProfile();
    final savedGeofences = await localStore.loadGeofences();
    final savedLocalReports = await localStore.loadDailyReports();
    final wizardDismissed = await localStore.isPermissionWizardDismissed();
    final savedMapEngine = await localStore.loadMapEngine();
    final savedPowerMode = await localStore.loadLocationPowerMode();
    final savedMoodId = await localStore.loadMyMoodId();
    final savedAnniversaryDate = await localStore.loadAnniversaryDate();
    final savedCareReminders = await localStore.loadCareReminders();
    final savedPreferredMode = await localStore.loadPreferredMode();
    final savedOutboxItems = await localStore.loadEncryptedOutbox();
    _outbox.replaceAll(savedOutboxItems);

    final now = DateTime.now();
    final todayKey = _dayKey(now);
    _hydrateTodayLocalBuffers(todayKey, savedLocalReports[todayKey]);

    var identity = await keyStore.loadIdentityKey();
    if (identity == null) {
      identity = await e2ee.generateIdentityKeyPair();
      await keyStore.saveIdentityKey(identity);
    }

    await _transport?.dispose();
    _transport = null;

    SyncTransport? transport;
    String? bootstrapBanner;
    final injectedTransport = ref.read(syncTransportOverrideProvider);
    if (injectedTransport != null) {
      await injectedTransport.initialize();
      transport = injectedTransport;
    } else if (config.hasSupabaseConfig) {
      try {
        final client = await _resolveSupabaseClient(config);
        final cloudTransport = SupabaseE2eeSyncTransport(
          client: client,
          localIdentity: identity,
          e2ee: e2ee,
        );
        await cloudTransport.initialize();
        transport = cloudTransport;
      } catch (_) {
        bootstrapBanner = '暂时无法连接云端节点，已切换为本地模式（可在设置中重新连接）';
      }
    }

    final isCloudConnected = transport != null && !transport.isDemoMode;
    final isPairedCloud =
        isCloudConnected && transport.currentCoupleId.isNotEmpty;
    final bool useSoloMode;
    final bool useDemoMode;

    if (isPairedCloud) {
      useSoloMode = false;
      useDemoMode = false;
    } else if (isCloudConnected) {
      if (savedPreferredMode == 'solo') {
        useSoloMode = true;
        useDemoMode = false;
      } else {
        useSoloMode = false;
        useDemoMode = false;
      }
    } else {
      // No cloud backend connected (or offline fallback):
      // Honor explicit Solo preference; default first-run to Demo showcase.
      if (savedPreferredMode == 'solo') {
        useSoloMode = true;
        useDemoMode = false;
      } else {
        useSoloMode = false;
        useDemoMode = true;
        final demo = DemoE2eeSyncTransport(e2ee: e2ee);
        await demo.initialize();
        transport = demo;
      }
    }

    _transport = transport;
    final resolvedUserId = (transport?.currentUserId.isNotEmpty ?? false)
        ? transport!.currentUserId
        : 'me_local';

    // Build cleanly separated base state: rich showcase ONLY in Demo Mode,
    // zero fake Chengdu data bleed in Solo Mode or live Supabase cloud mode.
    LvAppState nextState;
    if (useDemoMode) {
      nextState = _buildInitialShowcaseState(now, todayKey);
      if (savedProfile != null) {
        nextState = nextState.copyWith(
          session: nextState.session.copyWith(
            myNickname: savedProfile.nickname,
          ),
          myState: nextState.myState.copyWith(
            nickname: savedProfile.nickname,
            avatarKey: savedProfile.avatarKey,
            avatarEmoji: savedProfile.avatarEmoji,
            avatarImageB64: savedProfile.avatarImageB64,
            clearAvatarImage: !savedProfile.hasAvatarPhoto,
          ),
        );
      }
      if (savedGeofences != null) {
        nextState = nextState.copyWith(geofences: savedGeofences);
      }
      if (savedLocalReports.isNotEmpty) {
        final mergedMyReports = Map<String, DailyPhoneReport>.from(
          nextState.myDailyReports,
        );
        for (final entry in savedLocalReports.entries) {
          if (!entry.value.isEmpty) {
            mergedMyReports[entry.key] = mergedMyReports[entry.key] != null
                ? _mergeDailyReport(entry.value, mergedMyReports[entry.key]!)
                : entry.value;
          }
        }
        nextState = nextState.copyWith(myDailyReports: mergedMyReports);
      }
      if (savedMoodId != null) {
        nextState = nextState.copyWith(
          myState: nextState.myState.copyWith(moodId: savedMoodId),
        );
      }
      if (savedAnniversaryDate != null) {
        nextState = nextState.copyWith(
          session: nextState.session.copyWith(
            anniversaryDate: savedAnniversaryDate,
          ),
        );
      }
      nextState = nextState.copyWith(
        session: nextState.session.copyWith(
          careReminders: savedCareReminders,
        ),
      );
    } else {
      final savedSoloTimeline = useSoloMode
          ? await localStore.loadSoloTimeline(currentUserId: resolvedUserId)
          : const <TimelineItem>[];
      final cachedPartner = (isPairedCloud && transport != null)
          ? await localStore.loadCachedPartnerProfile(
              transport.currentCoupleId,
            )
          : null;
      nextState = _buildCleanCloudState(
        now,
        todayKey,
        config,
        savedProfile: savedProfile,
        cachedPartnerProfile: cachedPartner,
        savedGeofences: savedGeofences,
        savedLocalReports: savedLocalReports,
        savedSoloTimeline: savedSoloTimeline,
        savedMoodId: savedMoodId,
        savedAnniversaryDate: savedAnniversaryDate,
        savedCareReminders: savedCareReminders,
        isSoloMode: useSoloMode,
      );
    }

    final resolvedEngine = savedMapEngine ?? MapEngineType.amap;
    final activeCoupleId = transport?.currentCoupleId ?? '';
    final pendingItems = activeCoupleId.isNotEmpty
        ? _outbox.pendingForCouple(activeCoupleId)
        : const <PendingEncryptedUpload>[];
    final pendingIds = activeCoupleId.isNotEmpty
        ? _outbox.pendingTimelineIdsForCouple(activeCoupleId)
        : const <String>{};

    state = nextState.copyWith(
      isInitialized: true,
      config: config,
      permissionWizardDismissed: wizardDismissed,
      statusBannerMessage: bootstrapBanner,
      pendingOutboxCount: pendingItems.length,
      pendingTimelineItemIds: pendingIds,
      isRealtimeConnected: transport?.isRealtimeConnected ?? true,
      myState: nextState.myState.copyWith(userId: resolvedUserId),
      session: nextState.session.copyWith(
        coupleId: activeCoupleId,
        myUserId: resolvedUserId,
        partnerUserId: (transport?.partnerUserId.isNotEmpty ?? false)
            ? transport!.partnerUserId
            : nextState.session.partnerUserId,
        safetyFingerprint: (transport?.safetyFingerprint.isNotEmpty ?? false)
            ? transport!.safetyFingerprint
            : nextState.session.safetyFingerprint,
        isDemoMode: useDemoMode,
        isSoloMode: useSoloMode,
        status: useDemoMode
            ? PairingStatus.active
            : (isPairedCloud ? PairingStatus.active : PairingStatus.unpaired),
        mapEngine: resolvedEngine,
        locationPowerMode: savedPowerMode,
      ),
    );

    _reportEngine = AutoReportEngine(
      senderId: resolvedUserId,
      isMe: true,
      geofences: state.geofences,
      useSelfPronoun: useSoloMode,
    );

    if (transport != null) {
      _bindTransportStreams(transport);
    }
    _listenNativeTelemetry();

    await ref.read(telemetryBridgeProvider).setLocationPowerMode(savedPowerMode);
    await refreshPermissionHealth();
    _syncCareReminderTimer();

    if (isPairedCloud) {
      await _syncAfterActivePairing();
      if (state.pendingOutboxCount > 0) {
        await flushPendingOutbox();
      }
      _startInactivityMonitor();
    } else if (!useDemoMode) {
      await _hydrateMyTelemetryLocally();
      await _pushHomeWidgetUpdate();
    }
  }

  Future<SupabaseClient> _resolveSupabaseClient(AppConfig config) async {
    final url = config.supabaseUrl.trim();
    final anon = config.supabaseAnonKey.trim();

    if (_customSupabaseClient != null &&
        _activeSupabaseUrl == url &&
        _activeSupabaseKey == anon) {
      return _customSupabaseClient!;
    }

    // First initialization can safely use Supabase.instance singleton.
    if (_activeSupabaseUrl == null && _activeSupabaseKey == null) {
      try {
        final existing = Supabase.instance.client;
        _activeSupabaseUrl = url;
        _activeSupabaseKey = anon;
        return existing;
      } catch (_) {
        await Supabase.initialize(url: url, publishableKey: anon);
        _activeSupabaseUrl = url;
        _activeSupabaseKey = anon;
        return Supabase.instance.client;
      }
    }

    // URL or Key changed at runtime in Settings -> spin up a clean client.
    await _customSupabaseClient?.dispose();
    _customSupabaseClient = SupabaseClient(url, anon);
    _activeSupabaseUrl = url;
    _activeSupabaseKey = anon;
    return _customSupabaseClient!;
  }

  void _bindTransportStreams(SyncTransport transport) {
    _eventSub?.cancel();
    _eventSub = transport.incomingEvents.listen(_handleIncomingDecryptedEvent);

    _typingSub?.cancel();
    _typingSub = transport.partnerTypingStream.listen((typing) {
      state = state.copyWith(isPartnerTyping: typing);
    });

    _pairingSub?.cancel();
    _pairingSub = transport.pairingCompletedStream.listen((paired) async {
      await ref.read(localStoreProvider).savePreferredMode(null);
      state = state.copyWith(
        session: state.session.copyWith(
          coupleId: paired.coupleId,
          partnerUserId: paired.partnerUserId,
          status: PairingStatus.active,
          safetyFingerprint: paired.safetyFingerprint,
          isDemoMode: false,
          isSoloMode: false,
          clearInviteCode: true,
        ),
        statusBannerMessage: '双向配对成功！安全指纹 ${paired.safetyFingerprint}',
      );
      _reportEngine = AutoReportEngine(
        senderId: state.session.myUserId,
        isMe: true,
        geofences: state.geofences,
        useSelfPronoun: false,
      );
      await _syncAfterActivePairing();
      await refreshPermissionHealth();
      _startInactivityMonitor();
    });

    _pingSub?.cancel();
    _pingSub = transport.liveLocationPingStream.listen((_) async {
      if (state.session.shareLocation &&
          state.session.status == PairingStatus.active) {
        final now = DateTime.now();
        await _publishEventResilient(
          category: 'location_live',
          coalesceKey: 'location_live',
          payload: state.myState.copyWith(updatedAt: now).toJson(
                includeAvatarImage: state.myState.hasAvatarPhoto,
                profileOnly: !state.hasMyRealLocation && !state.session.isDemoMode,
              ),
        );
        if (state.myState.hasAvatarPhoto) {
          _lastAvatarSyncedAt = now;
          _lastAvatarSyncedB64 = state.myState.avatarImageB64;
        }
      }
    });

    _connSub?.cancel();
    _connSub = transport.realtimeConnectionStream.listen((connected) {
      final wasDisconnected = !state.isRealtimeConnected;
      state = state.copyWith(isRealtimeConnected: connected);
      if (connected && wasDisconnected && state.session.isPaired) {
        unawaited(flushPendingOutbox());
        unawaited(_syncAfterActivePairing());
      }
    });
  }

  void _startInactivityMonitor() {
    _inactivityCheckTimer?.cancel();
    if (state.session.isDemoMode || state.session.status != PairingStatus.active) {
      return;
    }
    _inactivityCheckTimer = Timer.periodic(
      const Duration(minutes: 15),
      (_) => checkPartnerInactivityNow(),
    );
  }

  void _syncCareReminderTimer() {
    _careReminderTimer?.cancel();
    _careReminderTimer = null;
    final care = state.session.careReminders;
    if (!care.waterEnabled && !care.bedtimeEnabled) return;
    _careReminderTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => checkCareRemindersNow(),
    );
  }

  /// Evaluates local hydration & bedtime care schedules and dispatches gentle
  /// OS notifications at most once per scheduled window per day.
  Future<List<CareReminderTrigger>> checkCareRemindersNow({
    DateTime? now,
  }) async {
    final care = state.session.careReminders;
    if (!care.waterEnabled && !care.bedtimeEnabled) return const [];
    final current = now ?? DateTime.now();
    final localStore = ref.read(localStoreProvider);
    final fired = await localStore.loadFiredCareReminderKeys();
    final pruned = _careScheduler.pruneFiredKeys(fired, current);

    final triggers = _careScheduler.evaluate(
      config: care,
      now: current,
      firedSlotKeys: pruned,
      isSoloMode: state.session.isSoloMode,
      partnerNickname: state.partnerState.nickname,
    );
    if (triggers.isEmpty) {
      if (pruned.length != fired.length) {
        await localStore.saveFiredCareReminderKeys(pruned);
      }
      return const [];
    }

    final bridge = ref.read(telemetryBridgeProvider);
    final updatedFired = {...pruned};
    for (final trigger in triggers) {
      updatedFired.add(trigger.slotKey);
      await bridge.showLocalNotification(
        title: trigger.title,
        body: trigger.body,
      );
    }
    await localStore.saveFiredCareReminderKeys(updatedFired);
    return triggers;
  }

  /// Called by [LvHomeShell] when the app returns to foreground. Refreshes OS
  /// permission health, triggers care reminders, heals stale Realtime links,
  /// flushes queued offline ciphertext, and catches up missed partner events.
  Future<void> onAppResumed() async {
    await _bootstrapFuture;
    await refreshPermissionHealth();
    await checkCareRemindersNow();

    if (state.session.isSoloMode) {
      await refreshMyTelemetryNow();
      return;
    }

    if (state.session.isPaired && _transport != null) {
      final connected = await _transport!.ensureRealtimeConnected();
      state = state.copyWith(isRealtimeConnected: connected);
      await flushPendingOutbox();

      final now = DateTime.now();
      final shouldSync = _lastCloudSyncAt == null ||
          now.difference(_lastCloudSyncAt!) >= const Duration(seconds: 45);
      if (shouldSync) {
        await _syncAfterActivePairing();
      }
    }
  }

  /// Persists and applies the native background location sampling power mode
  /// (`adaptive`, `powerSaver`, `highAccuracy`) across Android & iOS.
  Future<void> updateLocationPowerMode(LocationPowerMode mode) async {
    await _bootstrapFuture;
    state = state.copyWith(
      session: state.session.copyWith(locationPowerMode: mode),
    );
    await ref.read(localStoreProvider).saveLocationPowerMode(mode);
    await ref.read(telemetryBridgeProvider).setLocationPowerMode(mode);
  }

  /// Removes a single personal diary/timeline entry in Solo mode.
  Future<void> deleteSoloTimelineItem(String id) async {
    if (!state.session.isSoloMode) return;
    final next = state.timeline.where((e) => e.id != id).toList();
    state = state.copyWith(timeline: next);
    await ref.read(localStoreProvider).saveSoloTimeline(next);
  }

  Future<void> _syncOutboxState() async {
    final coupleId = state.session.coupleId;
    final pending = coupleId.isNotEmpty
        ? _outbox.pendingForCouple(coupleId)
        : const <PendingEncryptedUpload>[];
    final pendingIds = coupleId.isNotEmpty
        ? _outbox.pendingTimelineIdsForCouple(coupleId)
        : const <String>{};
    state = state.copyWith(
      pendingOutboxCount: pending.length,
      pendingTimelineItemIds: pendingIds,
    );
    await ref.read(localStoreProvider).saveEncryptedOutbox(_outbox.allItems);
  }

  void _scheduleOutboxRetry() {
    _outboxRetryTimer?.cancel();
    final coupleId = state.session.coupleId;
    if (coupleId.isEmpty || _outbox.pendingForCouple(coupleId).isEmpty) {
      _outboxRetryStep = 0;
      return;
    }
    const delaysSec = [5, 15, 30, 60];
    final delaySec = delaysSec[_outboxRetryStep.clamp(0, delaysSec.length - 1)];
    if (_outboxRetryStep < delaysSec.length - 1) {
      _outboxRetryStep += 1;
    }
    _outboxRetryTimer = Timer(Duration(seconds: delaySec), () {
      unawaited(flushPendingOutbox());
    });
  }

  /// Encrypts [payload] on-device and uploads it; if the network is offline or
  /// transiently broken (subway/elevator/handoff), stores ONLY the ciphertext
  /// envelope inside the persistent [EncryptedSyncOutbox] for automatic retry.
  Future<bool> _publishEventResilient({
    required String category,
    required Map<String, dynamic> payload,
    String? timelineItemId,
    String? coalesceKey,
  }) async {
    final transport = _transport;
    if (transport == null) return false;

    if (transport.isDemoMode) {
      await transport.publishEvent(category: category, payload: payload);
      state = state.copyWith(
        lastCiphertextPreview: transport.lastSentEnvelope,
      );
      return true;
    }

    final coupleId = transport.currentCoupleId;
    if (coupleId.isEmpty) return false;

    final prepared = await transport.encryptEventForOutbox(
      category: category,
      payload: payload,
    );
    if (prepared == null) return false;

    state = state.copyWith(lastCiphertextPreview: prepared.envelope);

    try {
      await transport.uploadEncryptedEvent(
        wireCategory: prepared.wireCategory,
        envelope: prepared.envelope,
      );
      if (_outbox.pendingForCouple(coupleId).isNotEmpty) {
        unawaited(flushPendingOutbox());
      }
      return true;
    } catch (_) {
      _outbox.enqueue(
        PendingEncryptedUpload(
          id: timelineItemId ?? _uuid.v4(),
          coupleId: coupleId,
          wireCategory: prepared.wireCategory,
          envelope: prepared.envelope,
          queuedAt: DateTime.now(),
          timelineItemId: timelineItemId,
          coalesceKey: coalesceKey,
        ),
      );
      await _syncOutboxState();
      _scheduleOutboxRetry();
      return false;
    }
  }

  /// Encrypts a daily phone/footprint snapshot on-device and uploads it,
  /// coalescing by `(coupleId, dayKey)` inside the offline encrypted outbox on failure.
  Future<bool> _publishDailySnapshotResilient({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final transport = _transport;
    if (transport == null) return false;

    if (transport.isDemoMode) {
      await transport.publishDailySnapshot(
        dayKey: dayKey,
        reportJson: reportJson,
      );
      state = state.copyWith(
        lastCiphertextPreview: transport.lastSentEnvelope,
      );
      return true;
    }

    final coupleId = transport.currentCoupleId;
    if (coupleId.isEmpty) return false;

    final envelope = await transport.encryptDailySnapshotForOutbox(
      dayKey: dayKey,
      reportJson: reportJson,
    );
    if (envelope == null) return false;

    state = state.copyWith(lastCiphertextPreview: envelope);

    try {
      await transport.uploadEncryptedDailySnapshot(
        dayKey: dayKey,
        envelope: envelope,
      );
      if (_outbox.pendingForCouple(coupleId).isNotEmpty) {
        unawaited(flushPendingOutbox());
      }
      return true;
    } catch (_) {
      _outbox.enqueue(
        PendingEncryptedUpload(
          id: 'snapshot:$coupleId:$dayKey',
          coupleId: coupleId,
          wireCategory: 'daily_snapshot',
          envelope: envelope,
          queuedAt: DateTime.now(),
          isDailySnapshot: true,
          dayKey: dayKey,
          coalesceKey: 'snapshot:$dayKey',
        ),
      );
      await _syncOutboxState();
      _scheduleOutboxRetry();
      return false;
    }
  }

  /// Attempts to upload all pending encrypted outbox records for the active
  /// couple in FIFO order. Returns the number of successfully uploaded items.
  Future<int> flushPendingOutbox() {
    if (_activeFlushFuture != null) return _activeFlushFuture!;
    final future = _runFlushPendingOutbox();
    _activeFlushFuture = future;
    future.whenComplete(() {
      if (identical(_activeFlushFuture, future)) {
        _activeFlushFuture = null;
      }
    });
    return future;
  }

  Future<int> _runFlushPendingOutbox() async {
    final transport = _transport;
    if (transport == null || transport.isDemoMode) return 0;
    final coupleId = transport.currentCoupleId;
    if (coupleId.isEmpty) return 0;

    final pending = _outbox.pendingForCouple(coupleId);
    if (pending.isEmpty) return 0;

    _outboxRetryTimer?.cancel();
    var flushed = 0;

    for (final entry in pending) {
      try {
        if (entry.isDailySnapshot && entry.dayKey != null) {
          await transport.uploadEncryptedDailySnapshot(
            dayKey: entry.dayKey!,
            envelope: entry.envelope,
          );
        } else {
          await transport.uploadEncryptedEvent(
            wireCategory: entry.wireCategory,
            envelope: entry.envelope,
          );
        }
        _outbox.removeById(entry.id);
        flushed += 1;
        _outboxRetryStep = 0;
      } catch (_) {
        _outbox.incrementAttempt(entry.id);
        break;
      }
    }
    await _syncOutboxState();
    if (_outbox.pendingForCouple(coupleId).isNotEmpty) {
      _scheduleOutboxRetry();
    }
    return flushed;
  }

  void _hydrateTodayLocalBuffers(String todayKey, DailyPhoneReport? savedToday) {
    _localTodayKey = todayKey;
    _todayMyTrack.clear();
    _todayMyNetworkIntervals.clear();
    _todayMySensitiveEvents.clear();
    if (savedToday != null) {
      _todayMyTrack.addAll(savedToday.trackPoints);
      _todayMyNetworkIntervals.addAll(savedToday.networkIntervals);
      _todayMySensitiveEvents.addAll(savedToday.sensitiveEvents);
      _todayMyAppUsages = List.of(savedToday.appUsages);
      _todayMyUnlockCount = savedToday.unlockCount;
      _todayMyScreenTimeMinutes = savedToday.screenTimeMinutes;
      _todayMyLastUnlockAt = savedToday.lastUnlockAt;
    } else {
      _todayMyAppUsages = const [];
      _todayMyUnlockCount = 0;
      _todayMyScreenTimeMinutes = 0;
      _todayMyLastUnlockAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
  }

  void _ensureTodayBufferDate(DateTime now) {
    final todayKey = _dayKey(now);
    if (_localTodayKey != todayKey) {
      _hydrateTodayLocalBuffers(todayKey, null);
    }
  }

  /// Restores real partner profile, encrypted event history, and BOTH partners'
  /// 7-day footprint/phone-report snapshots once a live Supabase couple is active.
  Future<void> _syncAfterActivePairing() async {
    final transport = _transport;
    if (transport == null || transport.isDemoMode) return;
    try {
      final history = await transport.fetchHistoryAndSnapshots();
      final localReports = await ref.read(localStoreProvider).loadDailyReports();
      final partner = history.partnerProfile;
      final profileSync = history.latestPartnerProfileSync;
      final todayKey = _dayKey(DateTime.now());

      _partnerLastHeartbeatAt = partner?.lastHeartbeatAt;

      final hasPartnerLoc = history.latestPartnerLocation != null;
      final partnerPhotoCleared = profileSync?.avatarImageCleared == true;
      final resolvedPartnerPhoto = partnerPhotoCleared
          ? null
          : (profileSync?.avatarImageB64 ??
              history.latestPartnerLocation?.avatarImageB64 ??
              state.partnerState.avatarImageB64);
      final resolvedPartnerAvatarKey = profileSync?.avatarKey ??
          history.latestPartnerLocation?.avatarKey ??
          partner?.avatarKey ??
          state.partnerState.avatarKey;
      final resolvedPartnerAvatarEmoji = profileSync?.avatarEmoji ??
          history.latestPartnerLocation?.avatarEmoji ??
          partner?.avatarEmoji ??
          state.partnerState.avatarEmoji;

      PartnerLiveState nextPartner;
      if (history.latestPartnerLocation != null) {
        nextPartner = history.latestPartnerLocation!.copyWith(
          nickname: profileSync?.nickname ??
              history.latestPartnerLocation!.nickname,
          avatarKey: resolvedPartnerAvatarKey,
          avatarEmoji: resolvedPartnerAvatarEmoji,
          avatarImageB64: resolvedPartnerPhoto,
          clearAvatarImage: partnerPhotoCleared,
          moodId: profileSync?.moodId ??
              history.latestPartnerLocation!.moodId ??
              state.partnerState.moodId,
          deviceModel: profileSync?.deviceModel ??
              partner?.deviceModel ??
              history.latestPartnerLocation!.deviceModel,
        );
      } else {
        nextPartner = state.partnerState.copyWith(
          userId: partner?.userId ?? state.session.partnerUserId,
          nickname:
              profileSync?.nickname ?? partner?.nickname ?? state.partnerState.nickname,
          avatarEmoji: resolvedPartnerAvatarEmoji,
          avatarKey: resolvedPartnerAvatarKey,
          avatarImageB64: resolvedPartnerPhoto,
          clearAvatarImage: partnerPhotoCleared,
          moodId: profileSync?.moodId ?? state.partnerState.moodId,
          deviceModel: profileSync?.deviceModel ??
              partner?.deviceModel ??
              state.partnerState.deviceModel,
        );
      }

      if (state.session.coupleId.isNotEmpty) {
        await ref.read(localStoreProvider).saveCachedPartnerProfile(
              state.session.coupleId,
              LocalUserProfile(
                nickname: nextPartner.nickname,
                avatarKey: nextPartner.avatarKey,
                avatarEmoji: nextPartner.avatarEmoji,
                avatarImageB64: nextPartner.avatarImageB64,
              ),
            );
      }

      // Merge cloud + local daily reports for ME (last 7 days) so local today
      // data is never overwritten and past cloud days are fully restored.
      final mergedMyReports = <String, DailyPhoneReport>{
        ...history.myDailyReports,
      };
      for (final entry in localReports.entries) {
        final cloudReport = mergedMyReports[entry.key];
        mergedMyReports[entry.key] = cloudReport != null
            ? _mergeDailyReport(entry.value, cloudReport)
            : entry.value;
      }
      if (mergedMyReports.containsKey(todayKey)) {
        _hydrateTodayLocalBuffers(todayKey, mergedMyReports[todayKey]);
        await ref.read(localStoreProvider).saveDailyReport(
              mergedMyReports[todayKey]!,
            );
      }

      final partnerReports = history.partnerDailyReports;
      final hasPartnerReport = partnerReports.values.any((r) => !r.isEmpty);

      final allDayKeys = <String>{
        ...partnerReports.keys,
        ...mergedMyReports.keys,
      }.toList()
        ..sort();

      final existingIds = state.timeline.map((e) => e.id).toSet();
      final newlySyncedIncoming = (_hasSyncedCloudTimeline && _activeTabIndex != 1)
          ? history.timeline
              .where((item) => !item.isMe && !existingIds.contains(item.id))
              .length
          : 0;
      _hasSyncedCloudTimeline = true;

      final resolvedAnniversary =
          state.session.anniversaryDate ?? profileSync?.anniversaryDate;
      if (state.session.anniversaryDate == null &&
          profileSync?.anniversaryDate != null) {
        await ref
            .read(localStoreProvider)
            .saveAnniversaryDate(profileSync!.anniversaryDate);
      }

      // Preserve any locally queued (pending outbox) timeline items not yet on server
      final pendingIds = state.session.coupleId.isNotEmpty
          ? _outbox.pendingTimelineIdsForCouple(state.session.coupleId)
          : const <String>{};
      final mergedTimeline = List<TimelineItem>.from(history.timeline);
      final syncedIds = mergedTimeline.map((e) => e.id).toSet();
      if (pendingIds.isNotEmpty) {
        for (final localItem in state.timeline) {
          if (pendingIds.contains(localItem.id) &&
              syncedIds.add(localItem.id)) {
            mergedTimeline.add(localItem);
          }
        }
        mergedTimeline.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      }
      _lastCloudSyncAt = DateTime.now();

      state = state.copyWith(
        session: state.session.copyWith(
          partnerNickname: nextPartner.nickname,
          anniversaryDate: resolvedAnniversary,
        ),
        partnerState: nextPartner,
        timeline: mergedTimeline,
        partnerDailyReports: partnerReports,
        myDailyReports: mergedMyReports,
        hasReceivedPartnerLocation: hasPartnerLoc,
        hasReceivedPartnerReport: hasPartnerReport,
        selectedDayKey:
            allDayKeys.isNotEmpty ? allDayKeys.last : todayKey,
        activeEmergency: history.pendingEmergency,
        unreadTimelineCount: state.unreadTimelineCount + newlySyncedIncoming,
      );

      await checkPartnerInactivityNow();
      await _pushHomeWidgetUpdate();

      // Sync our local avatar photo / mood / anniversary via E2EE if already
      // configured, ping partner for fresh GPS, and publish device telemetry.
      if (state.myState.hasAvatarPhoto ||
          state.myState.moodId != null ||
          state.session.anniversaryDate != null) {
        await _publishEncryptedProfileSync();
      }
      await transport.requestPartnerLiveLocation();
      await publishCurrentDeviceStateNow();
    } catch (_) {}
  }

  /// Refreshes cloud history & both partners' 7-day snapshots on demand.
  Future<void> refreshPartnerSnapshots() async {
    await _bootstrapFuture;
    await _syncAfterActivePairing();
  }

  Future<void> updateMyIdentityProfile({
    required String nickname,
    String? avatarEmoji,
    String? avatarKey,
    String? avatarImageB64,
    bool clearAvatarImage = false,
  }) async {
    await _bootstrapFuture;
    final trimmedName = nickname.trim().isEmpty ? '我' : nickname.trim();
    final resolvedKey = (avatarKey != null && kDefaultAvatarKeys.contains(avatarKey))
        ? avatarKey
        : (avatarEmoji != null
            ? inferAvatarKeyFromEmoji(avatarEmoji)
            : state.myState.avatarKey);
    final resolvedEmoji = avatarKey != null
        ? emojiForAvatarKey(resolvedKey)
        : (avatarEmoji ?? emojiForAvatarKey(resolvedKey));

    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    final updatedMe = state.myState.copyWith(
      nickname: trimmedName,
      avatarKey: resolvedKey,
      avatarEmoji: resolvedEmoji,
      avatarImageB64: avatarImageB64,
      clearAvatarImage: clearAvatarImage,
      deviceModel: snap?.deviceModel,
      updatedAt: DateTime.now(),
    );

    state = state.copyWith(
      session: state.session.copyWith(myNickname: trimmedName),
      myState: updatedMe,
    );

    await ref.read(localStoreProvider).saveUserProfile(
          LocalUserProfile(
            nickname: updatedMe.nickname,
            avatarKey: updatedMe.avatarKey,
            avatarEmoji: updatedMe.avatarEmoji,
            avatarImageB64: updatedMe.avatarImageB64,
          ),
        );

    await _transport?.updateMyProfile(
      nickname: updatedMe.nickname,
      avatarEmoji: updatedMe.avatarEmoji,
      avatarKey: updatedMe.avatarKey,
      deviceModel: snap?.deviceModel ?? updatedMe.deviceModel,
    );

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync(avatarImageCleared: clearAvatarImage);
    }
    await _pushHomeWidgetUpdate();
  }

  /// Saves a compressed JPEG photo avatar (<= 45KB) locally and syncs it
  /// strictly inside E2EE encrypted events (never unencrypted in Supabase).
  Future<void> updateMyAvatarPhoto(Uint8List jpegBytes) async {
    await _bootstrapFuture;
    if (jpegBytes.isEmpty) {
      throw const FormatException('头像图片内容为空');
    }
    if (jpegBytes.length > maxAvatarPhotoBytes) {
      throw const FormatException('头像照片超过 45KB 限制，请压缩后再试');
    }

    final b64 = base64Encode(jpegBytes);
    final updatedMe = state.myState.copyWith(
      avatarImageB64: b64,
      updatedAt: DateTime.now(),
    );
    state = state.copyWith(myState: updatedMe);

    await ref.read(localStoreProvider).saveUserProfile(
          LocalUserProfile(
            nickname: updatedMe.nickname,
            avatarKey: updatedMe.avatarKey,
            avatarEmoji: updatedMe.avatarEmoji,
            avatarImageB64: b64,
          ),
        );

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
    }
    await _pushHomeWidgetUpdate();
  }

  /// Removes the custom photo avatar and falls back to the illustrated avatar key.
  Future<void> clearMyAvatarPhoto() async {
    await _bootstrapFuture;
    final updatedMe = state.myState.copyWith(
      clearAvatarImage: true,
      updatedAt: DateTime.now(),
    );
    state = state.copyWith(myState: updatedMe);

    await ref.read(localStoreProvider).saveUserProfile(
          LocalUserProfile(
            nickname: updatedMe.nickname,
            avatarKey: updatedMe.avatarKey,
            avatarEmoji: updatedMe.avatarEmoji,
          ),
        );

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync(avatarImageCleared: true);
    }
    await _pushHomeWidgetUpdate();
  }

  Future<void> _publishEncryptedProfileSync({
    bool avatarImageCleared = false,
  }) async {
    final transport = _transport;
    if (transport == null) return;
    final now = DateTime.now();
    final payload = state.myState.copyWith(updatedAt: now).toJson(
          includeAvatarImage: !avatarImageCleared,
          profileOnly: true,
          avatarImageCleared: avatarImageCleared,
        );
    if (state.session.anniversaryDate != null) {
      payload['anniversary_date'] =
          state.session.anniversaryDate!.toIso8601String();
    }
    await _publishEventResilient(
      category: 'profile_sync',
      coalesceKey: 'profile_sync',
      payload: payload,
    );
    _lastAvatarSyncedAt = now;
    _lastAvatarSyncedB64 = avatarImageCleared ? null : state.myState.avatarImageB64;
  }

  /// Updates my live mood badge (`happy`, `missing`, `working`, `slacking`,
  /// `sleepy`, `eating`), persists locally, broadcasts encrypted `profile_sync`,
  /// and optionally emits a cute timeline status note when changed.
  Future<void> updateMyMood(
    String moodId, {
    bool emitTimelineNote = true,
  }) async {
    await _bootstrapFuture;
    final normalized = kMoodIds.contains(moodId.trim().toLowerCase())
        ? moodId.trim().toLowerCase()
        : kMoodIds.first;
    final previousMood = state.myState.moodId;
    final now = DateTime.now();

    final updatedMe = state.myState.copyWith(
      moodId: normalized,
      updatedAt: now,
    );
    state = state.copyWith(myState: updatedMe);
    await ref.read(localStoreProvider).saveMyMoodId(normalized);

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
    }
    if ((state.session.status == PairingStatus.active ||
            state.session.isSoloMode) &&
        emitTimelineNote &&
        previousMood != normalized) {
      final label = kMoodLabels[normalized] ?? normalized;
      await _appendAndPublishTimeline(
        TimelineItem(
          id: _uuid.v4(),
          senderId: state.session.myUserId,
          isMe: true,
          kind: TimelineKind.autoReport,
          text: '我更新了此刻心情：$label',
          subLabel: '实时心情状态',
          metadata: {'mood_id': normalized},
          linkedTabIndex: 0,
          timestamp: now,
        ),
      );
    }
  }

  /// Persists the couple's anniversary date locally and syncs it inside E2EE
  /// `profile_sync` when paired.
  Future<void> updateAnniversaryDate(DateTime date) async {
    await _bootstrapFuture;
    final normalized = DateTime(date.year, date.month, date.day);
    state = state.copyWith(
      session: state.session.copyWith(anniversaryDate: normalized),
    );
    await ref.read(localStoreProvider).saveAnniversaryDate(normalized);
    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
    }
  }

  /// Persists local gentle care reminder preferences (water & bedtime).
  Future<void> updateCareReminders(CareReminderConfig config) async {
    await _bootstrapFuture;
    state = state.copyWith(
      session: state.session.copyWith(careReminders: config),
    );
    await ref.read(localStoreProvider).saveCareReminders(config);
    _syncCareReminderTimer();
    if (config.waterEnabled || config.bedtimeEnabled) {
      unawaited(checkCareRemindersNow());
    }
  }

  /// Enters real Single-User (Solo) mode so a user can use the app directly
  /// with their own real GPS, footprints, phone report, geofences, avatar, and
  /// personal timeline without fake showcase data — and pair with a partner
  /// anytime later.
  Future<void> enterSoloMode() async {
    await _bootstrapFuture;
    _inactivityCheckTimer?.cancel();
    _hasSyncedCloudTimeline = false;

    final localStore = ref.read(localStoreProvider);
    await localStore.savePreferredMode('solo');

    // Keep live Supabase transport alive if already connected so pairing later
    // works instantly; dispose Demo loopback transport so fake partner replies
    // never fire in real Solo mode.
    if (_transport is DemoE2eeSyncTransport) {
      await _eventSub?.cancel();
      await _typingSub?.cancel();
      await _pairingSub?.cancel();
      await _pingSub?.cancel();
      await _connSub?.cancel();
      _eventSub = null;
      _typingSub = null;
      _pairingSub = null;
      _pingSub = null;
      _connSub = null;
      await _transport?.dispose();
      _transport = null;
    }

    final now = DateTime.now();
    final todayKey = _dayKey(now);
    final savedProfile = await localStore.loadUserProfile() ??
        LocalUserProfile(
          nickname: state.myState.nickname,
          avatarKey: state.myState.avatarKey,
          avatarEmoji: state.myState.avatarEmoji,
          avatarImageB64: state.myState.avatarImageB64,
        );
    final savedGeofences = await localStore.loadGeofences();
    final savedLocalReports = await localStore.loadDailyReports();
    final savedMoodId = await localStore.loadMyMoodId();
    final savedAnniversary = await localStore.loadAnniversaryDate();
    final savedCareReminders = await localStore.loadCareReminders();
    final resolvedUserId = (_transport?.currentUserId.isNotEmpty ?? false)
        ? _transport!.currentUserId
        : 'me_local';
    final savedSoloTimeline = await localStore.loadSoloTimeline(
      currentUserId: resolvedUserId,
    );

    _hydrateTodayLocalBuffers(todayKey, savedLocalReports[todayKey]);

    final clean = _buildCleanCloudState(
      now,
      todayKey,
      state.config,
      savedProfile: savedProfile,
      savedGeofences: savedGeofences,
      savedLocalReports: savedLocalReports,
      savedSoloTimeline: savedSoloTimeline,
      savedMoodId: savedMoodId,
      savedAnniversaryDate: savedAnniversary,
      savedCareReminders: savedCareReminders,
      isSoloMode: true,
    );

    state = clean.copyWith(
      isInitialized: true,
      permissionHealth: state.permissionHealth,
      permissionWizardDismissed: state.permissionWizardDismissed,
      needsPermissionWizard: false,
      backgroundGuardRunning: state.backgroundGuardRunning,
      myState: clean.myState.copyWith(userId: resolvedUserId),
      session: clean.session.copyWith(
        coupleId: '',
        myUserId: resolvedUserId,
        partnerUserId: '',
        safetyFingerprint: '------',
        isDemoMode: false,
        isSoloMode: true,
        status: PairingStatus.unpaired,
        mapEngine: state.session.mapEngine,
        locationPowerMode: state.session.locationPowerMode,
      ),
    );

    _reportEngine = AutoReportEngine(
      senderId: resolvedUserId,
      isMe: true,
      geofences: state.geofences,
      useSelfPronoun: true,
    );

    await _hydrateMyTelemetryLocally();
    await refreshPermissionHealth();
    await _pushHomeWidgetUpdate();
  }

  /// Refreshes my own local native device telemetry (GPS, battery, network,
  /// unlock count, screen time & app usage) immediately — works in Solo,
  /// Paired, and Demo modes alike.
  Future<bool> refreshMyTelemetryNow() async {
    await _bootstrapFuture;
    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (snap == null) {
      await refreshPermissionHealth();
      return false;
    }
    await _applyMyNativeSnapshot(
      snap,
      uploadToCloud: state.session.isPaired,
    );
    await refreshPermissionHealth();
    return snap.lat != null && snap.lng != null;
  }

  /// Clears locally accumulated Solo daily reports & personal timeline entries
  /// while keeping the user's profile, avatar, and custom geofences intact.
  Future<void> clearLocalSoloData() async {
    await _bootstrapFuture;
    final localStore = ref.read(localStoreProvider);
    await localStore.clearDailyData();
    await localStore.clearSoloTimeline();
    final todayKey = _dayKey(DateTime.now());
    _hydrateTodayLocalBuffers(todayKey, null);
    state = state.copyWith(
      timeline: const [],
      myDailyReports: const {},
      selectedDayKey: todayKey,
      unreadTimelineCount: 0,
      statusBannerMessage: '已清空本地单人足迹、手机报告与个人记录',
    );
  }

  Future<void> enterLocalDemoMode() async {
    _inactivityCheckTimer?.cancel();
    _hasSyncedCloudTimeline = false;
    final e2ee = ref.read(e2eeServiceProvider);
    final localStore = ref.read(localStoreProvider);
    await localStore.savePreferredMode('demo');
    await _transport?.dispose();
    final demo = DemoE2eeSyncTransport(e2ee: e2ee);
    await demo.initialize();
    _transport = demo;

    final now = DateTime.now();
    final todayKey = _dayKey(now);
    final showcase = _buildInitialShowcaseState(now, todayKey);
    final savedProfile = await localStore.loadUserProfile();
    final savedGeofences = await localStore.loadGeofences();
    final savedMoodId = await localStore.loadMyMoodId();
    final savedAnniversary = await localStore.loadAnniversaryDate();
    final savedCareReminders = await localStore.loadCareReminders();

    var myDemoState = savedProfile != null
        ? showcase.myState.copyWith(
            nickname: savedProfile.nickname,
            avatarKey: savedProfile.avatarKey,
            avatarEmoji: savedProfile.avatarEmoji,
            avatarImageB64: savedProfile.avatarImageB64,
            clearAvatarImage: !savedProfile.hasAvatarPhoto,
          )
        : showcase.myState;
    if (savedMoodId != null) {
      myDemoState = myDemoState.copyWith(moodId: savedMoodId);
    }

    state = showcase.copyWith(
      isInitialized: true,
      config: state.config,
      geofences: savedGeofences ?? showcase.geofences,
      permissionHealth: state.permissionHealth,
      permissionWizardDismissed: state.permissionWizardDismissed,
      needsPermissionWizard: false,
      myState: myDemoState,
      session: showcase.session.copyWith(
        coupleId: demo.currentCoupleId,
        myUserId: demo.currentUserId,
        partnerUserId: demo.partnerUserId,
        myNickname: savedProfile?.nickname ?? showcase.session.myNickname,
        safetyFingerprint: demo.safetyFingerprint,
        isDemoMode: true,
        isSoloMode: false,
        status: PairingStatus.active,
        mapEngine: state.session.mapEngine,
        locationPowerMode: state.session.locationPowerMode,
        anniversaryDate: savedAnniversary ?? showcase.session.anniversaryDate,
        careReminders: savedCareReminders,
      ),
    );

    _reportEngine = AutoReportEngine(
      senderId: demo.currentUserId,
      isMe: true,
      geofences: state.geofences,
    );
    _bindTransportStreams(demo);
    await _pushHomeWidgetUpdate();
  }

  /// Queries live OS permission status and updates [LvAppState.permissionHealth]
  /// and [LvAppState.needsPermissionWizard].
  Future<PermissionHealthSnapshot> refreshPermissionHealth() async {
    final bridge = ref.read(telemetryBridgeProvider);
    final fetched = await bridge.fetchPermissionHealth();
    if (fetched == null) {
      return state.permissionHealth;
    }
    final shouldShowWizard = !state.session.isDemoMode &&
        state.session.status == PairingStatus.active &&
        !state.permissionWizardDismissed &&
        !fetched.isAllGranted;
    state = state.copyWith(
      permissionHealth: fetched,
      needsPermissionWizard: shouldShowWizard,
    );
    return fetched;
  }

  Future<void> dismissPermissionWizard() async {
    await ref.read(localStoreProvider).setPermissionWizardDismissed(true);
    state = state.copyWith(
      permissionWizardDismissed: true,
      needsPermissionWizard: false,
    );
  }

  void reopenPermissionWizard() {
    state = state.copyWith(needsPermissionWizard: true);
  }

  /// Checks whether the partner has been inactive (>12h during daytime) and
  /// appends a gentle care reminder card if triggered.
  Future<void> checkPartnerInactivityNow({DateTime? now}) async {
    if (state.session.isDemoMode ||
        state.session.status != PairingStatus.active) {
      return;
    }
    final latestPartnerReport = state.partnerDailyReports.isNotEmpty
        ? state.partnerDailyReports[
            (state.partnerDailyReports.keys.toList()..sort()).last]
        : null;

    DateTime? latestActivity;
    final candidates = <DateTime>[
      if (state.hasReceivedPartnerLocation) state.partnerState.updatedAt,
      ?_partnerLastHeartbeatAt,
      if (latestPartnerReport != null &&
          latestPartnerReport.lastUnlockAt.millisecondsSinceEpoch > 0)
        latestPartnerReport.lastUnlockAt,
    ];
    for (final ts in candidates) {
      if (latestActivity == null || ts.isAfter(latestActivity)) {
        latestActivity = ts;
      }
    }

    final alertItem = _reportEngine?.checkPartnerInactivity(
      partnerUserId: state.partnerState.userId,
      partnerNickname: state.partnerState.nickname,
      lastActivityAt: latestActivity,
      now: now,
    );
    if (alertItem != null) {
      state = state.copyWith(
        timeline: [...state.timeline, alertItem],
        unreadTimelineCount: _activeTabIndex == 1
            ? state.unreadTimelineCount
            : state.unreadTimelineCount + 1,
      );
      await ref.read(telemetryBridgeProvider).showLocalNotification(
            title: '关心提醒 · 绿了么',
            body: alertItem.text,
          );
    }
  }

  Future<void> _hydrateMyTelemetryLocally() async {
    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (snap == null) return;
    await _applyMyNativeSnapshot(snap, uploadToCloud: false);
  }

  /// Captures native device telemetry immediately, updates local persistence,
  /// and uploads encrypted live location + daily phone report snapshot.
  Future<void> publishCurrentDeviceStateNow() async {
    final transport = _transport;
    if (transport == null || state.session.status != PairingStatus.active) {
      return;
    }
    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (snap == null) return;
    await _applyMyNativeSnapshot(snap, uploadToCloud: true);
  }

  Future<void> _applyMyNativeSnapshot(
    NativeDeviceTelemetry snap, {
    required bool uploadToCloud,
  }) async {
    final now = DateTime.now();
    _ensureTodayBufferDate(now);
    final dayKey = _dayKey(now);

    final hasRealCoords = snap.lat != null && snap.lng != null;
    final point =
        hasRealCoords ? GeoPoint(snap.lat!, snap.lng!) : state.myState.point;

    String placeName = state.myState.placeName;
    if (hasRealCoords &&
        (_lastGeocodedPoint == null ||
            CoordConverter.haversineMeters(_lastGeocodedPoint!, point) > 60)) {
      final resolved = await reverseGeocode(point);
      if (resolved != null && resolved.isNotEmpty) {
        placeName = resolved;
        _lastGeocodedPoint = point;
      }
    }

    final updatedMe = state.myState.copyWith(
      point: point,
      speedKmh: snap.speedKmh,
      motionMode: snap.isWalkingWithPhone
          ? MotionMode.walking
          : state.myState.motionMode,
      batteryPct: snap.batteryPct,
      isCharging: snap.isCharging,
      networkKind: snap.networkKind,
      wifiSsid: snap.wifiSsid,
      clearWifiSsid: snap.networkKind != NetworkKind.wifi,
      deviceModel: snap.deviceModel,
      isMockLocation: snap.isMockLocationDetected,
      placeName: placeName,
      updatedAt: now,
    );

    // Update local today's track, network intervals, unlock count & app usages
    if (hasRealCoords &&
        (_todayMyTrack.isEmpty ||
            CoordConverter.haversineMeters(_todayMyTrack.last.point, point) >
                20)) {
      _todayMyTrack.add(
        TrackPoint(
          point: point,
          timestamp: now,
          speedKmh: snap.speedKmh,
          placeName: placeName,
        ),
      );
    }

    _mergeNetworkIntervalsFromNativeOrSample(
      nativeIntervals: snap.networkIntervals,
      currentLabel: updatedMe.networkDisplay,
      isWifi: snap.networkKind == NetworkKind.wifi,
      now: now,
    );

    if (snap.unlockCount > _todayMyUnlockCount) {
      _todayMyUnlockCount = snap.unlockCount;
    }
    if (snap.lastUnlockAt != null &&
        snap.lastUnlockAt!.isAfter(_todayMyLastUnlockAt)) {
      _todayMyLastUnlockAt = snap.lastUnlockAt!;
    } else if (_todayMyUnlockCount > 0 &&
        _todayMyLastUnlockAt.millisecondsSinceEpoch <= 0) {
      _todayMyLastUnlockAt = now;
    }
    if (snap.screenTimeMinutes > _todayMyScreenTimeMinutes) {
      _todayMyScreenTimeMinutes = snap.screenTimeMinutes;
    }
    if (snap.appUsages.isNotEmpty) {
      _todayMyAppUsages = snap.appUsages;
    }
    if (snap.isMockLocationDetected &&
        !_todayMySensitiveEvents.contains('系统检测到疑似模拟定位')) {
      _todayMySensitiveEvents.add('系统检测到疑似模拟定位');
    }

    final myDaily = _buildCurrentMyDailyReport(dayKey);
    await ref.read(localStoreProvider).saveDailyReport(myDaily);

    final nextMyReports = Map<String, DailyPhoneReport>.from(
      state.myDailyReports,
    )..[dayKey] = myDaily;

    state = state.copyWith(
      myState: updatedMe,
      myDailyReports: nextMyReports,
      hasMyRealLocation: state.hasMyRealLocation || hasRealCoords,
    );

    await _pushHomeWidgetUpdate();

    if (!uploadToCloud) return;
    final transport = _transport;
    if (transport == null || state.session.status != PairingStatus.active) {
      return;
    }

    if (state.session.shareLocation &&
        (hasRealCoords || state.hasMyRealLocation || state.session.isDemoMode)) {
      final includeAvatar = _shouldIncludeAvatarInLiveLocation(updatedMe, now);
      await _publishEventResilient(
        category: 'location_live',
        coalesceKey: 'location_live',
        payload: updatedMe.toJson(includeAvatarImage: includeAvatar),
      );
      if (includeAvatar) {
        _lastAvatarSyncedAt = now;
        _lastAvatarSyncedB64 = updatedMe.avatarImageB64;
      }
    }

    if (state.session.sharePhoneReport) {
      final uploaded = await _publishDailySnapshotResilient(
        dayKey: dayKey,
        reportJson: myDaily.toJson(),
      );
      if (uploaded) {
        _lastSnapshotUploadedAt = now;
      }
    }
  }

  bool _shouldIncludeAvatarInLiveLocation(
    PartnerLiveState me,
    DateTime now,
  ) {
    if (!me.hasAvatarPhoto) return false;
    if (_lastAvatarSyncedB64 != me.avatarImageB64) return true;
    if (_lastAvatarSyncedAt == null) return true;
    return now.difference(_lastAvatarSyncedAt!) >= const Duration(minutes: 30);
  }

  void _mergeNetworkIntervalsFromNativeOrSample({
    required List<NetworkInterval> nativeIntervals,
    required String currentLabel,
    required bool isWifi,
    required DateTime now,
  }) {
    if (nativeIntervals.isNotEmpty) {
      final merged = _mergeNetworkIntervalLists(
        _todayMyNetworkIntervals,
        nativeIntervals,
      );
      _todayMyNetworkIntervals
        ..clear()
        ..addAll(merged);
      return;
    }

    final formattedLabel = isWifi && !currentLabel.startsWith('WiFi:')
        ? 'WiFi:$currentLabel'
        : currentLabel;

    if (_todayMyNetworkIntervals.isEmpty) {
      _todayMyNetworkIntervals.add(
        NetworkInterval(
          label: formattedLabel,
          startTime: now,
          endTime: now,
          isWifi: isWifi,
        ),
      );
      return;
    }

    final last = _todayMyNetworkIntervals.last;
    if (last.label == formattedLabel && last.isWifi == isWifi) {
      _todayMyNetworkIntervals[_todayMyNetworkIntervals.length - 1] =
          last.copyWith(endTime: now);
    } else {
      _todayMyNetworkIntervals[_todayMyNetworkIntervals.length - 1] =
          last.copyWith(endTime: now);
      _todayMyNetworkIntervals.add(
        NetworkInterval(
          label: formattedLabel,
          startTime: now,
          endTime: now,
          isWifi: isWifi,
        ),
      );
    }
  }

  DailyPhoneReport _buildCurrentMyDailyReport(String dayKey) {
    return DailyPhoneReport(
      dayKey: dayKey,
      screenTimeMinutes: _todayMyScreenTimeMinutes,
      unlockCount: _todayMyUnlockCount,
      lastUnlockAt: _todayMyLastUnlockAt,
      appOpenCount: _todayMyAppUsages.fold(0, (a, b) => a + b.openCount),
      sensitiveCount: _todayMySensitiveEvents.length,
      sensitiveEvents: List.of(_todayMySensitiveEvents),
      networkIntervals: List.of(_todayMyNetworkIntervals),
      appUsages: List.of(_todayMyAppUsages),
      trackPoints: List.of(_todayMyTrack),
    );
  }

  void _listenNativeTelemetry() {
    final bridge = ref.read(telemetryBridgeProvider);
    _nativeSub?.cancel();
    _nativeSub = bridge.telemetryEvents.listen((raw) async {
      // Handle lockscreen EmergencyAlertActivity "确认收到" tap callback.
      if (raw['emergency_acked'] == true) {
        await acknowledgeEmergency();
        return;
      }

      final canRecordLocally = state.session.isSoloMode ||
          (state.session.shareLocation &&
              state.session.status == PairingStatus.active);
      if (!canRecordLocally) {
        return;
      }

      final now = DateTime.now();
      _ensureTodayBufferDate(now);
      final dayKey = _dayKey(now);

      final rawLat = (raw['lat'] as num?)?.toDouble();
      final rawLng = (raw['lng'] as num?)?.toDouble();
      final hasCoords = rawLat != null && rawLng != null;
      final point =
          hasCoords ? GeoPoint(rawLat, rawLng) : state.myState.point;

      final battery =
          (raw['battery_pct'] as num?)?.toInt() ?? state.myState.batteryPct;
      final isCharging =
          raw['is_charging'] as bool? ?? state.myState.isCharging;
      final netKind = NetworkKindX.fromName(raw['network_type'] as String?);
      final wifiSsid = netKind == NetworkKind.wifi
          ? (raw['wifi_ssid'] as String? ?? state.myState.wifiSsid)
          : null;
      final speedKmh = (raw['speed_kmh'] as num?)?.toDouble() ?? 0;
      final isWalkingWithPhone = raw['is_walking_with_phone'] == true;
      final motion = isWalkingWithPhone
          ? MotionMode.walking
          : MotionModeX.fromName(raw['motion'] as String?);
      final isMock = raw['is_mock'] as bool? ?? false;
      final justUnlocked = raw['just_unlocked'] == true;

      String placeName = state.myState.placeName;
      if (hasCoords &&
          (_lastGeocodedPoint == null ||
              CoordConverter.haversineMeters(_lastGeocodedPoint!, point) >
                  60)) {
        final resolved = await reverseGeocode(point);
        if (resolved != null && resolved.isNotEmpty) {
          placeName = resolved;
          _lastGeocodedPoint = point;
        }
      }

      final updatedMe = state.myState.copyWith(
        point: point,
        speedKmh: speedKmh,
        motionMode: motion,
        batteryPct: battery,
        isCharging: isCharging,
        networkKind: netKind,
        wifiSsid: wifiSsid,
        clearWifiSsid: netKind != NetworkKind.wifi,
        isMockLocation: isMock,
        placeName: placeName,
        updatedAt: now,
      );

      // Update local daily buffers & persist so restarting never loses today's data.
      if (hasCoords &&
          (_todayMyTrack.isEmpty ||
              CoordConverter.haversineMeters(_todayMyTrack.last.point, point) >
                  20)) {
        _todayMyTrack.add(
          TrackPoint(
            point: point,
            timestamp: now,
            speedKmh: speedKmh,
            placeName: placeName,
          ),
        );
      }

      final rawIntervals = (raw['network_intervals'] as List?) ?? const [];
      final parsedNativeIntervals = <NetworkInterval>[];
      for (final item in rawIntervals) {
        if (item is Map) {
          try {
            parsedNativeIntervals.add(
              NetworkInterval.fromJson(Map<String, dynamic>.from(item)),
            );
          } catch (_) {}
        }
      }
      _mergeNetworkIntervalsFromNativeOrSample(
        nativeIntervals: parsedNativeIntervals,
        currentLabel: updatedMe.networkDisplay,
        isWifi: netKind == NetworkKind.wifi,
        now: now,
      );

      final nativeUnlockCount = (raw['unlock_count'] as num?)?.toInt();
      if (nativeUnlockCount != null && nativeUnlockCount > _todayMyUnlockCount) {
        _todayMyUnlockCount = nativeUnlockCount;
      } else if (justUnlocked) {
        _todayMyUnlockCount += 1;
      }
      final rawLastUnlock = raw['last_unlock_at'];
      DateTime? nativeLastUnlock;
      if (rawLastUnlock is String && rawLastUnlock.isNotEmpty) {
        nativeLastUnlock = DateTime.tryParse(rawLastUnlock);
      } else if (rawLastUnlock is num && rawLastUnlock > 0) {
        nativeLastUnlock =
            DateTime.fromMillisecondsSinceEpoch(rawLastUnlock.toInt());
      }
      if (nativeLastUnlock != null &&
          nativeLastUnlock.isAfter(_todayMyLastUnlockAt)) {
        _todayMyLastUnlockAt = nativeLastUnlock;
      } else if (justUnlocked) {
        _todayMyLastUnlockAt = now;
      }
      final rawScreenMins = (raw['screen_time_minutes'] as num?)?.toInt();
      if (rawScreenMins != null && rawScreenMins > _todayMyScreenTimeMinutes) {
        _todayMyScreenTimeMinutes = rawScreenMins;
      }
      if (isMock && !_todayMySensitiveEvents.contains('系统检测到疑似模拟定位')) {
        _todayMySensitiveEvents.add('系统检测到疑似模拟定位');
      }

      final myDaily = _buildCurrentMyDailyReport(dayKey);
      await ref.read(localStoreProvider).saveDailyReport(myDaily);

      final nextMyReports = Map<String, DailyPhoneReport>.from(
        state.myDailyReports,
      )..[dayKey] = myDaily;

      state = state.copyWith(
        myState: updatedMe,
        myDailyReports: nextMyReports,
        hasMyRealLocation: state.hasMyRealLocation || hasCoords,
      );

      await _pushHomeWidgetUpdate();

      final prevNet = _lastObservedNativeNetwork;
      _lastObservedNativeNetwork = netKind;
      final recoveredOrSwitchedOnline = netKind != NetworkKind.offline &&
          prevNet != null &&
          prevNet != netKind;

      if (!state.session.isSoloMode &&
          state.session.status == PairingStatus.active) {
        if (recoveredOrSwitchedOnline && _transport != null) {
          final connected = await _transport!.ensureRealtimeConnected();
          state = state.copyWith(isRealtimeConnected: connected);
          if (state.pendingOutboxCount > 0) {
            await flushPendingOutbox();
          }
          if (prevNet == NetworkKind.offline) {
            unawaited(_syncAfterActivePairing());
          }
        }

        if (hasCoords || state.hasMyRealLocation || state.session.isDemoMode) {
          final includeAvatar =
              _shouldIncludeAvatarInLiveLocation(updatedMe, now);
          await _publishEventResilient(
            category: 'location_live',
            coalesceKey: 'location_live',
            payload: updatedMe.toJson(includeAvatarImage: includeAvatar),
          );
          if (includeAvatar) {
            _lastAvatarSyncedAt = now;
            _lastAvatarSyncedB64 = updatedMe.avatarImageB64;
          }
        }

        // Periodically upload compact daily encrypted snapshot every 10 minutes
        if (_lastSnapshotUploadedAt == null ||
            now.difference(_lastSnapshotUploadedAt!) >=
                const Duration(minutes: 10)) {
          await publishCurrentDeviceStateNow();
        }
      }

      if (state.session.isSoloMode || state.session.shareAutoReport) {
        final generated = _reportEngine?.processSample(
              TelemetrySample(
                timestamp: now,
                point: point,
                speedKmh: speedKmh,
                motionMode: motion,
                batteryPct: battery,
                isCharging: isCharging,
                networkKind: netKind,
                wifiSsid: wifiSsid,
                justUnlocked: justUnlocked,
                isScreenOn: raw['is_screen_on'] == true,
                isMockLocation: isMock,
                endedCallDurationSec:
                    (raw['call_duration_sec'] as num?)?.toInt(),
                dailyScreenMinutes: _todayMyScreenTimeMinutes,
                isWalkingWithPhone: isWalkingWithPhone,
              ),
            ) ??
            const [];

        for (final item in generated) {
          await _appendAndPublishTimeline(item);
        }
      }
    });
  }

  void _handleIncomingDecryptedEvent(DecryptedIncomingEvent event) {
    switch (event.category) {
      case 'location_live':
      case 'profile_sync':
        final isProfileOnly = event.category == 'profile_sync' ||
            event.payload['profile_only'] == true;
        final avatarCleared = event.payload['avatar_image_cleared'] == true;
        final rawAvatarB64 = event.payload['avatar_image_b64'] as String?;
        final rawMood = event.payload['mood_id'] as String?;
        final resolvedMood =
            (rawMood != null && kMoodIds.contains(rawMood)) ? rawMood : null;
        final rawAnniv = event.payload['anniversary_date'] as String?;
        DateTime? syncedAnniversary;
        if (rawAnniv != null && rawAnniv.isNotEmpty) {
          final parsed = DateTime.tryParse(rawAnniv);
          if (parsed != null) {
            syncedAnniversary = DateTime(parsed.year, parsed.month, parsed.day);
            unawaited(
              ref.read(localStoreProvider).saveAnniversaryDate(syncedAnniversary),
            );
          }
        }

        if (isProfileOnly) {
          final rawKey = event.payload['avatar_key'] as String?;
          final updatedPartner = state.partnerState.copyWith(
            nickname: event.payload['nickname'] as String? ??
                state.partnerState.nickname,
            avatarEmoji: event.payload['avatar_emoji'] as String? ??
                state.partnerState.avatarEmoji,
            avatarKey: (rawKey != null && kDefaultAvatarKeys.contains(rawKey))
                ? rawKey
                : state.partnerState.avatarKey,
            avatarImageB64: avatarCleared
                ? null
                : (rawAvatarB64 != null && rawAvatarB64.isNotEmpty
                    ? rawAvatarB64
                    : state.partnerState.avatarImageB64),
            clearAvatarImage: avatarCleared,
            moodId: resolvedMood ?? state.partnerState.moodId,
            deviceModel: event.payload['device_model'] as String? ??
                state.partnerState.deviceModel,
          );
          state = state.copyWith(
            session: state.session.copyWith(
              partnerNickname: updatedPartner.nickname,
              anniversaryDate: syncedAnniversary ?? state.session.anniversaryDate,
            ),
            partnerState: updatedPartner,
            lastCiphertextPreview: event.rawEnvelope,
          );
          if (state.session.isPaired && state.session.coupleId.isNotEmpty) {
            unawaited(
              ref.read(localStoreProvider).saveCachedPartnerProfile(
                    state.session.coupleId,
                    LocalUserProfile(
                      nickname: updatedPartner.nickname,
                      avatarKey: updatedPartner.avatarKey,
                      avatarEmoji: updatedPartner.avatarEmoji,
                      avatarImageB64: updatedPartner.avatarImageB64,
                    ),
                  ),
            );
          }
        } else {
          var live = PartnerLiveState.fromJson(event.payload);
          if (avatarCleared) {
            live = live.copyWith(clearAvatarImage: true);
          } else if (!live.hasAvatarPhoto &&
              state.partnerState.hasAvatarPhoto) {
            live = live.copyWith(
              avatarImageB64: state.partnerState.avatarImageB64,
            );
          }
          if (live.moodId == null && state.partnerState.moodId != null) {
            live = live.copyWith(moodId: state.partnerState.moodId);
          }
          _partnerLastHeartbeatAt = live.updatedAt;
          state = state.copyWith(
            session: state.session.copyWith(
              partnerNickname: live.nickname,
              anniversaryDate: syncedAnniversary ?? state.session.anniversaryDate,
            ),
            partnerState: live,
            hasReceivedPartnerLocation: true,
            lastCiphertextPreview: event.rawEnvelope,
          );
          if (state.session.isPaired && state.session.coupleId.isNotEmpty) {
            unawaited(
              ref.read(localStoreProvider).saveCachedPartnerProfile(
                    state.session.coupleId,
                    LocalUserProfile(
                      nickname: live.nickname,
                      avatarKey: live.avatarKey,
                      avatarEmoji: live.avatarEmoji,
                      avatarImageB64: live.avatarImageB64,
                    ),
                  ),
            );
          }
        }
        unawaited(_pushHomeWidgetUpdate());
        break;
      case 'chat':
      case 'auto_report':
      case 'sensitive':
      case 'plugin_ext':
        final item = TimelineItem.fromJson(
          event.payload,
          currentUserId: state.session.myUserId,
        );
        if (state.timeline.any((existing) => existing.id == item.id)) {
          return;
        }
        if (!item.isMe) {
          _partnerLastHeartbeatAt = item.timestamp;
        }
        final shouldIncrementUnread = !item.isMe && _activeTabIndex != 1;
        state = state.copyWith(
          timeline: [...state.timeline, item],
          unreadTimelineCount: shouldIncrementUnread
              ? state.unreadTimelineCount + 1
              : state.unreadTimelineCount,
          lastCiphertextPreview: event.rawEnvelope,
        );
        // Trigger local OS notification banner after on-device E2EE decryption
        if (!item.isMe && !state.session.isDemoMode) {
          final body = item.hasAudio
              ? '发来一条 ${item.audioDurationSec ?? 1}″ 端到端加密语音'
              : item.hasImage
                  ? (item.text.isEmpty || item.text == '[加密照片]'
                      ? '发来一张端到端加密照片'
                      : '发来一张照片：${item.text}')
                  : item.text;
          ref.read(telemetryBridgeProvider).showLocalNotification(
                title: '${state.partnerState.nickname} · 绿了么',
                body: body,
              );
        }
        break;
      case 'emergency':
        final alert = EmergencyAlert.fromJson(event.payload, isIncoming: true);
        state = state.copyWith(
          activeEmergency: alert,
          lastCiphertextPreview: event.rawEnvelope,
        );
        ref.read(telemetryBridgeProvider).triggerNativeEmergencyAlarm(
              senderName: alert.senderName,
              message: alert.message,
            );
        break;
      case 'emergency_ack':
        final ackItem = TimelineItem(
          id: _uuid.v4(),
          senderId: event.senderId,
          isMe: false,
          kind: TimelineKind.highlightCard,
          reportType: AutoReportType.arrivedPlace,
          text: '对方已确认收到你的紧急联系',
          subLabel: '紧急回执',
          timestamp: DateTime.now(),
        );
        state = state.copyWith(
          timeline: [...state.timeline, ackItem],
          unreadTimelineCount: _activeTabIndex == 1
              ? state.unreadTimelineCount
              : state.unreadTimelineCount + 1,
          lastCiphertextPreview: event.rawEnvelope,
        );
        break;
    }
  }

  Future<void> _pushHomeWidgetUpdate() async {
    if (state.session.isSoloMode) {
      final me = state.myState;
      final hh = me.updatedAt.hour.toString().padLeft(2, '0');
      final mm = me.updatedAt.minute.toString().padLeft(2, '0');
      await ref.read(telemetryBridgeProvider).updateHomeWidget(
            partnerName: '${me.nickname} · 个人守护',
            distanceText: '个人守护模式',
            placeName: me.placeName,
            batteryPct: me.batteryPct,
            isCharging: me.isCharging,
            statusText: '${me.motionMode.label} · ${me.networkDisplay}',
            updatedTime: '$hh:$mm',
          );
      return;
    }

    final partner = state.partnerState;
    final hh = partner.updatedAt.hour.toString().padLeft(2, '0');
    final mm = partner.updatedAt.minute.toString().padLeft(2, '0');
    final distanceText =
        (state.session.isDemoMode ||
                (state.hasReceivedPartnerLocation && state.hasMyRealLocation))
            ? '我们相距 ${state.formattedDistance}'
            : '等待对方同步位置';
    final statusText =
        (state.session.isDemoMode || state.hasReceivedPartnerLocation)
            ? '${partner.motionMode.label} · ${partner.networkDisplay}'
            : '端到端加密守护中';

    await ref.read(telemetryBridgeProvider).updateHomeWidget(
          partnerName: partner.nickname,
          distanceText: distanceText,
          placeName: partner.placeName,
          batteryPct: partner.batteryPct,
          isCharging: partner.isCharging,
          statusText: statusText,
          updatedTime: '$hh:$mm',
        );
  }

  Future<void> _appendAndPublishTimeline(TimelineItem item) async {
    final nextTimeline = [...state.timeline, item];
    state = state.copyWith(timeline: nextTimeline);

    if (state.session.isSoloMode) {
      await ref.read(localStoreProvider).saveSoloTimeline(nextTimeline);
      return;
    }

    final category = switch (item.kind) {
      TimelineKind.chat => 'chat',
      TimelineKind.autoReport => 'auto_report',
      TimelineKind.highlightCard =>
        item.reportType == AutoReportType.sensitiveAlert
            ? 'sensitive'
            : 'auto_report',
    };
    await _publishEventResilient(
      category: category,
      payload: item.toJson(),
      timelineItemId: item.id,
    );
  }

  Future<void> sendChatMessage(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final item = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: trimmed,
      timestamp: DateTime.now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a compressed JPEG photo (<= 160KB) encrypted end-to-end inside chat.
  Future<void> sendPhotoMessage(
    Uint8List jpegBytes, {
    String? caption,
  }) async {
    if (jpegBytes.isEmpty) {
      throw const FormatException('照片数据为空');
    }
    if (jpegBytes.length > maxChatPhotoBytes) {
      throw const FormatException('照片超过 160KB 加密传输上限，请压缩后再发送');
    }
    final cleanCaption = caption?.trim() ?? '';
    final item = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: cleanCaption.isNotEmpty ? cleanCaption : '[加密照片]',
      imageB64: base64Encode(jpegBytes),
      timestamp: DateTime.now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a compressed AAC voice message (<= 150KB) encrypted end-to-end inside chat.
  Future<void> sendVoiceMessage(String audioB64, int durationSec) async {
    var cleaned = audioB64.trim();
    final commaIdx = cleaned.indexOf(',');
    if (cleaned.startsWith('data:') && commaIdx != -1) {
      cleaned = cleaned.substring(commaIdx + 1).trim();
    }
    if (cleaned.isEmpty) {
      throw const FormatException('语音数据为空');
    }
    int byteLength;
    try {
      byteLength = base64Decode(cleaned).length;
    } catch (_) {
      byteLength = utf8.encode(cleaned).length;
    }
    if (byteLength > maxVoiceAudioBytes) {
      throw const FormatException('语音超过 150KB 加密传输上限，请缩短录音时长');
    }
    final safeDuration = durationSec < 1 ? 1 : durationSec;
    final item = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: '[语音消息 $safeDuration″]',
      audioB64: cleaned,
      audioDurationSec: safeDuration,
      timestamp: DateTime.now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a cute quick-poke / care sticker encrypted end-to-end inside chat.
  Future<void> sendQuickSticker(String stickerId, String text) async {
    final normalizedId =
        kQuickStickerIds.contains(stickerId) ? stickerId : 'miss_you';
    final display = text.trim().isNotEmpty
        ? text.trim()
        : (kQuickStickerLabels[normalizedId] ?? '拍了拍你');
    final item = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: display,
      stickerId: normalizedId,
      timestamp: DateTime.now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a one-tap care reminder sticker (`miss_you`, `drink_water`,
  /// `good_night`, `safe_home`, `hug`) to the partner.
  Future<void> pokePartner(String stickerId, {String? customText}) async {
    final fallback = kQuickStickerLabels[stickerId] ?? '想你啦，记得照顾好自己';
    await sendQuickSticker(stickerId, customText ?? fallback);
  }

  Future<void> setMyTypingStatus(bool isTyping) async {
    await _transport?.sendTypingStatus(isTyping);
  }

  Future<void> sendEmergencyAlert(String message) async {
    final alert = EmergencyAlert(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      senderName: state.session.myNickname,
      message: message.trim().isEmpty ? '请马上回复我！急事！' : message.trim(),
      createdAt: DateTime.now(),
      isIncoming: false,
      location: state.myState.point,
    );
    final feedItem = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.highlightCard,
      reportType: AutoReportType.sensitiveAlert,
      text: '我发起了紧急联系：${alert.message}',
      subLabel: '静音穿透强提醒',
      timestamp: alert.createdAt,
      linkedTabIndex: 0,
    );
    state = state.copyWith(
      timeline: [...state.timeline, feedItem],
    );
    await _publishEventResilient(
      category: 'emergency',
      payload: alert.toJson(),
      timelineItemId: feedItem.id,
    );
  }

  /// Triggers an incoming E2EE-encrypted emergency alert in Demo Mode so users
  /// can test the full-screen ripple emergency alarm immediately.
  Future<void> simulateIncomingEmergency() async {
    await _bootstrapFuture;
    final transport = _transport;
    if (transport is DemoE2eeSyncTransport) {
      await transport.injectPartnerEncryptedEvent(
        category: 'emergency',
        payload: EmergencyAlert(
          id: _uuid.v4(),
          senderId: state.partnerState.userId,
          senderName: state.partnerState.nickname,
          message: '请马上回复我！急事！',
          createdAt: DateTime.now(),
          isIncoming: true,
          location: state.partnerState.point,
        ).toJson(),
      );
    }
  }

  Future<void> acknowledgeEmergency() async {
    final active = state.activeEmergency;
    if (active == null) return;
    final ackItem = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.autoReport,
      text: '已确认收到 ${active.senderName} 的紧急联系',
      timestamp: DateTime.now(),
    );
    // Dismiss full-screen alarm immediately for snappy UX, then dispatch E2EE ack.
    state = state.copyWith(
      clearEmergency: true,
      timeline: [...state.timeline, ackItem],
    );
    await ref.read(telemetryBridgeProvider).stopNativeEmergencyAlarm();
    await _publishEventResilient(
      category: 'emergency_ack',
      payload: {
        'alert_id': active.id,
        'acked_at': DateTime.now().toIso8601String(),
      },
    );
  }

  /// Simulates partner movement & automatic check-ins through real E2EE in demo mode.
  Future<void> simulatePartnerNextEvent() async {
    await _bootstrapFuture;
    final transport = _transport;
    if (transport is! DemoE2eeSyncTransport) return;

    final steps = [
      (
        point: const GeoPoint(30.6312, 104.0672),
        speed: 4.5,
        mode: MotionMode.walking,
        place: '武侯区广和二街南站公园',
        wifi: 'sweet_cafe',
        net: NetworkKind.wifi,
        battery: 88,
        charging: false,
        eventText: 'Ta 到达了 广和二街南站公园',
        type: AutoReportType.arrivedPlace,
        kind: TimelineKind.autoReport,
        linkedPlace: '武侯区广和二街南站公园',
        linkedTabIndex: 2,
      ),
      (
        point: const GeoPoint(30.6425, 104.0724),
        speed: 34.0,
        mode: MotionMode.driving,
        place: '二环高架 · 正在乘车移动',
        wifi: null,
        net: NetworkKind.mobile5g,
        battery: 84,
        charging: true,
        eventText: '手机开始充电 84% · 切换到了 5G 流量',
        type: AutoReportType.chargingStarted,
        kind: TimelineKind.autoReport,
        linkedPlace: null,
        linkedTabIndex: 3,
      ),
      (
        point: const GeoPoint(30.6548, 104.0785),
        speed: 0.0,
        mode: MotionMode.still,
        place: '春熙路 · 财富中心',
        wifi: 'Office_5G',
        net: NetworkKind.wifi,
        battery: 94,
        charging: false,
        eventText: 'Ta 结束了接打电话 1分05秒',
        type: AutoReportType.callEnded,
        kind: TimelineKind.highlightCard,
        linkedPlace: null,
        linkedTabIndex: 3,
      ),
      (
        point: const GeoPoint(30.6562, 104.0698),
        speed: 3.8,
        mode: MotionMode.walking,
        place: '天府广场西侧步道',
        wifi: null,
        net: NetworkKind.mobile5g,
        battery: 79,
        charging: false,
        eventText: 'Ta 还没入睡，刚刚解锁了手机',
        type: AutoReportType.lateNightUnlock,
        kind: TimelineKind.highlightCard,
        linkedPlace: null,
        linkedTabIndex: 3,
      ),
    ];

    final step = steps[_demoStepIndex % steps.length];
    _demoStepIndex++;

    final updatedPartner = state.partnerState.copyWith(
      point: step.point,
      speedKmh: step.speed,
      motionMode: step.mode,
      placeName: step.place,
      wifiSsid: step.wifi,
      clearWifiSsid: step.wifi == null,
      networkKind: step.net,
      batteryPct: step.battery,
      isCharging: step.charging,
      updatedAt: DateTime.now(),
    );

    await transport.injectPartnerEncryptedEvent(
      category: 'location_live',
      payload: updatedPartner.toJson(),
    );
    await transport.injectPartnerEncryptedEvent(
      category: 'auto_report',
      payload: TimelineItem(
        id: _uuid.v4(),
        senderId: updatedPartner.userId,
        isMe: false,
        kind: step.kind,
        reportType: step.type,
        text: step.eventText,
        subLabel: step.kind == TimelineKind.highlightCard ? '端到端加密自动报备' : null,
        linkedPlace: step.linkedPlace,
        linkedTabIndex: step.linkedTabIndex,
        timestamp: DateTime.now(),
      ).toJson(),
    );
  }

  Future<String> generatePairingInviteCode() async {
    await _bootstrapFuture;
    if (_transport == null) {
      throw StateError('请先在「设置 → 云端 / 自托管后端配置」连接同步后端，再生成双人邀请码');
    }
    final code = await _transport!.createInviteCode();
    state = state.copyWith(
      session: state.session.copyWith(inviteCode: code),
    );
    return code;
  }

  Future<void> redeemPairingInviteCode(String code) async {
    await _bootstrapFuture;
    if (_transport == null) {
      throw StateError('请先在「设置 → 云端 / 自托管后端配置」连接同步后端，再输入邀请码配对');
    }
    final paired = await _transport!.acceptInviteCode(code);
    await ref.read(localStoreProvider).savePreferredMode(null);
    state = state.copyWith(
      session: state.session.copyWith(
        coupleId: paired.coupleId,
        partnerUserId: paired.partnerUserId,
        status: PairingStatus.active,
        safetyFingerprint: paired.safetyFingerprint,
        isDemoMode: _transport!.isDemoMode,
        isSoloMode: false,
        clearInviteCode: true,
      ),
      statusBannerMessage: '双向配对成功！安全指纹 ${paired.safetyFingerprint}',
    );
    _reportEngine = AutoReportEngine(
      senderId: state.session.myUserId,
      isMe: true,
      geofences: state.geofences,
      useSelfPronoun: false,
    );
    await _syncAfterActivePairing();
    await refreshPermissionHealth();
    _startInactivityMonitor();
  }

  void selectDayKey(String dayKey) {
    if (state.partnerDailyReports.containsKey(dayKey) ||
        state.myDailyReports.containsKey(dayKey) ||
        state.sortedDayKeys.contains(dayKey)) {
      state = state.copyWith(selectedDayKey: dayKey);
    }
  }

  void requestTabNavigation(
    int tabIndex, {
    String? focusPlace,
    bool? focusIsPartner,
  }) {
    state = state.copyWith(
      pendingTabIndex: tabIndex,
      pendingFocusPlace: focusPlace,
      pendingFocusIsPartner: focusIsPartner,
    );
  }

  void clearPendingNavigation() {
    state = state.copyWith(clearPendingNavigation: true);
  }

  void clearStatusBanner() {
    state = state.copyWith(clearBanner: true);
  }

  void switchMapEngine(MapEngineType engine) {
    state = state.copyWith(
      session: state.session.copyWith(mapEngine: engine),
    );
    unawaited(ref.read(localStoreProvider).saveMapEngine(engine));
  }

  Future<void> toggleBackgroundGuard(bool enable) async {
    final bridge = ref.read(telemetryBridgeProvider);
    if (enable) {
      await bridge.requestCorePermissions();
      final started = await bridge.startBackgroundGuard(
        powerMode: state.session.locationPowerMode,
      );
      state = state.copyWith(backgroundGuardRunning: started || enable);
      final snap = await bridge.fetchDeviceTelemetry();
      if (snap != null) {
        await _applyMyNativeSnapshot(
          snap,
          uploadToCloud: state.session.status == PairingStatus.active,
        );
      }
      await refreshPermissionHealth();
    } else {
      await bridge.stopBackgroundGuard();
      state = state.copyWith(backgroundGuardRunning: false);
    }
  }

  Future<void> toggleSharingOption({
    bool? shareLocation,
    bool? sharePhoneReport,
    bool? shareAutoReport,
  }) async {
    final next = state.session.copyWith(
      shareLocation: shareLocation,
      sharePhoneReport: sharePhoneReport,
      shareAutoReport: shareAutoReport,
    );
    state = state.copyWith(session: next);

    // Anti-stalkerware transparent notification: turning off a toggle honestly
    // emits a sensitive transparency notice to the partner.
    final disabledLabels = <String>[];
    if (shareLocation == false) disabledLabels.add('实时定位');
    if (sharePhoneReport == false) disabledLabels.add('手机使用报告');
    if (shareAutoReport == false) disabledLabels.add('自动报备');
    if (disabledLabels.isNotEmpty && state.session.hasPartner) {
      await _appendAndPublishTimeline(
        TimelineItem(
          id: _uuid.v4(),
          senderId: state.session.myUserId,
          isMe: true,
          kind: TimelineKind.highlightCard,
          reportType: AutoReportType.sensitiveAlert,
          text: '敏感记录：我暂停了「${disabledLabels.join('、')}」共享',
          subLabel: '双向透明隐私通知',
          timestamp: DateTime.now(),
          linkedTabIndex: 3,
        ),
      );
    }
  }

  void addGeofence(GeofencePlace place) {
    final next = [...state.geofences, place];
    _reportEngine?.updateGeofences(next);
    state = state.copyWith(geofences: next);
    unawaited(ref.read(localStoreProvider).saveGeofences(next));
  }

  void updateGeofence(GeofencePlace updated) {
    final exists = state.geofences.any((e) => e.id == updated.id);
    final next = exists
        ? state.geofences
            .map((e) => e.id == updated.id ? updated : e)
            .toList()
        : [...state.geofences, updated];
    _reportEngine?.updateGeofences(next);
    state = state.copyWith(geofences: next);
    unawaited(ref.read(localStoreProvider).saveGeofences(next));
  }

  void removeGeofence(String id) {
    final next = state.geofences.where((e) => e.id != id).toList();
    _reportEngine?.updateGeofences(next);
    state = state.copyWith(geofences: next);
    unawaited(ref.read(localStoreProvider).saveGeofences(next));
  }

  Future<void> togglePauseAllSharing() async {
    final isPaused = state.session.status == PairingStatus.paused;
    state = state.copyWith(
      session: state.session.copyWith(
        status: isPaused ? PairingStatus.active : PairingStatus.paused,
      ),
    );
    await _appendAndPublishTimeline(
      TimelineItem(
        id: _uuid.v4(),
        senderId: state.session.myUserId,
        isMe: true,
        kind: TimelineKind.highlightCard,
        reportType: AutoReportType.sensitiveAlert,
        text: isPaused ? '我已恢复双向状态共享' : '敏感记录：我已暂时开启「暂停共享」',
        subLabel: '隐私状态变更',
        timestamp: DateTime.now(),
        linkedTabIndex: 3,
      ),
    );
  }

  Future<void> dissolvePairingAndWipe() async {
    _inactivityCheckTimer?.cancel();
    _outboxRetryTimer?.cancel();
    _outboxRetryStep = 0;
    _hasSyncedCloudTimeline = false;
    _outbox.clearAll();
    await _transport?.dissolveAndWipe();
    await ref.read(keyStoreProvider).wipeCoupleSecret();
    final localStore = ref.read(localStoreProvider);
    await localStore.clearDailyData();
    await localStore.clearSoloTimeline();
    await localStore.clearCachedPartnerProfile();
    await localStore.clearEncryptedOutbox();
    await localStore.savePreferredMode(null);
    _hydrateTodayLocalBuffers(_dayKey(DateTime.now()), null);
    state = state.copyWith(
      session: state.session.copyWith(
        coupleId: '',
        partnerUserId: '',
        safetyFingerprint: '------',
        status: PairingStatus.unpaired,
        isSoloMode: false,
        clearInviteCode: true,
      ),
      timeline: const [],
      partnerDailyReports: const {},
      myDailyReports: const {},
      hasReceivedPartnerLocation: false,
      hasReceivedPartnerReport: false,
      needsPermissionWizard: false,
      unreadTimelineCount: 0,
      pendingOutboxCount: 0,
      pendingTimelineItemIds: const {},
      statusBannerMessage: '已解除配对并销毁端侧密钥与云端密文',
    );
  }

  Future<void> saveCloudConfig({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required String amapWebKey,
  }) async {
    await ref.read(keyStoreProvider).saveRuntimeConfig(
          supabaseUrl: supabaseUrl,
          supabaseAnonKey: supabaseAnonKey,
          amapWebKey: amapWebKey,
        );
    await _bootstrap();
  }

  /// Resolves a canonical WGS-84 coordinate to a Chinese street address
  /// (used by visual geofence crosshair placement & live telemetry).
  Future<String?> reverseGeocodeCoordinate(GeoPoint wgsPoint) =>
      reverseGeocode(wgsPoint);

  /// Optional online reverse geocoding via AMap REST (if key present) or OSM Nominatim.
  Future<String?> reverseGeocode(GeoPoint wgsPoint) async {
    try {
      if (state.session.mapEngine == MapEngineType.amap &&
          state.config.amapWebKey.isNotEmpty) {
        final gcj = CoordConverter.wgs84ToGcj02(wgsPoint.lat, wgsPoint.lng);
        final uri = Uri.parse(
          'https://restapi.amap.com/v3/geocode/regeo?key=${state.config.amapWebKey}'
          '&location=${gcj.lng.toStringAsFixed(6)},${gcj.lat.toStringAsFixed(6)}&extensions=base',
        );
        final res = await http.get(uri).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final json = jsonDecode(res.body) as Map<String, dynamic>;
          return (json['regeocode'] as Map?)?['formatted_address'] as String?;
        }
      } else {
        final uri = Uri.parse(
          'https://nominatim.openstreetmap.org/reverse?format=jsonv2'
          '&lat=${wgsPoint.lat}&lon=${wgsPoint.lng}&accept-language=zh-CN',
        );
        final res = await http.get(
          uri,
          headers: {'User-Agent': 'LvLeMe-OpenSource/1.0'},
        ).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final json = jsonDecode(res.body) as Map<String, dynamic>;
          return json['display_name'] as String?;
        }
      }
    } catch (_) {}
    return null;
  }

  DailyPhoneReport _mergeDailyReport(
    DailyPhoneReport local,
    DailyPhoneReport cloud,
  ) {
    final mergedTracks = _mergeTrackPoints(local.trackPoints, cloud.trackPoints);
    final mergedNetworks = _mergeNetworkIntervalLists(
      local.networkIntervals,
      cloud.networkIntervals,
    );
    final mergedSensitive = <String>{
      ...cloud.sensitiveEvents,
      ...local.sensitiveEvents,
    }.toList();
    final localAppMins =
        local.appUsages.fold(0, (sum, e) => sum + e.durationMinutes);
    final cloudAppMins =
        cloud.appUsages.fold(0, (sum, e) => sum + e.durationMinutes);
    final mergedApps =
        localAppMins >= cloudAppMins ? local.appUsages : cloud.appUsages;

    return DailyPhoneReport(
      dayKey: local.dayKey,
      screenTimeMinutes:
          math.max(local.screenTimeMinutes, cloud.screenTimeMinutes),
      unlockCount: math.max(local.unlockCount, cloud.unlockCount),
      lastUnlockAt: local.lastUnlockAt.isAfter(cloud.lastUnlockAt)
          ? local.lastUnlockAt
          : cloud.lastUnlockAt,
      appOpenCount: math.max(local.appOpenCount, cloud.appOpenCount),
      sensitiveCount: math.max(
        mergedSensitive.length,
        math.max(local.sensitiveCount, cloud.sensitiveCount),
      ),
      sensitiveEvents: mergedSensitive,
      networkIntervals: mergedNetworks,
      appUsages: mergedApps,
      trackPoints: mergedTracks,
    );
  }

  List<TrackPoint> _mergeTrackPoints(
    List<TrackPoint> a,
    List<TrackPoint> b,
  ) {
    if (a.isEmpty) return List.of(b);
    if (b.isEmpty) return List.of(a);
    final combined = [...a, ...b]
      ..sort((x, y) => x.timestamp.compareTo(y.timestamp));
    final deduped = <TrackPoint>[];
    for (final pt in combined) {
      if (deduped.isEmpty) {
        deduped.add(pt);
        continue;
      }
      final prev = deduped.last;
      final dtSec = pt.timestamp.difference(prev.timestamp).inSeconds.abs();
      final dist = CoordConverter.haversineMeters(prev.point, pt.point);
      if (dtSec <= 5 && dist <= 15) continue;
      deduped.add(pt);
    }
    return deduped;
  }

  List<NetworkInterval> _mergeNetworkIntervalLists(
    List<NetworkInterval> a,
    List<NetworkInterval> b,
  ) {
    if (a.isEmpty) return List.of(b);
    if (b.isEmpty) return List.of(a);
    final combined = [...a, ...b]
      ..sort((x, y) => x.startTime.compareTo(y.startTime));
    final merged = <NetworkInterval>[];
    for (final item in combined) {
      if (merged.isEmpty) {
        merged.add(item);
        continue;
      }
      final prev = merged.last;
      final sameNet = prev.label == item.label && prev.isWifi == item.isWifi;
      final overlapsOrTouches =
          item.startTime.difference(prev.endTime).inMinutes <= 2;
      if (sameNet && overlapsOrTouches) {
        merged[merged.length - 1] = prev.copyWith(
          endTime: item.endTime.isAfter(prev.endTime)
              ? item.endTime
              : prev.endTime,
        );
      } else {
        merged.add(item);
      }
    }
    return merged;
  }

  static String _dayKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  /// Clean initial cloud / solo state with ZERO fake demo data bleed.
  LvAppState _buildCleanCloudState(
    DateTime now,
    String todayKey,
    AppConfig config, {
    LocalUserProfile? savedProfile,
    LocalUserProfile? cachedPartnerProfile,
    List<GeofencePlace>? savedGeofences,
    Map<String, DailyPhoneReport> savedLocalReports = const {},
    List<TimelineItem> savedSoloTimeline = const [],
    String? savedMoodId,
    DateTime? savedAnniversaryDate,
    CareReminderConfig savedCareReminders = const CareReminderConfig(),
    bool isSoloMode = false,
  }) {
    final savedToday = savedLocalReports[todayKey];
    final lastLocalPoint =
        (savedToday != null && savedToday.trackPoints.isNotEmpty)
            ? savedToday.trackPoints.last
            : null;

    final myNick = savedProfile?.nickname ?? '我';
    final myAvatarKey = savedProfile?.avatarKey ?? 'avatar_bear';
    final myAvatarEmoji = savedProfile?.avatarEmoji ?? '🐻';
    final myAvatarPhoto = savedProfile?.avatarImageB64;

    final partnerNick = cachedPartnerProfile?.nickname ?? '另一半';
    final partnerAvatarKey = cachedPartnerProfile?.avatarKey ?? 'avatar_cat';
    final partnerAvatarEmoji = cachedPartnerProfile?.avatarEmoji ?? '🥑';
    final partnerAvatarPhoto = cachedPartnerProfile?.avatarImageB64;

    return LvAppState(
      isInitialized: false,
      config: config,
      session: CoupleSession(
        coupleId: '',
        myUserId: '',
        partnerUserId: '',
        myNickname: myNick,
        partnerNickname: partnerNick,
        status: PairingStatus.unpaired,
        safetyFingerprint: '------',
        isDemoMode: false,
        isSoloMode: isSoloMode,
        anniversaryDate: savedAnniversaryDate,
        careReminders: savedCareReminders,
      ),
      myState: PartnerLiveState(
        userId: '',
        nickname: myNick,
        avatarEmoji: myAvatarEmoji,
        avatarKey: myAvatarKey,
        avatarImageB64: myAvatarPhoto,
        moodId: savedMoodId,
        point: lastLocalPoint?.point ?? const GeoPoint(30.6574, 104.0658),
        speedKmh: 0,
        motionMode: MotionMode.unknown,
        batteryPct: 100,
        isCharging: false,
        networkKind: NetworkKind.wifi,
        wifiSsid: null,
        deviceModel: '本机设备',
        inApp: true,
        isMockLocation: false,
        placeName: lastLocalPoint?.placeName ?? '正在获取定位...',
        updatedAt: now,
      ),
      partnerState: PartnerLiveState(
        userId: '',
        nickname: partnerNick,
        avatarEmoji: partnerAvatarEmoji,
        avatarKey: partnerAvatarKey,
        avatarImageB64: partnerAvatarPhoto,
        point: lastLocalPoint?.point ?? const GeoPoint(30.6574, 104.0658),
        speedKmh: 0,
        motionMode: MotionMode.unknown,
        batteryPct: 0,
        isCharging: false,
        networkKind: NetworkKind.offline,
        wifiSsid: null,
        deviceModel: '等待同步',
        inApp: false,
        isMockLocation: false,
        placeName: '等待对方同步位置...',
        updatedAt: now,
      ),
      timeline: savedSoloTimeline,
      geofences: savedGeofences ?? const [],
      partnerDailyReports: const {},
      myDailyReports: savedLocalReports,
      selectedDayKey: todayKey,
      isPartnerTyping: false,
      backgroundGuardRunning: false,
      hasReceivedPartnerLocation: false,
      hasReceivedPartnerReport: false,
      hasMyRealLocation: lastLocalPoint != null,
    );
  }

  /// Rich local showcase state used ONLY when `session.isDemoMode == true`.
  LvAppState _buildInitialShowcaseState(DateTime now, String todayKey) {
    final dayStart = DateTime(now.year, now.month, now.day);
    final yesterday = dayStart.subtract(const Duration(days: 1));
    final twoDaysAgo = dayStart.subtract(const Duration(days: 2));

    final myLoc = const GeoPoint(30.6290, 104.0650);
    final partnerLoc = const GeoPoint(30.6312, 104.0672);

    final geofences = [
      const GeofencePlace(
        id: 'home',
        name: '家 · 鲁能星城外滩',
        category: 'home',
        center: GeoPoint(30.6215, 104.0598),
        radiusMeters: 180,
      ),
      const GeofencePlace(
        id: 'company',
        name: '公司 · 财富中心',
        category: 'company',
        center: GeoPoint(30.6548, 104.0785),
        radiusMeters: 200,
      ),
      const GeofencePlace(
        id: 'park',
        name: '南站公园',
        category: 'park',
        center: GeoPoint(30.6312, 104.0672),
        radiusMeters: 160,
      ),
    ];

    // Partner's rich trajectories
    final todayTrack = <TrackPoint>[
      TrackPoint(
        point: const GeoPoint(30.6215, 104.0598),
        timestamp: dayStart.add(const Duration(hours: 8, minutes: 10)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6216, 104.0599),
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 5)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6320, 104.0660),
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 22)),
        speedKmh: 28,
        placeName: '科华南路',
      ),
      TrackPoint(
        point: const GeoPoint(30.6445, 104.0732),
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 38)),
        speedKmh: 31,
        placeName: '人民南路三段',
      ),
      TrackPoint(
        point: const GeoPoint(30.6548, 104.0785),
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 52)),
        placeName: '公司 · 财富中心',
      ),
      TrackPoint(
        point: const GeoPoint(30.6549, 104.0786),
        timestamp: dayStart.add(const Duration(hours: 12, minutes: 15)),
        placeName: '公司 · 财富中心',
      ),
      TrackPoint(
        point: const GeoPoint(30.6435, 104.0720),
        timestamp: dayStart.add(const Duration(hours: 12, minutes: 42)),
        speedKmh: 18,
        placeName: '锦江大道',
      ),
      TrackPoint(
        point: const GeoPoint(30.6312, 104.0672),
        timestamp: dayStart.add(const Duration(hours: 13, minutes: 10)),
        placeName: '武侯区广和二街南站公园',
      ),
      TrackPoint(
        point: const GeoPoint(30.6313, 104.0673),
        timestamp: dayStart.add(const Duration(hours: 14, minutes: 15)),
        placeName: '武侯区广和二街南站公园',
      ),
    ];

    final yesterdayTrack = <TrackPoint>[
      TrackPoint(
        point: const GeoPoint(30.6215, 104.0598),
        timestamp: yesterday.add(const Duration(hours: 9, minutes: 0)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6216, 104.0599),
        timestamp: yesterday.add(const Duration(hours: 10, minutes: 30)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6574, 104.0658),
        timestamp: yesterday.add(const Duration(hours: 11, minutes: 15)),
        speedKmh: 22,
        placeName: '天府广场',
      ),
      TrackPoint(
        point: const GeoPoint(30.6575, 104.0659),
        timestamp: yesterday.add(const Duration(hours: 15, minutes: 20)),
        placeName: '天府广场商圈',
      ),
    ];

    final twoDaysAgoTrack = <TrackPoint>[
      TrackPoint(
        point: const GeoPoint(30.6215, 104.0598),
        timestamp: twoDaysAgo.add(const Duration(hours: 10, minutes: 0)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6217, 104.0597),
        timestamp: twoDaysAgo.add(const Duration(hours: 14, minutes: 10)),
        placeName: '家 · 鲁能星城外滩',
      ),
    ];

    // My own distinct trajectories so "Ta / 我" toggle showcases real dual tracks
    final myTodayTrack = <TrackPoint>[
      TrackPoint(
        point: const GeoPoint(30.6215, 104.0598),
        timestamp: dayStart.add(const Duration(hours: 8, minutes: 0)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6216, 104.0599),
        timestamp: dayStart.add(const Duration(hours: 8, minutes: 40)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.5902, 104.0641),
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 12)),
        speedKmh: 36,
        placeName: '交子大道金融城',
      ),
      TrackPoint(
        point: const GeoPoint(30.5904, 104.0643),
        timestamp: dayStart.add(const Duration(hours: 12, minutes: 25)),
        placeName: '金融城双子塔工作室',
      ),
      TrackPoint(
        point: const GeoPoint(30.6140, 104.0648),
        timestamp: dayStart.add(const Duration(hours: 12, minutes: 52)),
        speedKmh: 24,
        placeName: '天府大道北段',
      ),
      TrackPoint(
        point: myLoc,
        timestamp: dayStart.add(const Duration(hours: 13, minutes: 8)),
        speedKmh: 3.2,
        placeName: '武侯区广和一街步道',
      ),
      TrackPoint(
        point: const GeoPoint(30.6291, 104.0651),
        timestamp: dayStart.add(const Duration(hours: 13, minutes: 48)),
        placeName: '武侯区广和一街步道',
      ),
    ];

    final myYesterdayTrack = <TrackPoint>[
      TrackPoint(
        point: const GeoPoint(30.6215, 104.0598),
        timestamp: yesterday.add(const Duration(hours: 9, minutes: 30)),
        placeName: '家 · 鲁能星城外滩',
      ),
      TrackPoint(
        point: const GeoPoint(30.6382, 104.0412),
        timestamp: yesterday.add(const Duration(hours: 14, minutes: 10)),
        speedKmh: 16,
        placeName: '玉林西路手冲咖啡馆',
      ),
      TrackPoint(
        point: const GeoPoint(30.6383, 104.0413),
        timestamp: yesterday.add(const Duration(hours: 16, minutes: 40)),
        placeName: '玉林西路手冲咖啡馆',
      ),
    ];

    final todayReport = DailyPhoneReport(
      dayKey: todayKey,
      screenTimeMinutes: 525, // 8h 45m
      unlockCount: 24,
      lastUnlockAt: now.subtract(const Duration(minutes: 18)),
      appOpenCount: 38,
      sensitiveCount: 2,
      sensitiveEvents: const [
        '11:04 定位信号短暂离线 3 分钟（地下车库）',
        '13:20 切换网络：WiFi:Office_5G → 5G 流量',
      ],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: dayStart,
          endTime: dayStart.add(const Duration(hours: 9, minutes: 5)),
          isWifi: true,
        ),
        NetworkInterval(
          label: '5G 移动网络',
          startTime: dayStart.add(const Duration(hours: 9, minutes: 5)),
          endTime: dayStart.add(const Duration(hours: 9, minutes: 52)),
          isWifi: false,
        ),
        NetworkInterval(
          label: 'WiFi:Office_5G',
          startTime: dayStart.add(const Duration(hours: 9, minutes: 52)),
          endTime: dayStart.add(const Duration(hours: 12, minutes: 15)),
          isWifi: true,
        ),
        NetworkInterval(
          label: 'WiFi:sweet_cafe',
          startTime: dayStart.add(const Duration(hours: 13, minutes: 10)),
          endTime: now,
          isWifi: true,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.tencent.mm',
          appName: '微信',
          durationMinutes: 148,
          openCount: 42,
        ),
        AppUsageEntry(
          packageName: 'tv.danmaku.bili',
          appName: '哔哩哔哩',
          durationMinutes: 96,
          openCount: 11,
          isVideoOrSocial: true,
        ),
        AppUsageEntry(
          packageName: 'com.ss.android.ugc.aweme',
          appName: '抖音',
          durationMinutes: 82,
          openCount: 15,
          isVideoOrSocial: true,
        ),
        AppUsageEntry(
          packageName: 'top.lvleme.lvleme',
          appName: '绿了么',
          durationMinutes: 35,
          openCount: 19,
        ),
      ],
      trackPoints: todayTrack,
    );

    final yesterdayReport = DailyPhoneReport(
      dayKey: _dayKey(yesterday),
      screenTimeMinutes: 410,
      unlockCount: 19,
      lastUnlockAt: yesterday.add(const Duration(hours: 23, minutes: 42)),
      appOpenCount: 29,
      sensitiveCount: 0,
      sensitiveEvents: const [],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: yesterday,
          endTime: yesterday.add(const Duration(hours: 10, minutes: 30)),
          isWifi: true,
        ),
        NetworkInterval(
          label: '5G 移动网络',
          startTime: yesterday.add(const Duration(hours: 10, minutes: 30)),
          endTime: yesterday.add(const Duration(hours: 16, minutes: 0)),
          isWifi: false,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.tencent.mm',
          appName: '微信',
          durationMinutes: 112,
          openCount: 31,
        ),
        AppUsageEntry(
          packageName: 'tv.danmaku.bili',
          appName: '哔哩哔哩',
          durationMinutes: 64,
          openCount: 7,
          isVideoOrSocial: true,
        ),
      ],
      trackPoints: yesterdayTrack,
    );

    final twoDaysAgoReport = DailyPhoneReport(
      dayKey: _dayKey(twoDaysAgo),
      screenTimeMinutes: 365,
      unlockCount: 14,
      lastUnlockAt: twoDaysAgo.add(const Duration(hours: 22, minutes: 50)),
      appOpenCount: 21,
      sensitiveCount: 0,
      sensitiveEvents: const [],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: twoDaysAgo,
          endTime: twoDaysAgo.add(const Duration(hours: 23, minutes: 59)),
          isWifi: true,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.ss.android.ugc.aweme',
          appName: '抖音',
          durationMinutes: 74,
          openCount: 12,
          isVideoOrSocial: true,
        ),
      ],
      trackPoints: twoDaysAgoTrack,
    );

    final myTodayReport = DailyPhoneReport(
      dayKey: todayKey,
      screenTimeMinutes: 312, // 5h 12m
      unlockCount: 16,
      lastUnlockAt: now.subtract(const Duration(minutes: 4)),
      appOpenCount: 26,
      sensitiveCount: 0,
      sensitiveEvents: const [],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: dayStart,
          endTime: dayStart.add(const Duration(hours: 8, minutes: 40)),
          isWifi: true,
        ),
        NetworkInterval(
          label: '5G 移动网络',
          startTime: dayStart.add(const Duration(hours: 8, minutes: 40)),
          endTime: dayStart.add(const Duration(hours: 9, minutes: 12)),
          isWifi: false,
        ),
        NetworkInterval(
          label: 'WiFi:Studio_5G',
          startTime: dayStart.add(const Duration(hours: 9, minutes: 12)),
          endTime: dayStart.add(const Duration(hours: 12, minutes: 25)),
          isWifi: true,
        ),
        NetworkInterval(
          label: '5G 移动网络',
          startTime: dayStart.add(const Duration(hours: 12, minutes: 25)),
          endTime: now,
          isWifi: false,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.tencent.mm',
          appName: '微信',
          durationMinutes: 98,
          openCount: 28,
        ),
        AppUsageEntry(
          packageName: 'top.lvleme.lvleme',
          appName: '绿了么',
          durationMinutes: 42,
          openCount: 22,
        ),
        AppUsageEntry(
          packageName: 'tv.danmaku.bili',
          appName: '哔哩哔哩',
          durationMinutes: 54,
          openCount: 6,
          isVideoOrSocial: true,
        ),
      ],
      trackPoints: myTodayTrack,
    );

    final myYesterdayReport = DailyPhoneReport(
      dayKey: _dayKey(yesterday),
      screenTimeMinutes: 284,
      unlockCount: 15,
      lastUnlockAt: yesterday.add(const Duration(hours: 22, minutes: 48)),
      appOpenCount: 22,
      sensitiveCount: 0,
      sensitiveEvents: const [],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: yesterday,
          endTime: yesterday.add(const Duration(hours: 13, minutes: 30)),
          isWifi: true,
        ),
        NetworkInterval(
          label: 'WiFi:Yulin_Coffee',
          startTime: yesterday.add(const Duration(hours: 14, minutes: 10)),
          endTime: yesterday.add(const Duration(hours: 16, minutes: 40)),
          isWifi: true,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.tencent.mm',
          appName: '微信',
          durationMinutes: 88,
          openCount: 24,
        ),
      ],
      trackPoints: myYesterdayTrack,
    );

    // Seed days -6..-3 so 7-day weekly insights & top frequent places are rich immediately
    DailyPhoneReport buildPastDemoReport({
      required DateTime day,
      required int screenTimeMinutes,
      required int unlockCount,
      required int lastUnlockHour,
      required int lastUnlockMin,
      required bool forPartner,
    }) {
      final homePt = const GeoPoint(30.6215, 104.0598);
      final workPt = forPartner
          ? const GeoPoint(30.6548, 104.0785)
          : const GeoPoint(30.5904, 104.0643);
      final workLabel = forPartner ? '公司 · 财富中心' : '金融城双子塔工作室';
      final thirdPt = forPartner
          ? const GeoPoint(30.6312, 104.0672)
          : const GeoPoint(30.6382, 104.0412);
      final thirdLabel = forPartner ? '武侯区广和二街南站公园' : '玉林西路手冲咖啡馆';

      return DailyPhoneReport(
        dayKey: _dayKey(day),
        screenTimeMinutes: screenTimeMinutes,
        unlockCount: unlockCount,
        lastUnlockAt: day.add(
          Duration(hours: lastUnlockHour, minutes: lastUnlockMin),
        ),
        appOpenCount: unlockCount + 9,
        sensitiveCount: 0,
        sensitiveEvents: const [],
        networkIntervals: [
          NetworkInterval(
            label: 'WiFi:home999',
            startTime: day,
            endTime: day.add(const Duration(hours: 8, minutes: 45)),
            isWifi: true,
          ),
          NetworkInterval(
            label: forPartner ? 'WiFi:Office_5G' : 'WiFi:Studio_5G',
            startTime: day.add(const Duration(hours: 9, minutes: 30)),
            endTime: day.add(const Duration(hours: 18, minutes: 10)),
            isWifi: true,
          ),
        ],
        appUsages: const [
          AppUsageEntry(
            packageName: 'com.tencent.mm',
            appName: '微信',
            durationMinutes: 95,
            openCount: 24,
          ),
          AppUsageEntry(
            packageName: 'tv.danmaku.bili',
            appName: '哔哩哔哩',
            durationMinutes: 60,
            openCount: 8,
            isVideoOrSocial: true,
          ),
        ],
        trackPoints: [
          TrackPoint(
            point: homePt,
            timestamp: day.add(const Duration(hours: 7, minutes: 50)),
            placeName: '家 · 鲁能星城外滩',
          ),
          TrackPoint(
            point: const GeoPoint(30.6216, 104.0599),
            timestamp: day.add(const Duration(hours: 8, minutes: 45)),
            placeName: '家 · 鲁能星城外滩',
          ),
          TrackPoint(
            point: workPt,
            timestamp: day.add(const Duration(hours: 9, minutes: 30)),
            placeName: workLabel,
          ),
          TrackPoint(
            point: GeoPoint(workPt.lat + 0.0001, workPt.lng + 0.0001),
            timestamp: day.add(const Duration(hours: 17, minutes: 40)),
            placeName: workLabel,
          ),
          TrackPoint(
            point: thirdPt,
            timestamp: day.add(const Duration(hours: 18, minutes: 20)),
            placeName: thirdLabel,
          ),
          TrackPoint(
            point: GeoPoint(thirdPt.lat + 0.0001, thirdPt.lng + 0.0001),
            timestamp: day.add(const Duration(hours: 19, minutes: 15)),
            placeName: thirdLabel,
          ),
        ],
      );
    }

    final partnerPastSpecs = [
      (daysAgo: 6, screen: 342, unlocks: 16, h: 22, m: 45),
      (daysAgo: 5, screen: 438, unlocks: 21, h: 23, m: 18),
      (daysAgo: 4, screen: 386, unlocks: 18, h: 22, m: 55),
      (daysAgo: 3, screen: 468, unlocks: 22, h: 23, m: 35),
    ];
    final myPastSpecs = [
      (daysAgo: 6, screen: 268, unlocks: 13, h: 22, m: 30),
      (daysAgo: 5, screen: 324, unlocks: 17, h: 22, m: 50),
      (daysAgo: 4, screen: 295, unlocks: 14, h: 22, m: 40),
      (daysAgo: 3, screen: 348, unlocks: 18, h: 23, m: 05),
    ];

    final partnerReportsMap = <String, DailyPhoneReport>{
      for (final s in partnerPastSpecs)
        _dayKey(dayStart.subtract(Duration(days: s.daysAgo))):
            buildPastDemoReport(
          day: dayStart.subtract(Duration(days: s.daysAgo)),
          screenTimeMinutes: s.screen,
          unlockCount: s.unlocks,
          lastUnlockHour: s.h,
          lastUnlockMin: s.m,
          forPartner: true,
        ),
      _dayKey(twoDaysAgo): twoDaysAgoReport,
      _dayKey(yesterday): yesterdayReport,
      todayKey: todayReport,
    };

    final myReportsMap = <String, DailyPhoneReport>{
      for (final s in myPastSpecs)
        _dayKey(dayStart.subtract(Duration(days: s.daysAgo))):
            buildPastDemoReport(
          day: dayStart.subtract(Duration(days: s.daysAgo)),
          screenTimeMinutes: s.screen,
          unlockCount: s.unlocks,
          lastUnlockHour: s.h,
          lastUnlockMin: s.m,
          forPartner: false,
        ),
      _dayKey(twoDaysAgo): twoDaysAgoReport,
      _dayKey(yesterday): myYesterdayReport,
      todayKey: myTodayReport,
    };

    final initialTimeline = <TimelineItem>[
      TimelineItem(
        id: 'init-1',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.highlightCard,
        reportType: AutoReportType.lateNightUnlock,
        text: 'Ta 还没入睡，刚刚解锁了手机',
        subLabel: '深夜作息提醒',
        timestamp: dayStart.add(const Duration(hours: 0, minutes: 56)),
        linkedTabIndex: 3,
      ),
      TimelineItem(
        id: 'init-2',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.autoReport,
        reportType: AutoReportType.leftPlace,
        text: 'Ta 离开了 家 · 鲁能星城外滩',
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 5)),
        linkedPlace: '家 · 鲁能星城外滩',
        linkedTabIndex: 2,
      ),
      TimelineItem(
        id: 'init-3',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.autoReport,
        reportType: AutoReportType.wifiConnected,
        text: '连接了 Wi-Fi：Office_5G',
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 52)),
        linkedTabIndex: 3,
      ),
      TimelineItem(
        id: 'init-4',
        senderId: 'me_local',
        isMe: true,
        kind: TimelineKind.chat,
        text: '到公司啦？中午一起吃饭吗',
        stickerId: 'miss_you',
        timestamp: dayStart.add(const Duration(hours: 9, minutes: 55)),
      ),
      TimelineItem(
        id: 'init-5',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.highlightCard,
        reportType: AutoReportType.callEnded,
        text: 'Ta 结束了接打电话 1分05秒',
        subLabel: '通话状态记录',
        timestamp: dayStart.add(const Duration(hours: 11, minutes: 34)),
        linkedTabIndex: 3,
      ),
      TimelineItem(
        id: 'init-6',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.autoReport,
        reportType: AutoReportType.exitedVehicle,
        text: 'Ta 下车了 · 到达 武侯区广和二街南站公园',
        timestamp: dayStart.add(const Duration(hours: 13, minutes: 10)),
        linkedPlace: '武侯区广和二街南站公园',
        linkedTabIndex: 2,
      ),
      TimelineItem(
        id: 'init-7',
        senderId: 'partner_local',
        isMe: false,
        kind: TimelineKind.chat,
        text: '我到南站公园门口等你啦，快来！',
        timestamp: dayStart.add(const Duration(hours: 13, minutes: 12)),
      ),
    ];

    return LvAppState(
      isInitialized: false,
      config: AppConfig.fromEnvironment,
      session: CoupleSession(
        coupleId: 'demo-couple-lvleme-001',
        myUserId: 'me_local',
        partnerUserId: 'partner_local',
        myNickname: '我',
        partnerNickname: 'Doris',
        status: PairingStatus.active,
        safetyFingerprint: '842-917',
        isDemoMode: true,
        anniversaryDate: dayStart.subtract(const Duration(days: 107)),
      ),
      myState: PartnerLiveState(
        userId: 'me_local',
        nickname: '我',
        avatarEmoji: '🐻',
        avatarKey: 'avatar_bear',
        moodId: 'happy',
        point: myLoc,
        speedKmh: 3.2,
        motionMode: MotionMode.walking,
        batteryPct: 86,
        isCharging: false,
        networkKind: NetworkKind.mobile5g,
        wifiSsid: null,
        deviceModel: 'Android / Flutter',
        inApp: true,
        isMockLocation: false,
        placeName: '武侯区广和一街步道',
        updatedAt: now,
      ),
      partnerState: PartnerLiveState(
        userId: 'partner_local',
        nickname: 'Doris',
        avatarEmoji: '🥑',
        avatarKey: 'avatar_cat',
        moodId: 'missing',
        point: partnerLoc,
        speedKmh: 4.0,
        motionMode: MotionMode.walking,
        batteryPct: 94,
        isCharging: false,
        networkKind: NetworkKind.wifi,
        wifiSsid: 'sweet_cafe',
        deviceModel: 'iPhone 15 Pro',
        inApp: true,
        isMockLocation: false,
        placeName: '武侯区广和二街南站公园',
        updatedAt: now,
      ),
      timeline: initialTimeline,
      geofences: geofences,
      partnerDailyReports: partnerReportsMap,
      myDailyReports: myReportsMap,
      selectedDayKey: todayKey,
      isPartnerTyping: false,
      backgroundGuardRunning: false,
      hasReceivedPartnerLocation: true,
      hasReceivedPartnerReport: true,
      hasMyRealLocation: true,
    );
  }
}

class _PlaceAccumulator {
  _PlaceAccumulator({
    required this.category,
    required this.totalMinutes,
    required this.visitCount,
  });

  final String category;
  int totalMinutes;
  int visitCount;
}

/// Helper to calculate map bounds zoom level cleanly.
double estimateZoomForDistance(double meters) {
  if (meters < 250) return 16.5;
  if (meters < 800) return 15.2;
  if (meters < 2500) return 14.0;
  if (meters < 8000) return 12.2;
  final z = 14.5 - math.log(meters / 1000.0) / math.ln2;
  return z.clamp(4.0, 16.5);
}
