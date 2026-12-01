import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/state/care_reminder_scheduler.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/sync/sync_outbox.dart';
import 'package:lvleme/core/sync/sync_transport.dart';
import 'package:lvleme/features/auto_report/auto_report_engine.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';

class _SpyTelemetryBridge extends TelemetryBridge {
  _SpyTelemetryBridge() : super(enablePlatformChannels: false);

  final List<({String title, String body})> notifications = [];
  final List<LocationPowerMode> appliedPowerModes = [];

  @override
  Future<bool> setLocationPowerMode(LocationPowerMode mode) async {
    appliedPowerModes.add(mode);
    return true;
  }

  @override
  Future<void> showLocalNotification({
    required String title,
    required String body,
  }) async {
    notifications.add((title: title, body: body));
  }
}

/// Real X25519 + AES-256-GCM test cloud transport with toggleable offline state
/// to test subway/elevator outbox buffering, coalescing, and reconnect flushing.
class _FlakyCloudSyncTransport implements SyncTransport {
  _FlakyCloudSyncTransport({E2eeService? e2ee}) : _e2ee = e2ee ?? E2eeService();

  final E2eeService _e2ee;
  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController.broadcast();
  final StreamController<bool> _typingCtrl = StreamController.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController.broadcast();
  final StreamController<void> _pingCtrl = StreamController.broadcast();
  final StreamController<bool> _connCtrl = StreamController.broadcast();

  late IdentityKeyBundle _myIdentity;
  late IdentityKeyBundle _partnerIdentity;
  late SecretKey _coupleKey;
  late SecretKey _partnerKey;

  bool isOffline = false;
  bool _realtimeConnected = true;
  int ensureRealtimeCalls = 0;
  EncryptedEnvelope? _lastSentEnvelope;

  final List<({String wireCategory, EncryptedEnvelope envelope})>
      uploadedEvents = [];
  final List<({String dayKey, EncryptedEnvelope envelope})> uploadedSnapshots =
      [];

  @override
  bool get isDemoMode => false;

  @override
  bool get isRealtimeConnected => _realtimeConnected;

  @override
  String get currentUserId => 'cloud_user_a';

  @override
  String get currentCoupleId => 'cloud-couple-001';

  @override
  String get partnerUserId => 'cloud_user_b';

  @override
  String get safetyFingerprint => '123-456';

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

  void simulateConnectionDrop() {
    isOffline = true;
    _realtimeConnected = false;
    _connCtrl.add(false);
  }

  Future<Map<String, dynamic>> decryptAsPartner({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) {
    final aad = utf8.encode('$currentCoupleId:$wireCategory');
    return _e2ee.decryptJson(
      envelope: envelope,
      secretKey: _partnerKey,
      aad: aad,
    );
  }

  @override
  Future<void> initialize() async {
    _myIdentity = await _e2ee.generateIdentityKeyPair();
    _partnerIdentity = await _e2ee.generateIdentityKeyPair();
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: _myIdentity,
      remotePublicKeyB64: _partnerIdentity.publicKeyB64,
      coupleId: currentCoupleId,
    );
    _partnerKey = await _e2ee.deriveCoupleKey(
      localIdentity: _partnerIdentity,
      remotePublicKeyB64: _myIdentity.publicKeyB64,
      coupleId: currentCoupleId,
    );
  }

