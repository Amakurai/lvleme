import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/plugins/activity_plugin.dart';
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
import 'package:lvleme/features/phone_report/phone_report_screen.dart';
import 'package:lvleme/features/settings/advanced_security_screen.dart';
import 'package:lvleme/features/settings/geofence_editor_screen.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';

class _TestMediaBridge extends MediaBridge {
  _TestMediaBridge({this.nextStartStatus = VoiceRecordStartStatus.started})
    : super(enablePlatformChannels: false);

  VoiceRecordStartStatus nextStartStatus;
  int startRecordingCalls = 0;
  int playAudioCalls = 0;

  @override
  Future<VoiceRecordStartStatus> startRecordingWithStatus() async {
    startRecordingCalls += 1;
    return nextStartStatus;
  }

  @override
  Future<bool> playAudioBase64(String audioB64) async {
    playAudioCalls += 1;
    return super.playAudioBase64(audioB64);
  }
}

class _TestTelemetryBridge extends TelemetryBridge {
  _TestTelemetryBridge({
    this.initialInviteCode,
    this.permissionHealthSnapshot,
    this.telemetrySnapshot,
  }) : super(enablePlatformChannels: false);

  final String? initialInviteCode;
  PermissionHealthSnapshot? permissionHealthSnapshot;
  NativeDeviceTelemetry? telemetrySnapshot;

  final StreamController<Map<String, dynamic>> _telemetryCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  int stopAlarmCalls = 0;

  @override
  Stream<Map<String, dynamic>> get telemetryEvents => _telemetryCtrl.stream;

