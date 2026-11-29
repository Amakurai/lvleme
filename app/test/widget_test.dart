import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/app.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/features/auth_pairing/permission_wizard_screen.dart';
import 'package:lvleme/features/auto_report/auto_report_chat_screen.dart';
import 'package:lvleme/features/phone_report/phone_report_screen.dart';
import 'package:lvleme/features/settings/settings_screen.dart';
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
      container.read(lvAppProvider).timeline.last.stickerId,
      equals('drink_water'),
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
    await tester.pageBack();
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
}
