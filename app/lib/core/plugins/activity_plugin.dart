/// Pluggable external activity extension contract.
///
/// Phase 1 ships ONLY this architecture contract & registry (zero third-party
/// scraping code). Future Phase 2 plugins (such as `BilibiliPlugin` or
/// `DouyinPlugin`) implement [ActivityPlugin] so their incremental events feed
/// directly into the same E2EE Auto-Report feed and Phone Report dashboard.
///
/// Security principle:
/// Third-party session cookies/tokens MUST remain strictly in on-device
/// `FlutterSecureStorage` on the consenting partner's phone. The server relay
/// only ever sees E2EE-encrypted summary events (`category = 'plugin_ext'`).
library;

import '../models/lv_models.dart';

enum PluginHealthState {
  disabled,
  active,
  authExpired,
  rateLimited,
  error,
}

class PluginAuthState {
  const PluginAuthState({
    required this.isAuthorized,
    required this.health,
    this.accountHint,
    this.message,
  });

  final bool isAuthorized;
  final PluginHealthState health;
  final String? accountHint;
  final String? message;
}

class PluginEventItem {
  const PluginEventItem({
    required this.pluginId,
    required this.eventType,
    required this.title,
    required this.timestamp,
    this.subtitle,
    this.metadata = const {},
  });

  final String pluginId;
  final String eventType;
  final String title;
  final DateTime timestamp;
  final String? subtitle;
  final Map<String, dynamic> metadata;

  Map<String, dynamic> toJson() => {
        'plugin_id': pluginId,
        'event_type': eventType,
        'title': title,
        'subtitle': subtitle,
        'ts': timestamp.toIso8601String(),
        'metadata': metadata,
      };

  factory PluginEventItem.fromJson(Map<String, dynamic> json) =>
      PluginEventItem(
        pluginId: json['plugin_id'] as String? ?? 'unknown',
        eventType: json['event_type'] as String? ?? 'activity',
        title: json['title'] as String? ?? '',
        subtitle: json['subtitle'] as String?,
        timestamp: json['ts'] != null
            ? DateTime.parse(json['ts'] as String)
            : DateTime.now(),
        metadata: Map<String, dynamic>.from(
          (json['metadata'] as Map?) ?? const {},
        ),
      );

  /// Adapts this plugin activity event into a canonical [TimelineItem] matching
  /// the `'plugin_ext'` wire contract consumed by [TimelineItem.fromJson].
  TimelineItem toTimelineItem({
    required String senderId,
    required bool isMe,
    String? id,
    int? linkedTabIndex,
  }) {
    final resolvedId = id ??
        'plugin_${pluginId}_${eventType}_${timestamp.microsecondsSinceEpoch}';
    return TimelineItem(
      id: resolvedId,
      senderId: senderId,
      isMe: isMe,
      kind: TimelineKind.autoReport,
      reportType: AutoReportType.pluginActivity,
      text: title,
      subLabel: subtitle,
      timestamp: timestamp,
      linkedTabIndex: linkedTabIndex ?? 3,
      metadata: {
        ...metadata,
        'plugin_id': pluginId,
        'event_type': eventType,
      },
    );
  }

  /// Restores a [PluginEventItem] from a [TimelineItem] carrying
  /// [AutoReportType.pluginActivity] metadata, or returns `null` if unrelated.
  static PluginEventItem? fromTimelineItem(TimelineItem item) {
    if (item.reportType != AutoReportType.pluginActivity) return null;
    final pluginId = item.metadata['plugin_id'] as String?;
    if (pluginId == null || pluginId.isEmpty) return null;
    final eventType = item.metadata['event_type'] as String? ?? 'activity';
    final extraMetadata = Map<String, dynamic>.from(item.metadata)
      ..remove('plugin_id')
      ..remove('event_type');
    return PluginEventItem(
      pluginId: pluginId,
      eventType: eventType,
      title: item.text,
      subtitle: item.subLabel,
      timestamp: item.timestamp,
      metadata: extraMetadata,
    );
  }
}

/// Observed runtime health & polling status for a registered [ActivityPlugin].
class PluginStatusSnapshot {
  const PluginStatusSnapshot({
    required this.pluginId,
    required this.health,
    this.isAuthorized = false,
    this.accountHint,
    this.errorSummary,
    this.lastPolledAt,
  });

  final String pluginId;
  final PluginHealthState health;
  final bool isAuthorized;
  final String? accountHint;
  final String? errorSummary;
  final DateTime? lastPolledAt;
}

class PluginSyncResult {
  const PluginSyncResult({
    required this.events,
    required this.health,
    this.nextCursor,
    this.errorMessage,
  });

  final List<PluginEventItem> events;
  final PluginHealthState health;
  final String? nextCursor;
  final String? errorMessage;
}

abstract class ActivityPlugin {
  /// Unique stable identifier, e.g. `'bilibili'`, `'douyin'`.
  String get pluginId;

  /// Localized display name shown in Settings & Phone Report.
  String get displayName;

  /// Short explanation of what data is shared upon explicit user opt-in.
  String get consentDescription;

  /// Minimum safe polling interval on-device to avoid platform rate limits.
  Duration get pollInterval => const Duration(minutes: 15);

  Future<PluginAuthState> checkAuthState();

  Future<PluginSyncResult> fetchIncrementalEvents(String? lastCursor);

  Future<void> revokeAndClearCredentials();
}

/// Placeholder descriptor for planned Phase 2 plugins so users can see the
/// architecture extension slots cleanly in Settings without shipping scrapers.
class PlannedPluginSlot {
  const PlannedPluginSlot({
    required this.pluginId,
    required this.displayName,
    required this.plannedCapabilities,
    required this.authApproach,
  });

