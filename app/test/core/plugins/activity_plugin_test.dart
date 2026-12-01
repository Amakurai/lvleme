import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/plugins/activity_plugin.dart';

class _HealthyMockPlugin extends ActivityPlugin {
  _HealthyMockPlugin({this.customInterval = const Duration(minutes: 15)});

  final Duration customInterval;
  int fetchCalls = 0;
  int revokeCalls = 0;
  bool authorized = true;
  PluginHealthState nextHealth = PluginHealthState.active;
  String? nextError;

  @override
  String get pluginId => 'mock_healthy';

  @override
  String get displayName => 'Healthy Plugin';

  @override
  String get consentDescription => 'Test';

  @override
  Duration get pollInterval => customInterval;

  @override
  Future<PluginAuthState> checkAuthState() async => PluginAuthState(
        isAuthorized: authorized,
        health: authorized ? nextHealth : PluginHealthState.disabled,
        accountHint: 'uid_9527',
        message: nextError,
      );

  @override
  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor) async {
    fetchCalls++;
    return PluginSyncResult(
      health: nextHealth,
      nextCursor: 'cursor-${fetchCalls + 1}',
      errorMessage: nextError,
      events: [
        PluginEventItem(
          pluginId: pluginId,
          eventType: 'follow',
          title: '新关注了一位 UP 主',
          subtitle: '哔哩哔哩动态',
          timestamp: DateTime(2026, 11, 29, 12, fetchCalls),
          metadata: const {'target_name': '影视飓风'},
        ),
      ],
    );
  }

  @override
  Future<void> revokeAndClearCredentials() async {
    revokeCalls++;
    authorized = false;
  }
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
  group('ActivityPluginRegistry & PluginEventItem protocol', () {
    test('isolates failing plugins, records health/error summaries, and keeps healthy plugins working',
        () async {
      final registry = ActivityPluginRegistry();
      registry.register(_FailingMockPlugin());
      registry.register(_HealthyMockPlugin());

      final cursors = <String, String?>{};
      final events = await registry.pollAllSafe(
        cursors,
        now: DateTime(2026, 11, 29, 12, 0),
      );

      expect(events.length, equals(1));
      expect(events.first.pluginId, equals('mock_healthy'));
      expect(cursors['mock_healthy'], equals('cursor-2'));

      expect(registry.healthOf('mock_healthy'), equals(PluginHealthState.active));
      expect(registry.lastErrorOf('mock_healthy'), isNull);
      expect(registry.statusOf('mock_healthy')?.accountHint, equals('uid_9527'));

      expect(registry.healthOf('mock_failing'), equals(PluginHealthState.error));
      expect(
        registry.lastErrorOf('mock_failing'),
        contains('Simulated risk control failure'),
      );
    });

    test('pollAllSafe enforces per-plugin pollInterval throttle and supports force/revokePlugin',
        () async {
      var clock = DateTime(2026, 11, 29, 10, 0);
      final healthy = _HealthyMockPlugin(
        customInterval: const Duration(minutes: 15),
      );
      final registry = ActivityPluginRegistry(clock: () => clock);
      registry.register(healthy);
      final cursors = <String, String?>{};

      // T=0 -> polls normally
      final first = await registry.pollAllSafe(cursors);
      expect(first.length, equals(1));
      expect(healthy.fetchCalls, equals(1));
      expect(cursors['mock_healthy'], equals('cursor-2'));

      // T+5m (< 15m pollInterval) -> throttled, skipped!
      clock = clock.add(const Duration(minutes: 5));
      final throttled = await registry.pollAllSafe(cursors);
      expect(throttled, isEmpty);
      expect(healthy.fetchCalls, equals(1));

      // T+15m -> interval elapsed, polls again
      clock = clock.add(const Duration(minutes: 10));
      final second = await registry.pollAllSafe(cursors);
      expect(second.length, equals(1));
      expect(healthy.fetchCalls, equals(2));
      expect(cursors['mock_healthy'], equals('cursor-3'));

      // force: true bypasses throttle
      final forced = await registry.pollAllSafe(cursors, force: true);
      expect(forced.length, equals(1));
      expect(healthy.fetchCalls, equals(3));

      // revokePlugin clears credentials, cursor, throttle & sets disabled
      final revoked = await registry.revokePlugin(
        'mock_healthy',
        cursors: cursors,
      );
      expect(revoked, isTrue);
      expect(healthy.revokeCalls, equals(1));
      expect(cursors.containsKey('mock_healthy'), isFalse);
      expect(registry.healthOf('mock_healthy'), equals(PluginHealthState.disabled));
      expect(registry.lastPolledAtOf('mock_healthy'), isNull);
      expect(await registry.revokePlugin('nonexistent'), isFalse);
    });

    test(
        'PluginEventItem.toTimelineItem adapts cleanly to plugin_ext TimelineItem wire format',
        () {
      final ts = DateTime(2026, 11, 29, 19, 30);
      final pluginEvent = PluginEventItem(
        pluginId: 'bilibili',
        eventType: 'watch',
        title: 'Ta 刚看了一个科普视频',
        subtitle: '哔哩哔哩 · 科技区',
        timestamp: ts,
        metadata: const {'bvid': 'BV1xx411c7mD'},
      );

      final item = pluginEvent.toTimelineItem(
        senderId: 'user-a',
        isMe: true,
      );
      expect(item.kind, equals(TimelineKind.autoReport));
      expect(item.reportType, equals(AutoReportType.pluginActivity));
      expect(item.text, equals('Ta 刚看了一个科普视频'));
      expect(item.subLabel, equals('哔哩哔哩 · 科技区'));
      expect(item.linkedTabIndex, equals(3));
      expect(item.metadata['plugin_id'], equals('bilibili'));
      expect(item.metadata['event_type'], equals('watch'));
      expect(item.metadata['bvid'], equals('BV1xx411c7mD'));

      // Round-trip through canonical E2EE TimelineItem JSON as receiver (partner)
      final received = TimelineItem.fromJson(
        item.toJson(),
        currentUserId: 'user-b',
      );
      expect(received.isMe, isFalse);
      expect(received.reportType, equals(AutoReportType.pluginActivity));
      expect(received.text, equals('Ta 刚看了一个科普视频'));
      expect(received.subLabel, equals('哔哩哔哩 · 科技区'));

      final restoredEvent = PluginEventItem.fromTimelineItem(received);
      expect(restoredEvent, isNotNull);
      expect(restoredEvent!.pluginId, equals('bilibili'));
      expect(restoredEvent.eventType, equals('watch'));
      expect(restoredEvent.title, equals('Ta 刚看了一个科普视频'));
      expect(restoredEvent.metadata['bvid'], equals('BV1xx411c7mD'));
    });

    test('exposes planned Bilibili and Douyin Phase 2 architecture slots', () {
      final ids = ActivityPluginRegistry.plannedPhase2Slots
          .map((e) => e.pluginId)
          .toList();
      expect(ids, containsAll(['bilibili', 'douyin']));
    });
  });
}
