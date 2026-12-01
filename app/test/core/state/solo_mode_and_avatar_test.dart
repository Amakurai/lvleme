import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/theme/lv_illustrations.dart';
import 'package:lvleme/core/theme/lv_theme.dart';
import 'package:lvleme/features/auth_pairing/onboarding_pairing_screen.dart';
import 'package:lvleme/features/auto_report/auto_report_engine.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';

// Valid 1x1 transparent PNG encoded in Base64 for testing MemoryImage rendering.
const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

ProviderContainer _createContainer({
  SecureKeyStore? keyStore,
  LvLocalStore? localStore,
}) {
  return ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(
        keyStore ?? SecureKeyStore(inMemoryOnly: true),
      ),
      localStoreProvider.overrideWithValue(
        localStore ?? LvLocalStore(inMemoryOnly: true),
      ),
      telemetryBridgeProvider.overrideWithValue(
        TelemetryBridge(enablePlatformChannels: false),
      ),
      mediaBridgeProvider.overrideWithValue(
        MediaBridge(enablePlatformChannels: false),
      ),
    ],
  );
}

void main() {
  group('LvDecodedImageCache & LvAvatarView consistency', () {
    test('caches identical Uint8List references across calls and strips data URI prefix', () {
      LvDecodedImageCache.clear();
      final first = LvDecodedImageCache.decode(_kTinyPngBase64);
      final second = LvDecodedImageCache.decode(
        'data:image/png;base64,$_kTinyPngBase64',
      );
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(identical(first, second), isTrue);
      expect(LvDecodedImageCache.decode('   '), isNull);
      expect(LvDecodedImageCache.decode('not-valid-base64!!!'), isNull);
    });

    testWidgets('LvAvatarView updates inner Image key cleanly when switching mascot -> photo -> mascot', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LvAvatarView(avatarKey: 'avatar_bear', size: 48),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_bear')), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LvAvatarView(
              avatarKey: 'avatar_bear',
              imageBase64: _kTinyPngBase64,
              size: 48,
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_bear')), findsNothing);
      expect(
        find.byKey(
          ValueKey(
            'lv_avatar_photo_${LvDecodedImageCache.cacheSignature(_kTinyPngBase64)}',
          ),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LvAvatarView(avatarKey: 'avatar_fox', size: 48),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_fox')), findsOneWidget);
    });
  });

  group('AutoReportEngine first-person copy in Solo mode', () {
    test('uses first-person phrasing when useSelfPronoun is true', () {
      final engine = AutoReportEngine(
        senderId: 'solo-me',
        isMe: true,
        geofences: const [],
        useSelfPronoun: true,
      );

      final items = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 30, 1, 20),
          point: const GeoPoint(31.2304, 121.4737),
          speedKmh: 3.2,
          motionMode: MotionMode.walking,
          batteryPct: 80,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          justUnlocked: true,
          isScreenOn: true,
          isWalkingWithPhone: true,
          endedCallDurationSec: 95,
          dailyScreenMinutes: 245,
        ),
      );

      expect(items.any((e) => e.text.startsWith('我还没入睡')), isTrue);
      expect(items.any((e) => e.text.contains('我正在边走边玩手机')), isTrue);
      expect(items.any((e) => e.text.startsWith('我结束了接打电话')), isTrue);
      expect(items.any((e) => e.text.startsWith('我今天手机屏幕已使用满 4 小时')), isTrue);
      expect(items.any((e) => e.text.startsWith('Ta ')), isFalse);
    });
  });

  group('Solo Mode lifecycle, persistence & avatar preservation', () {
    test('enters Solo mode, persists timeline & profile across cold restart, and clears local data cleanly', () async {
      final keyStore = SecureKeyStore(inMemoryOnly: true);
      final localStore = LvLocalStore(inMemoryOnly: true);

      final container1 = _createContainer(
        keyStore: keyStore,
        localStore: localStore,
      );
      final ctrl1 = container1.read(lvAppProvider.notifier);
      await ctrl1.ensureInitialized();

      // Default zero-config launch starts in Demo mode
      expect(container1.read(lvAppProvider).session.isDemoMode, isTrue);
      expect(container1.read(lvAppProvider).session.isSoloMode, isFalse);

      // Update profile & add custom geofence before entering Solo mode
      await ctrl1.updateMyIdentityProfile(
        nickname: '小绿同学',
        avatarKey: 'avatar_fox',
      );
      ctrl1.addGeofence(
        const GeofencePlace(
          id: 'solo-home-1',
          name: '温暖小家',
          category: 'home',
          center: GeoPoint(31.2304, 121.4737),
          radiusMeters: 200,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Enter Solo mode
      await ctrl1.enterSoloMode();
      final soloState = container1.read(lvAppProvider);
      expect(soloState.session.isSoloMode, isTrue);
      expect(soloState.session.isDemoMode, isFalse);
      expect(soloState.session.hasPartner, isFalse);
      expect(soloState.formattedDistance, equals('个人守护中'));
      expect(soloState.myState.nickname, equals('小绿同学'));
      expect(soloState.myState.avatarKey, equals('avatar_fox'));
      expect(
        soloState.geofences.any((g) => g.id == 'solo-home-1'),
        isTrue,
      );
      expect(soloState.timeline, isEmpty);
      expect(await localStore.loadPreferredMode(), equals('solo'));

      // Send a local diary note & update mood in Solo mode
      await ctrl1.sendChatMessage('今天去散步了');
      await ctrl1.updateMyMood('happy');
      final pngBytes = Uint8List.fromList(base64Decode(_kTinyPngBase64));
      await ctrl1.updateMyAvatarPhoto(pngBytes);

      expect(container1.read(lvAppProvider).timeline.length, equals(2));
      expect(container1.read(lvAppProvider).myState.hasAvatarPhoto, isTrue);

      // Cold restart: must boot directly into Solo mode with timeline & photo avatar restored
      container1.dispose();
      final container2 = _createContainer(
        keyStore: keyStore,
        localStore: localStore,
      );
      addTearDown(container2.dispose);
      final ctrl2 = container2.read(lvAppProvider.notifier);
      await ctrl2.ensureInitialized();

      final restored = container2.read(lvAppProvider);
      expect(restored.session.isSoloMode, isTrue);
      expect(restored.session.isDemoMode, isFalse);
      expect(restored.myState.nickname, equals('小绿同学'));
      expect(restored.myState.avatarKey, equals('avatar_fox'));
      expect(restored.myState.hasAvatarPhoto, isTrue);
      expect(restored.timeline.length, equals(2));
      expect(restored.timeline.first.text, equals('今天去散步了'));
      expect(restored.geofences.any((g) => g.id == 'solo-home-1'), isTrue);

      // Clear local solo data keeps profile & geofences but empties timeline
      await ctrl2.clearLocalSoloData();
      final cleared = container2.read(lvAppProvider);
      expect(cleared.session.isSoloMode, isTrue);
      expect(cleared.timeline, isEmpty);
      expect(cleared.myState.nickname, equals('小绿同学'));
      expect(cleared.geofences.any((g) => g.id == 'solo-home-1'), isTrue);

      // Switch back to Demo mode cleanly
      await ctrl2.enterLocalDemoMode();
      expect(container2.read(lvAppProvider).session.isDemoMode, isTrue);
      expect(container2.read(lvAppProvider).session.isSoloMode, isFalse);
      expect(await localStore.loadPreferredMode(), equals('demo'));
    });

    test('requestTabNavigation preserves pendingFocusIsPartner for self vs partner footprints', () async {
      final container = _createContainer();
      addTearDown(container.dispose);
      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      ctrl.requestTabNavigation(2, focusPlace: '家', focusIsPartner: false);
      final navState = container.read(lvAppProvider);
      expect(navState.pendingTabIndex, equals(2));
      expect(navState.pendingFocusPlace, equals('家'));
      expect(navState.pendingFocusIsPartner, isFalse);

      ctrl.clearPendingNavigation();
      final afterClear = container.read(lvAppProvider);
      expect(afterClear.pendingTabIndex, isNull);
      expect(afterClear.pendingFocusPlace, isNull);
      expect(afterClear.pendingFocusIsPartner, isNull);
    });
  });

  group('Solo Mode & Avatar Consistency UI integration', () {
    testWidgets('switching to Solo mode and changing mascot avatar reflects consistently across all 4 tabs and Settings', (tester) async {
      final container = _createContainer();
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

      // Demo mode top bar renders LvCoupleAvatarStack so my avatar is visible immediately
      expect(find.byType(LvCoupleAvatarStack), findsWidgets);

      // Tap "单人真实模式" pill right from the Map demo strip
      final soloPill = find.byKey(const ValueKey('demo-switch-solo-pill'));
      expect(soloPill, findsOneWidget);
      await tester.tap(soloPill);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(container.read(lvAppProvider).session.isSoloMode, isTrue);
      expect(find.text('个人守护'), findsOneWidget);
      expect(find.byKey(const ValueKey('solo-banner-card')), findsOneWidget);
      expect(find.text('我们相距'), findsNothing);
      expect(find.byTooltip('双人同框'), findsNothing);

      // Open Settings -> open profile editor -> tap mascot '橘子小狐' -> swipe/pop without clicking Save
      await tester.tap(find.byTooltip('设置与隐私'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('当前：单人守护模式（仅存本机）'), findsOneWidget);

      await tester.tap(find.text('点击更换真实照片、插画萌宠或修改昵称'));
      await tester.pumpAndSettle();
      expect(find.text('编辑我的资料与头像'), findsOneWidget);

      final foxLabel = find.text('橘子小狐');
      await tester.ensureVisible(foxLabel);
      await tester.pumpAndSettle();
      await tester.tap(foxLabel);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // Dismiss bottom sheet without pressing the save CTA -> mascot must already be persisted!
      Navigator.of(tester.element(find.text('编辑我的资料与头像'))).pop();
      await tester.pumpAndSettle();
      expect(container.read(lvAppProvider).myState.avatarKey, equals('avatar_fox'));

      // Return to Map -> verify avatar_fox is rendered and zero fake default avatar_cat remains
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_fox')), findsWidgets);
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_cat')), findsNothing);

      // Tab 1: Personal auto-report diary shows MY avatar & solo empty state
      await tester.tap(find.text('报备'));
      await tester.pumpAndSettle();
      expect(find.textContaining('个人报备本'), findsWidgets);
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_fox')), findsWidgets);
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_cat')), findsNothing);

      // Tab 2: Footprints shows "我的足迹" (no Ta switcher) with MY avatar
      await tester.tap(find.text('足迹'));
      await tester.pumpAndSettle();
      expect(find.text('我的足迹'), findsOneWidget);
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_fox')), findsWidgets);

      // Tab 3: Phone Report shows "我的手机报告" & "本机使用概览" (not waiting on partner!)
      await tester.tap(find.text('手机报告'));
      await tester.pumpAndSettle();
      expect(find.text('我的手机报告'), findsOneWidget);
      expect(find.text('本机使用概览'), findsOneWidget);
      expect(find.text('正在等待 Ta 的今日手机报告同步...'), findsNothing);
      expect(find.byKey(const ValueKey('lv_avatar_asset_avatar_fox')), findsWidgets);
    });

    testWidgets('OnboardingPairingScreen offers direct entry into Solo mode while saving chosen mascot & nickname', (tester) async {
      final container = _createContainer();
      addTearDown(container.dispose);

      await tester.runAsync(
        () => container.read(lvAppProvider.notifier).ensureInitialized(),
      );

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

      // Select mascot '奶油兔兔' ('avatar_bunny') and verify immediate persistence
      final bunnyLabel = find.text('奶油兔兔');
      await tester.ensureVisible(bunnyLabel);
      await tester.pumpAndSettle();
      await tester.tap(bunnyLabel);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(
        container.read(lvAppProvider).myState.avatarKey,
        equals('avatar_bunny'),
      );

      // Scroll to and tap Solo mode CTA
      final soloBtn = find.byKey(const ValueKey('onboarding-enter-solo-btn'));
      final listScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(soloBtn, 250, scrollable: listScroll);
      await tester.ensureVisible(soloBtn);
      await tester.pumpAndSettle();
      expect(soloBtn, findsOneWidget);

      await tester.tap(soloBtn);
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (container.read(lvAppProvider).session.isSoloMode) break;
      }
      await tester.pumpAndSettle();

      expect(container.read(lvAppProvider).session.isSoloMode, isTrue);
      expect(
        container.read(lvAppProvider).myState.avatarKey,
        equals('avatar_bunny'),
      );
    });
  });
}
