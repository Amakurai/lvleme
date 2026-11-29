import '../geo/coord_converter.dart';
import '../geo/stay_clusterer.dart';

/// Bundled illustrated couple avatar keys (matching `assets/avatars/<key>.png`).
const List<String> kDefaultAvatarKeys = [
  'avatar_bear',
  'avatar_cat',
  'avatar_bunny',
  'avatar_shiba',
  'avatar_frog',
  'avatar_fox',
];

/// Supported quick-poke / care sticker identifiers for encrypted chat.
const List<String> kQuickStickerIds = [
  'miss_you',
  'drink_water',
  'good_night',
  'safe_home',
  'hug',
];

/// Friendly default Chinese care copy for each quick sticker.
const Map<String, String> kQuickStickerLabels = {
  'miss_you': '想你啦，在干嘛呢？',
  'drink_water': '记得多喝点温水哦',
  'good_night': '早点休息，晚安好梦',
  'safe_home': '平安到家记得告诉我一声',
  'hug': '隔空给你一个大大的抱抱',
};

/// Returns the bundled asset path for an illustrated avatar key.
String avatarAssetPath(String avatarKey) {
  final normalized =
      kDefaultAvatarKeys.contains(avatarKey) ? avatarKey : 'avatar_cat';
  return 'assets/avatars/$normalized.png';
}

/// Maps a legacy emoji avatar to its corresponding illustrated avatar key.
String inferAvatarKeyFromEmoji(String? emoji) {
  return switch (emoji) {
    '🐻' || '🐼' => 'avatar_bear',
    '🥑' || '🐱' => 'avatar_cat',
    '🐰' => 'avatar_bunny',
    '🐶' => 'avatar_shiba',
    '🐸' => 'avatar_frog',
    '🦊' => 'avatar_fox',
    _ => 'avatar_cat',
  };
}

/// Maps an illustrated avatar key back to a legacy fallback emoji.
String emojiForAvatarKey(String? avatarKey) {
  return switch (avatarKey) {
    'avatar_bear' => '🐻',
    'avatar_cat' => '🥑',
    'avatar_bunny' => '🐰',
    'avatar_shiba' => '🐶',
    'avatar_frog' => '🐸',
    'avatar_fox' => '🦊',
    _ => '🥑',
  };
}

/// Extracts an illustrated avatar key stored as `'asset:<key>'` in `avatar_url`.
String? parseAvatarKeyFromUrl(String? avatarUrl) {
  if (avatarUrl == null || !avatarUrl.startsWith('asset:')) return null;
  final key = avatarUrl.substring('asset:'.length).trim();
  return kDefaultAvatarKeys.contains(key) ? key : null;
}

enum MotionMode { still, walking, cycling, driving, unknown }

extension MotionModeX on MotionMode {
  String get label => switch (this) {
        MotionMode.still => '静止',
        MotionMode.walking => '步行',
        MotionMode.cycling => '骑行',
        MotionMode.driving => '乘车',
        MotionMode.unknown => '在线',
      };

  static MotionMode fromName(String? raw) => MotionMode.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => MotionMode.unknown,
      );
}

enum NetworkKind { wifi, mobile5g, mobile4g, offline }

extension NetworkKindX on NetworkKind {
  String get label => switch (this) {
        NetworkKind.wifi => 'Wi-Fi',
        NetworkKind.mobile5g => '5G 流量',
        NetworkKind.mobile4g => '4G 流量',
        NetworkKind.offline => '离线',
      };

  static NetworkKind fromName(String? raw) => NetworkKind.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => NetworkKind.mobile5g,
      );
}

enum MapEngineType { amap, osm }

enum PairingStatus { unpaired, pending, active, paused }

/// Locally persisted user identity profile (real photo synced strictly via E2EE).
class LocalUserProfile {
  const LocalUserProfile({
    required this.nickname,
    this.avatarKey = 'avatar_bear',
    this.avatarEmoji = '🐻',
    this.avatarImageB64,
  });

