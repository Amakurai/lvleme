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
  final Map<String, ActivityPlugin> _plugins = {};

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
  }

  void unregister(String pluginId) {
    _plugins.remove(pluginId);
  }

  ActivityPlugin? findById(String pluginId) => _plugins[pluginId];

  List<ActivityPlugin> get registeredPlugins =>
      List.unmodifiable(_plugins.values);

  /// Polls all authorized plugins safely; one plugin failure never crashes others.
  Future<List<PluginEventItem>> pollAllSafe(
    Map<String, String?> cursors,
  ) async {
    final collected = <PluginEventItem>[];
    for (final plugin in _plugins.values) {
      try {
        final auth = await plugin.checkAuthState();
        if (!auth.isAuthorized || auth.health != PluginHealthState.active) {
          continue;
        }
        final result = await plugin.fetchIncrementalEvents(
          cursors[plugin.pluginId],
        );
        collected.addAll(result.events);
        if (result.nextCursor != null) {
          cursors[plugin.pluginId] = result.nextCursor;
        }
      } catch (_) {
        // Fault isolation: never break core location/auto-report sync.
      }
    }
    return collected;
  }
}