  final String pluginId;
  final String displayName;
  final String plannedCapabilities;
  final String authApproach;
}

/// Central registry managing active [ActivityPlugin] instances and planned slots.
class ActivityPluginRegistry {
  ActivityPluginRegistry({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, ActivityPlugin> _plugins = {};
  final Map<String, DateTime> _lastPollAt = {};
  final Map<String, PluginStatusSnapshot> _statuses = {};

  static const List<PlannedPluginSlot> plannedPhase2Slots = [
    PlannedPluginSlot(
      pluginId: 'bilibili',
      displayName: '哔哩哔哩活动插件（规划中）',
      plannedCapabilities: '近期观看历史、点赞/收藏、新关注 UP 主增量报备',
      authApproach: '本机扫码授权，凭据仅存本机安全区，端到端加密同步摘要',
    ),
    PlannedPluginSlot(
      pluginId: 'douyin',
      displayName: '抖音足迹插件（规划中）',
      plannedCapabilities: '喜欢列表、新关注博主、网页端观看记录（叠加 Android 原生刷抖音时长）',
      authApproach: '端内 WebView 本机授权或公开主页对比，风控自动降级不阻塞主干',
    ),
  ];

  void register(ActivityPlugin plugin) {
    _plugins[plugin.pluginId] = plugin;
    _statuses.putIfAbsent(
      plugin.pluginId,
      () => PluginStatusSnapshot(
        pluginId: plugin.pluginId,
        health: PluginHealthState.disabled,
      ),
    );
  }

  void unregister(String pluginId) {
    _plugins.remove(pluginId);
    _lastPollAt.remove(pluginId);
    _statuses.remove(pluginId);
  }

  ActivityPlugin? findById(String pluginId) => _plugins[pluginId];

  List<ActivityPlugin> get registeredPlugins =>
      List.unmodifiable(_plugins.values);

  /// Latest observed runtime health for [pluginId].
  PluginHealthState healthOf(String pluginId) =>
      _statuses[pluginId]?.health ?? PluginHealthState.disabled;

  /// Latest non-empty error summary for [pluginId], if any.
  String? lastErrorOf(String pluginId) => _statuses[pluginId]?.errorSummary;

  /// Timestamp of the last poll attempt for [pluginId], if any.
  DateTime? lastPolledAtOf(String pluginId) => _lastPollAt[pluginId];

  /// Full observed status snapshot for [pluginId] suitable for Settings UI.
  PluginStatusSnapshot? statusOf(String pluginId) => _statuses[pluginId];

  /// Unmodifiable view of all plugin runtime health snapshots.
  Map<String, PluginStatusSnapshot> get pluginStatuses =>
      Map.unmodifiable(_statuses);

  /// Revokes credentials for [pluginId], clears throttle & optional cursor
  /// state, and marks its health as [PluginHealthState.disabled].
  Future<bool> revokePlugin(
    String pluginId, {
    Map<String, String?>? cursors,
  }) async {
    final plugin = _plugins[pluginId];
    if (plugin == null) return false;
    try {
      await plugin.revokeAndClearCredentials();
    } catch (err) {
      _statuses[pluginId] = PluginStatusSnapshot(
        pluginId: pluginId,
        health: PluginHealthState.error,
        isAuthorized: false,
        errorSummary: err.toString(),
        lastPolledAt: _lastPollAt[pluginId],
      );
      return false;
    }
    _lastPollAt.remove(pluginId);
    cursors?.remove(pluginId);
    _statuses[pluginId] = PluginStatusSnapshot(
      pluginId: pluginId,
      health: PluginHealthState.disabled,
      isAuthorized: false,
      errorSummary: null,
      lastPolledAt: null,
    );
    return true;
  }

  /// Polls all authorized plugins safely while enforcing each plugin's
  /// [ActivityPlugin.pollInterval] throttle and recording per-plugin health &
  /// error summaries. One plugin failure never crashes others.
  Future<List<PluginEventItem>> pollAllSafe(
    Map<String, String?> cursors, {
    DateTime? now,
    bool force = false,
  }) async {
    final current = now ?? _clock();
    final collected = <PluginEventItem>[];
    for (final plugin in _plugins.values) {
      final pluginId = plugin.pluginId;
      final lastPolled = _lastPollAt[pluginId];
      if (!force && lastPolled != null) {
        final elapsed = current.difference(lastPolled);
        if (!elapsed.isNegative && elapsed < plugin.pollInterval) {
          continue;
        }
      }

      _lastPollAt[pluginId] = current;
      try {
        final auth = await plugin.checkAuthState();
        if (!auth.isAuthorized || auth.health != PluginHealthState.active) {
          _statuses[pluginId] = PluginStatusSnapshot(
            pluginId: pluginId,
            health: auth.health,
            isAuthorized: auth.isAuthorized,
            accountHint: auth.accountHint,
            errorSummary: auth.message,
            lastPolledAt: current,
          );
          continue;
        }

        final result = await plugin.fetchIncrementalEvents(
          cursors[pluginId],
        );
        _statuses[pluginId] = PluginStatusSnapshot(
          pluginId: pluginId,
          health: result.health,
          isAuthorized: auth.isAuthorized,
          accountHint: auth.accountHint,
          errorSummary: result.errorMessage,
          lastPolledAt: current,
        );
        collected.addAll(result.events);
        if (result.nextCursor != null) {
          cursors[pluginId] = result.nextCursor;
        }
      } catch (err) {
        // Fault isolation: never break core location/auto-report sync.
        _statuses[pluginId] = PluginStatusSnapshot(
          pluginId: pluginId,
          health: PluginHealthState.error,
          isAuthorized: false,
          errorSummary: err.toString(),
          lastPolledAt: current,
        );
      }
    }
    return collected;
  }
}