  final String nickname;
  final String avatarKey;
  final String avatarEmoji;
  final String? avatarImageB64;

  bool get hasAvatarPhoto =>
      avatarImageB64 != null && avatarImageB64!.isNotEmpty;

  LocalUserProfile copyWith({
    String? nickname,
    String? avatarKey,
    String? avatarEmoji,
    String? avatarImageB64,
    bool clearAvatarImage = false,
  }) {
    return LocalUserProfile(
      nickname: nickname ?? this.nickname,
      avatarKey: avatarKey ?? this.avatarKey,
      avatarEmoji: avatarEmoji ?? this.avatarEmoji,
      avatarImageB64:
          clearAvatarImage ? null : (avatarImageB64 ?? this.avatarImageB64),
    );
  }

  Map<String, dynamic> toJson() => {
        'nickname': nickname,
        'avatar_key': avatarKey,
        'avatar_emoji': avatarEmoji,
        if (avatarImageB64 != null && avatarImageB64!.isNotEmpty)
          'avatar_image_b64': avatarImageB64,
      };

  factory LocalUserProfile.fromJson(Map<String, dynamic> json) {
    final emoji = json['avatar_emoji'] as String? ?? '🐻';
    final rawKey = json['avatar_key'] as String?;
    final resolvedKey = (rawKey != null && kDefaultAvatarKeys.contains(rawKey))
        ? rawKey
        : inferAvatarKeyFromEmoji(emoji);
    final rawPhoto = json['avatar_image_b64'] as String?;
    return LocalUserProfile(
      nickname: json['nickname'] as String? ?? '我',
      avatarKey: resolvedKey,
      avatarEmoji: emoji,
      avatarImageB64: (rawPhoto != null && rawPhoto.isNotEmpty) ? rawPhoto : null,
    );
  }
}

/// Live partner (or self) snapshot rendered on the main map screen.
class PartnerLiveState {
  const PartnerLiveState({
    required this.userId,
    required this.nickname,
    this.avatarEmoji = '🥑',
    this.avatarKey = 'avatar_cat',
    this.avatarImageB64,
    required this.point,
    required this.speedKmh,
    required this.motionMode,
    required this.batteryPct,
    required this.isCharging,
    required this.networkKind,
    required this.wifiSsid,
    required this.deviceModel,
    required this.inApp,
    required this.isMockLocation,
    required this.placeName,
    required this.updatedAt,
  });

  final String userId;
  final String nickname;
  final String avatarEmoji;

  /// Bundled illustrated avatar key, e.g. `'avatar_bear'`, `'avatar_cat'`.
  final String avatarKey;

  /// Optional compressed JPEG avatar (<= 45KB), Base64-encoded and synced
  /// strictly inside AES-256-GCM encrypted events (never unencrypted in DB).
  final String? avatarImageB64;

  final GeoPoint point; // Always canonical WGS-84
  final double speedKmh;
  final MotionMode motionMode;
  final int batteryPct;
  final bool isCharging;
  final NetworkKind networkKind;
  final String? wifiSsid;
  final String deviceModel;
  final bool inApp;
  final bool isMockLocation;
  final String placeName;
  final DateTime updatedAt;

  bool get hasAvatarPhoto =>
      avatarImageB64 != null && avatarImageB64!.isNotEmpty;

  String get networkDisplay =>
      networkKind == NetworkKind.wifi && (wifiSsid?.isNotEmpty ?? false)
          ? wifiSsid!
          : networkKind.label;

