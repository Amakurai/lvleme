import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'demo_fixtures.dart';
import 'derived_providers.dart';
import 'geocoding_service.dart';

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
    this.extendedSafetyFingerprint = '',
    this.partnerKeyMismatchWarning,
    this.themeModePreference = 'system',
    this.pendingDeepLinkInviteCode,
    this.isAppInForeground = true,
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

  /// 60-digit (12 x 5) high-entropy safety verification code for out-of-band
  /// TOFU identity comparison.
  final String extendedSafetyFingerprint;

  /// Non-null warning copy when the partner's X25519 identity key changed
  /// unexpectedly relative to the locally pinned TOFU record.
  final String? partnerKeyMismatchWarning;

  /// User theme preference (`'system'`, `'light'`, or `'dark'`).
  final String themeModePreference;

  /// Pending 6-char couple invite code captured from a `lvleme://pair?code=...`
  /// deep link waiting to be pre-filled in onboarding/pairing UI.
  final String? pendingDeepLinkInviteCode;

  /// Whether the app is currently in the foreground (`AppLifecycleState.resumed`).
  final bool isAppInForeground;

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
      final now = DateTime.now().toLocal();
      final localDate = date.toLocal();
      final today = DateTime(now.year, now.month, now.day);
      final start = DateTime(localDate.year, localDate.month, localDate.day);
      final diff = today.difference(start).inDays + 1;
      return diff < 1 ? 1 : diff;
    }
    return session.isDemoMode ? 108 : null;
  }

  /// Up to the last 7 days of screen-time & unlock trend points sorted
  /// chronologically for either partner (`partner: true`) or self (`false`).
  ///
  /// Retained for backward compatibility; prefer `weeklyTrendProvider` in UI.
  List<DailyTrendPoint> weeklyTrendFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    return computeWeeklyTrend(source);
  }

  /// Top 3 frequently visited stayed places across all available days,
  /// clustered using [StayClusterer].
  ///
  /// Retained for backward compatibility; prefer `topPlacesProvider` in UI.
  List<FrequentPlaceStat> topPlacesFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    return computeTopPlaces(source, geofences: geofences);
  }

  /// Derives a gentle sleep rhythm summary from late-night unlocks/events and
  /// earliest morning activity (normalized via `.toLocal()`).
  ///
  /// Retained for backward compatibility; prefer `sleepRhythmProvider` in UI.
  SleepRhythmSummary sleepRhythmFor({required bool partner}) {
    final source = partner ? partnerDailyReports : myDailyReports;
    return computeSleepRhythm(
      source: source,
      timeline: timeline,
      selectedDayKey: selectedDayKey,
      isPartner: partner,
    );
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
    bool clearLastCiphertextPreview = false,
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
    String? extendedSafetyFingerprint,
    String? partnerKeyMismatchWarning,
    bool clearPartnerKeyMismatchWarning = false,
    String? themeModePreference,
    String? pendingDeepLinkInviteCode,
    bool clearPendingDeepLinkInviteCode = false,
    bool? isAppInForeground,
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
      lastCiphertextPreview: clearLastCiphertextPreview
          ? null
          : (lastCiphertextPreview ?? this.lastCiphertextPreview),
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
      extendedSafetyFingerprint:
          extendedSafetyFingerprint ?? this.extendedSafetyFingerprint,
      partnerKeyMismatchWarning: clearPartnerKeyMismatchWarning
          ? null
          : (partnerKeyMismatchWarning ?? this.partnerKeyMismatchWarning),
      themeModePreference: themeModePreference ?? this.themeModePreference,
      pendingDeepLinkInviteCode: clearPendingDeepLinkInviteCode
          ? null
          : (pendingDeepLinkInviteCode ?? this.pendingDeepLinkInviteCode),
      isAppInForeground: isAppInForeground ?? this.isAppInForeground,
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

/// Injectable clock for deterministic scheduling, rollover, and test execution.
final lvAppClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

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

  static const int _maxSeenEmergencyIds = 64;

  final Uuid _uuid = const Uuid();
  final EncryptedSyncOutbox _outbox = EncryptedSyncOutbox();
  final CareReminderScheduler _careScheduler = const CareReminderScheduler();
  final Map<String, String?> _pluginCursors = {};
  final Set<String> _seenEmergencyIds = {};

  SyncTransport? _transport;
  SupabaseClient? _customSupabaseClient;
  String? _activeSupabaseUrl;
  String? _activeSupabaseKey;

  StreamSubscription<DecryptedIncomingEvent>? _eventSub;
  StreamSubscription<bool>? _typingSub;
  StreamSubscription<CoupleSession>? _pairingSub;
  StreamSubscription<void>? _pingSub;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<CoupleStatusChange>? _coupleStatusSub;
  StreamSubscription<SyncSecurityWarning>? _securityWarningSub;
  StreamSubscription<Map<String, dynamic>>? _nativeSub;
  StreamSubscription<String>? _inviteCodeSub;

  Timer? _inactivityCheckTimer;
  Timer? _careReminderTimer;
  Timer? _outboxRetryTimer;
  Timer? _timedPauseTimer;

  AutoReportEngine? _reportEngine;
  Future<void>? _bootstrapFuture;

  Future<int>? _activeFlushFuture;
  Future<void> _telemetryQueue = Future<void>.value();
  Future<void> _careReminderMutex = Future<void>.value();

  bool _isDissolving = false;
  int _outboxRetryStep = 0;
  DateTime? _lastCloudSyncAt;
  NetworkKind? _lastObservedNativeNetwork;

  GeoPoint? _lastGeocodedPoint;
  DateTime? _lastSnapshotUploadedAt;
  DateTime? _lastAvatarSyncedAt;
  String? _lastAvatarSyncedB64;
  DateTime? _partnerLastHeartbeatAt;
  String? _pausedByUserId;

  String _localTodayKey = '';
  DateTime? _midnightGuardUntil;
  int _preMidnightUnlockCount = 0;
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

  DateTime _now() => ref.read(lvAppClockProvider)();

  /// Index of the currently visible bottom-dock tab (0 = Map, 1 = Auto-Report,
  /// 2 = Footprints, 3 = Phone Report).
  int get activeTabIndex => _activeTabIndex;

  /// Runtime health snapshots of registered external [ActivityPlugin] modules.
  Map<String, PluginStatusSnapshot> get pluginStatusSnapshots =>
      ref.read(pluginRegistryProvider).pluginStatuses;

  /// Registered external [ActivityPlugin] instances.
  List<ActivityPlugin> get registeredActivityPlugins =>
      ref.read(pluginRegistryProvider).registeredPlugins;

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

  /// Syncs the foreground lifecycle state into [LvAppState.isAppInForeground]
  /// and `myState.inApp`.
  void setAppForegroundState(bool inForeground) {
    if (!ref.mounted) return;
    if (state.isAppInForeground == inForeground &&
        state.myState.inApp == inForeground) {
      return;
    }
    state = state.copyWith(
      isAppInForeground: inForeground,
      myState: state.myState.copyWith(inApp: inForeground),
    );
  }

  /// Consumes and clears any pending `lvleme://pair?code=...` invite code.
  String? consumePendingDeepLinkInviteCode() {
    if (!ref.mounted) return null;
    final code = state.pendingDeepLinkInviteCode;
    if (code == null || code.isEmpty) return null;
    state = state.copyWith(clearPendingDeepLinkInviteCode: true);
    return code;
  }

  /// Updates & persists theme mode preference (`'system'`, `'light'`, `'dark'`).
  Future<void> setThemeModePreference(String mode) async {
    final normalized =
        (mode == 'light' || mode == 'dark' || mode == 'system')
            ? mode
            : 'system';
    if (!ref.mounted) return;
    if (state.themeModePreference != normalized) {
      state = state.copyWith(themeModePreference: normalized);
    }
    await ref.read(localStoreProvider).saveDarkModePreference(normalized);
  }

  /// Requests a single OS runtime permission (`fineLocation`,
  /// `backgroundLocation`, `notifications`, `phoneState`, `activityRecognition`)
  /// and refreshes [LvAppState.permissionHealth].
  Future<bool> requestSinglePermission(String permission) async {
    final granted = await ref
        .read(telemetryBridgeProvider)
        .requestSinglePermission(permission);
    if (!ref.mounted) return granted;
    await refreshPermissionHealth();
    return granted;
  }

  /// Revokes credentials and disables an optional [ActivityPlugin] by [id].
  Future<bool> revokeActivityPlugin(String id) async {
    final ok = await ref
        .read(pluginRegistryProvider)
        .revokePlugin(id, cursors: _pluginCursors);
    if (!ref.mounted) return ok;
    if (ok) {
      state = state.copyWith(
        statusBannerMessage: '已撤销扩展插件授权并清理本机凭据',
      );
    }
    return ok;
  }

  /// Polls any authorized [ActivityPlugin]s safely and appends incremental
  /// activity events into the E2EE timeline under category `'plugin_ext'`.
  Future<int> pollActivityPluginsNow({bool force = false}) async {
    await _bootstrapFuture;
    if (!ref.mounted) return 0;
    final registry = ref.read(pluginRegistryProvider);
    if (registry.registeredPlugins.isEmpty) return 0;

    final items = await registry.pollAllSafe(
      _pluginCursors,
      now: _now(),
      force: force,
    );
    if (!ref.mounted || items.isEmpty) return 0;

    var published = 0;
    for (final evt in items) {
      if (!ref.mounted) break;
      final timelineItem = evt.toTimelineItem(
        senderId: state.session.myUserId,
        isMe: true,
      );
      if (state.timeline.any((existing) => existing.id == timelineItem.id)) {
        continue;
      }
      await _appendAndPublishTimeline(timelineItem);
      published += 1;
    }
    return published;
  }

  @override
  LvAppState build() {
    ref.onDispose(() {
      _inactivityCheckTimer?.cancel();
      _careReminderTimer?.cancel();
      _outboxRetryTimer?.cancel();
      _timedPauseTimer?.cancel();
      _eventSub?.cancel();
      _typingSub?.cancel();
      _pairingSub?.cancel();
      _pingSub?.cancel();
      _connSub?.cancel();
      _coupleStatusSub?.cancel();
      _securityWarningSub?.cancel();
      _nativeSub?.cancel();
      _inviteCodeSub?.cancel();
      _transport?.dispose();
      _customSupabaseClient?.dispose();
    });

    final now = _now();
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

  Future<void> _disposeTransportAndSubscriptions() async {
    await _eventSub?.cancel();
    await _typingSub?.cancel();
    await _pairingSub?.cancel();
    await _pingSub?.cancel();
    await _connSub?.cancel();
    await _coupleStatusSub?.cancel();
    await _securityWarningSub?.cancel();
    _eventSub = null;
    _typingSub = null;
    _pairingSub = null;
    _pingSub = null;
    _connSub = null;
    _coupleStatusSub = null;
    _securityWarningSub = null;
    final old = _transport;
    _transport = null;
    await old?.dispose();
  }

  Future<void> _bootstrap() async {
    final keyStore = ref.read(keyStoreProvider);
    final localStore = ref.read(localStoreProvider);
    final e2ee = ref.read(e2eeServiceProvider);
    final bridge = ref.read(telemetryBridgeProvider);

    final config = await keyStore.loadRuntimeConfig();
    if (!ref.mounted) return;
    final savedProfile = await localStore.loadUserProfile();
    if (!ref.mounted) return;
    final savedGeofences = await localStore.loadGeofences();
    if (!ref.mounted) return;
    final savedLocalReports = await localStore.loadDailyReports();
    if (!ref.mounted) return;
    final wizardDismissed = await localStore.isPermissionWizardDismissed();
    if (!ref.mounted) return;
    final savedMapEngine = await localStore.loadMapEngine();
    if (!ref.mounted) return;
    final savedPowerMode = await localStore.loadLocationPowerMode();
    if (!ref.mounted) return;
    final savedMoodId = await localStore.loadMyMoodId();
    if (!ref.mounted) return;
    final savedAnniversaryDate = await localStore.loadAnniversaryDate();
    if (!ref.mounted) return;
    final savedCareReminders = await localStore.loadCareReminders();
    if (!ref.mounted) return;
    final savedPreferredMode = await localStore.loadPreferredMode();
    if (!ref.mounted) return;
    final savedOutboxItems = await localStore.loadEncryptedOutbox();
    if (!ref.mounted) return;
    final savedPrivacy = await localStore.loadPrivacyPreferences();
    if (!ref.mounted) return;
    final savedThemeMode = await localStore.loadDarkModePreference();
    if (!ref.mounted) return;
    final initialInviteCode = await bridge.getInitialInviteCode();
    if (!ref.mounted) return;

    final now = _now();
    _outbox.replaceAll(savedOutboxItems, now: now);

    final todayKey = _dayKey(now);
    _hydrateTodayLocalBuffers(todayKey, savedLocalReports[todayKey]);

    var identity = await keyStore.loadIdentityKey();
    if (!ref.mounted) return;
    if (identity == null) {
      identity = await e2ee.generateIdentityKeyPair();
      if (!ref.mounted) return;
      await keyStore.saveIdentityKey(identity);
      if (!ref.mounted) return;
    }

    await _disposeTransportAndSubscriptions();
    if (!ref.mounted) return;

    SyncTransport? transport;
    String? bootstrapBanner;
    final injectedTransport = ref.read(syncTransportOverrideProvider);
    if (injectedTransport != null) {
      await injectedTransport.initialize();
      if (!ref.mounted) return;
      transport = injectedTransport;
    } else if (config.hasSupabaseConfig) {
      try {
        final client = await _resolveSupabaseClient(config);
        if (!ref.mounted) return;
        final cloudTransport = SupabaseE2eeSyncTransport(
          client: client,
          localIdentity: identity,
          e2ee: e2ee,
          keyStore: keyStore,
        );
        await cloudTransport.initialize();
        if (!ref.mounted) return;
        transport = cloudTransport;
      } catch (_) {
        if (!ref.mounted) return;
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
        // Dispose idle cloud transport in Solo mode so no background timers linger.
        await transport.dispose();
        if (!ref.mounted) return;
        transport = null;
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
        if (!ref.mounted) return;
        transport = demo;
      }
    }

    _transport = transport;
    final resolvedUserId = (transport?.currentUserId.isNotEmpty ?? false)
        ? transport!.currentUserId
        : 'me_local';

    // Reconcile local PrivacyPreferences (auto-resuming expired timed pauses)
    // and align with cloud `couples.status == 'paused'` when connected.
    final shareLocation = savedPrivacy?.shareLocation ?? true;
    final sharePhoneReport = savedPrivacy?.sharePhoneReport ?? true;
    final shareAutoReport = savedPrivacy?.shareAutoReport ?? true;
    var effectivePaused = false;
    DateTime? effectivePausedUntil;
    String? effectivePausedBy = savedPrivacy?.pausedBy;

    if (savedPrivacy != null && savedPrivacy.paused) {
      if (savedPrivacy.isPausedAt(now)) {
        effectivePaused = true;
        effectivePausedUntil = savedPrivacy.pausedUntil;
      } else {
        // Timed pause expired while app was closed -> auto-resume cleanly.
        effectivePaused = false;
        effectivePausedUntil = null;
        effectivePausedBy = null;
        await localStore.savePrivacyPreferences(
          savedPrivacy.copyWith(
            paused: false,
            clearPausedUntil: true,
            clearPausedBy: true,
          ),
        );
        if (!ref.mounted) return;
        if (isPairedCloud && transport != null) {
          try {
            await transport.setCouplePaused(paused: false);
          } catch (_) {}
          if (!ref.mounted) return;
        }
      }
    }

    if (isPairedCloud && transport is SupabaseE2eeSyncTransport) {
      try {
        final coupleRow = await transport.client
            .from('couples')
            .select('status, paused_by, paused_until')
            .eq('id', transport.currentCoupleId)
            .maybeSingle();
        if (!ref.mounted) return;
        if (coupleRow != null) {
          final cloudStatus = (coupleRow['status'] as String? ?? '').trim();
          final cloudPausedBy = coupleRow['paused_by'] as String?;
          final rawCloudUntil = coupleRow['paused_until'] as String?;
          final cloudPausedUntil = rawCloudUntil != null
              ? DateTime.tryParse(rawCloudUntil)
              : null;

          if (cloudStatus == 'paused') {
            if (cloudPausedUntil != null && !now.isBefore(cloudPausedUntil)) {
              effectivePaused = false;
              effectivePausedUntil = null;
              effectivePausedBy = null;
              try {
                await transport.setCouplePaused(paused: false);
              } catch (_) {}
            } else {
              effectivePaused = true;
              effectivePausedUntil = cloudPausedUntil;
              effectivePausedBy = cloudPausedBy;
            }
            if (!ref.mounted) return;
            await localStore.savePrivacyPreferences(
              PrivacyPreferences(
                shareLocation: shareLocation,
                sharePhoneReport: sharePhoneReport,
                shareAutoReport: shareAutoReport,
                paused: effectivePaused,
                pausedUntil: effectivePausedUntil,
                pausedBy: effectivePausedBy,
              ),
            );
            if (!ref.mounted) return;
          } else if (cloudStatus == 'active' && effectivePaused) {
            if (effectivePausedBy == resolvedUserId) {
              // Sync our locally initiated pause to cloud.
              try {
                await transport.setCouplePaused(
                  paused: true,
                  pausedUntil: effectivePausedUntil,
                );
              } catch (_) {}
            } else {
              // Partner resumed on cloud while we were offline.
              effectivePaused = false;
              effectivePausedUntil = null;
              effectivePausedBy = null;
              await localStore.savePrivacyPreferences(
                PrivacyPreferences(
                  shareLocation: shareLocation,
                  sharePhoneReport: sharePhoneReport,
                  shareAutoReport: shareAutoReport,
                  paused: false,
                ),
              );
            }
            if (!ref.mounted) return;
          }
        }
      } catch (_) {}
    }
    _pausedByUserId = effectivePaused ? effectivePausedBy : null;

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
      if (!ref.mounted) return;
      final cachedPartner = (isPairedCloud && transport != null)
          ? await localStore.loadCachedPartnerProfile(
              transport.currentCoupleId,
            )
          : null;
      if (!ref.mounted) return;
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

    final resolvedStatus = useDemoMode
        ? (effectivePaused ? PairingStatus.paused : PairingStatus.active)
        : (isPairedCloud
            ? (effectivePaused ? PairingStatus.paused : PairingStatus.active)
            : PairingStatus.unpaired);

    final initialKeyWarning = (transport?.hasPartnerKeyMismatch ?? false)
        ? '检测到伴侣的端到端加密身份公钥发生非预期变更，已暂停自动加密同步。请先面对面或语音核对 60 位安全核对码后再确认信任。'
        : null;

    final resolvedDeepLink = (initialInviteCode != null &&
            initialInviteCode.trim().isNotEmpty)
        ? initialInviteCode.trim().toUpperCase()
        : state.pendingDeepLinkInviteCode;

    state = nextState.copyWith(
      isInitialized: true,
      config: config,
      permissionWizardDismissed: wizardDismissed,
      statusBannerMessage: initialKeyWarning ?? bootstrapBanner,
      pendingOutboxCount: pendingItems.length,
      pendingTimelineItemIds: pendingIds,
      isRealtimeConnected: transport?.isRealtimeConnected ?? true,
      extendedSafetyFingerprint: transport?.extendedSafetyFingerprint ?? '',
      partnerKeyMismatchWarning: initialKeyWarning,
      themeModePreference: savedThemeMode,
      pendingDeepLinkInviteCode: resolvedDeepLink,
      isAppInForeground: state.isAppInForeground,
      myState: nextState.myState.copyWith(
        userId: resolvedUserId,
        inApp: state.isAppInForeground,
      ),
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
        status: resolvedStatus,
        shareLocation: shareLocation,
        sharePhoneReport: sharePhoneReport,
        shareAutoReport: shareAutoReport,
        pausedUntil: effectivePaused ? effectivePausedUntil : null,
        clearPausedUntil: !effectivePaused || effectivePausedUntil == null,
        mapEngine: resolvedEngine,
        locationPowerMode: savedPowerMode,
      ),
    );

    if (resolvedStatus == PairingStatus.paused &&
        effectivePausedUntil != null) {
      _scheduleTimedPauseResume(effectivePausedUntil);
    } else {
      _timedPauseTimer?.cancel();
      _timedPauseTimer = null;
    }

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
    _listenDeepLinkInvites();

    await bridge.setLocationPowerMode(savedPowerMode);
    if (!ref.mounted) return;
    await refreshPermissionHealth();
    if (!ref.mounted) return;
    _syncCareReminderTimer();

    if (isPairedCloud) {
      await _syncAfterActivePairing();
      if (!ref.mounted) return;
      if (state.pendingOutboxCount > 0) {
        await flushPendingOutbox();
        if (!ref.mounted) return;
      }
      _startInactivityMonitor();
    } else if (!useDemoMode) {
      await _hydrateMyTelemetryLocally();
      if (!ref.mounted) return;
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

  /// Lazily spins up the configured cloud transport when transitioning out of
  /// Solo Mode back into pairing without requiring a full app restart.
  Future<SyncTransport?> _ensureCloudTransportReady() async {
    if (_transport != null) return _transport;
    final injected = ref.read(syncTransportOverrideProvider);
    if (injected != null) {
      await injected.initialize();
      if (!ref.mounted) return null;
      _transport = injected;
      _bindTransportStreams(injected);
      return injected;
    }
    if (!state.config.hasSupabaseConfig) return null;

    final keyStore = ref.read(keyStoreProvider);
    final e2ee = ref.read(e2eeServiceProvider);
    var identity = await keyStore.loadIdentityKey();
    if (!ref.mounted) return null;
    if (identity == null) {
      identity = await e2ee.generateIdentityKeyPair();
      if (!ref.mounted) return null;
      await keyStore.saveIdentityKey(identity);
      if (!ref.mounted) return null;
    }

    final client = await _resolveSupabaseClient(state.config);
    if (!ref.mounted) return null;
    final cloudTransport = SupabaseE2eeSyncTransport(
      client: client,
      localIdentity: identity,
      e2ee: e2ee,
      keyStore: keyStore,
    );
    await cloudTransport.initialize();
    if (!ref.mounted) return null;
    _transport = cloudTransport;
    _bindTransportStreams(cloudTransport);
    return cloudTransport;
  }

  void _listenDeepLinkInvites() {
    _inviteCodeSub?.cancel();
    _inviteCodeSub =
        ref.read(telemetryBridgeProvider).inviteCodeStream.listen((rawCode) {
      if (!ref.mounted) return;
      final normalized = rawCode.trim().toUpperCase();
      if (normalized.isEmpty) return;
      if (state.pendingDeepLinkInviteCode == normalized) return;
      state = state.copyWith(pendingDeepLinkInviteCode: normalized);
    });
  }

  void _bindTransportStreams(SyncTransport transport) {
    _eventSub?.cancel();
    _eventSub = transport.incomingEvents.listen((event) {
      if (!ref.mounted) return;
      _handleIncomingDecryptedEvent(event);
    });

    _typingSub?.cancel();
    _typingSub = transport.partnerTypingStream.listen((typing) {
      if (!ref.mounted) return;
      state = state.copyWith(isPartnerTyping: typing);
    });

    _pairingSub?.cancel();
    _pairingSub = transport.pairingCompletedStream.listen((paired) async {
      if (!ref.mounted) return;
      await _completePairingTransition(paired, transport: transport);
    });

    _pingSub?.cancel();
    _pingSub = transport.liveLocationPingStream.listen((_) async {
      if (!ref.mounted) return;
      if (state.session.shareLocation &&
          state.session.status == PairingStatus.active) {
        final now = _now();
        final includeAvatar = state.myState.hasAvatarPhoto;
        final uploaded = await _publishEventResilient(
          category: 'location_live',
          coalesceKey: 'location_live',
          payload: state.myState.copyWith(updatedAt: now).toJson(
                includeAvatarImage: includeAvatar,
                profileOnly:
                    !state.hasMyRealLocation && !state.session.isDemoMode,
              ),
        );
        if (!ref.mounted) return;
        if (uploaded && includeAvatar) {
          _lastAvatarSyncedAt = now;
          _lastAvatarSyncedB64 = state.myState.avatarImageB64;
        }
      }
    });

    _connSub?.cancel();
    _connSub = transport.realtimeConnectionStream.listen((connected) {
      if (!ref.mounted) return;
      final wasDisconnected = !state.isRealtimeConnected;
      state = state.copyWith(isRealtimeConnected: connected);
      if (connected && wasDisconnected && state.session.isPaired) {
        unawaited(flushPendingOutbox());
        unawaited(_syncAfterActivePairing());
      }
    });

    _coupleStatusSub?.cancel();
    _coupleStatusSub = transport.coupleStatusStream.listen((change) async {
      if (!ref.mounted) return;
      await _handleCoupleStatusChange(change);
    });

    _securityWarningSub?.cancel();
    _securityWarningSub = transport.securityWarningStream.listen((warning) {
      if (!ref.mounted) return;
      state = state.copyWith(
        partnerKeyMismatchWarning: warning.message,
        statusBannerMessage: warning.message,
      );
    });
  }

  Future<void> _completePairingTransition(
    CoupleSession paired, {
    required SyncTransport transport,
  }) async {
    final localStore = ref.read(localStoreProvider);
    await localStore.savePreferredMode(null);
    if (!ref.mounted) return;
    await localStore.clearSoloTimeline();
    if (!ref.mounted) return;

    final resolvedMyUserId = paired.myUserId.isNotEmpty
        ? paired.myUserId
        : (transport.currentUserId.isNotEmpty
            ? transport.currentUserId
            : state.session.myUserId);
    final keyWarning = transport.hasPartnerKeyMismatch
        ? '检测到伴侣的端到端加密身份公钥发生非预期变更，已暂停自动加密同步。请先面对面或语音核对 60 位安全核对码后再确认信任。'
        : null;

    state = state.copyWith(
      myState: state.myState.copyWith(userId: resolvedMyUserId),
      session: state.session.copyWith(
        coupleId: paired.coupleId,
        myUserId: resolvedMyUserId,
        partnerUserId: paired.partnerUserId,
        status: PairingStatus.active,
        safetyFingerprint: paired.safetyFingerprint,
        isDemoMode: transport.isDemoMode,
        isSoloMode: false,
        clearInviteCode: true,
        clearPausedUntil: true,
      ),
      extendedSafetyFingerprint: transport.extendedSafetyFingerprint,
      partnerKeyMismatchWarning: keyWarning,
      clearPartnerKeyMismatchWarning: keyWarning == null,
      clearPendingDeepLinkInviteCode: true,
      statusBannerMessage:
          keyWarning ?? '双向配对成功！安全指纹 ${paired.safetyFingerprint}',
    );

    _reportEngine = AutoReportEngine(
      senderId: resolvedMyUserId,
      isMe: true,
      geofences: state.geofences,
      useSelfPronoun: false,
    );

    // Always push my nickname & illustrated mascot avatar to cloud upon pairing
    // completion, even if no custom real photo has been uploaded.
    try {
      await transport.updateMyProfile(
        nickname: state.myState.nickname,
        avatarEmoji: state.myState.avatarEmoji,
        avatarKey: state.myState.avatarKey,
        deviceModel: state.myState.deviceModel,
      );
    } catch (_) {}
    if (!ref.mounted) return;

    await _syncAfterActivePairing();
    if (!ref.mounted) return;

    await _publishEncryptedProfileSync();
    if (!ref.mounted) return;

    await refreshPermissionHealth();
    if (!ref.mounted) return;
    _startInactivityMonitor();
  }

  Future<void> _handleCoupleStatusChange(CoupleStatusChange change) async {
    if (!ref.mounted) return;
    switch (change.status) {
      case CoupleLifecycleStatus.paused:
        if (state.session.coupleId.isNotEmpty &&
            change.coupleId.isNotEmpty &&
            change.coupleId != state.session.coupleId) {
          return;
        }
        _pausedByUserId = change.pausedBy;
        final initiatedByPartner = change.pausedBy != null &&
            change.pausedBy!.isNotEmpty &&
            change.pausedBy != state.session.myUserId;
        final alreadySame = state.session.status == PairingStatus.paused &&
            state.session.pausedUntil == change.pausedUntil;
        if (!alreadySame) {
          state = state.copyWith(
            session: state.session.copyWith(
              status: PairingStatus.paused,
              pausedUntil: change.pausedUntil,
              clearPausedUntil: change.pausedUntil == null,
            ),
            statusBannerMessage: initiatedByPartner
                ? '对方已暂时开启「暂停共享」'
                : state.statusBannerMessage,
          );
          await _persistCurrentPrivacyPreferences();
          if (!ref.mounted) return;
        }
        if (change.pausedUntil != null) {
          _scheduleTimedPauseResume(change.pausedUntil!);
        } else {
          _timedPauseTimer?.cancel();
          _timedPauseTimer = null;
        }
      case CoupleLifecycleStatus.active:
        if (state.session.coupleId.isNotEmpty &&
            change.coupleId.isNotEmpty &&
            change.coupleId != state.session.coupleId) {
          return;
        }
        if (state.session.status == PairingStatus.paused ||
            state.session.pausedUntil != null) {
          _timedPauseTimer?.cancel();
          _timedPauseTimer = null;
          _pausedByUserId = null;
          state = state.copyWith(
            session: state.session.copyWith(
              status: PairingStatus.active,
              clearPausedUntil: true,
            ),
          );
          await _persistCurrentPrivacyPreferences();
        }
      case CoupleLifecycleStatus.dissolved:
        if (_isDissolving) return;
        if (state.session.coupleId.isEmpty) return;
        if (change.coupleId.isNotEmpty &&
            change.coupleId != state.session.coupleId) {
          return;
        }
        await _wipeLocalCoupleState(
          bannerMessage: '对方已解除配对，本机密钥与缓存已自动清理',
        );
    }
  }

  /// Explicitly trusts an observed partner X25519 key change after out-of-band
  /// verification of [LvAppState.extendedSafetyFingerprint].
  Future<void> confirmPartnerKeyChange() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final transport = _transport;
    if (transport is SupabaseE2eeSyncTransport) {
      await transport.confirmPartnerKeyChange();
      if (!ref.mounted) return;
    }
    state = state.copyWith(
      clearPartnerKeyMismatchWarning: true,
      extendedSafetyFingerprint: transport?.extendedSafetyFingerprint ??
          state.extendedSafetyFingerprint,
      statusBannerMessage: '已确认伴侣新密钥指纹，恢复端到端加密同步',
    );
    if (state.session.isPaired) {
      await _syncAfterActivePairing();
    }
  }

  void _startInactivityMonitor() {
    _inactivityCheckTimer?.cancel();
    if (state.session.isDemoMode ||
        state.session.status != PairingStatus.active) {
      return;
    }
    _inactivityCheckTimer = Timer.periodic(
      const Duration(minutes: 15),
      (_) {
        if (!ref.mounted) return;
        unawaited(checkPartnerInactivityNow());
      },
    );
  }

  void _syncCareReminderTimer() {
    _careReminderTimer?.cancel();
    _careReminderTimer = null;
    final care = state.session.careReminders;
    if (!care.waterEnabled && !care.bedtimeEnabled) return;
    _careReminderTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) {
        if (!ref.mounted) return;
        unawaited(checkCareRemindersNow());
      },
    );
  }

  /// Evaluates local hydration & bedtime care schedules and dispatches gentle
  /// OS notifications at most once per scheduled window per day.
  ///
  /// Serialized via [_careReminderMutex] so concurrent callers never double-fire
  /// or race against persisted deduplication slots.
  Future<List<CareReminderTrigger>> checkCareRemindersNow({
    DateTime? now,
  }) {
    final completer = Completer<List<CareReminderTrigger>>();
    _careReminderMutex = _careReminderMutex.then((_) async {
      try {
        final result = await _runCheckCareRemindersNow(now: now);
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<List<CareReminderTrigger>> _runCheckCareRemindersNow({
    DateTime? now,
  }) async {
    if (!ref.mounted) return const [];
    final care = state.session.careReminders;
    if (!care.waterEnabled && !care.bedtimeEnabled) return const [];
    final current = now ?? _now();
    final localStore = ref.read(localStoreProvider);
    final fired = await localStore.loadFiredCareReminderKeys();
    if (!ref.mounted) return const [];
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
      if (!ref.mounted) return const [];
      updatedFired.add(trigger.slotKey);
      await bridge.showLocalNotification(
        title: trigger.title,
        body: trigger.body,
      );
    }
    if (!ref.mounted) return triggers;
    await localStore.saveFiredCareReminderKeys(updatedFired);
    return triggers;
  }

  /// Called by [LvHomeShell] when the app returns to foreground. Refreshes OS
  /// permission health, triggers care reminders, heals stale Realtime links,
  /// flushes queued offline ciphertext, and catches up missed partner events.
  Future<void> onAppResumed() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;

    // Auto-resume if a timed pause expired while backgrounded.
    final pausedUntil = state.session.pausedUntil;
    if (state.session.status == PairingStatus.paused &&
        pausedUntil != null &&
        !_now().isBefore(pausedUntil)) {
      await resumeSharing(autoResumed: true);
      if (!ref.mounted) return;
    }

    await refreshPermissionHealth();
    if (!ref.mounted) return;
    await checkCareRemindersNow();
    if (!ref.mounted) return;

    if (state.session.isSoloMode) {
      await refreshMyTelemetryNow();
      return;
    }

    if (state.session.isPaired && _transport != null) {
      final connected = await _transport!.ensureRealtimeConnected();
      if (!ref.mounted) return;
      state = state.copyWith(isRealtimeConnected: connected);
      await flushPendingOutbox();
      if (!ref.mounted) return;

      final now = _now();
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
    if (!ref.mounted) return;
    state = state.copyWith(
      session: state.session.copyWith(locationPowerMode: mode),
    );
    await ref.read(localStoreProvider).saveLocationPowerMode(mode);
    if (!ref.mounted) return;
    await ref.read(telemetryBridgeProvider).setLocationPowerMode(mode);
  }

  /// Removes a single personal diary/timeline entry in Solo mode.
  Future<void> deleteSoloTimelineItem(String id) async {
    if (!ref.mounted || !state.session.isSoloMode) return;
    final next = state.timeline.where((e) => e.id != id).toList();
    state = state.copyWith(timeline: next);
    await ref.read(localStoreProvider).saveSoloTimeline(next);
  }

  Future<void> _syncOutboxState() async {
    if (!ref.mounted) return;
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
    if (!ref.mounted) return;
    final coupleId = state.session.coupleId;
    if (coupleId.isEmpty || _outbox.pendingForCouple(coupleId).isEmpty) {
      _outboxRetryStep = 0;
      return;
    }
    final nextAt = _outbox.nextRetryTimeForCouple(coupleId);
    Duration delay;
    if (nextAt != null) {
      final remaining = nextAt.difference(_now());
      delay = remaining.isNegative || remaining < const Duration(seconds: 1)
          ? const Duration(seconds: 1)
          : remaining;
    } else {
      const delaysSec = [5, 15, 30, 60];
      final delaySec =
          delaysSec[_outboxRetryStep.clamp(0, delaysSec.length - 1)];
      if (_outboxRetryStep < delaysSec.length - 1) {
        _outboxRetryStep += 1;
      }
      delay = Duration(seconds: delaySec);
    }
    _outboxRetryTimer = Timer(delay, () {
      if (!ref.mounted) return;
      unawaited(flushPendingOutbox(ignoreBackoff: false));
    });
  }

  /// Encrypts [payload] on-device and uploads it; if an outbox backlog already
  /// exists, flushes FIFO first so new messages never overtake older unsent
  /// messages. On transient network failure, stores ONLY ciphertext inside
  /// [EncryptedSyncOutbox]. Permanent 4xx errors are never enqueued.
  Future<bool> _publishEventResilient({
    required String category,
    required Map<String, dynamic> payload,
    String? timelineItemId,
    String? coalesceKey,
  }) async {
    final transport = _transport;
    if (transport == null || !ref.mounted) return false;

    if (transport.isDemoMode) {
      await transport.publishEvent(category: category, payload: payload);
      if (!ref.mounted) return true;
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
    if (!ref.mounted || prepared == null) return false;

    state = state.copyWith(lastCiphertextPreview: prepared.envelope);

    // Flush any existing backlog first so strict FIFO ordering is maintained.
    if (_outbox.pendingForCouple(coupleId).isNotEmpty) {
      await flushPendingOutbox();
      if (!ref.mounted) return false;
      if (_outbox.pendingForCouple(coupleId).isNotEmpty) {
        _outbox.enqueue(
          PendingEncryptedUpload(
            id: timelineItemId ?? _uuid.v4(),
            coupleId: coupleId,
            wireCategory: prepared.wireCategory,
            envelope: prepared.envelope,
            queuedAt: _now(),
            timelineItemId: timelineItemId,
            coalesceKey: coalesceKey,
          ),
          now: _now(),
        );
        await _syncOutboxState();
        _scheduleOutboxRetry();
        return false;
      }
    }

    try {
      await transport.uploadEncryptedEvent(
        wireCategory: prepared.wireCategory,
        envelope: prepared.envelope,
      );
      return true;
    } catch (e) {
      if (!ref.mounted) return false;
      if (classifySyncOutboxError(e) == SyncOutboxErrorKind.permanent) {
        return false;
      }
      _outbox.enqueue(
        PendingEncryptedUpload(
          id: timelineItemId ?? _uuid.v4(),
          coupleId: coupleId,
          wireCategory: prepared.wireCategory,
          envelope: prepared.envelope,
          queuedAt: _now(),
          timelineItemId: timelineItemId,
          coalesceKey: coalesceKey,
        ),
        now: _now(),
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
    if (transport == null || !ref.mounted) return false;

    if (transport.isDemoMode) {
      await transport.publishDailySnapshot(
        dayKey: dayKey,
        reportJson: reportJson,
      );
      if (!ref.mounted) return true;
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
    if (!ref.mounted || envelope == null) return false;

    state = state.copyWith(lastCiphertextPreview: envelope);

    try {
      await transport.uploadEncryptedDailySnapshot(
        dayKey: dayKey,
        envelope: envelope,
      );
      if (ref.mounted && _outbox.pendingForCouple(coupleId).isNotEmpty) {
        unawaited(flushPendingOutbox());
      }
      return true;
    } catch (e) {
      if (!ref.mounted) return false;
      if (classifySyncOutboxError(e) == SyncOutboxErrorKind.permanent) {
        return false;
      }
      _outbox.enqueue(
        PendingEncryptedUpload(
          id: 'snapshot:$coupleId:$dayKey',
          coupleId: coupleId,
          wireCategory: 'daily_snapshot',
          envelope: envelope,
          queuedAt: _now(),
          isDailySnapshot: true,
          dayKey: dayKey,
          coalesceKey: 'snapshot:$dayKey',
        ),
        now: _now(),
      );
      await _syncOutboxState();
      _scheduleOutboxRetry();
      return false;
    }
  }

  /// Attempts to upload all pending encrypted outbox records for the active
  /// couple in FIFO order. Returns the number of successfully uploaded items.
  Future<int> flushPendingOutbox({bool ignoreBackoff = true}) {
    if (_activeFlushFuture != null) return _activeFlushFuture!;
    final future = _runFlushPendingOutbox(ignoreBackoff: ignoreBackoff);
    _activeFlushFuture = future;
    future.whenComplete(() {
      if (identical(_activeFlushFuture, future)) {
        _activeFlushFuture = null;
      }
    });
    return future;
  }

  Future<int> _runFlushPendingOutbox({bool ignoreBackoff = true}) async {
    if (!ref.mounted) return 0;
    final transport = _transport;
    if (transport == null || transport.isDemoMode) return 0;
    final coupleId = transport.currentCoupleId;
    if (coupleId.isEmpty) return 0;

    final now = _now();
    _outbox.pruneExpired(now: now);
    final pending = ignoreBackoff
        ? _outbox.pendingForCouple(coupleId)
        : _outbox.readyForCouple(coupleId, now: now);
    if (pending.isEmpty) {
      await _syncOutboxState();
      if (ref.mounted && _outbox.pendingForCouple(coupleId).isNotEmpty) {
        _scheduleOutboxRetry();
      }
      return 0;
    }

    _outboxRetryTimer?.cancel();
    var flushed = 0;

    for (final entry in pending) {
      if (!ref.mounted) return flushed;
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
        if (!ref.mounted) return flushed;
        // Version-safe removal protects newer concurrently coalesced snapshots.
        _outbox.removeIfVersionMatches(entry.id, entry.version);
        flushed += 1;
        _outboxRetryStep = 0;
      } catch (e) {
        if (!ref.mounted) return flushed;
        final kind = classifySyncOutboxError(e);
        final action = _outbox.recordFailure(
          entry.id,
          errorKind: kind,
          expectedVersion: entry.version,
          now: _now(),
          errorMessage: e.toString(),
        );
        // Permanent 4xx / poison-pill errors are dropped immediately so they
        // never head-of-line block subsequent valid encrypted messages.
        if (action == SyncOutboxFailureAction.droppedPermanent ||
            action == SyncOutboxFailureAction.droppedMaxAttempts ||
            action == SyncOutboxFailureAction.ignoredStale) {
          continue;
        }
        break;
      }
    }

    if (!ref.mounted) return flushed;
    await _syncOutboxState();
    if (!ref.mounted) return flushed;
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

  /// Handles local midnight rollover cleanly:
  /// 1. Persists & uploads yesterday's final encrypted snapshot before reset.
  /// 2. Resets today's local telemetry buffers and sets a guard window to block
  ///    stale yesterday Android native unlock counters from leaking into today.
  /// 3. Advances `selectedDayKey` if the user was viewing yesterday.
  /// 4. Resets [_reportEngine] daily milestone counters.
  Future<void> _ensureTodayBufferDate(DateTime now) async {
    final todayKey = _dayKey(now);
    if (_localTodayKey == todayKey) return;

    final prevDayKey = _localTodayKey;
    final prevUnlockCount = _todayMyUnlockCount;

    if (prevDayKey.isNotEmpty) {
      final finalYesterdayReport = _buildCurrentMyDailyReport(prevDayKey);
      if (!finalYesterdayReport.isEmpty) {
        await ref.read(localStoreProvider).saveDailyReport(finalYesterdayReport);
        if (!ref.mounted) return;

        final updatedMyReports = Map<String, DailyPhoneReport>.from(
          state.myDailyReports,
        )..[prevDayKey] = finalYesterdayReport;
        state = state.copyWith(myDailyReports: updatedMyReports);

        if (state.session.status == PairingStatus.active &&
            state.session.sharePhoneReport) {
          await _publishDailySnapshotResilient(
            dayKey: prevDayKey,
            reportJson: finalYesterdayReport.toJson(),
          );
          if (!ref.mounted) return;
        }
      }
    }

    _preMidnightUnlockCount = prevUnlockCount;
    _midnightGuardUntil = now.add(const Duration(minutes: 5));
    _hydrateTodayLocalBuffers(todayKey, null);
    _reportEngine?.resetDailyState();

    if (ref.mounted && state.selectedDayKey == prevDayKey) {
      state = state.copyWith(selectedDayKey: todayKey);
    }
  }

  bool _isStaleYesterdayCounter({
    required DateTime now,
    required String todayKey,
    required DateTime? nativeLastUnlock,
    required int? nativeUnlockCount,
    required bool justUnlocked,
  }) {
    if (nativeLastUnlock != null &&
        nativeLastUnlock.millisecondsSinceEpoch > 0 &&
        _dayKey(nativeLastUnlock) != todayKey) {
      return true;
    }
    if (_midnightGuardUntil != null &&
        now.isBefore(_midnightGuardUntil!) &&
        !justUnlocked &&
        nativeLastUnlock == null &&
        nativeUnlockCount != null &&
        _preMidnightUnlockCount > 0 &&
        nativeUnlockCount >= _preMidnightUnlockCount) {
      return true;
    }
    return false;
  }

  /// Restores real partner profile, encrypted event history, and BOTH partners'
  /// 7-day footprint/phone-report snapshots once a live Supabase couple is active.
  Future<void> _syncAfterActivePairing() async {
    final transport = _transport;
    if (transport == null || transport.isDemoMode || !ref.mounted) return;
    try {
      final history = await transport.fetchHistoryAndSnapshots();
      if (!ref.mounted) return;
      final localReports = await ref.read(localStoreProvider).loadDailyReports();
      if (!ref.mounted) return;

      final partner = history.partnerProfile;
      final profileSync = history.latestPartnerProfileSync;
      final todayKey = _dayKey(_now());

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
          nickname: profileSync?.nickname ??
              partner?.nickname ??
              state.partnerState.nickname,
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
        if (!ref.mounted) return;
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
        if (!ref.mounted) return;
      }

      final partnerReports = history.partnerDailyReports;
      final hasPartnerReport = partnerReports.values.any((r) => !r.isEmpty);

      final allDayKeys = <String>{
        ...partnerReports.keys,
        ...mergedMyReports.keys,
      }.toList()
        ..sort();

      final existingIds = state.timeline.map((e) => e.id).toSet();
      final newlySyncedIncoming =
          (_hasSyncedCloudTimeline && _activeTabIndex != 1)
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
        if (!ref.mounted) return;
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

      EmergencyAlert? resolvedEmergency = history.pendingEmergency;
      if (resolvedEmergency != null) {
        if (!_recordSeenEmergencyId(resolvedEmergency.id)) {
          resolvedEmergency = state.activeEmergency;
        }
      }

      _lastCloudSyncAt = _now();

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
        selectedDayKey: allDayKeys.isNotEmpty ? allDayKeys.last : todayKey,
        activeEmergency: resolvedEmergency,
        unreadTimelineCount: state.unreadTimelineCount + newlySyncedIncoming,
      );

      await checkPartnerInactivityNow();
      if (!ref.mounted) return;
      await _pushHomeWidgetUpdate();
      if (!ref.mounted) return;

      // Sync our local avatar photo / mood / anniversary via E2EE if already
      // configured, ping partner for fresh GPS, and publish device telemetry.
      if (state.myState.hasAvatarPhoto ||
          state.myState.moodId != null ||
          state.session.anniversaryDate != null) {
        await _publishEncryptedProfileSync();
        if (!ref.mounted) return;
      }
      await transport.requestPartnerLiveLocation();
      if (!ref.mounted) return;
      await publishCurrentDeviceStateNow();
    } catch (_) {}
  }

  /// Refreshes cloud history & both partners' 7-day snapshots on demand.
  Future<void> refreshPartnerSnapshots() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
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
    if (!ref.mounted) return;
    final trimmedName = nickname.trim().isEmpty ? '我' : nickname.trim();
    final resolvedKey =
        (avatarKey != null && kDefaultAvatarKeys.contains(avatarKey))
            ? avatarKey
            : (avatarEmoji != null
                ? inferAvatarKeyFromEmoji(avatarEmoji)
                : state.myState.avatarKey);
    final resolvedEmoji = avatarKey != null
        ? emojiForAvatarKey(resolvedKey)
        : (avatarEmoji ?? emojiForAvatarKey(resolvedKey));

    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (!ref.mounted) return;
    final updatedMe = state.myState.copyWith(
      nickname: trimmedName,
      avatarKey: resolvedKey,
      avatarEmoji: resolvedEmoji,
      avatarImageB64: avatarImageB64,
      clearAvatarImage: clearAvatarImage,
      deviceModel: snap?.deviceModel,
      updatedAt: _now(),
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
    if (!ref.mounted) return;

    try {
      await _transport?.updateMyProfile(
        nickname: updatedMe.nickname,
        avatarEmoji: updatedMe.avatarEmoji,
        avatarKey: updatedMe.avatarKey,
        deviceModel: snap?.deviceModel ?? updatedMe.deviceModel,
      );
    } catch (_) {}
    if (!ref.mounted) return;

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync(avatarImageCleared: clearAvatarImage);
      if (!ref.mounted) return;
    }
    await _pushHomeWidgetUpdate();
  }

  /// Saves a compressed JPEG photo avatar (<= 45KB) locally and syncs it
  /// strictly inside E2EE encrypted events (never unencrypted in Supabase).
  Future<void> updateMyAvatarPhoto(Uint8List jpegBytes) async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    if (jpegBytes.isEmpty) {
      throw const FormatException('头像图片内容为空');
    }
    if (jpegBytes.length > maxAvatarPhotoBytes) {
      throw const FormatException('头像照片超过 45KB 限制，请压缩后再试');
    }

    final b64 = base64Encode(jpegBytes);
    final updatedMe = state.myState.copyWith(
      avatarImageB64: b64,
      updatedAt: _now(),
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
    if (!ref.mounted) return;

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
      if (!ref.mounted) return;
    }
    await _pushHomeWidgetUpdate();
  }

  /// Removes the custom photo avatar and falls back to the illustrated avatar key.
  Future<void> clearMyAvatarPhoto() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final updatedMe = state.myState.copyWith(
      clearAvatarImage: true,
      updatedAt: _now(),
    );
    state = state.copyWith(myState: updatedMe);

    await ref.read(localStoreProvider).saveUserProfile(
          LocalUserProfile(
            nickname: updatedMe.nickname,
            avatarKey: updatedMe.avatarKey,
            avatarEmoji: updatedMe.avatarEmoji,
          ),
        );
    if (!ref.mounted) return;

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync(avatarImageCleared: true);
      if (!ref.mounted) return;
    }
    await _pushHomeWidgetUpdate();
  }

  Future<void> _publishEncryptedProfileSync({
    bool avatarImageCleared = false,
  }) async {
    final transport = _transport;
    if (transport == null || !ref.mounted) return;
    final now = _now();
    final payload = state.myState.copyWith(updatedAt: now).toJson(
          includeAvatarImage: !avatarImageCleared,
          profileOnly: true,
          avatarImageCleared: avatarImageCleared,
        );
    if (state.session.anniversaryDate != null) {
      payload['anniversary_date'] =
          state.session.anniversaryDate!.toIso8601String();
    }
    final uploaded = await _publishEventResilient(
      category: 'profile_sync',
      coalesceKey: 'profile_sync',
      payload: payload,
    );
    if (!ref.mounted) return;
    if (uploaded) {
      _lastAvatarSyncedAt = now;
      _lastAvatarSyncedB64 =
          avatarImageCleared ? null : state.myState.avatarImageB64;
    }
  }

  /// Updates my live mood badge (`happy`, `missing`, `working`, `slacking`,
  /// `sleepy`, `eating`), persists locally, broadcasts encrypted `profile_sync`,
  /// and optionally emits a cute timeline status note when changed.
  Future<void> updateMyMood(
    String moodId, {
    bool emitTimelineNote = true,
  }) async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final normalized = kMoodIds.contains(moodId.trim().toLowerCase())
        ? moodId.trim().toLowerCase()
        : kMoodIds.first;
    final previousMood = state.myState.moodId;
    final now = _now();

    final updatedMe = state.myState.copyWith(
      moodId: normalized,
      updatedAt: now,
    );
    state = state.copyWith(myState: updatedMe);
    await ref.read(localStoreProvider).saveMyMoodId(normalized);
    if (!ref.mounted) return;

    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
      if (!ref.mounted) return;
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
    if (!ref.mounted) return;
    final local = date.toLocal();
    final normalized = DateTime(local.year, local.month, local.day);
    state = state.copyWith(
      session: state.session.copyWith(anniversaryDate: normalized),
    );
    await ref.read(localStoreProvider).saveAnniversaryDate(normalized);
    if (!ref.mounted) return;
    if (state.session.status == PairingStatus.active) {
      await _publishEncryptedProfileSync();
    }
  }

  /// Persists local gentle care reminder preferences (water & bedtime).
  ///
  /// Intentionally does NOT fire an unawaited background `checkCareRemindersNow`
  /// so timer cadence remains predictable and deterministic tests never race.
  Future<void> updateCareReminders(CareReminderConfig config) async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    state = state.copyWith(
      session: state.session.copyWith(careReminders: config),
    );
    await ref.read(localStoreProvider).saveCareReminders(config);
    if (!ref.mounted) return;
    _syncCareReminderTimer();
  }

  /// Enters real Single-User (Solo) mode so a user can use the app directly
  /// with their own real GPS, footprints, phone report, geofences, avatar, and
  /// personal timeline without fake showcase data — and pair with a partner
  /// anytime later.
  Future<void> enterSoloMode() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    _inactivityCheckTimer?.cancel();
    _outboxRetryTimer?.cancel();
    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    _hasSyncedCloudTimeline = false;

    final localStore = ref.read(localStoreProvider);
    await localStore.savePreferredMode('solo');
    if (!ref.mounted) return;

    // Dispose ANY active transport (including SupabaseE2eeSyncTransport) so no
    // 3-second invite polling timers or idle Realtime sockets leak in Solo Mode.
    await _disposeTransportAndSubscriptions();
    if (!ref.mounted) return;

    final now = _now();
    final todayKey = _dayKey(now);
    final savedProfile = await localStore.loadUserProfile() ??
        LocalUserProfile(
          nickname: state.myState.nickname,
          avatarKey: state.myState.avatarKey,
          avatarEmoji: state.myState.avatarEmoji,
          avatarImageB64: state.myState.avatarImageB64,
        );
    if (!ref.mounted) return;
    final savedGeofences = await localStore.loadGeofences();
    if (!ref.mounted) return;
    final savedLocalReports = await localStore.loadDailyReports();
    if (!ref.mounted) return;
    final savedMoodId = await localStore.loadMyMoodId();
    if (!ref.mounted) return;
    final savedAnniversary = await localStore.loadAnniversaryDate();
    if (!ref.mounted) return;
    final savedCareReminders = await localStore.loadCareReminders();
    if (!ref.mounted) return;
    const resolvedUserId = 'me_local';
    final savedSoloTimeline = await localStore.loadSoloTimeline(
      currentUserId: resolvedUserId,
    );
    if (!ref.mounted) return;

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
      themeModePreference: state.themeModePreference,
      pendingDeepLinkInviteCode: state.pendingDeepLinkInviteCode,
      isAppInForeground: state.isAppInForeground,
      myState: clean.myState.copyWith(
        userId: resolvedUserId,
        inApp: state.isAppInForeground,
      ),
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
    if (!ref.mounted) return;
    await refreshPermissionHealth();
    if (!ref.mounted) return;
    await _pushHomeWidgetUpdate();
  }

  /// Refreshes my own local native device telemetry (GPS, battery, network,
  /// unlock count, screen time & app usage) immediately — works in Solo,
  /// Paired, and Demo modes alike.
  Future<bool> refreshMyTelemetryNow() async {
    await _bootstrapFuture;
    if (!ref.mounted) return false;
    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (!ref.mounted) return false;
    if (snap == null) {
      await refreshPermissionHealth();
      return false;
    }
    await _applyMyNativeSnapshot(
      snap,
      uploadToCloud: state.session.isPaired,
    );
    if (!ref.mounted) return false;
    await refreshPermissionHealth();
    return snap.lat != null && snap.lng != null;
  }

  /// Clears locally accumulated Solo daily reports & personal timeline entries
  /// while keeping the user's profile, avatar, and custom geofences intact.
  Future<void> clearLocalSoloData() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final localStore = ref.read(localStoreProvider);
    await localStore.clearDailyData();
    if (!ref.mounted) return;
    await localStore.clearSoloTimeline();
    if (!ref.mounted) return;
    final todayKey = _dayKey(_now());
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
    _outboxRetryTimer?.cancel();
    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    _hasSyncedCloudTimeline = false;

    final e2ee = ref.read(e2eeServiceProvider);
    final localStore = ref.read(localStoreProvider);
    await localStore.savePreferredMode('demo');
    if (!ref.mounted) return;
    await _disposeTransportAndSubscriptions();
    if (!ref.mounted) return;

    final demo = DemoE2eeSyncTransport(e2ee: e2ee);
    await demo.initialize();
    if (!ref.mounted) return;
    _transport = demo;

    final now = _now();
    final todayKey = _dayKey(now);
    final showcase = _buildInitialShowcaseState(now, todayKey);
    final savedProfile = await localStore.loadUserProfile();
    if (!ref.mounted) return;
    final savedGeofences = await localStore.loadGeofences();
    if (!ref.mounted) return;
    final savedMoodId = await localStore.loadMyMoodId();
    if (!ref.mounted) return;
    final savedAnniversary = await localStore.loadAnniversaryDate();
    if (!ref.mounted) return;
    final savedCareReminders = await localStore.loadCareReminders();
    if (!ref.mounted) return;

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
      themeModePreference: state.themeModePreference,
      pendingDeepLinkInviteCode: state.pendingDeepLinkInviteCode,
      isAppInForeground: state.isAppInForeground,
      extendedSafetyFingerprint: demo.extendedSafetyFingerprint,
      clearPartnerKeyMismatchWarning: true,
      myState: myDemoState.copyWith(inApp: state.isAppInForeground),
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
    if (!ref.mounted) return const PermissionHealthSnapshot();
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
    if (!ref.mounted) return;
    state = state.copyWith(
      permissionWizardDismissed: true,
      needsPermissionWizard: false,
    );
  }

  void reopenPermissionWizard() {
    if (!ref.mounted) return;
    state = state.copyWith(needsPermissionWizard: true);
  }

  /// Checks whether the partner has been inactive (>12h during daytime) and
  /// appends a gentle care reminder card if triggered.
  Future<void> checkPartnerInactivityNow({DateTime? now}) async {
    if (!ref.mounted) return;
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
      now: now ?? _now(),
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
    if (!ref.mounted || snap == null) return;
    await _applyMyNativeSnapshot(snap, uploadToCloud: false);
  }

  /// Captures native device telemetry immediately, updates local persistence,
  /// and uploads encrypted live location + daily phone report snapshot.
  Future<void> publishCurrentDeviceStateNow() async {
    final transport = _transport;
    if (transport == null ||
        !ref.mounted ||
        state.session.status != PairingStatus.active) {
      return;
    }
    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (!ref.mounted || snap == null) return;
    await _applyMyNativeSnapshot(snap, uploadToCloud: true);
  }

  /// Refreshes native app usage / screen time and uploads ONLY the daily
  /// encrypted snapshot (eliminating duplicate `location_live` uploads when
  /// called from the 10-minute periodic cadence inside telemetry stream).
  Future<void> _refreshAndUploadDailySnapshotOnly() async {
    if (!ref.mounted || state.session.status != PairingStatus.active) return;
    if (!state.session.sharePhoneReport) return;

    final snap = await ref.read(telemetryBridgeProvider).fetchDeviceTelemetry();
    if (!ref.mounted) return;
    if (snap != null) {
      await _applyMyNativeSnapshot(
        snap,
        uploadToCloud: true,
        uploadLiveLocation: false,
      );
      return;
    }

    final now = _now();
    await _ensureTodayBufferDate(now);
    if (!ref.mounted) return;
    final dayKey = _dayKey(now);
    final myDaily = _buildCurrentMyDailyReport(dayKey);
    final uploaded = await _publishDailySnapshotResilient(
      dayKey: dayKey,
      reportJson: myDaily.toJson(),
    );
    if (!ref.mounted) return;
    if (uploaded) {
      _lastSnapshotUploadedAt = now;
    }
  }

  void _scheduleNonBlockingGeocode(GeoPoint point, String dayKey) {
    final geocoder = ref.read(geocodingServiceProvider);
    final mapEngine = state.session.mapEngine;
    final amapKey = state.config.amapWebKey;
    final geofences = state.geofences;
    _lastGeocodedPoint = point;

    unawaited(
      geocoder
          .reverseGeocode(
            point,
            mapEngine: mapEngine,
            amapWebKey: amapKey,
            geofences: geofences,
            waitForRateLimit: false,
          )
          .then((resolved) async {
        if (!ref.mounted || resolved == null || resolved.isEmpty) return;

        // Only apply resolved place name if user is still near this coordinate.
        final dist = CoordConverter.haversineMeters(state.myState.point, point);
        if (dist > 150) return;

        var trackUpdated = false;
        if (_localTodayKey == dayKey && _todayMyTrack.isNotEmpty) {
          for (var i = _todayMyTrack.length - 1; i >= 0; i--) {
            final tp = _todayMyTrack[i];
            if (CoordConverter.haversineMeters(tp.point, point) <= 120) {
              _todayMyTrack[i] = TrackPoint(
                point: tp.point,
                timestamp: tp.timestamp,
                speedKmh: tp.speedKmh,
                placeName: resolved,
                accuracyMeters: tp.accuracyMeters,
              );
              trackUpdated = true;
              break;
            }
          }
        }

        var nextMyReports = state.myDailyReports;
        if (trackUpdated) {
          final updatedDaily = _buildCurrentMyDailyReport(dayKey);
          await ref.read(localStoreProvider).saveDailyReport(updatedDaily);
          if (!ref.mounted) return;
          nextMyReports = Map<String, DailyPhoneReport>.from(
            state.myDailyReports,
          )..[dayKey] = updatedDaily;
        }

        if (state.myState.placeName != resolved || trackUpdated) {
          state = state.copyWith(
            myState: state.myState.copyWith(placeName: resolved),
            myDailyReports: nextMyReports,
          );
          await _pushHomeWidgetUpdate();
        }
      }).catchError((Object _, StackTrace _) {}),
    );
  }

  Future<void> _applyMyNativeSnapshot(
    NativeDeviceTelemetry snap, {
    required bool uploadToCloud,
    bool uploadLiveLocation = true,
  }) async {
    if (!ref.mounted) return;
    final now = _now();
    await _ensureTodayBufferDate(now);
    if (!ref.mounted) return;
    final dayKey = _dayKey(now);

    final hasRealCoords = snap.lat != null && snap.lng != null;
    final point =
        hasRealCoords ? GeoPoint(snap.lat!, snap.lng!) : state.myState.point;

    // Non-blocking reverse geocoding on hot path: instant geofence / LRU lookup
    // synchronously, async HTTP backfill in the background when uncached.
    String placeName = state.myState.placeName;
    if (hasRealCoords) {
      final geocoder = ref.read(geocodingServiceProvider);
      final instant = geocoder.peekCachedAddress(
        point,
        mapEngine: state.session.mapEngine,
        amapWebKey: state.config.amapWebKey,
        geofences: state.geofences,
      );
      if (instant != null && instant.isNotEmpty) {
        placeName = instant;
        _lastGeocodedPoint = point;
      } else if (_lastGeocodedPoint == null ||
          CoordConverter.haversineMeters(_lastGeocodedPoint!, point) > 60) {
        _scheduleNonBlockingGeocode(point, dayKey);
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

    final staleYesterday = _isStaleYesterdayCounter(
      now: now,
      todayKey: dayKey,
      nativeLastUnlock: snap.lastUnlockAt,
      nativeUnlockCount: snap.unlockCount,
      justUnlocked: false,
    );
    if (!staleYesterday) {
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
    }
    if (snap.isMockLocationDetected &&
        !_todayMySensitiveEvents.contains('系统检测到疑似模拟定位')) {
      _todayMySensitiveEvents.add('系统检测到疑似模拟定位');
    }

    final myDaily = _buildCurrentMyDailyReport(dayKey);
    await ref.read(localStoreProvider).saveDailyReport(myDaily);
    if (!ref.mounted) return;

    final nextMyReports = Map<String, DailyPhoneReport>.from(
      state.myDailyReports,
    )..[dayKey] = myDaily;

    state = state.copyWith(
      myState: updatedMe,
      myDailyReports: nextMyReports,
      hasMyRealLocation: state.hasMyRealLocation || hasRealCoords,
    );

    await _pushHomeWidgetUpdate();
    if (!ref.mounted) return;

    if (!uploadToCloud) return;
    final transport = _transport;
    if (transport == null || state.session.status != PairingStatus.active) {
      return;
    }

    if (uploadLiveLocation &&
        state.session.shareLocation &&
        (hasRealCoords ||
            state.hasMyRealLocation ||
            state.session.isDemoMode)) {
      final includeAvatar = _shouldIncludeAvatarInLiveLocation(updatedMe, now);
      final uploaded = await _publishEventResilient(
        category: 'location_live',
        coalesceKey: 'location_live',
        payload: updatedMe.toJson(includeAvatarImage: includeAvatar),
      );
      if (!ref.mounted) return;
      if (uploaded && includeAvatar) {
        _lastAvatarSyncedAt = now;
        _lastAvatarSyncedB64 = updatedMe.avatarImageB64;
      }
    }

    if (state.session.sharePhoneReport) {
      final uploaded = await _publishDailySnapshotResilient(
        dayKey: dayKey,
        reportJson: myDaily.toJson(),
      );
      if (!ref.mounted) return;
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
    _nativeSub = bridge.telemetryEvents.listen((raw) {
      if (!ref.mounted) return;
      // Single-step serialized async queue ensures strict arrival-order processing
      // without overlapping mutations across concurrent GPS / unlock events.
      _telemetryQueue = _telemetryQueue
          .then((_) => _processNativeTelemetryEvent(raw))
          .catchError((Object _, StackTrace _) {});
    });
  }

  Future<void> _processNativeTelemetryEvent(Map<String, dynamic> raw) async {
    if (!ref.mounted) return;

    // Handle lockscreen EmergencyAlertActivity "确认收到" tap callback.
    if (raw['emergency_acked'] == true) {
      await acknowledgeEmergency();
      return;
    }

    // Pure deep-link invite_code events are handled by `inviteCodeStream`.
    final isPureInviteEvent = raw.containsKey('invite_code') &&
        raw['lat'] == null &&
        raw['lng'] == null &&
        raw['battery_pct'] == null &&
        raw['network_type'] == null &&
        raw['just_unlocked'] != true &&
        raw['unlock_count'] == null &&
        raw['screen_time_minutes'] == null &&
        raw['call_duration_sec'] == null;
    if (isPureInviteEvent) return;

    final canRecordLocally = state.session.isSoloMode ||
        (state.session.shareLocation &&
            state.session.status == PairingStatus.active);
    if (!canRecordLocally) {
      return;
    }

    final now = _now();
    await _ensureTodayBufferDate(now);
    if (!ref.mounted) return;
    final dayKey = _dayKey(now);

    final rawLat = (raw['lat'] as num?)?.toDouble();
    final rawLng = (raw['lng'] as num?)?.toDouble();
    final hasCoords = rawLat != null && rawLng != null;
    final point = hasCoords ? GeoPoint(rawLat, rawLng) : state.myState.point;

    final battery =
        (raw['battery_pct'] as num?)?.toInt() ?? state.myState.batteryPct;
    final isCharging = raw['is_charging'] as bool? ?? state.myState.isCharging;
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

    // Non-blocking reverse geocoding: NEVER await HTTP on the GPS hot path.
    String placeName = state.myState.placeName;
    if (hasCoords) {
      final geocoder = ref.read(geocodingServiceProvider);
      final instant = geocoder.peekCachedAddress(
        point,
        mapEngine: state.session.mapEngine,
        amapWebKey: state.config.amapWebKey,
        geofences: state.geofences,
      );
      if (instant != null && instant.isNotEmpty) {
        placeName = instant;
        _lastGeocodedPoint = point;
      } else if (_lastGeocodedPoint == null ||
          CoordConverter.haversineMeters(_lastGeocodedPoint!, point) > 60) {
        _scheduleNonBlockingGeocode(point, dayKey);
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
    final rawLastUnlock = raw['last_unlock_at'];
    DateTime? nativeLastUnlock;
    if (rawLastUnlock is String && rawLastUnlock.isNotEmpty) {
      nativeLastUnlock = DateTime.tryParse(rawLastUnlock);
    } else if (rawLastUnlock is num && rawLastUnlock > 0) {
      nativeLastUnlock =
          DateTime.fromMillisecondsSinceEpoch(rawLastUnlock.toInt());
    }

    final staleYesterday = _isStaleYesterdayCounter(
      now: now,
      todayKey: dayKey,
      nativeLastUnlock: nativeLastUnlock,
      nativeUnlockCount: nativeUnlockCount,
      justUnlocked: justUnlocked,
    );

    if (staleYesterday) {
      if (justUnlocked) {
        _todayMyUnlockCount += 1;
        _todayMyLastUnlockAt = now;
      }
    } else {
      if (nativeUnlockCount != null &&
          nativeUnlockCount > _todayMyUnlockCount) {
        _todayMyUnlockCount = nativeUnlockCount;
      } else if (justUnlocked) {
        _todayMyUnlockCount += 1;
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
    }

    if (isMock && !_todayMySensitiveEvents.contains('系统检测到疑似模拟定位')) {
      _todayMySensitiveEvents.add('系统检测到疑似模拟定位');
    }

    final myDaily = _buildCurrentMyDailyReport(dayKey);
    await ref.read(localStoreProvider).saveDailyReport(myDaily);
    if (!ref.mounted) return;

    final nextMyReports = Map<String, DailyPhoneReport>.from(
      state.myDailyReports,
    )..[dayKey] = myDaily;

    state = state.copyWith(
      myState: updatedMe,
      myDailyReports: nextMyReports,
      hasMyRealLocation: state.hasMyRealLocation || hasCoords,
    );

    await _pushHomeWidgetUpdate();
    if (!ref.mounted) return;

    final prevNet = _lastObservedNativeNetwork;
    _lastObservedNativeNetwork = netKind;
    final recoveredOrSwitchedOnline = netKind != NetworkKind.offline &&
        prevNet != null &&
        prevNet != netKind;

    if (!state.session.isSoloMode &&
        state.session.status == PairingStatus.active) {
      if (recoveredOrSwitchedOnline && _transport != null) {
        final connected = await _transport!.ensureRealtimeConnected();
        if (!ref.mounted) return;
        state = state.copyWith(isRealtimeConnected: connected);
        if (state.pendingOutboxCount > 0) {
          await flushPendingOutbox();
          if (!ref.mounted) return;
        }
        if (prevNet == NetworkKind.offline) {
          unawaited(_syncAfterActivePairing());
        }
      }

      if (hasCoords || state.hasMyRealLocation || state.session.isDemoMode) {
        final includeAvatar =
            _shouldIncludeAvatarInLiveLocation(updatedMe, now);
        final uploaded = await _publishEventResilient(
          category: 'location_live',
          coalesceKey: 'location_live',
          payload: updatedMe.toJson(includeAvatarImage: includeAvatar),
        );
        if (!ref.mounted) return;
        if (uploaded && includeAvatar) {
          _lastAvatarSyncedAt = now;
          _lastAvatarSyncedB64 = updatedMe.avatarImageB64;
        }
      }

      // Periodically upload compact daily encrypted snapshot every 10 minutes
      // WITHOUT duplicating `location_live`.
      if (state.session.sharePhoneReport &&
          (_lastSnapshotUploadedAt == null ||
              now.difference(_lastSnapshotUploadedAt!) >=
                  const Duration(minutes: 10))) {
        await _refreshAndUploadDailySnapshotOnly();
        if (!ref.mounted) return;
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
        if (!ref.mounted) return;
        await _appendAndPublishTimeline(item);
      }
    }
  }

  bool _recordSeenEmergencyId(String id) {
    if (id.isEmpty) return false;
    final added = _seenEmergencyIds.add(id);
    if (added && _seenEmergencyIds.length > _maxSeenEmergencyIds) {
      _seenEmergencyIds.remove(_seenEmergencyIds.first);
    }
    return added;
  }

  void _handleIncomingDecryptedEvent(DecryptedIncomingEvent event) {
    if (!ref.mounted) return;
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
          final parsed = DateTime.tryParse(rawAnniv)?.toLocal();
          if (parsed != null) {
            syncedAnniversary = DateTime(parsed.year, parsed.month, parsed.day);
            unawaited(
              ref
                  .read(localStoreProvider)
                  .saveAnniversaryDate(syncedAnniversary),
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
              anniversaryDate:
                  syncedAnniversary ?? state.session.anniversaryDate,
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
              anniversaryDate:
                  syncedAnniversary ?? state.session.anniversaryDate,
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
        var updatedTimeline = List<TimelineItem>.from(state.timeline);
        // Apply heart reaction metadata back onto the referenced report card.
        final targetId = item.metadata['target_item_id'] as String?;
        if (item.metadata['reaction'] == 'heart' &&
            targetId != null &&
            targetId.isNotEmpty) {
          final targetIdx = updatedTimeline.indexWhere((e) => e.id == targetId);
          if (targetIdx != -1) {
            final target = updatedTimeline[targetIdx];
            final prevCount =
                (target.metadata['heart_count'] as num?)?.toInt() ?? 0;
            updatedTimeline[targetIdx] = target.copyWith(
              metadata: {
                ...target.metadata,
                'hearted_by_partner': true,
                'heart_count': prevCount + 1,
              },
            );
          }
        }
        updatedTimeline.add(item);

        final shouldIncrementUnread = !item.isMe && _activeTabIndex != 1;
        state = state.copyWith(
          timeline: updatedTimeline,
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
        // Reject stale (> 10 min) or replayed emergency alerts.
        final age = _now().difference(alert.createdAt);
        if (age > const Duration(minutes: 10) ||
            age < const Duration(minutes: -5)) {
          return;
        }
        if (!_recordSeenEmergencyId(alert.id)) {
          return;
        }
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
        final ackedId = event.payload['alert_id'] as String?;
        if (ackedId != null && ackedId.isNotEmpty) {
          _recordSeenEmergencyId(ackedId);
        }
        final quickReply = (event.payload['quick_reply'] as String?)?.trim();
        final ackText = (quickReply != null && quickReply.isNotEmpty)
            ? '对方已确认收到你的紧急联系：「$quickReply」'
            : '对方已确认收到你的紧急联系';
        final ackItem = TimelineItem(
          id: _uuid.v4(),
          senderId: event.senderId,
          isMe: false,
          kind: TimelineKind.highlightCard,
          reportType: AutoReportType.arrivedPlace,
          text: ackText,
          subLabel: '紧急回执',
          timestamp: _now(),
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
    if (!ref.mounted) return;
    if (state.session.isSoloMode) {
      final me = state.myState;
      final localUpdated = me.updatedAt.toLocal();
      final hh = localUpdated.hour.toString().padLeft(2, '0');
      final mm = localUpdated.minute.toString().padLeft(2, '0');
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
    final localUpdated = partner.updatedAt.toLocal();
    final hh = localUpdated.hour.toString().padLeft(2, '0');
    final mm = localUpdated.minute.toString().padLeft(2, '0');
    final distanceText = (state.session.isDemoMode ||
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
    if (!ref.mounted) return;
    final nextTimeline = [...state.timeline, item];
    state = state.copyWith(timeline: nextTimeline);

    if (state.session.isSoloMode) {
      await ref.read(localStoreProvider).saveSoloTimeline(nextTimeline);
      return;
    }

    final category = item.reportType == AutoReportType.pluginActivity
        ? 'plugin_ext'
        : switch (item.kind) {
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
    if (trimmed.isEmpty || !ref.mounted) return;
    final item = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: trimmed,
      timestamp: _now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a gentle heart reaction on a partner's auto-report / timeline card,
  /// marking the card locally and dispatching an E2EE reaction message.
  Future<void> sendHeartReaction(TimelineItem target) async {
    if (!ref.mounted) return;
    final alreadyHearted = target.metadata['hearted_by_me'] == true;
    if (alreadyHearted) return;

    final updatedTimeline = state.timeline.map((entry) {
      if (entry.id != target.id) return entry;
      final prevCount = (entry.metadata['heart_count'] as num?)?.toInt() ?? 0;
      return entry.copyWith(
        metadata: {
          ...entry.metadata,
          'hearted_by_me': true,
          'heart_count': prevCount + 1,
        },
      );
    }).toList();
    state = state.copyWith(timeline: updatedTimeline);

    if (state.session.isSoloMode) {
      await ref.read(localStoreProvider).saveSoloTimeline(updatedTimeline);
      return;
    }

    final snippet = target.text.trim().length > 24
        ? '${target.text.trim().substring(0, 24)}…'
        : target.text.trim();
    final reactionItem = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.chat,
      text: snippet.isEmpty ? '给你点了颗爱心' : '给「$snippet」点了颗爱心',
      stickerId: 'hug',
      metadata: {
        'reaction': 'heart',
        'target_item_id': target.id,
      },
      timestamp: _now(),
    );
    await _appendAndPublishTimeline(reactionItem);
  }

  /// Sends a compressed JPEG photo (<= 160KB) encrypted end-to-end inside chat.
  Future<void> sendPhotoMessage(
    Uint8List jpegBytes, {
    String? caption,
  }) async {
    if (!ref.mounted) return;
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
      timestamp: _now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a compressed AAC voice message (<= 150KB) encrypted end-to-end inside chat.
  /// Strictly rejects malformed Base64 strings.
  Future<void> sendVoiceMessage(String audioB64, int durationSec) async {
    if (!ref.mounted) return;
    var cleaned = audioB64.trim();
    final commaIdx = cleaned.indexOf(',');
    if (cleaned.startsWith('data:') && commaIdx != -1) {
      cleaned = cleaned.substring(commaIdx + 1).trim();
    }
    if (cleaned.isEmpty) {
      throw const FormatException('语音数据为空');
    }
    final Uint8List decodedBytes;
    try {
      decodedBytes = base64Decode(base64.normalize(cleaned));
    } on FormatException {
      throw const FormatException('语音数据不是有效的 Base64 编码');
    }
    if (decodedBytes.isEmpty) {
      throw const FormatException('语音数据为空');
    }
    if (decodedBytes.length > maxVoiceAudioBytes) {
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
      timestamp: _now(),
    );
    await _appendAndPublishTimeline(item);
  }

  /// Sends a cute quick-poke / care sticker encrypted end-to-end inside chat.
  Future<void> sendQuickSticker(String stickerId, String text) async {
    if (!ref.mounted) return;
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
      timestamp: _now(),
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
    if (!ref.mounted) return;
    final now = _now();
    // Never transmit hardcoded fallback coordinates when real GPS is unavailable.
    final realLocation = (state.hasMyRealLocation || state.session.isDemoMode)
        ? state.myState.point
        : null;
    final alert = EmergencyAlert(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      senderName: state.session.myNickname,
      message: message.trim().isEmpty ? '请马上回复我！急事！' : message.trim(),
      createdAt: now,
      isIncoming: false,
      location: realLocation,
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
    if (!ref.mounted) return;
    final transport = _transport;
    if (transport is DemoE2eeSyncTransport) {
      await transport.injectPartnerEncryptedEvent(
        category: 'emergency',
        payload: EmergencyAlert(
          id: _uuid.v4(),
          senderId: state.partnerState.userId,
          senderName: state.partnerState.nickname,
          message: '请马上回复我！急事！',
          createdAt: _now(),
          isIncoming: true,
          location: state.partnerState.point,
        ).toJson(),
      );
    }
  }

  Future<void> acknowledgeEmergency() => acknowledgeEmergencyWithReply();

  /// Acknowledges the active incoming emergency alert, stops the native alarm,
  /// dispatches an E2EE `emergency_ack`, and optionally sends a one-tap quick
  /// reply message to reassure the partner immediately.
  Future<void> acknowledgeEmergencyWithReply({String? quickReply}) async {
    if (!ref.mounted) return;
    final active = state.activeEmergency;
    if (active == null) return;
    final now = _now();
    final trimmedReply = quickReply?.trim() ?? '';
    final ackItem = TimelineItem(
      id: _uuid.v4(),
      senderId: state.session.myUserId,
      isMe: true,
      kind: TimelineKind.autoReport,
      text: trimmedReply.isNotEmpty
          ? '已确认收到 ${active.senderName} 的紧急联系并回复：$trimmedReply'
          : '已确认收到 ${active.senderName} 的紧急联系',
      timestamp: now,
    );
    // Dismiss full-screen alarm immediately for snappy UX, then dispatch E2EE ack.
    state = state.copyWith(
      clearEmergency: true,
      timeline: [...state.timeline, ackItem],
    );
    await ref.read(telemetryBridgeProvider).stopNativeEmergencyAlarm();
    if (!ref.mounted) return;
    await _publishEventResilient(
      category: 'emergency_ack',
      payload: {
        'alert_id': active.id,
        'acked_at': now.toIso8601String(),
        if (trimmedReply.isNotEmpty) 'quick_reply': trimmedReply,
      },
    );
    if (!ref.mounted) return;
    if (trimmedReply.isNotEmpty) {
      await sendChatMessage(trimmedReply);
    }
  }

  /// Simulates partner movement & automatic check-ins through real E2EE in demo mode.
  Future<void> simulatePartnerNextEvent() async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final transport = _transport;
    if (transport is! DemoE2eeSyncTransport) return;

    final step = kDemoPartnerSimulationSteps[
        _demoStepIndex % kDemoPartnerSimulationSteps.length];
    _demoStepIndex++;

    final now = _now();
    final updatedPartner = state.partnerState.copyWith(
      point: step.point,
      speedKmh: step.speedKmh,
      motionMode: step.motionMode,
      placeName: step.placeName,
      wifiSsid: step.wifiSsid,
      clearWifiSsid: step.wifiSsid == null,
      networkKind: step.networkKind,
      batteryPct: step.batteryPct,
      isCharging: step.isCharging,
      updatedAt: now,
    );

    await transport.injectPartnerEncryptedEvent(
      category: 'location_live',
      payload: updatedPartner.toJson(),
    );
    if (!ref.mounted) return;
    await transport.injectPartnerEncryptedEvent(
      category: 'auto_report',
      payload: TimelineItem(
        id: _uuid.v4(),
        senderId: updatedPartner.userId,
        isMe: false,
        kind: step.kind,
        reportType: step.reportType,
        text: step.eventText,
        subLabel:
            step.kind == TimelineKind.highlightCard ? '端到端加密自动报备' : null,
        linkedPlace: step.linkedPlace,
        linkedTabIndex: step.linkedTabIndex,
        timestamp: now,
      ).toJson(),
    );
  }

  Future<String> generatePairingInviteCode() async {
    await _bootstrapFuture;
    if (!ref.mounted) {
      throw StateError('控制器已释放');
    }
    final transport = await _ensureCloudTransportReady();
    if (!ref.mounted) {
      throw StateError('控制器已释放');
    }
    if (transport == null) {
      throw StateError('请先在「设置 → 云端 / 自托管后端配置」连接同步后端，再生成双人邀请码');
    }
    final code = await transport.createInviteCode();
    if (!ref.mounted) return code;
    state = state.copyWith(
      session: state.session.copyWith(inviteCode: code),
    );
    return code;
  }

  Future<void> redeemPairingInviteCode(String code) async {
    await _bootstrapFuture;
    if (!ref.mounted) return;
    final transport = await _ensureCloudTransportReady();
    if (!ref.mounted) return;
    if (transport == null) {
      throw StateError('请先在「设置 → 云端 / 自托管后端配置」连接同步后端，再输入邀请码配对');
    }
    final paired = await transport.acceptInviteCode(code);
    if (!ref.mounted) return;
    await _completePairingTransition(paired, transport: transport);
  }

  void selectDayKey(String dayKey) {
    if (!ref.mounted) return;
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
    if (!ref.mounted) return;
    state = state.copyWith(
      pendingTabIndex: tabIndex,
      pendingFocusPlace: focusPlace,
      pendingFocusIsPartner: focusIsPartner,
    );
  }

  void clearPendingNavigation() {
    if (!ref.mounted) return;
    state = state.copyWith(clearPendingNavigation: true);
  }

  void clearStatusBanner() {
    if (!ref.mounted) return;
    state = state.copyWith(clearBanner: true);
  }

  void switchMapEngine(MapEngineType engine) {
    if (!ref.mounted) return;
    state = state.copyWith(
      session: state.session.copyWith(mapEngine: engine),
    );
    unawaited(ref.read(localStoreProvider).saveMapEngine(engine));
  }

  Future<void> toggleBackgroundGuard(bool enable) async {
    if (!ref.mounted) return;
    final bridge = ref.read(telemetryBridgeProvider);
    if (enable) {
      await bridge.requestCorePermissions();
      if (!ref.mounted) return;
      final started = await bridge.startBackgroundGuard(
        powerMode: state.session.locationPowerMode,
      );
      if (!ref.mounted) return;
      state = state.copyWith(backgroundGuardRunning: started);
      final snap = await bridge.fetchDeviceTelemetry();
      if (!ref.mounted) return;
      if (snap != null) {
        await _applyMyNativeSnapshot(
          snap,
          uploadToCloud: state.session.status == PairingStatus.active,
        );
        if (!ref.mounted) return;
      }
      await refreshPermissionHealth();
    } else {
      await bridge.stopBackgroundGuard();
      if (!ref.mounted) return;
      state = state.copyWith(backgroundGuardRunning: false);
    }
  }

  PrivacyPreferences _currentPrivacyPreferences() {
    final isPaused = state.session.status == PairingStatus.paused;
    return PrivacyPreferences(
      shareLocation: state.session.shareLocation,
      sharePhoneReport: state.session.sharePhoneReport,
      shareAutoReport: state.session.shareAutoReport,
      paused: isPaused,
      pausedUntil: isPaused ? state.session.pausedUntil : null,
      pausedBy: isPaused ? (_pausedByUserId ?? state.session.myUserId) : null,
    );
  }

  Future<void> _persistCurrentPrivacyPreferences() async {
    await ref
        .read(localStoreProvider)
        .savePrivacyPreferences(_currentPrivacyPreferences());
  }

  void _scheduleTimedPauseResume(DateTime pausedUntil) {
    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    final delay = pausedUntil.difference(_now());
    if (delay <= Duration.zero) {
      unawaited(resumeSharing(autoResumed: true));
      return;
    }
    _timedPauseTimer = Timer(delay, () {
      if (!ref.mounted) return;
      unawaited(resumeSharing(autoResumed: true));
    });
  }

  String _formatPauseDuration(Duration duration) {
    final mins = duration.inMinutes;
    if (mins < 60) return '$mins 分钟';
    final hours = duration.inHours;
    final remMins = mins % 60;
    return remMins == 0 ? '$hours 小时' : '$hours 小时 $remMins 分钟';
  }

  Future<void> toggleSharingOption({
    bool? shareLocation,
    bool? sharePhoneReport,
    bool? shareAutoReport,
  }) async {
    if (!ref.mounted) return;
    final next = state.session.copyWith(
      shareLocation: shareLocation,
      sharePhoneReport: sharePhoneReport,
      shareAutoReport: shareAutoReport,
    );
    state = state.copyWith(session: next);
    await _persistCurrentPrivacyPreferences();
    if (!ref.mounted) return;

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
          timestamp: _now(),
          linkedTabIndex: 3,
        ),
      );
    }
  }

  void addGeofence(GeofencePlace place) {
    if (!ref.mounted) return;
    final next = [...state.geofences, place];
    _reportEngine?.updateGeofences(next);
    state = state.copyWith(geofences: next);
    unawaited(ref.read(localStoreProvider).saveGeofences(next));
  }

  void updateGeofence(GeofencePlace updated) {
    if (!ref.mounted) return;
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
    if (!ref.mounted) return;
    final next = state.geofences.where((e) => e.id != id).toList();
    _reportEngine?.updateGeofences(next);
    state = state.copyWith(geofences: next);
    unawaited(ref.read(localStoreProvider).saveGeofences(next));
  }

  /// Toggles indefinite sharing pause (backward-compatible signature).
  Future<void> togglePauseAllSharing() async {
    if (!ref.mounted) return;
    final isPaused = state.session.status == PairingStatus.paused;
    if (isPaused) {
      await resumeSharing();
      return;
    }

    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    _pausedByUserId = state.session.myUserId;

    state = state.copyWith(
      session: state.session.copyWith(
        status: PairingStatus.paused,
        clearPausedUntil: true,
      ),
    );
    await _persistCurrentPrivacyPreferences();
    if (!ref.mounted) return;

    try {
      await _transport?.setCouplePaused(paused: true, pausedUntil: null);
    } catch (_) {}
    if (!ref.mounted) return;

    await _appendAndPublishTimeline(
      TimelineItem(
        id: _uuid.v4(),
        senderId: state.session.myUserId,
        isMe: true,
        kind: TimelineKind.highlightCard,
        reportType: AutoReportType.sensitiveAlert,
        text: '敏感记录：我已暂时开启「暂停共享」',
        subLabel: '隐私状态变更',
        timestamp: _now(),
        linkedTabIndex: 3,
      ),
    );
  }

  /// Pauses all sharing for [duration], syncing with Supabase `pause_couple`
  /// RPC, persisting locally, and scheduling automatic resume upon expiry.
  Future<void> setTimedPause(Duration duration) async {
    if (!ref.mounted) return;
    if (duration <= Duration.zero) {
      await resumeSharing();
      return;
    }
    final until = _now().add(duration);
    _pausedByUserId = state.session.myUserId;

    state = state.copyWith(
      session: state.session.copyWith(
        status: PairingStatus.paused,
        pausedUntil: until,
      ),
    );
    await _persistCurrentPrivacyPreferences();
    if (!ref.mounted) return;

    _scheduleTimedPauseResume(until);

    try {
      await _transport?.setCouplePaused(paused: true, pausedUntil: until);
    } catch (_) {}
    if (!ref.mounted) return;

    await _appendAndPublishTimeline(
      TimelineItem(
        id: _uuid.v4(),
        senderId: state.session.myUserId,
        isMe: true,
        kind: TimelineKind.highlightCard,
        reportType: AutoReportType.sensitiveAlert,
        text: '敏感记录：我已开启定时暂停共享（${_formatPauseDuration(duration)}后自动恢复）',
        subLabel: '隐私状态变更',
        timestamp: _now(),
        linkedTabIndex: 3,
      ),
    );
  }

  /// Resumes bidirectional sharing immediately (called manually or when a
  /// timed pause expires).
  Future<void> resumeSharing({bool autoResumed = false}) async {
    if (!ref.mounted) return;
    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    _pausedByUserId = null;

    final wasPaused = state.session.status == PairingStatus.paused ||
        state.session.pausedUntil != null;
    state = state.copyWith(
      session: state.session.copyWith(
        status: state.session.isPaired || state.session.isDemoMode
            ? PairingStatus.active
            : state.session.status,
        clearPausedUntil: true,
      ),
    );
    await _persistCurrentPrivacyPreferences();
    if (!ref.mounted) return;

    try {
      await _transport?.setCouplePaused(paused: false);
    } catch (_) {}
    if (!ref.mounted) return;

    if (wasPaused && state.session.hasPartner) {
      await _appendAndPublishTimeline(
        TimelineItem(
          id: _uuid.v4(),
          senderId: state.session.myUserId,
          isMe: true,
          kind: TimelineKind.highlightCard,
          reportType: AutoReportType.sensitiveAlert,
          text: autoResumed ? '定时暂停已到期，已自动恢复双向状态共享' : '我已恢复双向状态共享',
          subLabel: '隐私状态变更',
          timestamp: _now(),
          linkedTabIndex: 3,
        ),
      );
    }
  }

  Future<void> dissolvePairingAndWipe() async {
    if (!ref.mounted || _isDissolving) return;
    _isDissolving = true;
    try {
      try {
        await _transport?.dissolveAndWipe();
      } catch (_) {
        // Offline or server failure must NEVER prevent complete local wipe.
      }
      if (!ref.mounted) return;
      await _wipeLocalCoupleState(
        bannerMessage: '已解除配对并销毁端侧密钥与云端密文',
      );
    } finally {
      _isDissolving = false;
    }
  }

  Future<void> _wipeLocalCoupleState({required String bannerMessage}) async {
    _inactivityCheckTimer?.cancel();
    _outboxRetryTimer?.cancel();
    _timedPauseTimer?.cancel();
    _timedPauseTimer = null;
    _outboxRetryStep = 0;
    _hasSyncedCloudTimeline = false;
    _pausedByUserId = null;
    _partnerLastHeartbeatAt = null;
    _lastCloudSyncAt = null;
    _lastSnapshotUploadedAt = null;
    _lastAvatarSyncedAt = null;
    _lastAvatarSyncedB64 = null;
    _seenEmergencyIds.clear();
    _outbox.clearAll();
    _reportEngine?.reset();

    final bridge = ref.read(telemetryBridgeProvider);
    final keyStore = ref.read(keyStoreProvider);
    final localStore = ref.read(localStoreProvider);

    try {
      await bridge.stopBackgroundGuard();
    } catch (_) {}
    try {
      await bridge.stopNativeEmergencyAlarm();
    } catch (_) {}
    try {
      await bridge.clearHomeWidget();
    } catch (_) {}
    try {
      await keyStore.wipeCoupleSecret();
    } catch (_) {}

    await localStore.clearDailyData();
    await localStore.clearSoloTimeline();
    await localStore.clearCachedPartnerProfile();
    await localStore.clearEncryptedOutbox();
    await localStore.saveAnniversaryDate(null);
    await localStore.clearPrivacyPreferences();
    await localStore.savePreferredMode(null);
    if (!ref.mounted) return;

    final now = _now();
    final todayKey = _dayKey(now);
    _hydrateTodayLocalBuffers(todayKey, null);

    final wipedPartner = PartnerLiveState(
      userId: '',
      nickname: '另一半',
      avatarEmoji: '🥑',
      avatarKey: 'avatar_cat',
      avatarImageB64: null,
      moodId: null,
      point: const GeoPoint(0, 0),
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
    );

    state = state.copyWith(
      session: state.session.copyWith(
        coupleId: '',
        partnerUserId: '',
        partnerNickname: '另一半',
        safetyFingerprint: '------',
        status: PairingStatus.unpaired,
        isSoloMode: false,
        shareLocation: true,
        sharePhoneReport: true,
        shareAutoReport: true,
        clearInviteCode: true,
        clearPausedUntil: true,
        clearAnniversaryDate: true,
      ),
      partnerState: wipedPartner,
      timeline: const [],
      partnerDailyReports: const {},
      myDailyReports: const {},
      selectedDayKey: todayKey,
      isPartnerTyping: false,
      backgroundGuardRunning: false,
      hasReceivedPartnerLocation: false,
      hasReceivedPartnerReport: false,
      needsPermissionWizard: false,
      clearEmergency: true,
      clearLastCiphertextPreview: true,
      clearPartnerKeyMismatchWarning: true,
      extendedSafetyFingerprint: '',
      unreadTimelineCount: 0,
      pendingOutboxCount: 0,
      pendingTimelineItemIds: const {},
      statusBannerMessage: bannerMessage,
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
    if (!ref.mounted) return;
    await _bootstrap();
  }

  /// Resolves a canonical WGS-84 coordinate to a Chinese street address
  /// (used by visual geofence crosshair placement & interactive lookups).
  Future<String?> reverseGeocodeCoordinate(GeoPoint wgsPoint) =>
      reverseGeocode(wgsPoint, waitForRateLimit: true);

  /// Optional online reverse geocoding backed by [GeocodingService] with
  /// geofence short-circuit, ~100 m LRU cache, in-flight dedup, and rate limit.
  Future<String?> reverseGeocode(
    GeoPoint wgsPoint, {
    bool waitForRateLimit = false,
  }) {
    return ref.read(geocodingServiceProvider).reverseGeocode(
          wgsPoint,
          mapEngine: state.session.mapEngine,
          amapWebKey: state.config.amapWebKey,
          geofences: state.geofences,
          waitForRateLimit: waitForRateLimit,
        );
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

  static String _dayKey(DateTime dt) => formatLocalDayKey(dt);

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
        point: lastLocalPoint?.point ?? kFallbackDefaultCenter,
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
        point: lastLocalPoint?.point ?? kFallbackDefaultCenter,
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
    final fixture = buildDemoShowcaseFixture(now: now, todayKey: todayKey);
    return LvAppState(
      isInitialized: false,
      config: AppConfig.fromEnvironment,
      session: fixture.session,
      myState: fixture.myState,
      partnerState: fixture.partnerState,
      timeline: fixture.timeline,
      geofences: fixture.geofences,
      partnerDailyReports: fixture.partnerDailyReports,
      myDailyReports: fixture.myDailyReports,
      selectedDayKey: fixture.selectedDayKey,
      isPartnerTyping: false,
      backgroundGuardRunning: false,
      hasReceivedPartnerLocation: true,
      hasReceivedPartnerReport: true,
      hasMyRealLocation: true,
    );
  }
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
