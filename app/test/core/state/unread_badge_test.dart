import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/features/map_live/live_map_screen.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';

ProviderContainer _createTestContainer() {
  return ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(SecureKeyStore(inMemoryOnly: true)),
      localStoreProvider.overrideWithValue(LvLocalStore(inMemoryOnly: true)),
      telemetryBridgeProvider.overrideWithValue(
        TelemetryBridge(enablePlatformChannels: false),
      ),
    ],
  );
}

void main() {
  group('LvAppController unread timeline badge tracking', () {
    test('starts at 0, increments on incoming partner events off tab 1, and clears on markTimelineAsRead', () async {
      final container = _createTestContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // Default tab is 0 (Map) and initial unread count is 0.
      expect(ctrl.activeTabIndex, equals(0));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));

      // Incoming partner auto-report while on tab 0 increments unread count.
      await ctrl.simulatePartnerNextEvent();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(1));

      // A second incoming partner event increments to 2.
      await ctrl.simulatePartnerNextEvent();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(2));

      // Sending our own chat message does NOT increment unread count.
      await ctrl.sendChatMessage('马上就到啦');
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(2));

      // Explicit markTimelineAsRead() resets count to 0.
      ctrl.markTimelineAsRead();
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));
    });

    test('setActiveTabIndex(1) clears unread count and suppresses increments while viewing tab 1', () async {
      final container = _createTestContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // Switch to tab 2 (Footprints) -> incoming partner event increments unread.
      ctrl.setActiveTabIndex(2);
      expect(ctrl.activeTabIndex, equals(2));

      await ctrl.simulatePartnerNextEvent();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(1));

      // Switching onto tab 1 (Auto-Report & Chat) marks everything read.
      ctrl.setActiveTabIndex(1);
      expect(ctrl.activeTabIndex, equals(1));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));

      // Incoming partner events arriving while actively viewing tab 1 stay at 0.
      await ctrl.simulatePartnerNextEvent();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(0));

      // Leaving tab 1 back to tab 0 resumes unread tracking.
      ctrl.setActiveTabIndex(0);
      await ctrl.simulatePartnerNextEvent();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(lvAppProvider).unreadTimelineCount, equals(1));
    });
  });

  group('formatLocationFreshness', () {
    test('formats fresh, minute, hour, and day intervals cleanly', () {
      final now = DateTime(2026, 11, 29, 18, 0, 0);
      expect(
        formatLocationFreshness(now.subtract(const Duration(seconds: 25)), now: now),
        equals('刚刚更新'),
      );
      expect(
        formatLocationFreshness(now.add(const Duration(seconds: 10)), now: now),
        equals('刚刚更新'),
      );
      expect(
        formatLocationFreshness(now.subtract(const Duration(minutes: 3)), now: now),
        equals('3分钟前更新'),
      );
      expect(
        formatLocationFreshness(now.subtract(const Duration(hours: 2)), now: now),
        equals('2小时前更新'),
      );
      expect(
        formatLocationFreshness(now.subtract(const Duration(days: 2)), now: now),
        equals('2天前更新'),
      );
    });
  });
}