  PartnerLiveState copyWith({
    String? userId,
    String? nickname,
    String? avatarEmoji,
    String? avatarKey,
    String? avatarImageB64,
    bool clearAvatarImage = false,
    GeoPoint? point,
    double? speedKmh,
    MotionMode? motionMode,
    int? batteryPct,
    bool? isCharging,
    NetworkKind? networkKind,
    String? wifiSsid,
    bool clearWifiSsid = false,
    String? deviceModel,
    bool? inApp,
    bool? isMockLocation,
    String? placeName,
    DateTime? updatedAt,
  }) {
    return PartnerLiveState(
      userId: userId ?? this.userId,
      nickname: nickname ?? this.nickname,
      avatarEmoji: avatarEmoji ?? this.avatarEmoji,
      avatarKey: avatarKey ?? this.avatarKey,
      avatarImageB64:
          clearAvatarImage ? null : (avatarImageB64 ?? this.avatarImageB64),
      point: point ?? this.point,
      speedKmh: speedKmh ?? this.speedKmh,
      motionMode: motionMode ?? this.motionMode,
      batteryPct: batteryPct ?? this.batteryPct,
      isCharging: isCharging ?? this.isCharging,
      networkKind: networkKind ?? this.networkKind,
      wifiSsid: clearWifiSsid ? null : (wifiSsid ?? this.wifiSsid),
      deviceModel: deviceModel ?? this.deviceModel,
      inApp: inApp ?? this.inApp,
      isMockLocation: isMockLocation ?? this.isMockLocation,
      placeName: placeName ?? this.placeName,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson({
    bool includeAvatarImage = true,
    bool profileOnly = false,
    bool avatarImageCleared = false,
  }) =>
      {
        'user_id': userId,
        'nickname': nickname,
        'avatar_emoji': avatarEmoji,
        'avatar_key': avatarKey,
        if (includeAvatarImage &&
            avatarImageB64 != null &&
            avatarImageB64!.isNotEmpty)
          'avatar_image_b64': avatarImageB64,
        if (avatarImageCleared) 'avatar_image_cleared': true,
        if (profileOnly) 'profile_only': true,
        'lat': point.lat,
        'lng': point.lng,
        'speed_kmh': speedKmh,
        'motion': motionMode.name,
        'battery_pct': batteryPct,
        'is_charging': isCharging,
        'network_type': networkKind.name,
        'wifi_ssid': wifiSsid,
        'device_model': deviceModel,
        'in_app': inApp,
        'is_mock': isMockLocation,
        'place_name': placeName,
        'updated_at': updatedAt.toIso8601String(),
      };

  factory PartnerLiveState.fromJson(Map<String, dynamic> json) {
    final emoji = json['avatar_emoji'] as String? ?? '🥑';
    final rawKey = json['avatar_key'] as String?;
    final resolvedKey = (rawKey != null && kDefaultAvatarKeys.contains(rawKey))
        ? rawKey
        : inferAvatarKeyFromEmoji(emoji);
    final rawPhoto = json['avatar_image_b64'] as String?;
    return PartnerLiveState(
      userId: json['user_id'] as String? ?? 'partner',
      nickname: json['nickname'] as String? ?? '另一半',
      avatarEmoji: emoji,
      avatarKey: resolvedKey,
      avatarImageB64: (rawPhoto != null && rawPhoto.isNotEmpty) ? rawPhoto : null,
      point: GeoPoint(
        (json['lat'] as num?)?.toDouble() ?? 0.0,
        (json['lng'] as num?)?.toDouble() ?? 0.0,
      ),
      speedKmh: (json['speed_kmh'] as num?)?.toDouble() ?? 0,
      motionMode: MotionModeX.fromName(json['motion'] as String?),
      batteryPct: (json['battery_pct'] as num?)?.toInt() ?? 80,
      isCharging: json['is_charging'] as bool? ?? false,
      networkKind: NetworkKindX.fromName(json['network_type'] as String?),
      wifiSsid: json['wifi_ssid'] as String?,
      deviceModel: json['device_model'] as String? ?? 'Smartphone',
      inApp: json['in_app'] as bool? ?? false,
      isMockLocation: json['is_mock'] as bool? ?? false,
      placeName: json['place_name'] as String? ?? '定位更新中',
      updatedAt: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'] as String)
          : DateTime.now(),
    );
  }
}

/// Named geofence place (Home, Company, School, Park, Cafe, or custom).
class GeofencePlace {
  const GeofencePlace({
    required this.id,
    required this.name,
    required this.category,
    required this.center,
    this.radiusMeters = 150,
  });

  final String id;
  final String name;
  final String category; // 'home' | 'company' | 'school' | 'park' | 'cafe' | 'custom'
  final GeoPoint center; // WGS-84
  final double radiusMeters;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'lat': center.lat,
        'lng': center.lng,
        'radius_m': radiusMeters,
      };

  factory GeofencePlace.fromJson(Map<String, dynamic> json) => GeofencePlace(
        id: json['id'] as String,
        name: json['name'] as String,
        category: json['category'] as String? ?? 'custom',
        center: GeoPoint(
          (json['lat'] as num).toDouble(),
          (json['lng'] as num).toDouble(),
        ),
        radiusMeters: (json['radius_m'] as num?)?.toDouble() ?? 150,
      );
}

enum AutoReportType {
  arrivedPlace,
  leftPlace,
  boardedVehicle,
  exitedVehicle,
  chargingStarted,
  chargingEnded,
  wifiConnected,
  mobileNetwork,
  lateNightUnlock,
  walkingUsingPhone,
  screenTimeMilestone,
  callEnded,
  inactivityAlert,
  sensitiveAlert,
  pluginActivity,
}

enum TimelineKind { chat, autoReport, highlightCard }

/// Single item in the Auto-Report & Couple Chat mixed timeline.
class TimelineItem {
  const TimelineItem({
    required this.id,
    required this.senderId,
    required this.isMe,
    required this.kind,
    required this.text,
    required this.timestamp,
    this.reportType,
    this.subLabel,
    this.metadata = const {},
    this.isE2eeVerified = true,
    this.imageB64,
    this.stickerId,
    this.linkedPlace,
    this.linkedTabIndex,
  });

