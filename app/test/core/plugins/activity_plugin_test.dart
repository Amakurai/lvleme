import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/plugins/activity_plugin.dart';

class _HealthyMockPlugin extends ActivityPlugin {
  @override
  String get pluginId => 'mock_healthy';

  @override
  String get displayName => 'Healthy Plugin';

  @override
  String get consentDescription => 'Test';

  @override
  Future<PluginAuthState> checkAuthState() async => const PluginAuthState(
        isAuthorized: true,
        health: PluginHealthState.active,
      );

  @override
  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor) async =>
      PluginSyncResult(
        health: PluginHealthState.active,
        nextCursor: 'cursor-2',
        events: [
          PluginEventItem(
            pluginId: pluginId,
            eventType: 'follow',
            title: '新关注了一位 UP 主',
            timestamp: DateTime(2026, 11, 29, 12, 0),
          ),
        ],
      );

  @override
  Future<void> revokeAndClearCredentials() async {}
}

class _FailingMockPlugin extends ActivityPlugin {
  @override
  String get pluginId => 'mock_failing';

  @override
  String get displayName => 'Failing Plugin';

  @override
  String get consentDescription => 'Test';

  @override
  Future<PluginAuthState> checkAuthState() async =>
      throw StateError('Simulated risk control failure');

  @override
  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor) async =>
      throw UnimplementedError();

  @override
  Future<void> revokeAndClearCredentials() async {}
}

void main() {
  group('ActivityPluginRegistry', () {
    test('isolates failing plugins and keeps healthy plugins working',
        () async {
      final registry = ActivityPluginRegistry();
      registry.register(_FailingMockPlugin());
      registry.register(_HealthyMockPlugin());

      final cursors = <String, String?>{};
      final events = await registry.pollAllSafe(cursors);

      expect(events.length, equals(1));
      expect(events.first.pluginId, equals('mock_healthy'));
      expect(cursors['mock_healthy'], equals('cursor-2'));
    });

    test('exposes planned Bilibili and Douyin Phase 2 architecture slots', () {
      final ids = ActivityPluginRegistry.plannedPhase2Slots
          .map((e) => e.pluginId)
          .toList();
      expect(ids, containsAll(['bilibili', 'douyin']));
    });
  });
}
