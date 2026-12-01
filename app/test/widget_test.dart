import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/theme/lv_illustrations.dart';
import 'package:lvleme/core/theme/lv_theme.dart';
import 'package:lvleme/features/auth_pairing/permission_wizard_screen.dart';
import 'package:lvleme/features/auto_report/auto_report_chat_screen.dart';
import 'package:lvleme/features/phone_report/phone_report_screen.dart';
import 'package:lvleme/features/settings/geofence_editor_screen.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
      'LvLeMeApp v2.0 renders floating dock, clutter-free map, draggable sheet, sticker tray, settings wizard, and emergency takeover',
      (tester) async {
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

    expect(container.read(lvAppProvider).isInitialized, isTrue);

    // 1. Live Map tab: clutter-free top bar (no developer map engine jargon),
    //    draggable bottom sheet with distance banner, freshness subtitle,
    //    dual-partner fit button, and real unread badge tracking
    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(find.text('我们相距'), findsOneWidget);
    expect(find.textContaining('在这里'), findsOneWidget);
    expect(find.text('刚刚更新'), findsOneWidget);
    expect(find.text('演示体验'), findsOneWidget);
    expect(find.textContaining('高德中文'), findsNothing);
    expect(find.byTooltip('双人同框'), findsOneWidget);

    // Initially no unread badge on either map chat icon or floating dock
    expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));
    expect(find.byKey(const ValueKey('dock-unread-badge')), findsNothing);
    expect(find.byKey(const ValueKey('map-chat-unread-badge')), findsNothing);

    // Trigger "双人同框" smooth camera fit without errors
    await tester.tap(find.byTooltip('双人同框'));
    await tester.pumpAndSettle();

    // Simulate an incoming partner report while on Map tab -> unread becomes 1
    await tester.tap(find.text('模拟对方移动/报备'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(container.read(lvAppProvider).unreadTimelineCount, equals(1));
    expect(find.byKey(const ValueKey('dock-unread-badge')), findsOneWidget);
    expect(find.byKey(const ValueKey('map-chat-unread-badge')), findsOneWidget);

    // 2. Switch to Auto-Report & Chat tab via floating dock -> clears unread badge
    await tester.tap(find.text('报备'));
    await tester.pumpAndSettle();
    expect(find.textContaining('自动报备'), findsWidgets);
    expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));
    expect(find.byKey(const ValueKey('dock-unread-badge')), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AutoReportChatScreen),
        matching: find.byType(RefreshIndicator),
      ),
      findsOneWidget,
    );

    final initialTimelineCount = container.read(lvAppProvider).timeline.length;
    await tester.tap(find.byTooltip('贴纸与戳一戳'));
    await tester.pumpAndSettle();
    expect(find.text('想你啦'), findsOneWidget);
    expect(find.text('记得喝水'), findsOneWidget);

    await tester.tap(find.text('记得喝水'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(
      container.read(lvAppProvider).timeline.length,
      greaterThan(initialTimelineCount),
    );
    expect(
      container.read(lvAppProvider).timeline.any(
            (e) => e.isMe && e.stickerId == 'drink_water',
          ),
      isTrue,
    );

    // 3. Switch to Footprints tab
    await tester.tap(find.text('足迹'));
    await tester.pumpAndSettle();
    expect(find.text('足迹时光轴'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);

    // 4. Switch to Phone Report tab (Phase 2 plugin slots moved out into Settings)
    await tester.tap(find.text('手机报告'));
    await tester.pumpAndSettle();
    expect(find.text('屏幕使用时间'), findsOneWidget);
    expect(find.text('解锁手机次数'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PhoneReportScreen),
        matching: find.byType(RefreshIndicator),
      ),
      findsOneWidget,
    );

    final reportScroll = find
        .descendant(
          of: find.byType(PhoneReportScreen),
          matching: find.byType(Scrollable),
        )
        .first;

    await tester.scrollUntilVisible(
      find.text('网络记录'),
      250,
      scrollable: reportScroll,
    );
    expect(find.text('网络记录'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('敏感记录'),
      250,
      scrollable: reportScroll,
    );
    expect(find.text('敏感记录'), findsOneWidget);
    expect(find.textContaining('查岗插件扩展槽位'), findsNothing);

    // 5. Return to Map tab, open Settings -> verify Permission Wizard & Phase 2 slots
    await tester.tap(find.text('定位'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置与隐私'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('权限守护体检'), findsOneWidget);

    // Open Permission Health Wizard from Settings & verify keep-alive tips card
    await tester.tap(find.text('权限守护体检'));
    await tester.pumpAndSettle();
    expect(find.byType(PermissionWizardScreen), findsOneWidget);
    expect(find.textContaining('项守护已就绪'), findsOneWidget);
    expect(find.text('完成并返回'), findsOneWidget);

    final wizardScroll = find
        .descendant(
          of: find.byType(PermissionWizardScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    final keepAliveHeader = find.text('国产手机后台保活小贴士（小米 / 华为 / OPPO / vivo）');
    await tester.scrollUntilVisible(
      keepAliveHeader,
      250,
      scrollable: wizardScroll,
    );
    await tester.ensureVisible(keepAliveHeader);
    await tester.pumpAndSettle();
    expect(keepAliveHeader, findsOneWidget);
    expect(find.text('后台任务卡片上锁'), findsNothing);

    await tester.tap(keepAliveHeader);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('vivo / iQOO'),
      200,
      scrollable: wizardScroll,
    );
    expect(find.text('后台任务卡片上锁'), findsOneWidget);
    expect(find.text('小米 / Redmi'), findsOneWidget);
    expect(find.text('华为 / 荣耀'), findsOneWidget);
    expect(find.text('OPPO / 一加 / 真我'), findsOneWidget);
    expect(find.text('vivo / iQOO'), findsOneWidget);

    await tester.tap(find.text('完成并返回'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);

    // Scroll Settings to verify Home Widget preview & moved Phase 2 plugin slots
    final settingsScroll = find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('桌面小组件'),
      250,
      scrollable: settingsScroll,
    );
    expect(find.text('桌面小组件'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('扩展能力'),
      300,
      scrollable: settingsScroll,
    );
    expect(find.text('扩展能力'), findsOneWidget);
    await tester.tap(find.text('扩展能力'));
    await tester.pumpAndSettle();
    expect(find.textContaining('哔哩哔哩'), findsWidgets);
    expect(find.textContaining('抖音'), findsWidgets);

    // Navigate back to Map tab
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    // 6. Verify Emergency Alert full-screen takeover & acknowledge flow
    await tester.tap(find.text('测试收到紧急响铃'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('正在紧急联系你'), findsOneWidget);
    expect(find.text('确认收到'), findsOneWidget);

    await tester.tap(find.text('确认收到'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.textContaining('正在紧急联系你'), findsNothing);
  });

  group('LvLeMe v2.1 features (Anniversary, Mood Picker, Voice Mode, Weekly Insights, Visual Geofence Editor)', () {
    testWidgets(
      'verifies Live Map anniversary & mood picker, Auto-Report voice-mode pill, and Phone Report weekly insights & Partner/Self switcher',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(
              TelemetryBridge(enablePlatformChannels: false),
            ),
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

        // 1. Live Map: Anniversary pill & partner Mood badge visible, tapping
        //    ValueKey('my-mood-chip') opens 6-mood picker and updates mood
        expect(find.text('在一起第 108 天'), findsOneWidget);
        expect(find.byType(LvMoodBadge), findsWidgets);

        final sheetScroll = find
            .descendant(
              of: find.byType(DraggableScrollableSheet),
              matching: find.byType(Scrollable),
            )
            .first;
        final myMoodChip = find.byKey(const ValueKey('my-mood-chip'));
        await tester.scrollUntilVisible(
          myMoodChip,
          120,
          scrollable: sheetScroll,
        );
        await tester.ensureVisible(myMoodChip);
        await tester.pumpAndSettle();
        expect(myMoodChip, findsOneWidget);

        await tester.tap(myMoodChip);
        await tester.pumpAndSettle();

        expect(find.text('更新我的此刻状态'), findsOneWidget);
        for (final preset in LvBrandCatalog.moods) {
          expect(find.text(preset.label), findsWidgets);
        }

        // Select '摸鱼中' ('slacking') inside the 6-mood picker bottom sheet
        await tester.tap(find.text('摸鱼中').last);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(lvAppProvider).myState.moodId,
          equals('slacking'),
        );
        expect(find.text('更新我的此刻状态'), findsNothing);

        // Allow the 2-second mood confirmation SnackBar to dismiss before
        // interacting with bottom composer controls on the Chat tab.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        // 2. Auto-Report Chat: toggling voice mode reveals "按住说话" pill
        await tester.tap(find.text('报备'));
        await tester.pumpAndSettle();
        expect(find.byType(AutoReportChatScreen), findsOneWidget);
        expect(find.text('按住说话'), findsNothing);

        final voiceToggle = find.byTooltip('语音消息');
        expect(voiceToggle, findsOneWidget);
        await tester.tap(voiceToggle);
        await tester.pumpAndSettle();
        expect(find.text('按住说话'), findsOneWidget);
        expect(find.byTooltip('切换键盘输入'), findsOneWidget);

        // Switch back to keyboard mode cleanly
        await tester.tap(find.byTooltip('切换键盘输入'));
        await tester.pumpAndSettle();
        expect(find.text('按住说话'), findsNothing);

        // 3. Phone Report: Sleep Rhythm, 7-Day Trend Chart (toggle metrics),
        //    Weekly Top 3 places, and Partner/Self switcher
        await tester.tap(find.text('手机报告'));
        await tester.pumpAndSettle();
        expect(find.byType(PhoneReportScreen), findsOneWidget);
        expect(find.text('Ta 的报告'), findsOneWidget);
        expect(find.text('我的报告'), findsOneWidget);

        final reportScroll = find
            .descendant(
              of: find.byType(PhoneReportScreen),
              matching: find.byType(Scrollable),
            )
            .first;

        await tester.scrollUntilVisible(
          find.text('昨夜作息节奏'),
          240,
          scrollable: reportScroll,
        );
        expect(find.text('昨夜作息节奏'), findsOneWidget);
        expect(find.text('最晚亮屏'), findsOneWidget);
        expect(find.text('首次解锁'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('近 7 天用机趋势'),
          240,
          scrollable: reportScroll,
        );
        expect(find.text('近 7 天用机趋势'), findsOneWidget);
        expect(find.text('屏幕时长'), findsOneWidget);
        expect(find.text('解锁次数'), findsOneWidget);

        // Toggle 7-day trend chart metric from 屏幕时长 -> 解锁次数 -> 屏幕时长
        await tester.ensureVisible(find.text('解锁次数'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('解锁次数'));
        await tester.pumpAndSettle();
        expect(find.textContaining('次解锁'), findsOneWidget);

        await tester.tap(find.text('屏幕时长'));
        await tester.pumpAndSettle();
        expect(find.textContaining('7日均值'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('本周常去 Top 3'),
          240,
          scrollable: reportScroll,
        );
        expect(find.text('本周常去 Top 3'), findsOneWidget);

        // Switch from Partner to Self report and back cleanly
        await tester.tap(find.text('我的报告'));
        await tester.pumpAndSettle();
        expect(find.text('我的手机报告'), findsOneWidget);

        await tester.tap(find.text('Ta 的报告'));
        await tester.pumpAndSettle();
        expect(find.textContaining('的手机报告'), findsOneWidget);
      },
    );

    testWidgets(
      'GeofenceEditorScreen(enableNetworkTiles: false) renders crosshair, radius slider, category chips, and saves new geofence',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            keyStoreProvider.overrideWithValue(
              SecureKeyStore(inMemoryOnly: true),
            ),
            localStoreProvider.overrideWithValue(
              LvLocalStore(inMemoryOnly: true),
            ),
            telemetryBridgeProvider.overrideWithValue(
              TelemetryBridge(enablePlatformChannels: false),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.runAsync(
          () => container.read(lvAppProvider.notifier).ensureInitialized(),
        );
        final initialGeofenceCount =
            container.read(lvAppProvider).geofences.length;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LvTheme.lightTheme,
              home: const GeofenceEditorScreen(enableNetworkTiles: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Crosshair readout, geocode action, radius slider, category chips, and save CTA
        expect(find.text('新建电子围栏'), findsOneWidget);
        expect(find.textContaining('拖动地图选点'), findsOneWidget);
        expect(find.text('解析街道地址'), findsOneWidget);
        expect(find.byType(Slider), findsOneWidget);
        expect(find.text('围栏触发半径'), findsOneWidget);
        expect(find.text('保存电子围栏'), findsOneWidget);

        // Verify category chips are rendered and selectable
        expect(find.text('家'), findsOneWidget);
        expect(find.text('公司'), findsOneWidget);
        expect(find.text('学校'), findsOneWidget);
        expect(find.text('公园'), findsOneWidget);

        await tester.tap(find.text('公园'));
        await tester.pumpAndSettle();

        // Enter a place name and save the geofence
        await tester.enterText(find.byType(TextField), '浣花溪公园');
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('保存电子围栏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存电子围栏'));
        await tester.pumpAndSettle();

        final updatedGeofences = container.read(lvAppProvider).geofences;
        expect(updatedGeofences.length, equals(initialGeofenceCount + 1));
        expect(
          updatedGeofences.any(
            (g) => g.name == '浣花溪公园' && g.category == 'park',
          ),
          isTrue,
        );
      },
    );
  });
}