  final String id;
  final String senderId;
  final bool isMe;
  final TimelineKind kind;
  final String text;
  final DateTime timestamp;
  final AutoReportType? reportType;
  final String? subLabel;
  final Map<String, dynamic> metadata;
  final bool isE2eeVerified;

  /// Optional compressed encrypted photo (<= 160KB), Base64-encoded.
  final String? imageB64;

  /// Optional cute poke / care sticker identifier (`miss_you`, `drink_water`,
  /// `good_night`, `safe_home`, `hug`).
  final String? stickerId;

  /// Optional place name linked to this report card (e.g. jump to Footprints).
  final String? linkedPlace;

  /// Optional tab index to jump to when tapping this report card
  /// (`0`: Map, `1`: Chat, `2`: Footprints, `3`: Phone Report).
  final int? linkedTabIndex;

  bool get hasImage => imageB64 != null && imageB64!.isNotEmpty;
  bool get hasSticker => stickerId != null && stickerId!.isNotEmpty;
  bool get hasDeepLink =>
      linkedTabIndex != null || (linkedPlace != null && linkedPlace!.isNotEmpty);

  TimelineItem copyWith({
    String? id,
    String? senderId,
    bool? isMe,
    TimelineKind? kind,
    String? text,
    DateTime? timestamp,
    AutoReportType? reportType,
    String? subLabel,
    Map<String, dynamic>? metadata,
    bool? isE2eeVerified,
    String? imageB64,
    String? stickerId,
    String? linkedPlace,
    int? linkedTabIndex,
  }) {
    return TimelineItem(
      id: id ?? this.id,
      senderId: senderId ?? this.senderId,
      isMe: isMe ?? this.isMe,
      kind: kind ?? this.kind,
      text: text ?? this.text,
      timestamp: timestamp ?? this.timestamp,
      reportType: reportType ?? this.reportType,
      subLabel: subLabel ?? this.subLabel,
      metadata: metadata ?? this.metadata,
      isE2eeVerified: isE2eeVerified ?? this.isE2eeVerified,
      imageB64: imageB64 ?? this.imageB64,
      stickerId: stickerId ?? this.stickerId,
      linkedPlace: linkedPlace ?? this.linkedPlace,
      linkedTabIndex: linkedTabIndex ?? this.linkedTabIndex,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender_id': senderId,
        'kind': kind.name,
        'text': text,
        'ts': timestamp.toIso8601String(),
        'report_type': reportType?.name,
        'sub_label': subLabel,
        'metadata': metadata,
        if (imageB64 != null && imageB64!.isNotEmpty) 'image_b64': imageB64,
        if (stickerId != null && stickerId!.isNotEmpty) 'sticker_id': stickerId,
        if (linkedPlace != null && linkedPlace!.isNotEmpty)
          'linked_place': linkedPlace,
        if (linkedTabIndex != null) 'linked_tab_index': linkedTabIndex,
      };

  factory TimelineItem.fromJson(
    Map<String, dynamic> json, {
    required String currentUserId,
  }) {
    final sender = json['sender_id'] as String? ?? '';
    final reportName = json['report_type'] as String?;
    final rawImage = json['image_b64'] as String?;
    final rawSticker = json['sticker_id'] as String?;
    final rawPlace = json['linked_place'] as String?;
    return TimelineItem(
      id: json['id'] as String? ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      senderId: sender,
      isMe: sender == currentUserId,
      kind: TimelineKind.values.firstWhere(
        (e) => e.name == json['kind'],
        orElse: () => TimelineKind.autoReport,
      ),
      text: json['text'] as String? ?? '',
      timestamp: json['ts'] != null
          ? DateTime.parse(json['ts'] as String)
          : DateTime.now(),
      reportType: reportName == null
          ? null
          : AutoReportType.values.firstWhere(
              (e) => e.name == reportName,
              orElse: () => AutoReportType.sensitiveAlert,
            ),
      subLabel: json['sub_label'] as String?,
      metadata: Map<String, dynamic>.from(
        (json['metadata'] as Map?) ?? const {},
      ),
      imageB64: (rawImage != null && rawImage.isNotEmpty) ? rawImage : null,
      stickerId:
          (rawSticker != null && rawSticker.isNotEmpty) ? rawSticker : null,
      linkedPlace:
          (rawPlace != null && rawPlace.isNotEmpty) ? rawPlace : null,
      linkedTabIndex: (json['linked_tab_index'] as num?)?.toInt(),
    );
  }
}

class NetworkInterval {
  const NetworkInterval({
    required this.label,
    required this.startTime,
    required this.endTime,
    required this.isWifi,
  });

