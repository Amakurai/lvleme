import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/plugins/activity_plugin.dart';
import 'package:lvleme/core/state/derived_providers.dart';
import 'package:lvleme/core/state/geocoding_service.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/sync/sync_transport.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

class _ControllableTelemetryBridge extends TelemetryBridge {
  _ControllableTelemetryBridge({
    this.initialInviteCode,
    this.startGuardResult = false,
  }) : super(enablePlatformChannels: false);

  final String? initialInviteCode;
  bool startGuardResult;
  NativeDeviceTelemetry? nextTelemetrySnapshot;

  final StreamController<Map<String, dynamic>> _telemetryCtrl =
      StreamController.broadcast();
  final List<String> requestedSinglePermissions = [];
  int stopGuardCalls = 0;
  int stopAlarmCalls = 0;
  int clearWidgetCalls = 0;
  int triggerAlarmCalls = 0;
  final List<({String title, String body})> notifications = [];

  @override
  Stream<Map<String, dynamic>> get telemetryEvents => _telemetryCtrl.stream;

  void emitTelemetry(Map<String, dynamic> event) {
    if (!_telemetryCtrl.isClosed) {
      _telemetryCtrl.add(event);
    }
  }

  @override
  Future<String?> getInitialInviteCode() async => initialInviteCode;

  @override
  Future<bool> startBackgroundGuard({
    LocationPowerMode powerMode = LocationPowerMode.adaptive,
  }) async =>
      startGuardResult;

  @override
  Future<void> stopBackgroundGuard() async {
    stopGuardCalls += 1;
  }

  @override
  Future<void> stopNativeEmergencyAlarm() async {
    stopAlarmCalls += 1;
  }

  @override
  Future<void> triggerNativeEmergencyAlarm({
    required String senderName,
    required String message,
  }) async {
    triggerAlarmCalls += 1;
  }

  @override
  Future<bool> clearHomeWidget() async {
    clearWidgetCalls += 1;
    return true;
  }

  @override
  Future<bool> requestSinglePermission(String permission) async {
    requestedSinglePermissions.add(permission);
    return true;
  }

  @override
  Future<NativeDeviceTelemetry?> fetchDeviceTelemetry() async =>
      nextTelemetrySnapshot;

  @override
  Future<void> showLocalNotification({
    required String title,
    required String body,
  }) async {
    notifications.add((title: title, body: body));
  }

  Future<void> close() => _telemetryCtrl.close();
}

