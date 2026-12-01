import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/state/demo_fixtures.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/sync/sync_transport.dart';
import 'package:lvleme/core/theme/lv_theme.dart';
import 'package:lvleme/features/auth_pairing/onboarding_pairing_screen.dart';
import 'package:lvleme/features/auth_pairing/pairing_screen.dart';
import 'package:lvleme/features/auth_pairing/permission_wizard_screen.dart';
import 'package:lvleme/features/auto_report/auto_report_chat_screen.dart';
import 'package:lvleme/features/emergency/emergency_overlay_screen.dart';
import 'package:lvleme/features/footprints/footprints_screen.dart';
import 'package:lvleme/features/map_live/live_map_screen.dart';
import 'package:lvleme/features/settings/advanced_security_screen.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';

class _E2eMediaBridge extends MediaBridge {
  _E2eMediaBridge() : super(enablePlatformChannels: false);

  Completer<VoiceRecordStartStatus>? pendingStartCompleter;
  Completer<bool>? pendingPlayCompleter;

  int startRecordingCalls = 0;
  int stopRecordingCalls = 0;
  bool? lastStopRecordingCancel;
  int playAudioCalls = 0;
  int stopAudioCalls = 0;

  @override
  Future<VoiceRecordStartStatus> startRecordingWithStatus() async {
    startRecordingCalls += 1;
    final completer = pendingStartCompleter;
    if (completer != null) {
      pendingStartCompleter = null;
      return completer.future;
    }
    return VoiceRecordStartStatus.started;
  }

  @override
  Future<VoiceRecordingResult?> stopRecording({bool cancel = false}) async {
    stopRecordingCalls += 1;
    lastStopRecordingCancel = cancel;
    return super.stopRecording(cancel: cancel);
  }

  @override
  Future<bool> playAudioBase64(String audioB64) async {
    playAudioCalls += 1;
    final completer = pendingPlayCompleter;
    if (completer != null) {
      pendingPlayCompleter = null;
      return completer.future;
    }
    return super.playAudioBase64(audioB64);
  }

  @override
  Future<void> stopAudio() async {
    stopAudioCalls += 1;
    await super.stopAudio();
  }
}

class _E2eTelemetryBridge extends TelemetryBridge {
  _E2eTelemetryBridge({
    this.permissionHealthSnapshot,
    this.telemetrySnapshot,
  }) : super(enablePlatformChannels: false);

  PermissionHealthSnapshot? permissionHealthSnapshot;
  NativeDeviceTelemetry? telemetrySnapshot;

  final StreamController<Map<String, dynamic>> _telemetryCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  int stopAlarmCalls = 0;

  @override
  Stream<Map<String, dynamic>> get telemetryEvents => _telemetryCtrl.stream;

  @override
  Future<PermissionHealthSnapshot?> fetchPermissionHealth() async =>
      permissionHealthSnapshot;

  @override
  Future<NativeDeviceTelemetry?> fetchDeviceTelemetry() async =>
      telemetrySnapshot;

  @override
  Future<void> stopNativeEmergencyAlarm() async {
    stopAlarmCalls += 1;
  }

  Future<void> close() => _telemetryCtrl.close();
}