  @override
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final wireCategory =
        category == 'profile_sync' ? 'location_live' : category;
    final wirePayload = category == 'profile_sync'
        ? {...payload, 'profile_only': true}
        : payload;
    final aad = utf8.encode('$currentCoupleId:$wireCategory');
    final env = await _e2ee.encryptJson(
      payload: wirePayload,
      secretKey: _coupleKey,
      aad: aad,
    );
    _lastSentEnvelope = env;
    return PreparedEncryptedEvent(wireCategory: wireCategory, envelope: env);
  }

  @override
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) async {
    if (isOffline) {
      throw StateError('Simulated offline network failure');
    }
    _lastSentEnvelope = envelope;
    uploadedEvents.add((wireCategory: wireCategory, envelope: envelope));
  }

  @override
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final aad = utf8.encode('$currentCoupleId:snapshot:$dayKey');
    final env = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: aad,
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
      throw StateError('Simulated offline snapshot upload failure');
    }
    _lastSentEnvelope = envelope;
    uploadedSnapshots.add((dayKey: dayKey, envelope: envelope));
  }

  @override
  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final prepared =
        await encryptEventForOutbox(category: category, payload: payload);
    if (prepared == null) return;
    await uploadEncryptedEvent(
      wireCategory: prepared.wireCategory,
      envelope: prepared.envelope,
    );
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
    if (env == null) return;
    await uploadEncryptedDailySnapshot(dayKey: dayKey, envelope: env);
  }

  @override
  Future<bool> ensureRealtimeConnected() async {
    ensureRealtimeCalls += 1;
    if (isOffline) {
      _realtimeConnected = false;
      return false;
    }
    _realtimeConnected = true;
    _connCtrl.add(true);
    return true;
  }

  @override
  Future<SyncHistoryBundle> fetchHistoryAndSnapshots() async {
    return const SyncHistoryBundle();
  }

  @override
  Future<String> createInviteCode() async => 'ABC234';

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    return const CoupleSession(
      coupleId: 'cloud-couple-001',
      myUserId: 'cloud_user_a',
      partnerUserId: 'cloud_user_b',
      myNickname: '我',
      partnerNickname: '另一半',
      status: PairingStatus.active,
      safetyFingerprint: '123-456',
      isDemoMode: false,
    );
  }

  @override
  Future<void> updateMyProfile({
    required String nickname,
    required String avatarEmoji,
    String? avatarKey,
    String? devicePlatform,
    String? deviceModel,
  }) async {}

  @override
  Future<void> sendTypingStatus(bool isTyping) async {}

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> dissolveAndWipe() async {}

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
  }
}