  final String label;
  final DateTime startTime;
  final DateTime endTime;
  final bool isWifi;

  NetworkInterval copyWith({
    String? label,
    DateTime? startTime,
    DateTime? endTime,
    bool? isWifi,
  }) {
    return NetworkInterval(
      label: label ?? this.label,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      isWifi: isWifi ?? this.isWifi,
    );
  }

  Map<String, dynamic> toJson() => {
        'label': label,
        'start': startTime.toIso8601String(),
        'end': endTime.toIso8601String(),
        'is_wifi': isWifi,
      };

  factory NetworkInterval.fromJson(Map<String, dynamic> json) =>
      NetworkInterval(
        label: json['label'] as String? ?? '未知网络',
        startTime: DateTime.parse(json['start'] as String),
        endTime: DateTime.parse(json['end'] as String),
        isWifi: json['is_wifi'] as bool? ?? false,
      );
}

class AppUsageEntry {
  const AppUsageEntry({
    required this.packageName,
    required this.appName,
    required this.durationMinutes,
    required this.openCount,
    this.isVideoOrSocial = false,
  });

  final String packageName;
  final String appName;
  final int durationMinutes;
  final int openCount;
  final bool isVideoOrSocial;

  Map<String, dynamic> toJson() => {
        'package_name': packageName,
        'app_name': appName,
        'duration_minutes': durationMinutes,
        'open_count': openCount,
        'is_video_or_social': isVideoOrSocial,
      };