class _E2eCloudTransport
    implements SyncTransport, SyncTransportSecurityAndLifecycle {
  _E2eCloudTransport({
    this.paired = true,
    this.realtimeConnected = true,
    this.historyBundle = const SyncHistoryBundle(),
    this.reusable = false,
  });

  final E2eeService _e2ee = E2eeService();
  final bool reusable;
  bool paired;
  bool realtimeConnected;
  SyncHistoryBundle historyBundle;

  late SecretKey _coupleKey;
  EncryptedEnvelope? _lastSentEnvelope;
  final List<bool> typingEvents = [];

  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController<DecryptedIncomingEvent>.broadcast();
  final StreamController<bool> _typingCtrl = StreamController<bool>.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController<CoupleSession>.broadcast();
  final StreamController<void> _pingCtrl = StreamController<void>.broadcast();
  final StreamController<bool> _connCtrl = StreamController<bool>.broadcast();
  final StreamController<CoupleStatusChange> _statusCtrl =
      StreamController<CoupleStatusChange>.broadcast();
  final StreamController<SyncSecurityWarning> _warningCtrl =
      StreamController<SyncSecurityWarning>.broadcast();

  @override
  bool get isDemoMode => false;

  @override
  bool get isRealtimeConnected => realtimeConnected;

  @override
  String get currentUserId => 'user-me-e2e';

  @override
  String get currentCoupleId => paired ? 'couple-e2e-001' : '';

  @override
  String get partnerUserId => paired ? 'user-partner-e2e' : '';

  @override
  String get safetyFingerprint => paired ? '888-666' : '------';

  @override
  String get extendedSafetyFingerprint => paired
      ? '11111 22222 33333 44444 55555 66666 77777 88888 99999 00000 12345 67890'
      : '';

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

  void emitIncoming(DecryptedIncomingEvent event) {
    if (!_eventCtrl.isClosed) {
      _eventCtrl.add(event);
    }
  }

  void emitCoupleStatus(CoupleStatusChange change) {
    if (!_statusCtrl.isClosed) {
      _statusCtrl.add(change);
    }
  }

  void emitRealtimeConnection(bool connected) {
    realtimeConnected = connected;
    if (!_connCtrl.isClosed) {
      _connCtrl.add(connected);
    }
  }

  void emitPairingCompleted() {
    paired = true;
    if (!_pairingCtrl.isClosed) {
      _pairingCtrl.add(
        CoupleSession(
          coupleId: 'couple-e2e-001',
          myUserId: currentUserId,
          partnerUserId: 'user-partner-e2e',
          myNickname: '我',
          partnerNickname: '牛油果',
          status: PairingStatus.active,
          safetyFingerprint: safetyFingerprint,
          isDemoMode: false,
        ),
      );
    }
  }

  @override
  Future<void> initialize() async {
    final idA = await _e2ee.generateIdentityKeyPair();
    final idB = await _e2ee.generateIdentityKeyPair();
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: idA,
      remotePublicKeyB64: idB.publicKeyB64,
      coupleId: 'couple-e2e-001',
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
  Future<String> createInviteCode() async => 'AB7K9P';

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    paired = true;
    return CoupleSession(
      coupleId: 'couple-e2e-001',
      myUserId: currentUserId,
      partnerUserId: 'user-partner-e2e',
      myNickname: '我',
      partnerNickname: '牛油果',
      status: PairingStatus.active,
      safetyFingerprint: safetyFingerprint,
      isDemoMode: false,
    );
  }

  @override
  Future<SyncHistoryBundle> fetchHistoryAndSnapshots() async => historyBundle;

  @override
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final env = await _e2ee.encryptJson(
      payload: payload,
      secretKey: _coupleKey,
      aad: utf8.encode('couple-e2e-001:$category'),
    );
    _lastSentEnvelope = env;
    return PreparedEncryptedEvent(wireCategory: category, envelope: env);
  }

  @override
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) async {}

  @override
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final env = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: utf8.encode('couple-e2e-001:snapshot:$dayKey'),
    );
    _lastSentEnvelope = env;
    return env;
  }

  @override
  Future<void> uploadEncryptedDailySnapshot({
    required String dayKey,
    required EncryptedEnvelope envelope,
  }) async {}

  @override
  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final prepared = await encryptEventForOutbox(
      category: category,
      payload: payload,
    );
    if (prepared != null) {
      await uploadEncryptedEvent(
        wireCategory: prepared.wireCategory,
        envelope: prepared.envelope,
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
  Future<bool> ensureRealtimeConnected() async => realtimeConnected;

  @override
  Future<void> sendTypingStatus(bool isTyping) async {
    typingEvents.add(isTyping);
  }

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {}

  @override
  Future<void> dissolveAndWipe() async {
    paired = false;
  }

  @override
  Future<void> dispose() async {
    if (reusable) return;
    await closeStreams();
  }

  Future<void> closeStreams() async {
    if (!_eventCtrl.isClosed) await _eventCtrl.close();
    if (!_typingCtrl.isClosed) await _typingCtrl.close();
    if (!_pairingCtrl.isClosed) await _pairingCtrl.close();
    if (!_pingCtrl.isClosed) await _pingCtrl.close();
    if (!_connCtrl.isClosed) await _connCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_warningCtrl.isClosed) await _warningCtrl.close();
  }
}

/// Drains pending real async microtasks & widget frames deterministically
/// until [predicate] becomes true, without any wall-clock `Future.delayed` sleep.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxTurns = 40,
}) async {
  for (var i = 0; i < maxTurns; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.value();
      await Future<void>.value();
    });
    await tester.pump();
  }
}