void main() {
  group('EncryptedSyncOutbox & LvLocalStore outbox/power persistence', () {
    test('coalesces location/snapshots, preserves FIFO chats, deduplicates, and prunes expired items', () async {
      final outbox = EncryptedSyncOutbox(
        maxEntries: 5,
        maxAge: const Duration(days: 7),
      );
      final now = DateTime(2026, 11, 30, 12, 0);
      const env1 = EncryptedEnvelope(
        ciphertextB64: 'Y2lwaGVyMQ==',
        nonceB64: 'bm9uY2Ux',
        macB64: 'bWFjMQ==',
      );
      const env2 = EncryptedEnvelope(
        ciphertextB64: 'Y2lwaGVyMg==',
        nonceB64: 'bm9uY2Uy',
        macB64: 'bWFjMg==',
      );

      // Expired entry gets pruned on enqueue
      outbox.enqueue(
        PendingEncryptedUpload(
          id: 'old-1',
          coupleId: 'c1',
          wireCategory: 'chat',
          envelope: env1,
          queuedAt: now.subtract(const Duration(days: 9)),
        ),
        now: now,
      );
      expect(outbox.pendingForCouple('c1'), isEmpty);

      // Coalescable location_live replaces older pending copy
      outbox.enqueue(
        PendingEncryptedUpload(
          id: 'loc-1',
          coupleId: 'c1',
          wireCategory: 'location_live',
          envelope: env1,
          queuedAt: now,
          coalesceKey: 'location_live',
        ),
        now: now,
      );
      outbox.enqueue(
        PendingEncryptedUpload(
          id: 'loc-2',
          coupleId: 'c1',
          wireCategory: 'location_live',
          envelope: env2,
          queuedAt: now.add(const Duration(seconds: 20)),
          coalesceKey: 'location_live',
        ),
        now: now,
      );
      expect(outbox.pendingForCouple('c1').length, equals(1));
      expect(outbox.pendingForCouple('c1').first.id, equals('loc-2'));

      // Ordered chats deduplicate by timelineItemId and stay FIFO
      outbox.enqueue(
        PendingEncryptedUpload(
          id: 'chat-1',
          coupleId: 'c1',
          wireCategory: 'chat',
          envelope: env1,
          queuedAt: now,
          timelineItemId: 'msg-1',
        ),
        now: now,
      );
      outbox.enqueue(
        PendingEncryptedUpload(
          id: 'chat-1-dup',
          coupleId: 'c1',
          wireCategory: 'chat',
          envelope: env2,
          queuedAt: now,
          timelineItemId: 'msg-1',
        ),
        now: now,
      );
      expect(outbox.pendingForCouple('c1').length, equals(2));
      expect(outbox.pendingTimelineIdsForCouple('c1'), equals({'msg-1'}));

      // Persistence roundtrip via LvLocalStore preserves ciphertext envelopes & power mode
      final store = LvLocalStore(inMemoryOnly: true);
      await store.saveEncryptedOutbox(outbox.allItems);
      final loaded = await store.loadEncryptedOutbox();
      expect(loaded.length, equals(2));
      expect(loaded.first.envelope.ciphertextB64, equals('Y2lwaGVyMg=='));

      await store.saveLocationPowerMode(LocationPowerMode.powerSaver);
      expect(
        await store.loadLocationPowerMode(),
        equals(LocationPowerMode.powerSaver),
      );
    });
  });

  group('Weak-network E2EE outbox, reconnect flush & timeline preservation', () {
    test('queues AES-GCM ciphertext while offline, preserves messages on refresh, and flushes FIFO on resume', () async {
      final localStore = LvLocalStore(inMemoryOnly: true);
      final transport = _FlakyCloudSyncTransport();
      final spyBridge = _SpyTelemetryBridge();

      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(localStore),
          telemetryBridgeProvider.overrideWithValue(spyBridge),
          mediaBridgeProvider.overrideWithValue(
            MediaBridge(enablePlatformChannels: false),
          ),
          syncTransportOverrideProvider.overrideWithValue(transport),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      expect(container.read(lvAppProvider).session.isPaired, isTrue);
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(0));

      // Enter subway -> drop connection & go offline
      transport.simulateConnectionDrop();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).isRealtimeConnected, isFalse);

      // Send 2 chat messages while completely offline
      await ctrl.sendChatMessage('进地铁啦，信号不好');
      await ctrl.sendChatMessage('出站第一时间找你');

      final offlineState = container.read(lvAppProvider);
      expect(offlineState.pendingOutboxCount, equals(2));
      expect(offlineState.pendingTimelineItemIds.length, equals(2));
      expect(offlineState.timeline.length, equals(2));
      expect(transport.uploadedEvents, isEmpty);

      // Disk outbox holds ONLY ciphertext (zero plaintext leakage!)
      final storedOutbox = await localStore.loadEncryptedOutbox();
      expect(storedOutbox.length, equals(2));
      final serializedOutbox = jsonEncode(
        storedOutbox.map((e) => e.toJson()).toList(),
      );
      expect(serializedOutbox.contains('进地铁啦'), isFalse);
      expect(serializedOutbox.contains('出站第一时间'), isFalse);

      // Cloud history refresh while items are still pending MUST NOT wipe unsent bubbles
      await ctrl.refreshPartnerSnapshots();
      expect(container.read(lvAppProvider).timeline.length, equals(2));
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(2));

      // Exit subway -> network returns, app resumes
      transport.isOffline = false;
      await ctrl.onAppResumed();

      final recovered = container.read(lvAppProvider);
      expect(transport.ensureRealtimeCalls, greaterThanOrEqualTo(1));
      expect(recovered.isRealtimeConnected, isTrue);
      expect(recovered.pendingOutboxCount, equals(0));
      expect(recovered.pendingTimelineItemIds, isEmpty);
      expect(await localStore.loadEncryptedOutbox(), isEmpty);

      // Partner decrypts the uploaded chat envelopes and receives exact FIFO text
      final chatUploads = transport.uploadedEvents
          .where((e) => e.wireCategory == 'chat')
          .toList();
      expect(chatUploads.length, equals(2));
      final msg1 = await transport.decryptAsPartner(
        wireCategory: 'chat',
        envelope: chatUploads[0].envelope,
      );
      final msg2 = await transport.decryptAsPartner(
        wireCategory: 'chat',
        envelope: chatUploads[1].envelope,
      );
      expect(msg1['text'], equals('进地铁啦，信号不好'));
      expect(msg2['text'], equals('出站第一时间找你'));

      // Verify dissolve wipes any newly queued offline outbox entries
      transport.simulateConnectionDrop();
      await ctrl.sendChatMessage('测试销毁清空');
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(1));
      await ctrl.dissolvePairingAndWipe();
      expect(container.read(lvAppProvider).pendingOutboxCount, equals(0));
      expect(await localStore.loadEncryptedOutbox(), isEmpty);
    });
  });

  group('AutoReportEngine low-battery hysteresis & CareReminderScheduler', () {
    test('lowBattery triggers once at <=15% unplugged and resets only after charging or >=25%', () {
      final engine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        useSelfPronoun: true,
      );
      final base = DateTime(2026, 11, 30, 15, 0);

      // 18% -> no low-battery alert
      final e1 = engine.processSample(
        TelemetrySample(
          timestamp: base,
          point: const GeoPoint(30.65, 104.06),
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 18,
          isCharging: false,
          networkKind: NetworkKind.wifi,
        ),
      );
      expect(e1.any((e) => e.reportType == AutoReportType.lowBattery), isFalse);

      // 15% unplugged -> triggers once with first-person phrasing
      final e2 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 5)),
          point: const GeoPoint(30.65, 104.06),
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 15,
          isCharging: false,
          networkKind: NetworkKind.wifi,
        ),
      );
      final lowEvt = e2.where((e) => e.reportType == AutoReportType.lowBattery);
      expect(lowEvt.length, equals(1));
      expect(lowEvt.first.text, contains('我手机电量仅剩 15%'));

      // 13% unplugged -> suppressed by hysteresis
      final e3 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 10)),
          point: const GeoPoint(30.65, 104.06),
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 13,
          isCharging: false,
          networkKind: NetworkKind.wifi,
        ),
      );
      expect(e3.any((e) => e.reportType == AutoReportType.lowBattery), isFalse);

      // Plugged in -> resets hysteresis
      engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 15)),
          point: const GeoPoint(30.65, 104.06),
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 14,
          isCharging: true,
          networkKind: NetworkKind.wifi,
        ),
      );

      // Unplugged again at 12% -> re-triggers cleanly
      final e5 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 25)),
          point: const GeoPoint(30.65, 104.06),
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 12,
          isCharging: false,
          networkKind: NetworkKind.wifi,
        ),
      );
      expect(e5.any((e) => e.reportType == AutoReportType.lowBattery), isTrue);
    });

    test('CareReminderScheduler fires water & bedtime reminders once per slot including midnight crossover', () async {
      const scheduler = CareReminderScheduler();
      const config = CareReminderConfig(
        waterEnabled: true,
        bedtimeEnabled: true,
        bedtimeHour: 23,
        bedtimeMinute: 45,
      );

      // 14:40 is inside the 14:30 water window
      final fired = <String>{};
      final afternoon = scheduler.evaluate(
        config: config,
        now: DateTime(2026, 11, 30, 14, 40),
        firedSlotKeys: fired,
        partnerNickname: 'Doris',
      );
      expect(afternoon.length, equals(1));
      expect(afternoon.first.stickerId, equals('drink_water'));
      expect(afternoon.first.body, contains('Doris'));

      // Re-evaluating same slot does not double fire
      fired.add(afternoon.first.slotKey);
      expect(
        scheduler.evaluate(
          config: config,
          now: DateTime(2026, 11, 30, 14, 55),
          firedSlotKeys: fired,
        ),
        isEmpty,
      );

      // 00:05 next day is within 45 min of 23:45 bedtime -> fires bedtime reminder!
      final afterMidnight = scheduler.evaluate(
        config: config,
        now: DateTime(2026, 12, 1, 0, 5),
        firedSlotKeys: fired,
      );
      expect(afterMidnight.length, equals(1));
      expect(afterMidnight.first.stickerId, equals('good_night'));
      expect(afterMidnight.first.body, contains('23:45'));

      // End-to-end controller check dispatches local notification via TelemetryBridge
      final spyBridge = _SpyTelemetryBridge();
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(LvLocalStore(inMemoryOnly: true)),
          telemetryBridgeProvider.overrideWithValue(spyBridge),
          mediaBridgeProvider.overrideWithValue(
            MediaBridge(enablePlatformChannels: false),
          ),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();
      await ctrl.updateCareReminders(config);
      spyBridge.notifications.clear();

      final triggers = await ctrl.checkCareRemindersNow(
        now: DateTime(2026, 11, 30, 10, 35),
      );
      expect(triggers.length, equals(1));
      expect(spyBridge.notifications.length, equals(1));
      expect(spyBridge.notifications.first.title, contains('喝水关怀'));

      // Calling again in same window is deduplicated by LvLocalStore
      final second = await ctrl.checkCareRemindersNow(
        now: DateTime(2026, 11, 30, 10, 45),
      );
      expect(second, isEmpty);
      expect(spyBridge.notifications.length, equals(1));
    });
  });

  group('UI integration: Power mode selector, Chat filters & Solo delete', () {
    testWidgets('Settings switches LocationPowerMode and AutoReportChatScreen filters timeline cleanly', (tester) async {
      final spyBridge = _SpyTelemetryBridge();
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
          localStoreProvider.overrideWithValue(LvLocalStore(inMemoryOnly: true)),
          telemetryBridgeProvider.overrideWithValue(spyBridge),
          mediaBridgeProvider.overrideWithValue(
            MediaBridge(enablePlatformChannels: false),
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

      // 1. Open Settings -> switch LocationPowerMode to 极致省电
      await tester.tap(find.byTooltip('设置与隐私'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);

      final settingsScroll = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-power-mode-selector')),
        220,
        scrollable: settingsScroll,
      );
      await tester.ensureVisible(find.text('极致省电'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('极致省电'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(
        container.read(lvAppProvider).session.locationPowerMode,
        equals(LocationPowerMode.powerSaver),
      );
      expect(
        spyBridge.appliedPowerModes.contains(LocationPowerMode.powerSaver),
        isTrue,
      );

      // 2. Return to main tabs -> switch to Auto-Report & test filter pills
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('报备'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-filter-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-filter-chat')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-filter-autoReport')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-filter-highlight')),
        findsOneWidget,
      );

      // Filter to Highlights -> only highlight cards shown
      await tester.tap(find.byKey(const ValueKey('chat-filter-highlight')));
      await tester.pumpAndSettle();
      expect(find.textContaining('结束了接打电话'), findsWidgets);

      // Return to All
      await tester.tap(find.byKey(const ValueKey('chat-filter-all')));
      await tester.pumpAndSettle();

      // 3. Verify deleteSoloTimelineItem works in Solo mode
      final ctrl = container.read(lvAppProvider.notifier);
      await tester.runAsync(() async {
        await ctrl.enterSoloMode();
        await ctrl.sendChatMessage('待删除的单人日记');
      });
      await tester.pumpAndSettle();

      expect(container.read(lvAppProvider).timeline.length, equals(1));
      final entryId = container.read(lvAppProvider).timeline.first.id;
      await tester.runAsync(() => ctrl.deleteSoloTimelineItem(entryId));
      await tester.pumpAndSettle();
      expect(container.read(lvAppProvider).timeline, isEmpty);
    });
  });
}