class _FullLifecycleMockTransport
    implements SyncTransport, SyncTransportSecurityAndLifecycle {
  _FullLifecycleMockTransport({
    E2eeService? e2ee,
    this.failDissolve = false,
  }) : _e2ee = e2ee ?? E2eeService();

  final E2eeService _e2ee;
  String coupleId = 'couple-v2-001';
  bool failDissolve;
  bool disposed = false;
  bool isOffline = false;
  Object? nextUploadError;

  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController.broadcast();
  final StreamController<bool> _typingCtrl = StreamController.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController.broadcast();
  final StreamController<void> _pingCtrl = StreamController.broadcast();
  final StreamController<bool> _connCtrl = StreamController.broadcast();
  final StreamController<CoupleStatusChange> _statusCtrl =
      StreamController.broadcast();
  final StreamController<SyncSecurityWarning> _warningCtrl =
      StreamController.broadcast();

  final List<({bool paused, DateTime? pausedUntil})> pauseCalls = [];
  final List<({String wireCategory, EncryptedEnvelope envelope})>
      uploadedEvents = [];
  final List<({String dayKey, EncryptedEnvelope envelope})> uploadedSnapshots =
      [];
  final List<Map<String, dynamic>> decryptedOutboxHistory = [];
  final List<String> profileUpdates = [];

  late SecretKey _coupleKey;
  EncryptedEnvelope? _lastSentEnvelope;

  @override
  bool get isDemoMode => false;

  @override
  bool get isRealtimeConnected => !isOffline;

  @override
  String get currentUserId => 'user-me-001';

  @override
  String get currentCoupleId => coupleId;

  @override
  String get partnerUserId => 'user-partner-002';

  @override
  String get safetyFingerprint => '654-321';

  @override
  String get extendedSafetyFingerprint =>
      '11111 22222 33333 44444 55555 66666 77777 88888 99999 00000 12345 67890';

  @override
  bool get hasPartnerKeyMismatch => false;

  @override
  EncryptedEnvelope? get lastSentEnvelope => _lastSentEnvelope;

  @override
  Stream<DecryptedIncomingEvent> get incomingEvents => _eventCtrl.stream;

  @override
  Stream<bool> get partnerTypingStream => _typingCtrl.stream;

  @override
  Stream<CoupleSession> get pairingCompletedStream => _pairingCtrl.stream;

  @override
  Stream<void> get liveLocationPingStream => _pingCtrl.stream;

  @override
  Stream<bool> get realtimeConnectionStream => _connCtrl.stream;

  @override
  Stream<CoupleStatusChange> get coupleStatusStream => _statusCtrl.stream;

  @override
  Stream<SyncSecurityWarning> get securityWarningStream => _warningCtrl.stream;

  void emitIncoming(DecryptedIncomingEvent event) => _eventCtrl.add(event);

  void emitStatusChange(CoupleStatusChange change) => _statusCtrl.add(change);

  void emitSecurityWarning(SyncSecurityWarning warning) =>
      _warningCtrl.add(warning);

  @override
  Future<void> initialize() async {
    final idA = await _e2ee.generateIdentityKeyPair();
    final idB = await _e2ee.generateIdentityKeyPair();
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: idA,
      remotePublicKeyB64: idB.publicKeyB64,
      coupleId: coupleId.isEmpty ? 'couple-v2-001' : coupleId,
    );
  }

  @override
  Future<void> updateMyProfile({
    required String nickname,
    required String avatarEmoji,
    String? avatarKey,
    String? devicePlatform,
    String? deviceModel,
  }) async {
    profileUpdates.add('$nickname:$avatarKey');
  }

  @override
  Future<String> createInviteCode() async => 'K9M2P4';

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    coupleId = 'couple-v2-001';
    return CoupleSession(
      coupleId: coupleId,
      myUserId: currentUserId,
      partnerUserId: partnerUserId,
      myNickname: '我',
      partnerNickname: '另一半',
      status: PairingStatus.active,
      safetyFingerprint: safetyFingerprint,
      isDemoMode: false,
    );
  }

  @override
  Future<SyncHistoryBundle> fetchHistoryAndSnapshots() async =>
      const SyncHistoryBundle();

  @override
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final env = await _e2ee.encryptJson(
      payload: payload,
      secretKey: _coupleKey,
      aad: utf8.encode('$coupleId:$category'),
    );
    _lastSentEnvelope = env;
    decryptedOutboxHistory.add({'category': category, 'payload': payload});
    return PreparedEncryptedEvent(wireCategory: category, envelope: env);
  }

  @override
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) async {
    final err = nextUploadError;
    if (err != null) {
      nextUploadError = null;
      throw err;
    }
    if (isOffline) {
      throw StateError('offline');
    }
    uploadedEvents.add((wireCategory: wireCategory, envelope: envelope));
  }

  @override
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final env = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: utf8.encode('$coupleId:snapshot:$dayKey'),
    );
    _lastSentEnvelope = env;
    return env;
  }

  @override
  Future<void> uploadEncryptedDailySnapshot({
    required String dayKey,
    required EncryptedEnvelope envelope,
  }) async {
    if (isOffline) {
      throw StateError('offline');
    }
    uploadedSnapshots.add((dayKey: dayKey, envelope: envelope));
  }

  @override
  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final prep =
        await encryptEventForOutbox(category: category, payload: payload);
    if (prep != null) {
      await uploadEncryptedEvent(
        wireCategory: prep.wireCategory,
        envelope: prep.envelope,
      );
    }
  }

  @override
  Future<void> publishDailySnapshot({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final env = await encryptDailySnapshotForOutbox(
      dayKey: dayKey,
      reportJson: reportJson,
    );
    if (env != null) {
      await uploadEncryptedDailySnapshot(dayKey: dayKey, envelope: env);
    }
  }

  @override
  Future<bool> ensureRealtimeConnected() async => !isOffline;

  @override
  Future<void> sendTypingStatus(bool isTyping) async {}

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {
    pauseCalls.add((paused: paused, pausedUntil: pausedUntil));
    _statusCtrl.add(
      CoupleStatusChange(
        coupleId: coupleId,
        status: paused
            ? CoupleLifecycleStatus.paused
            : CoupleLifecycleStatus.active,
        pausedBy: paused ? currentUserId : null,
        pausedUntil: paused ? pausedUntil : null,
        updatedAt: DateTime.now(),
      ),
    );
  }

  @override
  Future<void> dissolveAndWipe() async {
    if (failDissolve) {
      throw StateError('network unavailable during dissolve');
    }
    coupleId = '';
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
    await _statusCtrl.close();
    await _warningCtrl.close();
  }
}