  factory AppUsageEntry.fromJson(Map<String, dynamic> json) => AppUsageEntry(
        packageName: json['package_name'] as String? ?? '',
        appName: json['app_name'] as String? ?? '未知应用',
        durationMinutes: (json['duration_minutes'] as num?)?.toInt() ?? 0,
        openCount: (json['open_count'] as num?)?.toInt() ?? 0,
        isVideoOrSocial: json['is_video_or_social'] as bool? ?? false,
      );
}

/// Complete daily phone usage + footprint snapshot (stored E2EE as 1 compact blob).
class DailyPhoneReport {
  const DailyPhoneReport({
    required this.dayKey,
    required this.screenTimeMinutes,
    required this.unlockCount,
    required this.lastUnlockAt,
    required this.appOpenCount,
    required this.sensitiveCount,
    required this.sensitiveEvents,
    required this.networkIntervals,
    required this.appUsages,
    required this.trackPoints,
  });

  factory DailyPhoneReport.empty(String dayKey) => DailyPhoneReport(
        dayKey: dayKey,
        screenTimeMinutes: 0,
        unlockCount: 0,
        lastUnlockAt: DateTime.fromMillisecondsSinceEpoch(0),
        appOpenCount: 0,
        sensitiveCount: 0,
        sensitiveEvents: const [],
        networkIntervals: const [],
        appUsages: const [],
        trackPoints: const [],
      );

  final String dayKey; // YYYY-MM-DD
  final int screenTimeMinutes;
  final int unlockCount;
  final DateTime lastUnlockAt;
  final int appOpenCount;
  final int sensitiveCount;
  final List<String> sensitiveEvents;
  final List<NetworkInterval> networkIntervals;
  final List<AppUsageEntry> appUsages;
  final List<TrackPoint> trackPoints;

  bool get isEmpty =>
      screenTimeMinutes == 0 &&
      unlockCount == 0 &&
      appOpenCount == 0 &&
      sensitiveCount == 0 &&
      sensitiveEvents.isEmpty &&
      networkIntervals.isEmpty &&
      appUsages.isEmpty &&
      trackPoints.isEmpty;

  String get formattedScreenTime {
    final h = screenTimeMinutes ~/ 60;
    final m = screenTimeMinutes % 60;
    return '$h时${m.toString().padLeft(2, '0')}分';
  }