  @override
  Future<String?> getInitialInviteCode() async => initialInviteCode;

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

class _TestCloudTransport
    implements SyncTransport, SyncTransportSecurityAndLifecycle {
  _TestCloudTransport({
    this.historyBundle = const SyncHistoryBundle(),
    this.paired = true,
    this.initialInviteCode = 'K9M2P4',
  });

  final E2eeService _e2ee = E2eeService();
  final SyncHistoryBundle historyBundle;
  final String initialInviteCode;

  bool paired;
  bool dissolved = false;
  late SecretKey _coupleKey;
  EncryptedEnvelope? _lastSentEnvelope;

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

  static const String sampleExtendedCode =
      '11111 22222 33333 44444 55555 66666 77777 88888 99999 00000 12345 67890';

  @override
  bool get isDemoMode => false;

  @override
  bool get isRealtimeConnected => true;

  @override
  String get currentUserId => 'user-me-qa';

  @override
  String get currentCoupleId => paired ? 'couple-qa-001' : '';

  @override
  String get partnerUserId => paired ? 'user-partner-qa' : '';

  @override
  String get safetyFingerprint => paired ? '654-321' : '------';

  @override
  String get extendedSafetyFingerprint => paired ? sampleExtendedCode : '';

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

  @override
  Future<void> initialize() async {
    final idA = await _e2ee.generateIdentityKeyPair();
    final idB = await _e2ee.generateIdentityKeyPair();
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: idA,
      remotePublicKeyB64: idB.publicKeyB64,
      coupleId: 'couple-qa-001',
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
  Future<String> createInviteCode() async => initialInviteCode;

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    paired = true;
    return CoupleSession(
      coupleId: 'couple-qa-001',
      myUserId: currentUserId,
      partnerUserId: 'user-partner-qa',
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
      aad: utf8.encode('couple-qa-001:$category'),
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
      aad: utf8.encode('couple-qa-001:snapshot:$dayKey'),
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
  Future<bool> ensureRealtimeConnected() async => true;

  @override
  Future<void> sendTypingStatus(bool isTyping) async {}

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {}

  @override
  Future<void> dissolveAndWipe() async {
    dissolved = true;
    paired = false;
  }

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
    await _statusCtrl.close();
    await _warningCtrl.close();
  }
}

class _SampleActivityPlugin implements ActivityPlugin {
  @override
  String get pluginId => 'qa_sample_plugin';

  @override
  String get displayName => '本地阅读插件';

  @override
  String get consentDescription => '仅在本地安全区保存凭据并同步加密摘要';

  @override
  Duration get pollInterval => const Duration(minutes: 15);

  @override
  Future<PluginAuthState> checkAuthState() async => const PluginAuthState(
    isAuthorized: true,
    health: PluginHealthState.active,
    accountHint: 'qa-reader',
  );

  @override
  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor) async =>
      PluginSyncResult(
        events: [
          PluginEventItem(
            pluginId: pluginId,
            eventType: 'read',
            title: '读完一章短篇故事',
            timestamp: DateTime(2026, 12, 1, 12, 0),
          ),
        ],
        health: PluginHealthState.active,
        nextCursor: 'cursor-qa-1',
      );

  @override
  Future<void> revokeAndClearCredentials() async {}
}

void _configureTestViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  group(
    'SettingsScreen, AdvancedSecurityScreen & Warm Charcoal Dark Theme',
    () {
      testWidgets(
        'dissolvePairingAndWipe pops SettingsScreen back to root route and clears paired label',
        (tester) async {
          final telemetry = _TestTelemetryBridge(
            permissionHealthSnapshot: const PermissionHealthSnapshot(
              fineLocation: true,
              backgroundLocation: true,
              notifications: true,
              phoneState: true,
              usageStats: true,
              batteryOptimizationIgnored: true,
            ),
          );
          final transport = _TestCloudTransport();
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
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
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

          // Dismiss modal permission wizard if shown, then open Settings from root.
          expect(container.read(lvAppProvider).session.isPaired, isTrue);

          await tester.tap(find.byTooltip('设置与隐私'));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsScreen), findsOneWidget);
          expect(find.textContaining('已绑定：'), findsOneWidget);

          // Scroll to dissolve CTA and confirm destructive wipe.
          final settingsScroll = find
              .descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('解绑并销毁数据'),
            200,
            scrollable: settingsScroll,
          );
          await tester.tap(find.text('解绑并销毁数据'));
          await tester.pumpAndSettle();
          expect(find.text('确认解绑并销毁密文？'), findsOneWidget);

          await tester.tap(find.text('彻底销毁'));
          await tester.runAsync(() async {});
          await tester.pumpAndSettle();

          // SettingsScreen automatically popped back to root route and paired copy is gone.
          expect(transport.dissolved, isTrue);
          expect(find.byType(SettingsScreen), findsNothing);
          expect(find.byType(OnboardingPairingScreen), findsOneWidget);
          expect(find.textContaining('已绑定'), findsNothing);
          expect(
            container.read(lvAppProvider).session.status,
            equals(PairingStatus.unpaired),
          );
        },
      );

      testWidgets(
        'navigating from SettingsScreen to AdvancedSecurityScreen displays 60-digit safety code, ciphertext auditor, and plugin status',
        (tester) async {
          final telemetry = _TestTelemetryBridge();
          final transport = _TestCloudTransport();
          final registry = ActivityPluginRegistry()
            ..register(_SampleActivityPlugin());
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
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
              syncTransportOverrideProvider.overrideWithValue(transport),
              pluginRegistryProvider.overrideWithValue(registry),
            ],
          );
          addTearDown(container.dispose);

          await tester.runAsync(() async {
            final ctrl = container.read(lvAppProvider.notifier);
            await ctrl.ensureInitialized();
            await ctrl.sendChatMessage('加密抽检消息');
            await ctrl.pollActivityPluginsNow(force: true);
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
          await tester.pumpAndSettle();

          final settingsScroll = find
              .descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          final advancedEntry = find.byKey(
            const ValueKey('settings-advanced-security-entry'),
          );
          await tester.scrollUntilVisible(
            advancedEntry,
            300,
            scrollable: settingsScroll,
          );
          await tester.ensureVisible(advancedEntry);
          await tester.pumpAndSettle();

          await tester.tap(advancedEntry);
          await tester.pumpAndSettle();

          expect(find.byType(AdvancedSecurityScreen), findsOneWidget);
          expect(find.text('60 位完整安全核对码（12 组 × 5 位）'), findsOneWidget);
          for (final group in _TestCloudTransport.sampleExtendedCode.split(
            ' ',
          )) {
            expect(find.text(group), findsOneWidget);
          }

          final secScroll = find
              .descendant(
                of: find.byType(AdvancedSecurityScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('最新密文信封抽检'),
            250,
            scrollable: secScroll,
          );
          expect(find.textContaining('密文载荷 (ciphertext):'), findsOneWidget);
          expect(find.textContaining('随机盐值 (nonce):'), findsOneWidget);
          expect(find.textContaining('防篡改校验 (mac):'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('本地阅读插件'),
            300,
            scrollable: secScroll,
          );
          expect(find.text('活动扩展插件管理'), findsOneWidget);
          expect(find.text('本地阅读插件'), findsOneWidget);
          expect(find.text('运行中'), findsOneWidget);
        },
      );

      testWidgets(
        'switching theme mode preference to dark renders Brightness.dark warm charcoal theme in LvLeMeApp',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              keyStoreProvider.overrideWithValue(
                SecureKeyStore(inMemoryOnly: true),
              ),
              localStoreProvider.overrideWithValue(
                LvLocalStore(inMemoryOnly: true),
              ),
              telemetryBridgeProvider.overrideWithValue(_TestTelemetryBridge()),
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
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

          await tester.tap(find.byTooltip('设置与隐私'));
          await tester.pumpAndSettle();

          final darkSegment = find.text('暖炭黑夜间');
          expect(darkSegment, findsOneWidget);
          await tester.tap(darkSegment);
          await tester.runAsync(() async {});
          await tester.pumpAndSettle();

          expect(
            container.read(lvAppProvider).themeModePreference,
            equals('dark'),
          );

          final settingsCtx = tester.element(find.byType(SettingsScreen));
          final resolvedTheme = Theme.of(settingsCtx);
          expect(resolvedTheme.brightness, equals(Brightness.dark));
          expect(
            resolvedTheme.scaffoldBackgroundColor,
            equals(LvColors.darkSurfaceBg),
          );
          expect(settingsCtx.lvColors.isDark, isTrue);
        },
      );
    },
  );

  group(
    'AutoReportChatScreen: Date Dividers, Native Voice & Heart Reactions',
    () {
      testWidgets(
        'shows today date divider, avoids error SnackBar on permissionPending, stops playback on playbackCompleted event, and sends heart reaction',
        (tester) async {
          final mediaBridge = _TestMediaBridge(
            nextStartStatus: VoiceRecordStartStatus.permissionPending,
          );
          final container = ProviderContainer(
            overrides: [
              keyStoreProvider.overrideWithValue(
                SecureKeyStore(inMemoryOnly: true),
              ),
              localStoreProvider.overrideWithValue(
                LvLocalStore(inMemoryOnly: true),
              ),
              telemetryBridgeProvider.overrideWithValue(_TestTelemetryBridge()),
              mediaBridgeProvider.overrideWithValue(mediaBridge),
            ],
          );
          addTearDown(container.dispose);

          await tester.runAsync(() async {
            final ctrl = container.read(lvAppProvider.notifier);
            await ctrl.ensureInitialized();
            await ctrl.sendVoiceMessage(
              'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=',
              6,
            );
          });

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

          // 1. Date separator ("今天") is present in timeline.
          final chatScroll = find
              .descendant(
                of: find.descendant(
                  of: find.byType(AutoReportChatScreen),
                  matching: find.byType(ListView),
                ),
                matching: find.byType(Scrollable),
              )
              .first;
          // Timeline starts anchored at bottom (`reverse: true`, offset 0.0);
          // scroll upward (positive delta for AxisDirection.up) to inspect top date header.
          await tester.scrollUntilVisible(
            find.text('今天'),
            300,
            scrollable: chatScroll,
          );
          expect(find.text('今天'), findsOneWidget);

          // 2. Partner auto-report heart reaction interaction (`sendHeartReaction`).
          final partnerReport = container
              .read(lvAppProvider)
              .timeline
              .firstWhere(
                (item) =>
                    !item.isMe &&
                    (item.kind == TimelineKind.autoReport ||
                        item.kind == TimelineKind.highlightCard),
              );
          await tester.scrollUntilVisible(
            find.text(partnerReport.text),
            -250,
            scrollable: chatScroll,
          );
          final heartButton = find.byIcon(Icons.favorite_border_rounded).first;
          await tester.ensureVisible(heartButton);
          await tester.pumpAndSettle();
          await tester.tap(heartButton);
          // Advance past parent GestureDetector's double-tap disambiguation window.
          await tester.pump(const Duration(milliseconds: 350));
          await tester.runAsync(() async {});
          await tester.pump();

          final updatedTimeline = container.read(lvAppProvider).timeline;
          expect(
            updatedTimeline.any((e) => e.metadata['hearted_by_me'] == true),
            isTrue,
          );
          expect(find.byIcon(Icons.favorite_rounded), findsWidgets);

          // Dismiss the heart confirmation SnackBar before checking permissionPending silence.
          ScaffoldMessenger.of(
            tester.element(find.byType(AutoReportChatScreen)),
          ).clearSnackBars();
          await tester.pumpAndSettle();

          // 3. permissionPending on hold-to-talk MUST NOT flash any error SnackBar.
          await tester.tap(find.byTooltip('语音消息'));
          await tester.pumpAndSettle();
          final holdToTalk = find.text('按住说话');
          expect(holdToTalk, findsOneWidget);

          final gesture = await tester.startGesture(
            tester.getCenter(holdToTalk),
          );
          await tester.pump(const Duration(milliseconds: 650));
          await gesture.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));

          expect(mediaBridge.startRecordingCalls, equals(1));
          expect(find.byType(SnackBar), findsNothing);
          expect(find.text('松开发送 · 上滑取消'), findsNothing);

          // 4. Playback starts on voice bubble tap & ends immediately on playbackCompleted event.
          await tester.scrollUntilVisible(
            find.text('加密语音'),
            -300,
            scrollable: chatScroll,
          );
          await tester.ensureVisible(find.text('加密语音').last);
          await tester.pumpAndSettle();

          await tester.tap(find.text('加密语音').last);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(mediaBridge.playAudioCalls, equals(1));
          expect(find.text('正在播放'), findsOneWidget);

          mediaBridge.emitMockEvent(
            const MediaPlaybackEvent(
              type: MediaPlaybackEventType.playbackCompleted,
            ),
          );
          await tester.pump();
          expect(find.text('正在播放'), findsNothing);
          expect(find.text('加密语音'), findsWidgets);
        },
      );
    },
  );

  group(
    'PairingScreen: Deep Link Pre-fill, Validation & 15-Minute Countdown',
    () {
      testWidgets(
        'auto-prefills pendingDeepLinkInviteCode, shows friendly error for <6 chars, and renders 15-minute countdown after generating code',
        (tester) async {
          final keyStore = SecureKeyStore(inMemoryOnly: true);
          final telemetry = _TestTelemetryBridge(initialInviteCode: 'ab7k9p');
          final transport = _TestCloudTransport(
            paired: false,
            initialInviteCode: 'Q8W4R6',
          );
          addTearDown(telemetry.close);

          final container = ProviderContainer(
            overrides: [
              keyStoreProvider.overrideWithValue(keyStore),
              localStoreProvider.overrideWithValue(
                LvLocalStore(inMemoryOnly: true),
              ),
              telemetryBridgeProvider.overrideWithValue(telemetry),
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
              syncTransportOverrideProvider.overrideWithValue(transport),
            ],
          );
          addTearDown(container.dispose);

          await tester.runAsync(() async {
            await keyStore.saveRuntimeConfig(
              supabaseUrl: 'https://example.supabase.co',
              supabaseAnonKey: 'example-public-anon-key',
              amapWebKey: '',
            );
            await container.read(lvAppProvider.notifier).ensureInitialized();
          });
          expect(
            container.read(lvAppProvider).pendingDeepLinkInviteCode,
            equals('AB7K9P'),
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LvTheme.lightTheme,
                darkTheme: LvTheme.darkTheme,
                home: const PairingScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Invite TextField pre-filled from pendingDeepLinkInviteCode & consumed once.
          final pairingScroll = find
              .descendant(
                of: find.byType(PairingScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.byType(TextField),
            300,
            scrollable: pairingScroll,
          );
          final field = tester.widget<TextField>(find.byType(TextField));
          expect(field.controller?.text, equals('AB7K9P'));
          expect(
            container.read(lvAppProvider).pendingDeepLinkInviteCode,
            isNull,
          );

          // 2. Submitting fewer than 6 characters shows friendly validation SnackBar.
          await tester.enterText(find.byType(TextField), 'AB1');
          await tester.pump();
          await tester.ensureVisible(find.text('确认双向绑定'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('确认双向绑定'));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('请输入完整的 6 位字母数字邀请码（当前仅输入了 3 位）'),
            findsOneWidget,
          );

          // 3. Generating an invite code renders the code & 15-minute live countdown.
          await tester.scrollUntilVisible(
            find.text('生成配对二维码与邀请码'),
            -250,
            scrollable: pairingScroll,
          );
          await tester.ensureVisible(find.text('生成配对二维码与邀请码'));
          await tester.pump();
          await tester.tap(find.text('生成配对二维码与邀请码'));
          await tester.runAsync(() async {});
          await tester.pump();

          expect(find.textContaining('Q8W4R6'), findsWidgets);
          expect(find.textContaining('剩余 15:00 有效'), findsOneWidget);

          // Unmount before test completion to cancel the 1-second periodic countdown timer.
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    },
  );

  group('PermissionWizardScreen: iOS 4-Item Platform Branching', () {
    testWidgets(
      'displays 4 iOS permissions and hides Android-only permissions & domestic ROM keep-alive tips',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        try {
          final telemetry = _TestTelemetryBridge(
            permissionHealthSnapshot: const PermissionHealthSnapshot(
              fineLocation: true,
              backgroundLocation: true,
              notifications: true,
              phoneState: false,
              usageStats: false,
              batteryOptimizationIgnored: true,
              activityRecognition: true,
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
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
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

          expect(find.text('4/4'), findsOneWidget);
          expect(find.text('4/4 项守护已就绪'), findsOneWidget);
          expect(find.text('逐项点亮 iPhone 守护权限'), findsOneWidget);
          expect(find.text('1. 使用期间定位'), findsOneWidget);
          expect(find.text('2. 后台持续定位'), findsOneWidget);
          expect(find.text('3. 报备与消息通知'), findsOneWidget);

          final wizardScroll = find
              .descendant(
                of: find.byType(PermissionWizardScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('4. 运动步态与后台刷新'),
            220,
            scrollable: wizardScroll,
          );
          expect(find.text('4. 运动步态与后台刷新'), findsOneWidget);

          // Android-exclusive items & domestic OEM keep-alive guide must NOT exist on iOS.
          expect(find.textContaining('通话状态时长'), findsNothing);
          expect(find.textContaining('屏幕与 App 使用时长'), findsNothing);
          expect(find.textContaining('电池后台防杀白名单'), findsNothing);
          expect(find.textContaining('Android 14+ 全屏紧急提醒授权'), findsNothing);
          expect(find.textContaining('国产手机后台保活小贴士'), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('EmergencyOverlayScreen: PopScope, Compact Landscape & Quick Reply', () {
    testWidgets(
      'enforces PopScope(canPop: false), renders without overflow at 800x360 landscape, and quick-reply pill clears emergency and appends encrypted reply',
      (tester) async {
        _configureTestViewport(tester, const Size(800, 360));

        final now = DateTime(2026, 12, 1, 15, 30);
        final telemetry = _TestTelemetryBridge();
        final transport = _TestCloudTransport();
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
            mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );

        final incomingAlert = EmergencyAlert(
          id: 'qa-emergency-001',
          senderId: transport.partnerUserId,
          senderName: '牛油果',
          message: '快看手机，我有急事找你！',
          createdAt: now.subtract(const Duration(seconds: 10)),
          isIncoming: true,
        );
        transport.emitIncoming(
          DecryptedIncomingEvent(
            id: 'evt-qa-emergency-001',
            senderId: transport.partnerUserId,
            category: 'emergency',
            timestamp: now,
            payload: incomingAlert.toJson(),
            rawEnvelope: const EncryptedEnvelope(
              ciphertextB64: 'YWJj',
              nonceB64: 'MTIzNDU2Nzg5MDEy',
              macB64: 'MTIzNDU2Nzg5MDEyMzQ1Ng==',
            ),
          ),
        );
        await tester.runAsync(() async {});
        expect(
          container.read(lvAppProvider).activeEmergency?.id,
          equals('qa-emergency-001'),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: EmergencyOverlayScreen(
                alert: incomingAlert,
                onAcknowledge: () => container
                    .read(lvAppProvider.notifier)
                    .acknowledgeEmergency(),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // 1. Zero RenderFlex overflow at 800x360 compact landscape.
        expect(tester.takeException(), isNull);

        // 2. PopScope(canPop: false) blocks accidental back-gesture dismissal.
        final popScopeFinder = find.descendant(
          of: find.byType(EmergencyOverlayScreen),
          matching: find.byType(PopScope),
        );
        expect(popScopeFinder, findsOneWidget);
        expect(tester.widget<PopScope>(popScopeFinder).canPop, isFalse);

        // 3. Tapping "马上回电" simultaneously ends the emergency and writes reply to timeline.
        final quickReplyBtn = find.text('马上回电');
        await tester.ensureVisible(quickReplyBtn);
        await tester.pump();
        await tester.tap(quickReplyBtn);
        await tester.runAsync(() async {});
        await tester.pump();

        expect(container.read(lvAppProvider).activeEmergency, isNull);
        expect(telemetry.stopAlarmCalls, greaterThanOrEqualTo(1));
        expect(
          container
              .read(lvAppProvider)
              .timeline
              .any((item) => item.isMe && item.text.contains('马上回电')),
          isTrue,
        );

        // Unmount repeating ripple AnimationController cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('FootprintsScreen: 360x780 Narrow Date Strip, Cross-Date Deep Link & Playback Speed', () {
    testWidgets(
      'renders 7-day date strip with zero overflow at 360x780, switches day on cross-date pendingFocusPlace, and cycles 1x -> 2x -> 4x playback speed',
      (tester) async {
        _configureTestViewport(tester, const Size(360, 780));

        final now = DateTime(2026, 12, 1, 14, 30);
        final todayKey = formatLocalDayKey(now);
        final yesterdayKey = formatLocalDayKey(
          now.subtract(const Duration(days: 1)),
        );

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(_TestTelemetryBridge()),
            mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );
        expect(
          container.read(lvAppProvider).partnerDailyReports.length,
          equals(7),
        );
        expect(container.read(lvAppProvider).selectedDayKey, equals(todayKey));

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

        // 1. Zero RenderFlex overflow on narrow 360x780 viewport with 7-day date strip.
        expect(tester.takeException(), isNull);
        expect(find.text('足迹时光轴'), findsOneWidget);

        // 2. Start playback on today's track and cycle speed: 1x -> 2x -> 4x -> 1x.
        await tester.tap(find.byTooltip('播放当天轨迹'));
        await tester.pump();
        expect(find.text('1x'), findsOneWidget);

        await tester.tap(find.text('1x'));
        await tester.pump();
        expect(find.text('2x'), findsOneWidget);

        await tester.tap(find.text('2x'));
        await tester.pump();
        expect(find.text('4x'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('playback-close-btn')));
        await tester.pumpAndSettle();
        expect(find.text('4x'), findsNothing);

        // 3. Cross-day `pendingFocusPlace` ("天府广场商圈" lives on yesterday's track)
        //    automatically switches `selectedDayKey` to yesterday!
        container
            .read(lvAppProvider.notifier)
            .requestTabNavigation(
              2,
              focusPlace: '天府广场商圈',
              focusIsPartner: true,
            );
        await tester.pumpAndSettle();

        expect(
          container.read(lvAppProvider).selectedDayKey,
          equals(yesterdayKey),
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('PhoneReportScreen: Empty Sleep Rhythm, Narrow Long App Names & iOS Sandbox Notice', () {
    testWidgets(
      'displays 暂无作息数据 instead of 作息规律 when sleep data is absent and renders ultra-long app names at 360x780 without overflow',
      (tester) async {
        _configureTestViewport(tester, const Size(360, 780));

        final now = DateTime(2026, 12, 1, 14, 0);
        final todayKey = formatLocalDayKey(now);
        const longAppName = '超级无敌长名称的影音图文社交互动娱乐客户端专业旗舰纪念版UltraProMax';

        final reportWithoutSleep = DailyPhoneReport(
          dayKey: todayKey,
          screenTimeMinutes: 145,
          unlockCount: 9,
          lastUnlockAt: DateTime.fromMillisecondsSinceEpoch(0),
          appOpenCount: 14,
          sensitiveCount: 0,
          sensitiveEvents: const [],
          networkIntervals: [
            NetworkInterval(
              label: 'WiFi:SweetHome_5G',
              startTime: DateTime(2026, 12, 1, 15, 0),
              endTime: DateTime(2026, 12, 1, 16, 30),
              isWifi: true,
            ),
          ],
          appUsages: const [
            AppUsageEntry(
              packageName: 'com.example.ultralongapp',
              appName: longAppName,
              durationMinutes: 88,
              openCount: 19,
              isVideoOrSocial: true,
            ),
          ],
          trackPoints: const [],
        );

        final transport = _TestCloudTransport(
          historyBundle: SyncHistoryBundle(
            dailyReports: {todayKey: reportWithoutSleep},
          ),
        );
        final telemetry = _TestTelemetryBridge();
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
            mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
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
              home: const PhoneReportScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final reportScroll = find
            .descendant(
              of: find.byType(PhoneReportScreen),
              matching: find.byType(Scrollable),
            )
            .first;

        // 1. Sleep rhythm card shows "暂无作息数据" and NEVER falsely displays "作息规律".
        await tester.scrollUntilVisible(
          find.text('昨夜作息节奏'),
          240,
          scrollable: reportScroll,
        );
        expect(find.text('暂无作息数据'), findsOneWidget);
        expect(find.text('作息规律'), findsNothing);

        // 2. Ultra-long app name renders at 360x780 with zero RenderFlex overflow.
        await tester.scrollUntilVisible(
          find.text(longAppName),
          260,
          scrollable: reportScroll,
        );
        expect(find.text(longAppName), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'on iOS hides Android usage-stats permission prompt and shows iOS sandbox privacy notice',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        try {
          final telemetry = _TestTelemetryBridge(
            permissionHealthSnapshot: const PermissionHealthSnapshot(
              fineLocation: true,
              backgroundLocation: true,
              notifications: true,
              phoneState: false,
              usageStats: false,
              batteryOptimizationIgnored: true,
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
              mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
            ],
          );
          addTearDown(container.dispose);

          await tester.runAsync(() async {
            final ctrl = container.read(lvAppProvider.notifier);
            await ctrl.ensureInitialized();
            await ctrl.enterSoloMode();
          });

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LvTheme.lightTheme,
                darkTheme: LvTheme.darkTheme,
                home: const PhoneReportScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('开启统计权限 ›'), findsNothing);
          expect(find.text('权限守护体检'), findsNothing);
          expect(
            find.byKey(const ValueKey('ios-usage-privacy-notice')),
            findsOneWidget,
          );
          expect(find.textContaining('iOS 系统沙盒限制不开放跨应用时长'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('LiveMapScreen & GeofenceEditorScreen: Together Pin, Keyboard Insets & Overlap Warning', () {
    testWidgets(
      'LiveMapScreen renders 在一起啦 merged couple pin when partner distance is under 35m',
      (tester) async {
        final now = DateTime(2026, 12, 1, 15, 0);
        const sharedLocation = GeoPoint(30.6312, 104.0672);
        const nearbyMyLocation = GeoPoint(30.63128, 104.06725); // ~10m away

        final telemetry = _TestTelemetryBridge(
          telemetrySnapshot: NativeDeviceTelemetry(
            deviceModel: 'QA-Phone',
            batteryPct: 86,
            isCharging: false,
            networkKind: NetworkKind.wifi,
            wifiSsid: 'sweet_cafe',
            screenTimeMinutes: 90,
            unlockCount: 12,
            isMockLocationDetected: false,
            hasUsageStatsPermission: true,
            hasLocationAlwaysPermission: true,
            appUsages: const [],
            lat: nearbyMyLocation.lat,
            lng: nearbyMyLocation.lng,
            lastUnlockAt: now,
          ),
        );
        final transport = _TestCloudTransport(
          historyBundle: SyncHistoryBundle(
            latestPartnerLocation: PartnerLiveState(
              userId: 'user-partner-qa',
              nickname: '牛油果',
              avatarEmoji: '🥑',
              avatarKey: 'avatar_cat',
              point: sharedLocation,
              speedKmh: 0,
              motionMode: MotionMode.still,
              batteryPct: 92,
              isCharging: false,
              networkKind: NetworkKind.wifi,
              wifiSsid: 'sweet_cafe',
              deviceModel: 'Partner-Phone',
              inApp: true,
              isMockLocation: false,
              placeName: '南站公园',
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
            mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
            syncTransportOverrideProvider.overrideWithValue(transport),
            lvAppClockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(() async {
          final ctrl = container.read(lvAppProvider.notifier);
          await ctrl.ensureInitialized();
          await ctrl.refreshMyTelemetryNow();
        });

        final distance = container.read(lvAppProvider).distanceMeters;
        expect(distance, lessThan(35.0));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: LiveMapScreen(
                enableNetworkTiles: false,
                onOpenChat: () {},
                onOpenSettings: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('together-map-pin')), findsOneWidget);
        expect(find.text('在一起啦'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'GeofenceEditorScreen renders cleanly under 300px soft keyboard inset and displays overlap warning against existing geofence',
      (tester) async {
        _configureTestViewport(tester, const Size(390, 780));

        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(_TestTelemetryBridge()),
            mediaBridgeProvider.overrideWithValue(_TestMediaBridge()),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(() async {
          final ctrl = container.read(lvAppProvider.notifier);
          await ctrl.ensureInitialized();
          // Add an existing geofence right at myState.point so creating a new
          // geofence at the default center immediately overlaps it.
          final myPoint = container.read(lvAppProvider).myState.point;
          ctrl.addGeofence(
            GeofencePlace(
              id: 'existing-overlap-qa',
              name: '手冲咖啡屋',
              category: 'cafe',
              center: myPoint,
              radiusMeters: 200,
            ),
          );
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              darkTheme: LvTheme.darkTheme,
              home: Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(viewInsets: const EdgeInsets.only(bottom: 300)),
                  child: const GeofenceEditorScreen(enableNetworkTiles: false),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('geofence-overlap-warning')),
          findsOneWidget,
        );
        expect(find.textContaining('与「手冲咖啡屋」范围有重叠'), findsOneWidget);
      },
    );
  });
}