class _FakeActivityPlugin implements ActivityPlugin {
  _FakeActivityPlugin();

  final String id = 'mock_plugin';
  bool revoked = false;

  @override
  String get pluginId => id;

  @override
  String get displayName => '测试插件';

  @override
  String get consentDescription => '仅用于单元测试';

  @override
  Duration get pollInterval => const Duration(minutes: 15);

  @override
  Future<PluginAuthState> checkAuthState() async => const PluginAuthState(
        isAuthorized: true,
        health: PluginHealthState.active,
      );

  @override
  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor) async =>
      PluginSyncResult(
        events: [
          PluginEventItem(
            pluginId: id,
            eventType: 'watch',
            title: '看了一集新番',
            timestamp: DateTime(2026, 12, 1, 14, 0),
          ),
        ],
        health: PluginHealthState.active,
        nextCursor: 'cursor-1',
      );

  @override
  Future<void> revokeAndClearCredentials() async {
    revoked = true;
  }
}

void main() {
  group('GeocodingService (geofence short-circuit, LRU, dedup, rate-limit, URL encoding)', () {
    test('short-circuits inside geofence with zero HTTP calls', () async {
      var httpCalls = 0;
      final client = MockClient((req) async {
        httpCalls += 1;
        return http.Response('{"display_name":"Remote"}', 200);
      });
      final service = GeocodingService(client: client);
      addTearDown(service.dispose);

      const fences = [
        GeofencePlace(
          id: 'home',
          name: '温馨小家',
          category: 'home',
          center: GeoPoint(30.6215, 104.0598),
          radiusMeters: 200,
        ),
      ];

      final name = await service.reverseGeocode(
        const GeoPoint(30.6216, 104.0599),
        mapEngine: MapEngineType.osm,
        amapWebKey: '',
        geofences: fences,
      );
      expect(name, equals('温馨小家'));
      expect(httpCalls, equals(0));
    });

    test('deduplicates in-flight requests, caches ~100m grid with LRU, enforces 1.5s rate limit, and encodes AMap/OSM safely', () async {
      var now = DateTime(2026, 12, 1, 12, 0, 0);
      final requests = <http.Request>[];
      final completer = Completer<void>();

      final client = MockClient((req) async {
        requests.add(req);
        if (requests.length == 1) {
          await completer.future;
        }
        if (req.url.host == 'restapi.amap.com') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'regeocode': {'formatted_address': '成都市武侯区天府大道'},
              }),
            ),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({'display_name': '人民南路四段 ${requests.length}'}),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final service = GeocodingService(
        client: client,
        maxCacheEntries: 2,
        minRequestInterval: const Duration(milliseconds: 1500),
        clock: () => now,
      );
      addTearDown(service.dispose);

      // 1. Concurrent same-grid requests deduplicate to 1 HTTP call & encode key safely
      final f1 = service.reverseGeocode(
        const GeoPoint(30.65001, 104.06001),
        mapEngine: MapEngineType.amap,
        amapWebKey: 'my&secret=key+1',
      );
      final f2 = service.reverseGeocode(
        const GeoPoint(30.65004, 104.06003),
        mapEngine: MapEngineType.amap,
        amapWebKey: 'my&secret=key+1',
      );
      completer.complete();
      final results = await Future.wait([f1, f2]);
      expect(results[0], equals('成都市武侯区天府大道'));
      expect(results[1], equals('成都市武侯区天府大道'));
      expect(requests.length, equals(1));
      expect(requests.first.url.host, equals('restapi.amap.com'));
      expect(requests.first.url.queryParameters['key'], equals('my&secret=key+1'));

      // 2. Different grid within 1.5s is rate-limited (returns null, 0 extra HTTP)
      now = now.add(const Duration(milliseconds: 500));
      final throttled = await service.reverseGeocode(
        const GeoPoint(30.7000, 104.1000),
        mapEngine: MapEngineType.osm,
        amapWebKey: '',
      );
      expect(throttled, isNull);
      expect(requests.length, equals(1));

      // 3. After 1.5s, OSM request succeeds with compliant User-Agent 2.0
      now = now.add(const Duration(milliseconds: 1100));
      final osm1 = await service.reverseGeocode(
        const GeoPoint(30.7000, 104.1000),
        mapEngine: MapEngineType.osm,
        amapWebKey: '',
      );
      expect(osm1, equals('人民南路四段 2'));
      expect(requests.last.headers['User-Agent'], equals('LvLeMe-OpenSource/2.0'));
      expect(service.cacheSize, equals(2));

      // 4. LRU eviction when maxCacheEntries=2 is exceeded
      now = now.add(const Duration(seconds: 2));
      final osm2 = await service.reverseGeocode(
        const GeoPoint(30.8000, 104.2000),
        mapEngine: MapEngineType.osm,
        amapWebKey: '',
      );
      expect(osm2, equals('人民南路四段 3'));
      expect(service.cacheSize, equals(2));
    });
  });

  group('Derived Riverpod providers (memoization & UTC -> local sleep fix)', () {
    test('memoizes topPlacesProvider & dayTrackSegmentsProvider and normalizes UTC timestamps in sleepRhythmProvider', () async {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(LvLocalStore(inMemoryOnly: true)),
          telemetryBridgeProvider.overrideWithValue(
            TelemetryBridge(enablePlatformChannels: false),
          ),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      final trend = container.read(weeklyTrendProvider(true));
      expect(trend.length, equals(7));

      final topPlacesFirst = container.read(topPlacesProvider(true));
      expect(topPlacesFirst, isNotEmpty);

      final dayKey = container.read(lvAppProvider).selectedDayKey;
      final segmentsFirst = container.read(
        dayTrackSegmentsProvider((isPartner: true, dayKey: dayKey)),
      );
      expect(segmentsFirst, isNotEmpty);

      final dist = container.read(partnerDistanceMetersProvider);
      expect(dist, isNotNull);
      expect(dist!, greaterThan(0));

      // Unrelated state change (app foreground toggle) must NOT invalidate memoized topPlaces/segments!
      ctrl.setAppForegroundState(false);
      final topPlacesAfter = container.read(topPlacesProvider(true));
      final segmentsAfter = container.read(
        dayTrackSegmentsProvider((isPartner: true, dayKey: dayKey)),
      );
      expect(identical(topPlacesFirst, topPlacesAfter), isTrue);
      expect(identical(segmentsFirst, segmentsAfter), isTrue);

      // Verify computeSleepRhythm normalizes UTC timestamps via `.toLocal()`
      final localLate = DateTime(2026, 12, 1, 1, 25);
      final utcLate = localLate.toUtc();
      final sleep = computeSleepRhythm(
        source: {
          '2026-12-01': DailyPhoneReport.empty('2026-12-01').copyWith(
            lastUnlockAt: utcLate,
            unlockCount: 3,
          ),
        },
        timeline: const [],
        selectedDayKey: '2026-12-01',
        isPartner: true,
      );
      expect(sleep.isLateNight, isTrue);
      expect(sleep.lastNightActiveLabel, equals('01:25'));
    });
  });

  group('LvAppController Wave 2A reliability, privacy, lifecycle & security hardening', () {
    test('persists privacy toggles, timed pause, theme mode, deep-link invite, foreground state, and handles coupleStatus/securityWarning streams', () async {
      var now = DateTime(2026, 12, 1, 10, 0, 0);
      final localStore = LvLocalStore(inMemoryOnly: true);
      final keyStore = SecureKeyStore(inMemoryOnly: true);
      final bridge = _ControllableTelemetryBridge(
        initialInviteCode: 'ab12cd',
        startGuardResult: false,
      );
      final transport = _FullLifecycleMockTransport();
      addTearDown(bridge.close);

      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(keyStore),
          localStoreProvider.overrideWithValue(localStore),
          telemetryBridgeProvider.overrideWithValue(bridge),
          mediaBridgeProvider.overrideWithValue(
            MediaBridge(enablePlatformChannels: false),
          ),
          syncTransportOverrideProvider.overrideWithValue(transport),
          lvAppClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // 1. Initial deep-link invite captured & consumable once
      expect(container.read(lvAppProvider).pendingDeepLinkInviteCode, equals('AB12CD'));
      expect(ctrl.consumePendingDeepLinkInviteCode(), equals('AB12CD'));
      expect(container.read(lvAppProvider).pendingDeepLinkInviteCode, isNull);

      // Live inviteCodeStream updates pendingDeepLinkInviteCode
      bridge.emitTelemetry({'invite_code': 'xy89zw'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).pendingDeepLinkInviteCode, equals('XY89ZW'));

      // 2. Theme mode persists & updates LvAppState
      await ctrl.setThemeModePreference('dark');
      expect(container.read(lvAppProvider).themeModePreference, equals('dark'));
      expect(await localStore.loadDarkModePreference(), equals('dark'));

      // 3. Foreground state syncs to myState.inApp
      ctrl.setAppForegroundState(false);
      expect(container.read(lvAppProvider).isAppInForeground, isFalse);
      expect(container.read(lvAppProvider).myState.inApp, isFalse);
      ctrl.setAppForegroundState(true);
      expect(container.read(lvAppProvider).myState.inApp, isTrue);

      // 4. toggleBackgroundGuard reflects real `started` bool (false when denied)
      await ctrl.toggleBackgroundGuard(true);
      expect(container.read(lvAppProvider).backgroundGuardRunning, isFalse);
      bridge.startGuardResult = true;
      await ctrl.toggleBackgroundGuard(true);
      expect(container.read(lvAppProvider).backgroundGuardRunning, isTrue);

      // 5. Privacy sharing toggles persist immediately to LvLocalStore
      await ctrl.toggleSharingOption(shareLocation: false);
      final savedPrivacy = await localStore.loadPrivacyPreferences();
      expect(savedPrivacy?.shareLocation, isFalse);

      // 6. Timed pause syncs to transport RPC + persists + resume restores active
      await ctrl.setTimedPause(const Duration(hours: 2));
      expect(container.read(lvAppProvider).session.status, equals(PairingStatus.paused));
      expect(container.read(lvAppProvider).session.pausedUntil, equals(now.add(const Duration(hours: 2))));
      expect(transport.pauseCalls.last.paused, isTrue);
      expect((await localStore.loadPrivacyPreferences())?.paused, isTrue);

      await ctrl.resumeSharing();
      expect(container.read(lvAppProvider).session.status, equals(PairingStatus.active));
      expect(container.read(lvAppProvider).session.pausedUntil, isNull);
      expect(transport.pauseCalls.last.paused, isFalse);

      // 7. Security warning stream populates warning & confirmPartnerKeyChange clears it
      transport.emitSecurityWarning(
        SyncSecurityWarning(
          code: 'partner_key_mismatch',
          message: '检测到伴侣密钥变化',
          coupleId: transport.currentCoupleId,
          detectedAt: now,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).partnerKeyMismatchWarning, equals('检测到伴侣密钥变化'));
      await ctrl.confirmPartnerKeyChange();
      expect(container.read(lvAppProvider).partnerKeyMismatchWarning, isNull);

      // 8. requestSinglePermission delegates to TelemetryBridge
      final granted = await ctrl.requestSinglePermission('notifications');
      expect(granted, isTrue);
      expect(bridge.requestedSinglePermissions, contains('notifications'));
    });

    test('hardens emergency replay defense, omits fake GPS in sendEmergencyAlert, rejects malformed voice Base64, and wipes completely offline', () async {
      final now = DateTime(2026, 12, 1, 15, 0, 0);
      final localStore = LvLocalStore(inMemoryOnly: true);
      final bridge = _ControllableTelemetryBridge();
      final transport = _FullLifecycleMockTransport(failDissolve: true);
      addTearDown(bridge.close);

      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(localStore),
          telemetryBridgeProvider.overrideWithValue(bridge),
          syncTransportOverrideProvider.overrideWithValue(transport),
          lvAppClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // 1. sendVoiceMessage rejects invalid Base64 strictly
      await expectLater(
        () => ctrl.sendVoiceMessage('@@@not-valid-base64!!!', 5),
        throwsA(isA<FormatException>()),
      );

      // 2. sendEmergencyAlert without real GPS does NOT attach fake Chengdu coordinates
      expect(container.read(lvAppProvider).hasMyRealLocation, isFalse);
      await ctrl.sendEmergencyAlert('紧急测试');
      final lastEmergencyPayload = transport.decryptedOutboxHistory
          .lastWhere((e) => e['category'] == 'emergency')['payload']
          as Map<String, dynamic>;
      expect(lastEmergencyPayload.containsKey('lat'), isFalse);
      expect(lastEmergencyPayload.containsKey('lng'), isFalse);

      // 3. Stale (>10 min) emergency alert replay is rejected silently
      const dummyEnv = EncryptedEnvelope(
        ciphertextB64: 'YWJj',
        nonceB64: 'MTIz',
        macB64: 'NDU2',
      );
      transport.emitIncoming(
        DecryptedIncomingEvent(
          id: 'evt-stale',
          senderId: transport.partnerUserId,
          category: 'emergency',
          timestamp: now.subtract(const Duration(minutes: 15)),
          payload: EmergencyAlert(
            id: 'alert-stale-1',
            senderId: transport.partnerUserId,
            senderName: '对方',
            message: '过期重放攻击',
            createdAt: now.subtract(const Duration(minutes: 15)),
            isIncoming: true,
          ).toJson(),
          rawEnvelope: dummyEnv,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).activeEmergency, isNull);
      expect(bridge.triggerAlarmCalls, equals(0));

      // 4. Fresh emergency fires once, duplicate ID is ignored, quick reply acknowledges cleanly
      final freshAlert = EmergencyAlert(
        id: 'alert-fresh-1',
        senderId: transport.partnerUserId,
        senderName: '对方',
        message: '看到回我！',
        createdAt: now.subtract(const Duration(seconds: 20)),
        isIncoming: true,
      );
      transport.emitIncoming(
        DecryptedIncomingEvent(
          id: 'evt-fresh-1',
          senderId: transport.partnerUserId,
          category: 'emergency',
          timestamp: now,
          payload: freshAlert.toJson(),
          rawEnvelope: dummyEnv,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).activeEmergency?.id, equals('alert-fresh-1'));
      expect(bridge.triggerAlarmCalls, equals(1));

      await ctrl.acknowledgeEmergencyWithReply(quickReply: '马上回电！');
      expect(container.read(lvAppProvider).activeEmergency, isNull);
      expect(bridge.stopAlarmCalls, equals(1));
      expect(
        container.read(lvAppProvider).timeline.any((t) => t.text == '马上回电！'),
        isTrue,
      );

      // Replaying same alert ID after ack must be dropped
      transport.emitIncoming(
        DecryptedIncomingEvent(
          id: 'evt-fresh-replay',
          senderId: transport.partnerUserId,
          category: 'emergency',
          timestamp: now,
          payload: freshAlert.toJson(),
          rawEnvelope: dummyEnv,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).activeEmergency, isNull);
      expect(bridge.triggerAlarmCalls, equals(1));

      // 5. Heart reaction marks target timeline card
      final targetItem = container.read(lvAppProvider).timeline.first;
      await ctrl.sendHeartReaction(targetItem);
      final updatedTarget = container
          .read(lvAppProvider)
          .timeline
          .firstWhere((e) => e.id == targetItem.id);
      expect(updatedTarget.metadata['hearted_by_me'], isTrue);
      expect(updatedTarget.metadata['heart_count'], equals(1));

      // 6. Offline dissolvePairingAndWipe still performs complete local wipe
      await ctrl.updateAnniversaryDate(DateTime(2025, 5, 20));
      await ctrl.dissolvePairingAndWipe();
      final wiped = container.read(lvAppProvider);
      expect(wiped.session.status, equals(PairingStatus.unpaired));
      expect(wiped.anniversaryDate, isNull);
      expect(wiped.lastCiphertextPreview, isNull);
      expect(wiped.partnerState.wifiSsid, isNull);
      expect(wiped.partnerState.point, equals(const GeoPoint(0, 0)));
      expect(wiped.backgroundGuardRunning, isFalse);
      expect(bridge.stopGuardCalls, greaterThanOrEqualTo(1));
      expect(bridge.stopAlarmCalls, greaterThanOrEqualTo(2));
      expect(bridge.clearWidgetCalls, greaterThanOrEqualTo(1));
      expect(await localStore.loadAnniversaryDate(), isNull);
      expect(await localStore.loadPrivacyPreferences(), isNull);
    });

    test('evicts permanent 4xx outbox errors without head-of-line blocking, disposes transport in Solo mode, and supports ActivityPluginRegistry', () async {
      final localStore = LvLocalStore(inMemoryOnly: true);
      final transport = _FullLifecycleMockTransport();
      final registry = ActivityPluginRegistry();
      final plugin = _FakeActivityPlugin();
      registry.register(plugin);

      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(localStore),
          telemetryBridgeProvider.overrideWithValue(
            TelemetryBridge(enablePlatformChannels: false),
          ),
          pluginRegistryProvider.overrideWithValue(registry),
          syncTransportOverrideProvider.overrideWithValue(transport),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // Queue two messages while offline
      transport.isOffline = true;
      await ctrl.sendChatMessage('第一条将被永久拒绝');
      await ctrl.sendChatMessage('第二条正常送达');
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(2));

      // Reconnect: 1st upload hits permanent 42501 RLS error -> dropped; 2nd succeeds!
      transport.isOffline = false;
      transport.nextUploadError = const PostgrestException(
        message: 'new row violates row-level security policy',
        code: '42501',
      );
      final flushed = await ctrl.flushPendingOutbox();
      expect(flushed, equals(1));
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(0));

      // ActivityPluginRegistry poll & revoke
      final polled = await ctrl.pollActivityPluginsNow(force: true);
      expect(polled, equals(1));
      expect(ctrl.pluginStatusSnapshots['mock_plugin']?.health, equals(PluginHealthState.active));
      expect(await ctrl.revokeActivityPlugin('mock_plugin'), isTrue);
      expect(plugin.revoked, isTrue);
      expect(ctrl.pluginStatusSnapshots['mock_plugin']?.health, equals(PluginHealthState.disabled));

      // enterSoloMode disposes the active transport unconditionally
      await ctrl.enterSoloMode();
      expect(transport.disposed, isTrue);
      expect(container.read(lvAppProvider).session.isSoloMode, isTrue);
    });

    test('rolls over local midnight cleanly (uploads yesterday snapshot, advances selectedDayKey, blocks stale unlock count) and avoids double location_live', () async {
      var now = DateTime(2026, 12, 1, 23, 59, 0);
      final localStore = LvLocalStore(inMemoryOnly: true);
      final bridge = _ControllableTelemetryBridge();
      final transport = _FullLifecycleMockTransport();
      addTearDown(bridge.close);

      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(localStore),
          telemetryBridgeProvider.overrideWithValue(bridge),
          geocodingServiceProvider.overrideWithValue(
            GeocodingService(
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
          ),
          syncTransportOverrideProvider.overrideWithValue(transport),
          lvAppClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // Emit telemetry at 23:59 with unlock_count=42
      bridge.emitTelemetry({
        'lat': 30.6500,
        'lng': 104.0600,
        'battery_pct': 75,
        'network_type': 'wifi',
        'wifi_ssid': 'HomeWiFi',
        'unlock_count': 42,
        'last_unlock_at': now.toIso8601String(),
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Exactly 1 location_live event (no duplicate from 10-min snapshot cadence!)
      final locUploadsBefore = transport.uploadedEvents
          .where((e) => e.wireCategory == 'location_live')
          .length;
      expect(locUploadsBefore, equals(1));
      expect(container.read(lvAppProvider).myDailyReports['2026-12-01']?.unlockCount, equals(42));
      expect(container.read(lvAppProvider).selectedDayKey, equals('2026-12-01'));

      // Cross midnight to 00:01 next day; Android sends stale yesterday unlock_count=42!
      final yesterdayLastUnlock = now;
      now = DateTime(2026, 12, 2, 0, 1, 0);
      bridge.emitTelemetry({
        'lat': 30.6505,
        'lng': 104.0605,
        'battery_pct': 74,
        'network_type': 'wifi',
        'wifi_ssid': 'HomeWiFi',
        'unlock_count': 42,
        'last_unlock_at': yesterdayLastUnlock.toIso8601String(),
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Yesterday snapshot uploaded, selectedDayKey advanced, today unlockCount stays 0!
      expect(
        transport.uploadedSnapshots.any((s) => s.dayKey == '2026-12-01'),
        isTrue,
      );
      expect(container.read(lvAppProvider).selectedDayKey, equals('2026-12-02'));
      expect(container.read(lvAppProvider).myDailyReports['2026-12-02']?.unlockCount, equals(0));
    });

    testWidgets('LvLeMeApp applies zh_CN Chinese MaterialLocalizations and reactive themeMode', (tester) async {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(LvLocalStore(inMemoryOnly: true)),
          telemetryBridgeProvider.overrideWithValue(
            TelemetryBridge(enablePlatformChannels: false),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const LvLeMeApp(enableNetworkTiles: false),
        ),
      );
      await tester.runAsync(
        () => container.read(lvAppProvider.notifier).ensureInitialized(),
      );
      await tester.pumpAndSettle();

      final appWidget = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(appWidget.locale, equals(const Locale('zh', 'CN')));
      expect(appWidget.themeMode, equals(ThemeMode.system));

      final ctx = tester.element(find.byType(LvHomeShell));
      expect(MaterialLocalizations.of(ctx).okButtonLabel, equals('确定'));
      expect(MaterialLocalizations.of(ctx).cancelButtonLabel, equals('取消'));
      expect(MaterialLocalizations.of(ctx).backButtonTooltip, equals('返回'));

      await tester.runAsync(
        () => container.read(lvAppProvider.notifier).setThemeModePreference('dark'),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        equals(ThemeMode.dark),
      );
    });
  });
}