  String get formattedLastUnlockAgo {
    if (unlockCount <= 0 && lastUnlockAt.millisecondsSinceEpoch <= 0) {
      return '暂无记录';
    }
    final diff = DateTime.now().difference(lastUnlockAt);
    if (diff.isNegative || diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
    if (diff.inHours < 24) return '${diff.inHours}小时前';
    return '${diff.inDays}天前';
  }

  DailyPhoneReport copyWith({
    String? dayKey,
    int? screenTimeMinutes,
    int? unlockCount,
    DateTime? lastUnlockAt,
    int? appOpenCount,
    int? sensitiveCount,
    List<String>? sensitiveEvents,
    List<NetworkInterval>? networkIntervals,
    List<AppUsageEntry>? appUsages,
    List<TrackPoint>? trackPoints,
  }) {
    return DailyPhoneReport(
      dayKey: dayKey ?? this.dayKey,
      screenTimeMinutes: screenTimeMinutes ?? this.screenTimeMinutes,
      unlockCount: unlockCount ?? this.unlockCount,
      lastUnlockAt: lastUnlockAt ?? this.lastUnlockAt,
      appOpenCount: appOpenCount ?? this.appOpenCount,
      sensitiveCount: sensitiveCount ?? this.sensitiveCount,
      sensitiveEvents: sensitiveEvents ?? this.sensitiveEvents,
      networkIntervals: networkIntervals ?? this.networkIntervals,
      appUsages: appUsages ?? this.appUsages,
      trackPoints: trackPoints ?? this.trackPoints,
    );
  }

  Map<String, dynamic> toJson() => {
        'day_key': dayKey,
        'screen_time_minutes': screenTimeMinutes,
        'unlock_count': unlockCount,
        'last_unlock_at': lastUnlockAt.toIso8601String(),
        'app_open_count': appOpenCount,
        'sensitive_count': sensitiveCount,
        'sensitive_events': sensitiveEvents,
        'network_intervals': networkIntervals.map((e) => e.toJson()).toList(),
        'app_usages': appUsages.map((e) => e.toJson()).toList(),
        'track_points': trackPoints.map((e) => e.toJson()).toList(),
      };

  factory DailyPhoneReport.fromJson(Map<String, dynamic> json) =>
      DailyPhoneReport(
        dayKey: json['day_key'] as String,
        screenTimeMinutes: (json['screen_time_minutes'] as num?)?.toInt() ?? 0,
        unlockCount: (json['unlock_count'] as num?)?.toInt() ?? 0,
        lastUnlockAt: json['last_unlock_at'] != null
            ? DateTime.parse(json['last_unlock_at'] as String)
            : DateTime.fromMillisecondsSinceEpoch(0),
        appOpenCount: (json['app_open_count'] as num?)?.toInt() ?? 0,
        sensitiveCount: (json['sensitive_count'] as num?)?.toInt() ?? 0,
        sensitiveEvents: List<String>.from(
          (json['sensitive_events'] as List?) ?? const [],
        ),
        networkIntervals: ((json['network_intervals'] as List?) ?? const [])
            .map((e) => NetworkInterval.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        appUsages: ((json['app_usages'] as List?) ?? const [])
            .map((e) => AppUsageEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        trackPoints: ((json['track_points'] as List?) ?? const [])
            .map((e) => TrackPoint.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

/// Live audit of native Android / iOS permissions powering continuous guard.
class PermissionHealthSnapshot {
  const PermissionHealthSnapshot({
    this.fineLocation = false,
    this.backgroundLocation = false,
    this.notifications = false,
    this.phoneState = false,
    this.usageStats = false,
    this.batteryOptimizationIgnored = false,
    this.checkedAt,
  });

  final bool fineLocation;
  final bool backgroundLocation;
  final bool notifications;
  final bool phoneState;
  final bool usageStats;
  final bool batteryOptimizationIgnored;
  final DateTime? checkedAt;

  int get totalCount => 6;

  int get grantedCount =>
      (fineLocation ? 1 : 0) +
      (backgroundLocation ? 1 : 0) +
      (notifications ? 1 : 0) +
      (phoneState ? 1 : 0) +
      (usageStats ? 1 : 0) +
      (batteryOptimizationIgnored ? 1 : 0);

  double get completionRatio => grantedCount / totalCount;

  bool get isCoreReady => fineLocation && notifications;

  bool get isAllGranted => grantedCount == totalCount;

  PermissionHealthSnapshot copyWith({
    bool? fineLocation,
    bool? backgroundLocation,
    bool? notifications,
    bool? phoneState,
    bool? usageStats,
    bool? batteryOptimizationIgnored,
    DateTime? checkedAt,
  }) {
    return PermissionHealthSnapshot(
      fineLocation: fineLocation ?? this.fineLocation,
      backgroundLocation: backgroundLocation ?? this.backgroundLocation,
      notifications: notifications ?? this.notifications,
      phoneState: phoneState ?? this.phoneState,
      usageStats: usageStats ?? this.usageStats,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ?? this.batteryOptimizationIgnored,
      checkedAt: checkedAt ?? this.checkedAt,
    );
  }

  Map<String, bool> toMap() => {
        'fineLocation': fineLocation,
        'backgroundLocation': backgroundLocation,
        'notifications': notifications,
        'phoneState': phoneState,
        'usageStats': usageStats,
        'batteryOptimizationIgnored': batteryOptimizationIgnored,
      };

  factory PermissionHealthSnapshot.fromMap(Map<dynamic, dynamic> map) {
    return PermissionHealthSnapshot(
      fineLocation: map['fineLocation'] == true,
      backgroundLocation: map['backgroundLocation'] == true,
      notifications: map['notifications'] == true,
      phoneState: map['phoneState'] == true,
      usageStats: map['usageStats'] == true,
      batteryOptimizationIgnored: map['batteryOptimizationIgnored'] == true,
      checkedAt: DateTime.now(),
    );
  }
}

class EmergencyAlert {
  const EmergencyAlert({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.message,
    required this.createdAt,
    required this.isIncoming,
    this.location,
    this.ackedAt,
  });

  final String id;
  final String senderId;
  final String senderName;
  final String message;
  final DateTime createdAt;
  final bool isIncoming;
  final GeoPoint? location;
  final DateTime? ackedAt;

  EmergencyAlert copyWith({DateTime? ackedAt}) => EmergencyAlert(
        id: id,
        senderId: senderId,
        senderName: senderName,
        message: message,
        createdAt: createdAt,
        isIncoming: isIncoming,
        location: location,
        ackedAt: ackedAt ?? this.ackedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender_id': senderId,
        'sender_name': senderName,
        'message': message,
        'created_at': createdAt.toIso8601String(),
        if (location != null) 'lat': location!.lat,
        if (location != null) 'lng': location!.lng,
        if (ackedAt != null) 'acked_at': ackedAt!.toIso8601String(),
      };

  factory EmergencyAlert.fromJson(
    Map<String, dynamic> json, {
    required bool isIncoming,
  }) =>
      EmergencyAlert(
        id: json['id'] as String,
        senderId: json['sender_id'] as String? ?? 'partner',
        senderName: json['sender_name'] as String? ?? '另一半',
        message: json['message'] as String? ?? '请马上回复我！急事！',
        createdAt: json['created_at'] != null
            ? DateTime.parse(json['created_at'] as String)
            : DateTime.now(),
        isIncoming: isIncoming,
        location: json['lat'] != null && json['lng'] != null
            ? GeoPoint(
                (json['lat'] as num).toDouble(),
                (json['lng'] as num).toDouble(),
              )
            : null,
        ackedAt: json['acked_at'] != null
            ? DateTime.parse(json['acked_at'] as String)
            : null,
      );
}

class CoupleSession {
  const CoupleSession({
    required this.coupleId,
    required this.myUserId,
    required this.partnerUserId,
    required this.myNickname,
    required this.partnerNickname,
    required this.status,
    required this.safetyFingerprint,
    required this.isDemoMode,
    this.inviteCode,
    this.shareLocation = true,
    this.sharePhoneReport = true,
    this.shareAutoReport = true,
    this.mapEngine = MapEngineType.amap,
  });

  final String coupleId;
  final String myUserId;
  final String partnerUserId;
  final String myNickname;
  final String partnerNickname;
  final PairingStatus status;
  final String safetyFingerprint;
  final bool isDemoMode;
  final String? inviteCode;
  final bool shareLocation;
  final bool sharePhoneReport;
  final bool shareAutoReport;
  final MapEngineType mapEngine;

  CoupleSession copyWith({
    String? coupleId,
    String? myUserId,
    String? partnerUserId,
    String? myNickname,
    String? partnerNickname,
    PairingStatus? status,
    String? safetyFingerprint,
    bool? isDemoMode,
    String? inviteCode,
    bool? shareLocation,
    bool? sharePhoneReport,
    bool? shareAutoReport,
    MapEngineType? mapEngine,
  }) {
    return CoupleSession(
      coupleId: coupleId ?? this.coupleId,
      myUserId: myUserId ?? this.myUserId,
      partnerUserId: partnerUserId ?? this.partnerUserId,
      myNickname: myNickname ?? this.myNickname,
      partnerNickname: partnerNickname ?? this.partnerNickname,
      status: status ?? this.status,
      safetyFingerprint: safetyFingerprint ?? this.safetyFingerprint,
      isDemoMode: isDemoMode ?? this.isDemoMode,
      inviteCode: inviteCode ?? this.inviteCode,
      shareLocation: shareLocation ?? this.shareLocation,
      sharePhoneReport: sharePhoneReport ?? this.sharePhoneReport,
      shareAutoReport: shareAutoReport ?? this.shareAutoReport,
      mapEngine: mapEngine ?? this.mapEngine,
    );
  }
}