void main() {
  group('Journey A: Beginner Cloud Config Guardrails, Demo Anti-Fake-Pairing & Smart Paste', () {
    testWidgets(
      'AdvancedSecurityScreen hints /rest/v1/ cleanup, blocks sb_secret_ key with red warning, shows honest amber disconnected badge, and normalizes valid save',
      (tester) async {
        final keyStore = SecureKeyStore(inMemoryOnly: true);
        final telemetry = _E2eTelemetryBridge();
        final transport = _E2eCloudTransport(
          paired: false,
          realtimeConnected: false,
          reusable: true,
        );
        addTearDown(telemetry.close);
        addTearDown(transport.closeStreams);

        await keyStore.saveRuntimeConfig(
          supabaseUrl: 'https://initial-proj.supabase.co',
          supabaseAnonKey: 'sb_publishable_initial_key',
          amapWebKey: '',
        );

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(keyStore),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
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

        // Unpaired cloud mode starts on OnboardingPairingScreen with top-right config entry.
        expect(find.byType(OnboardingPairingScreen), findsOneWidget);
        final configBtn = find.byKey(
          const ValueKey('onboarding-sync-config-btn'),
        );
        expect(configBtn, findsOneWidget);
        expect(find.text('同步服务配置'), findsOneWidget);

        await tester.tap(configBtn);
        await tester.pumpAndSettle();
        expect(find.byType(AdvancedSecurityScreen), findsOneWidget);

        final secScroll = find
            .descendant(
              of: find.byType(AdvancedSecurityScreen),
              matching: find.byType(Scrollable),
            )
            .first;

        // 1. Cloud config exists + isRealtimeConnected == false -> honest amber badge!
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('cloud-connection-status-badge')),
          260,
          scrollable: secScroll,
        );
        expect(find.text('连接异常 / 待检查'), findsWidgets);
        expect(find.text('连接正常'), findsNothing);

        // 2. Scroll to URL & key fields, enter /rest/v1/ URL + forbidden sb_secret_ key.
        final urlField = find.byKey(const ValueKey('cloud-url-field'));
        final keyField = find.byKey(const ValueKey('cloud-anon-key-field'));
        final saveBtn = find.byKey(const ValueKey('cloud-config-save-btn'));

        await tester.scrollUntilVisible(
          saveBtn,
          280,
          scrollable: secScroll,
        );
        await tester.enterText(
          urlField,
          'https://my-couple.supabase.co/rest/v1/',
        );
        await tester.enterText(keyField, 'sb_secret_admin_leaked_key_999');
        await tester.pumpAndSettle();

        // Live lime URL normalization hint & coral-red secret key interception banner appear!
        expect(
          find.byKey(const ValueKey('cloud-url-normalize-hint')),
          findsOneWidget,
        );
        expect(
          find.text('检测到 /rest/v1/ 后缀，保存时将自动帮你清理干净'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('cloud-secret-key-warning')),
          findsOneWidget,
        );
        expect(
          find.text('禁止填入 Secret / service_role 管理员私钥！请复制中部的 Publishable key'),
          findsOneWidget,
        );

        // 3. Pressing save MUST reject secret key with inline red error box & NEVER claim success.
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('cloud-config-error-box')),
          findsOneWidget,
        );
        expect(find.textContaining('配置已保存并重新连接'), findsNothing);
        expect(
          container.read(lvAppProvider).config.supabaseAnonKey,
          equals('sb_publishable_initial_key'),
        );

        // 4. Replace with a valid Publishable key and save -> normalizes URL & pops to onboarding.
        transport.realtimeConnected = true;
        await tester.enterText(keyField, 'sb_publishable_valid_couple_key');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('cloud-secret-key-warning')),
          findsNothing,
        );

        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await _pumpUntil(
          tester,
          () =>
              container.read(lvAppProvider).config.supabaseUrl ==
                  'https://my-couple.supabase.co' &&
              container.read(lvAppProvider).isRealtimeConnected,
        );
        await tester.pumpAndSettle();

        expect(
          container.read(lvAppProvider).config.supabaseUrl,
          equals('https://my-couple.supabase.co'),
        );
        expect(find.byType(AdvancedSecurityScreen), findsNothing);
        expect(find.byType(OnboardingPairingScreen), findsOneWidget);
      },
    );

    testWidgets(
      'Demo mode blocks fake pairing on PairingScreen, jumps straight to AdvancedSecurityScreen, and SettingsScreen offers safe Demo exit + partner pause initiator copy',
      (tester) async {
        final telemetry = _E2eTelemetryBridge();
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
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

        expect(container.read(lvAppProvider).session.isDemoMode, isTrue);

        // 1. Open Settings -> Demo mode MUST NOT show destructive red "解绑并销毁数据",
        //    and MUST show gentle "退出体验模式（切换为单人真实守护）".
        await tester.tap(find.byTooltip('设置与隐私'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('解绑并销毁数据'), findsNothing);
        expect(
          find.byKey(const ValueKey('settings-exit-demo-solo-btn')),
          findsOneWidget,
        );
        expect(find.text('退出体验模式（切换为单人真实守护）'), findsOneWidget);

        // 2. Navigate from Settings to PairingScreen while in Demo mode:
        //    invite forms must be hidden (cannot fake-pair) and CTA pushes AdvancedSecurityScreen.
        await tester.tap(find.textContaining('演示伴侣：'));
        await tester.pumpAndSettle();
        expect(find.byType(PairingScreen), findsOneWidget);
        expect(
          find.byKey(const ValueKey('pairing-cloud-required-card')),
          findsOneWidget,
        );
        expect(find.text('方式一：生成 6 位邀请码给另一半'), findsNothing);
        expect(find.text('方式二：输入另一半的邀请码'), findsNothing);

        final openCloudBtn = find.byKey(
          const ValueKey('pairing-open-cloud-config-btn'),
        );
        await tester.ensureVisible(openCloudBtn);
        await tester.pumpAndSettle();
        await tester.tap(openCloudBtn);
        await tester.pumpAndSettle();

        expect(find.byType(AdvancedSecurityScreen), findsOneWidget);

        // Pop back to SettingsScreen and tap safe Demo exit -> enters Solo mode & pops to root.
        Navigator.of(tester.element(find.byType(AdvancedSecurityScreen))).pop();
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(PairingScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        final exitDemoBtn = find.byKey(
          const ValueKey('settings-exit-demo-solo-btn'),
        );
        await tester.ensureVisible(exitDemoBtn);
        await tester.pumpAndSettle();
        await tester.tap(exitDemoBtn);
        await _pumpUntil(
          tester,
          () => container.read(lvAppProvider).session.isSoloMode,
        );
        await tester.pumpAndSettle();

        expect(container.read(lvAppProvider).session.isSoloMode, isTrue);
        expect(container.read(lvAppProvider).session.isDemoMode, isFalse);
        expect(find.byType(SettingsScreen), findsNothing);
      },
    );

    testWidgets(
      'SettingsScreen clearly indicates when partner initiated timed pause',
      (tester) async {
        final now = DateTime(2026, 12, 1, 14, 0);
        final telemetry = _E2eTelemetryBridge();
        final transport = _E2eCloudTransport(paired: true);
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(() async {
          await container.read(lvAppProvider.notifier).ensureInitialized();
          transport.emitCoupleStatus(
            CoupleStatusChange(
              coupleId: transport.currentCoupleId,
              status: CoupleLifecycleStatus.paused,
              pausedUntil: now.add(const Duration(hours: 2)),
              pausedBy: transport.partnerUserId,
            ),
          );
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: const SettingsScreen(enableNetworkTiles: false),
            ),
          ),
        );
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('settings-pause-status-card')),
          findsOneWidget,
        );
        expect(find.textContaining('由对方开启，可随时沟通或恢复'), findsOneWidget);
      },
    );

    testWidgets(
      'Smart paste extracts AB7K9P from lvleme://pair?code=AB7K9P on Onboarding & PairingScreen, and Partner A auto-exits PairingScreen on isPaired true',
      (tester) async {
        final keyStore = SecureKeyStore(inMemoryOnly: true);
        final telemetry = _E2eTelemetryBridge();
        final transport = _E2eCloudTransport(paired: false);
        addTearDown(telemetry.close);

        await keyStore.saveRuntimeConfig(
          supabaseUrl: 'https://e2e-pair.supabase.co',
          supabaseAnonKey: 'sb_publishable_e2e_key',
          amapWebKey: '',
        );

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(keyStore),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );

        // 1. OnboardingPairingScreen smart paste via system paste (`enterText`).
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              home: const OnboardingPairingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final onboardingScroll = find
            .descendant(
              of: find.byType(OnboardingPairingScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final onboardingCodeField = find.widgetWithText(
          TextField,
          '输入 6 位邀请码或粘贴配对链接',
        );
        await tester.scrollUntilVisible(
          onboardingCodeField,
          280,
          scrollable: onboardingScroll,
        );
        await tester.enterText(
          onboardingCodeField,
          'lvleme://pair?code=AB7K9P',
        );
        await tester.pump();
        expect(
          tester.widget<TextField>(onboardingCodeField).controller?.text,
          equals('AB7K9P'),
        );

        // 2. PairingScreen pushed as secondary route: smart paste + Partner A auto-exit.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const PairingScreen(),
                        ),
                      ),
                      child: const Text('打开配对页'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('打开配对页'));
        await tester.pumpAndSettle();
        expect(find.byType(PairingScreen), findsOneWidget);

        final pairingScroll = find
            .descendant(
              of: find.byType(PairingScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final pairingCodeField = find.byType(TextField);
        await tester.scrollUntilVisible(
          pairingCodeField,
          280,
          scrollable: pairingScroll,
        );
        await tester.enterText(
          pairingCodeField,
          '快来和我配对吧 lvleme://pair?code=ab7k9p 15分钟有效',
        );
        await tester.pump();
        expect(
          tester.widget<TextField>(pairingCodeField).controller?.text,
          equals('AB7K9P'),
        );

        // Partner B redeems Partner A's invite code -> Realtime flips session.isPaired false -> true.
        transport.emitPairingCompleted();
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(container.read(lvAppProvider).session.isPaired, isTrue);
        expect(find.byType(PairingScreen), findsNothing);
        expect(find.text('打开配对页'), findsOneWidget);
      },
    );
  });

  group('Journey B & E: Global Emergency Takeover, Dark Floating Dock & iOS Motion Permission', () {
    testWidgets(
      'incoming emergency alert covers secondary SettingsScreen globally and 马上回电 silences alarm and logs reply',
      (tester) async {
        final now = DateTime(2026, 12, 1, 16, 0);
        final telemetry = _E2eTelemetryBridge(
          permissionHealthSnapshot: const PermissionHealthSnapshot(
            fineLocation: true,
            backgroundLocation: true,
            notifications: true,
            phoneState: true,
            usageStats: true,
            batteryOptimizationIgnored: true,
          ),
        );
        final transport = _E2eCloudTransport(paired: true);
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
            lvAppClockProvider.overrideWithValue(() => now),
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

        // Navigate onto secondary route SettingsScreen.
        await tester.tap(find.byTooltip('设置与隐私'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        // Trigger incoming emergency while user is on SettingsScreen.
        final alert = EmergencyAlert(
          id: 'e2e-emergency-sec-route',
          senderId: transport.partnerUserId,
          senderName: '牛油果',
          message: '急事找你，快接电话！',
          createdAt: now,
          isIncoming: true,
        );
        transport.emitIncoming(
          DecryptedIncomingEvent(
            id: 'evt-e2e-emergency-01',
            senderId: transport.partnerUserId,
            category: 'emergency',
            timestamp: now,
            payload: alert.toJson(),
            rawEnvelope: const EncryptedEnvelope(
              ciphertextB64: 'YWJj',
              nonceB64: 'MTIzNDU2Nzg5MDEy',
              macB64: 'MTIzNDU2Nzg5MDEyMzQ1Ng==',
            ),
          ),
        );
        await tester.runAsync(() async {});
        await tester.pump(const Duration(milliseconds: 120));

        // EmergencyOverlayScreen is visibly stacked ABOVE SettingsScreen!
        expect(find.byType(EmergencyOverlayScreen), findsOneWidget);
        expect(find.text('马上回电'), findsOneWidget);

        await tester.tap(find.text('马上回电'));
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(container.read(lvAppProvider).activeEmergency, isNull);
        expect(telemetry.stopAlarmCalls, greaterThanOrEqualTo(1));
        expect(find.byType(EmergencyOverlayScreen), findsNothing);
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(
          container
              .read(lvAppProvider)
              .timeline
              .any((item) => item.isMe && item.text.contains('马上回电')),
          isTrue,
        );
      },
    );

    testWidgets(
      'dark mode renders _FloatingPillDock with warm charcoal dark background instead of white',
      (tester) async {
        final telemetry = _E2eTelemetryBridge();
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const LvLeMeApp(enableNetworkTiles: false),
          ),
        );
        await tester.runAsync(() async {
          final ctrl = container.read(lvAppProvider.notifier);
          await ctrl.ensureInitialized();
          await ctrl.setThemeModePreference('dark');
        });
        await tester.pumpAndSettle();

        final outerDock = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('floating-pill-dock-outer')),
        );
        final innerBar = tester.widget<Container>(
          find.byKey(const ValueKey('floating-pill-dock-bar')),
        );
        final barDecoration = innerBar.decoration! as BoxDecoration;

        expect(outerDock.color, equals(LvColors.darkSurfaceBg));
        expect(outerDock.color, isNot(equals(Colors.white)));
        expect(barDecoration.color, equals(LvColors.darkCard));
        expect(barDecoration.color, isNot(equals(Colors.white)));
        expect(barDecoration.color, isNot(equals(LvColors.cardWhite)));
      },
    );

    testWidgets(
      'iOS PermissionWizardScreen shows 3/4 and 去开启 when activityRecognition is false even if batteryOptimizationIgnored is true',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        try {
          final telemetry = _E2eTelemetryBridge(
            permissionHealthSnapshot: const PermissionHealthSnapshot(
              fineLocation: true,
              backgroundLocation: true,
              notifications: true,
              phoneState: false,
              usageStats: false,
              batteryOptimizationIgnored: true,
              activityRecognition: false,
            ),
          );
          addTearDown(telemetry.close);

          final container = ProviderContainer(
            overrides: [
              keyStoreProvider.overrideWithValue(
                SecureKeyStore(inMemoryOnly: true),
              ),
              localStoreProvider.overrideWithValue(
                LvLocalStore(inMemoryOnly: true),
              ),
              telemetryBridgeProvider.overrideWithValue(telemetry),
              mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            ],
          );
          addTearDown(container.dispose);

          await tester.runAsync(
            () => container.read(lvAppProvider.notifier).ensureInitialized(),
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LvTheme.lightTheme,
                darkTheme: LvTheme.darkTheme,
                home: const PermissionWizardScreen(),
              ),
            ),
          );
          await tester.runAsync(() async {});
          await tester.pumpAndSettle();

          expect(find.text('3/4'), findsOneWidget);
          expect(find.text('3/4 项守护已就绪'), findsOneWidget);

          final wizardScroll = find
              .descendant(
                of: find.byType(PermissionWizardScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('4. 运动步态与后台刷新'),
            240,
            scrollable: wizardScroll,
          );
          expect(find.text('4. 运动步态与后台刷新'), findsOneWidget);
          expect(find.text('去开启'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('Journey C: Reverse Chat List, Voice Cancel/Playback Race, Safe Dispose & Folded Heart', () {
    testWidgets(
      'AutoReportChatScreen uses reverse:true ListView anchored at bottom and folds heart reaction onto card without adding 抱抱你 sticker bubble',
      (tester) async {
        final telemetry = _E2eTelemetryBridge();
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: const AutoReportChatScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Verify ListView is reverse: true and natively anchored at bottom (offset 0.0).
        final listViewFinder = find.descendant(
          of: find.byType(AutoReportChatScreen),
          matching: find.byType(ListView),
        );
        expect(listViewFinder, findsOneWidget);
        final listView = tester.widget<ListView>(listViewFinder);
        expect(listView.reverse, isTrue);
        expect(listView.controller?.offset, equals(0.0));

        // Newest message (init-7) is immediately visible at bottom without manual scrolling!
        expect(find.text('我到南站公园门口等你啦，快来！'), findsOneWidget);

        // 2. Tap heart reaction on partner's visible auto-report card (`init-6`) ->
        //    metadata folds onto target card and NEVER appends a "抱抱你" sticker bubble!
        final countBeforeHeart = container.read(lvAppProvider).timeline.length;
        final heartIcon = find.byIcon(Icons.favorite_border_rounded).first;
        await tester.ensureVisible(heartIcon);
        await tester.pumpAndSettle();
        await tester.tap(heartIcon);
        // Advance past GestureDetector double-tap disambiguation window.
        await tester.pump(const Duration(milliseconds: 350));
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        final timelineAfter = container.read(lvAppProvider).timeline;
        expect(timelineAfter.length, equals(countBeforeHeart));
        expect(
          timelineAfter.any((item) => item.metadata['hearted_by_me'] == true),
          isTrue,
        );
        expect(
          timelineAfter.any((item) => item.text.contains('抱抱你')),
          isFalse,
        );
        expect(find.text('已比心'), findsWidgets);
        expect(find.textContaining('抱抱你'), findsNothing);
      },
    );

    testWidgets(
      'voice cancel before native start resolves never sends audio, A->B switch ignores stale completion, tab switch stops playback, and dispose clears typing safely',
      (tester) async {
        final mediaBridge = _E2eMediaBridge();
        final telemetry = _E2eTelemetryBridge();
        final transport = _E2eCloudTransport(paired: true);
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(mediaBridge),
            syncTransportOverrideProvider.overrideWithValue(transport),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(() async {
          final ctrl = container.read(lvAppProvider.notifier);
          await ctrl.ensureInitialized();
          await ctrl.sendVoiceMessage(
            'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=',
            5,
          );
          await ctrl.sendVoiceMessage(
            'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=',
            8,
          );
        });

        final tickerNotifier = ValueNotifier<bool>(true);
        addTearDown(tickerNotifier.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: ValueListenableBuilder<bool>(
                valueListenable: tickerNotifier,
                builder: (_, enabled, _) => TickerMode(
                  enabled: enabled,
                  child: const AutoReportChatScreen(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Voice cancel race: startRecordingWithStatus is still awaiting when
        //    gesture cancels -> MUST stop with cancel: true and NOT send a voice message!
        final voiceCountBefore = container
            .read(lvAppProvider)
            .timeline
            .where((item) => item.hasAudio)
            .length;
        final pendingStart = Completer<VoiceRecordStartStatus>();
        mediaBridge.pendingStartCompleter = pendingStart;

        await tester.tap(find.byTooltip('语音消息'));
        await tester.pumpAndSettle();
        final holdPill = find.text('按住说话');
        expect(holdPill, findsOneWidget);

        final gesture = await tester.startGesture(tester.getCenter(holdPill));
        await tester.pump(const Duration(milliseconds: 600));
        expect(mediaBridge.startRecordingCalls, equals(1));

        // Cancel pointer before startRecordingWithStatus finishes.
        await gesture.cancel();
        await tester.pump();

        // Now resolve native start -> early-stop branch MUST cancel instead of sending!
        pendingStart.complete(VoiceRecordStartStatus.started);
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(mediaBridge.lastStopRecordingCancel, isTrue);
        expect(find.text('已取消语音录制'), findsOneWidget);
        final voiceCountAfter = container
            .read(lvAppProvider)
            .timeline
            .where((item) => item.hasAudio)
            .length;
        expect(voiceCountAfter, equals(voiceCountBefore));

        // Clear cancel SnackBar so bottom composer controls are unobstructed.
        ScaffoldMessenger.of(
          tester.element(find.byType(AutoReportChatScreen)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        // 2. Voice playback A -> B switch ignores stale playbackCompleted from A,
        //    and switching away from tab (TickerMode=false) stops playback automatically.
        final voiceBubbles = find.text('加密语音');
        expect(voiceBubbles, findsNWidgets(2));

        await tester.tap(voiceBubbles.first);
        await tester.pump();
        expect(find.text('正在播放'), findsOneWidget);

        // Switch directly to second voice bubble (B) while A is playing.
        final pendingPlayB = Completer<bool>();
        mediaBridge.pendingPlayCompleter = pendingPlayB;
        await tester.tap(find.text('加密语音').first);
        await tester.pump();

        // Stale playbackCompleted from A arrives while B is starting -> ignored!
        mediaBridge.emitMockEvent(
          const MediaPlaybackEvent(
            type: MediaPlaybackEventType.playbackCompleted,
          ),
        );
        pendingPlayB.complete(true);
        await tester.runAsync(() async {});
        await tester.pump();
        expect(find.text('正在播放'), findsOneWidget);

        // Switching away from chat tab (TickerMode=false) stops playback automatically.
        tickerNotifier.value = false;
        await tester.pump();
        expect(mediaBridge.stopAudioCalls, greaterThanOrEqualTo(1));
        expect(find.text('正在播放'), findsNothing);

        // Re-enable tab, start typing, and dispose screen -> no StateError and typing cleared!
        tickerNotifier.value = true;
        await tester.pump();
        await tester.tap(find.byTooltip('切换键盘输入'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), '正在输入中');
        await tester.pump();
        expect(transport.typingEvents.last, isTrue);

        // Unmount screen while typing -> dispose() uses cached _appController safely.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(transport.typingEvents.last, isFalse);
      },
    );
  });

  group('Journey D: Footprints Day-Switch Playback Reset & Map No-GPS Anti-Chengdu Guard', () {
    testWidgets(
      'FootprintsScreen automatically stops active playback when selectedDayKey switches',
      (tester) async {
        final now = DateTime(2026, 12, 1, 14, 30);
        final yesterdayKey = formatLocalDayKey(
          now.subtract(const Duration(days: 1)),
        );
        final telemetry = _E2eTelemetryBridge();
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: const FootprintsScreen(enableNetworkTiles: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start playback on today's trajectory.
        await tester.tap(find.byTooltip('播放当天轨迹'));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('playback-close-btn')),
          findsOneWidget,
        );
        expect(find.text('1x'), findsOneWidget);

        // Switch selectedDayKey to yesterday -> old playback MUST stop & close automatically!
        container.read(lvAppProvider.notifier).selectDayKey(yesterdayKey);
        await tester.pumpAndSettle();

        expect(
          container.read(lvAppProvider).selectedDayKey,
          equals(yesterdayKey),
        );
        expect(find.byKey(const ValueKey('playback-close-btn')), findsNothing);
        expect(find.text('1x'), findsNothing);
      },
    );

    testWidgets(
      'LiveMapScreen does not fly camera to Chengdu when user has no real GPS fix',
      (tester) async {
        final now = DateTime(2026, 12, 1, 15, 0);
        const shanghaiPartner = GeoPoint(31.2304, 121.4737);

        final telemetry = _E2eTelemetryBridge(
          telemetrySnapshot: NativeDeviceTelemetry(
            deviceModel: 'E2E-Phone',
            batteryPct: 80,
            isCharging: false,
            networkKind: NetworkKind.wifi,
            wifiSsid: 'HomeWiFi',
            screenTimeMinutes: 30,
            unlockCount: 5,
            isMockLocationDetected: false,
            hasUsageStatsPermission: true,
            hasLocationAlwaysPermission: false,
            appUsages: const [],
            lat: null,
            lng: null,
            lastUnlockAt: now,
          ),
        );
        final transport = _E2eCloudTransport(
          paired: true,
          historyBundle: SyncHistoryBundle(
            latestPartnerLocation: PartnerLiveState(
              userId: 'user-partner-e2e',
              nickname: '牛油果',
              avatarEmoji: '🥑',
              avatarKey: 'avatar_cat',
              point: shanghaiPartner,
              speedKmh: 0,
              motionMode: MotionMode.still,
              batteryPct: 90,
              isCharging: false,
              networkKind: NetworkKind.wifi,
              wifiSsid: 'ShanghaiCafe',
              deviceModel: 'Partner-Phone',
              inApp: true,
              isMockLocation: false,
              placeName: '上海人民广场',
              updatedAt: now,
            ),
          ),
        );
        addTearDown(telemetry.close);

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(telemetry),
            mediaBridgeProvider.overrideWithValue(_E2eMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );
        expect(container.read(lvAppProvider).hasMyRealLocation, isFalse);
        expect(container.read(lvAppProvider).hasReceivedPartnerLocation, isTrue);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: Scaffold(
                body: LiveMapScreen(
                  enableNetworkTiles: false,
                  onOpenChat: () {},
                  onOpenSettings: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final flutterMap = tester.widget<FlutterMap>(find.byType(FlutterMap));
        final mapController = flutterMap.mapController!;
        // Camera starts near Shanghai partner location, NOT Chengdu fallback!
        expect(
          (mapController.camera.center.latitude - shanghaiPartner.lat).abs(),
          lessThan(0.05),
        );
        expect(
          (mapController.camera.center.longitude - shanghaiPartner.lng).abs(),
          lessThan(0.05),
        );

        // Tapping "回到我的位置" without GPS must NOT fly camera to Chengdu (30.6574, 104.0658).
        await tester.tap(find.byTooltip('回到我的位置'));
        await tester.runAsync(() async {});
        await tester.pumpAndSettle();

        expect(
          find.text('尚未获取到本机定位，可在「权限体检」中开启定位权限'),
          findsOneWidget,
        );
        expect(
          (mapController.camera.center.latitude - kFallbackDefaultCenter.lat)
              .abs(),
          greaterThan(0.4),
        );
        expect(
          (mapController.camera.center.longitude - kFallbackDefaultCenter.lng)
              .abs(),
          greaterThan(10.0),
        );
      },
    );
  });
}
