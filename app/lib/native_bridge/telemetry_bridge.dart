import 'dart:async';

import 'package:flutter/services.dart';

import '../core/models/lv_models.dart';

/// Snapshot returned by native Android (Kotlin) / iOS (Swift) telemetry modules.
class NativeDeviceTelemetry {
  const NativeDeviceTelemetry({
    required this.deviceModel,
    required this.batteryPct,
    required this.isCharging,
    required this.networkKind,
    required this.wifiSsid,
    required this.screenTimeMinutes,
    required this.unlockCount,
    required this.isMockLocationDetected,
    required this.hasUsageStatsPermission,
    required this.hasLocationAlwaysPermission,
    required this.appUsages,
    this.lat,
    this.lng,
    this.speedKmh = 0,
    this.networkIntervals = const [],
    this.isWalkingWithPhone = false,
    this.lastUnlockAt,
  });

  final String deviceModel;
  final int batteryPct;
  final bool isCharging;
  final NetworkKind networkKind;
  final String? wifiSsid;
  final int screenTimeMinutes;
  final int unlockCount;
  final bool isMockLocationDetected;
  final bool hasUsageStatsPermission;
  final bool hasLocationAlwaysPermission;
  final List<AppUsageEntry> appUsages;
  final double? lat;
  final double? lng;
  final double speedKmh;
  final List<NetworkInterval> networkIntervals;
  final bool isWalkingWithPhone;
  final DateTime? lastUnlockAt;

  factory NativeDeviceTelemetry.fromMap(Map<String, dynamic> map) {
    final rawApps = (map['app_usages'] as List?) ?? const [];
    final rawIntervals = (map['network_intervals'] as List?) ?? const [];
    final parsedIntervals = <NetworkInterval>[];
    for (final entry in rawIntervals) {
      if (entry is Map) {
        try {
          parsedIntervals.add(
            NetworkInterval.fromJson(Map<String, dynamic>.from(entry)),
          );
        } catch (_) {
          // Ignore malformed interval item safely.
        }
      }
    }

    DateTime? parsedLastUnlock;
    final rawLastUnlock = map['last_unlock_at'];
    if (rawLastUnlock is String && rawLastUnlock.isNotEmpty) {
      parsedLastUnlock = DateTime.tryParse(rawLastUnlock);
    } else if (rawLastUnlock is num && rawLastUnlock > 0) {
      parsedLastUnlock =
          DateTime.fromMillisecondsSinceEpoch(rawLastUnlock.toInt());
    }

    final rawBgLocation = map['has_background_location_permission'];
    final hasLocationAlways = rawBgLocation is bool
        ? rawBgLocation
        : (map['has_location_permission'] as bool? ?? false);

    return NativeDeviceTelemetry(
      deviceModel: map['device_model'] as String? ?? 'Unknown Device',
      batteryPct: (map['battery_pct'] as num?)?.toInt() ?? 100,
      isCharging: map['is_charging'] as bool? ?? false,
      networkKind: NetworkKindX.fromName(map['network_type'] as String?),
      wifiSsid: map['wifi_ssid'] as String?,
      screenTimeMinutes: (map['screen_time_minutes'] as num?)?.toInt() ?? 0,
      unlockCount: (map['unlock_count'] as num?)?.toInt() ?? 0,
      isMockLocationDetected: map['is_mock'] as bool? ?? false,
      hasUsageStatsPermission: map['has_usage_permission'] as bool? ?? false,
      hasLocationAlwaysPermission: hasLocationAlways,
      appUsages: rawApps
          .whereType<Map>()
          .map((e) => AppUsageEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      lat: (map['lat'] as num?)?.toDouble(),
      lng: (map['lng'] as num?)?.toDouble(),
      speedKmh: (map['speed_kmh'] as num?)?.toDouble() ?? 0,
      networkIntervals: parsedIntervals,
      isWalkingWithPhone: map['is_walking_with_phone'] == true,
      lastUnlockAt: parsedLastUnlock,
    );
  }
}

/// Bridge to Android Kotlin ForegroundService / UsageStatsManager /
/// Home Screen Widget / EmergencyAlertActivity and iOS Swift CoreLocation /
/// NWPathMonitor / CMMotionActivity.
class TelemetryBridge {
  TelemetryBridge({this.enablePlatformChannels = true});

  final bool enablePlatformChannels;

  static const MethodChannel _methodChannel =
      MethodChannel('top.lvleme/telemetry');
  static const EventChannel _eventChannel =
      EventChannel('top.lvleme/telemetry_events');
  static const MethodChannel _emergencyChannel =
      MethodChannel('top.lvleme/emergency');

  Stream<Map<String, dynamic>>? _cachedStream;

  Stream<Map<String, dynamic>> get telemetryEvents {
    if (!enablePlatformChannels) {
      return const Stream.empty();
    }
    _cachedStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => Map<String, dynamic>.from(event as Map))
        .handleError((_) {});
    return _cachedStream!;
  }

  /// Dedicated stream surfacing deep-link `invite_code` payloads pushed via
  /// `top.lvleme/telemetry_events` (while keeping them in [telemetryEvents]).
  Stream<String> get inviteCodeStream => telemetryEvents
      .map((event) => event['invite_code'])
      .where((raw) => raw is String && raw.trim().isNotEmpty)
      .map((raw) => (raw as String).trim());

  Future<bool> startBackgroundGuard({
    LocationPowerMode powerMode = LocationPowerMode.adaptive,
  }) async {
    if (!enablePlatformChannels) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>('startGuard', {
        'power_profile': powerMode.name,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Updates the native background location sampling profile (`adaptive`,
  /// `powerSaver`, `highAccuracy`) on Android ForegroundService & iOS CoreLocation.
  Future<bool> setLocationPowerMode(LocationPowerMode mode) async {
    if (!enablePlatformChannels) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>('setPowerProfile', {
        'power_profile': mode.name,
      });
      return ok ?? true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> stopBackgroundGuard() async {
    if (!enablePlatformChannels) return;
    try {
      await _methodChannel.invokeMethod<void>('stopGuard');
    } on MissingPluginException {
      // Headless / test mode.
    } on PlatformException {
      // Ignore.
    }
  }

  /// Fetches live telemetry snapshot including `network_intervals` and
  /// `is_walking_with_phone`.
  Future<NativeDeviceTelemetry?> fetchDeviceTelemetry() async {
    if (!enablePlatformChannels) return null;
    try {
      final raw = await _methodChannel
          .invokeMapMethod<String, dynamic>('getDeviceTelemetry');
      if (raw == null) return null;
      return NativeDeviceTelemetry.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Queries live OS permission status with exact keys:
  /// `fineLocation`, `backgroundLocation`, `notifications`, `phoneState`,
  /// `usageStats`, `batteryOptimizationIgnored`.
  Future<Map<String, bool>> getPermissionStatus() async {
    final fallback = const PermissionHealthSnapshot().toMap();
    if (!enablePlatformChannels) return fallback;
    try {
      final raw = await _methodChannel
          .invokeMapMethod<String, dynamic>('getPermissionStatus');
      if (raw == null) return fallback;
      return PermissionHealthSnapshot.fromMap(raw).toMap();
    } on MissingPluginException {
      return fallback;
    } on PlatformException {
      return fallback;
    }
  }

  /// Returns a structured [PermissionHealthSnapshot], or `null` when platform
  /// channels are disabled or unsupported (e.g. headless tests / desktop).
  Future<PermissionHealthSnapshot?> fetchPermissionHealth() async {
    if (!enablePlatformChannels) return null;
    try {
      final raw = await _methodChannel
          .invokeMapMethod<String, dynamic>('getPermissionStatus');
      if (raw == null) return null;
      return PermissionHealthSnapshot.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Pushes the latest decrypted partner status to the Android 4x2 Home Screen
  /// Widget (and iOS shared UserDefaults stub).
  Future<bool> updateHomeWidget({
    required String partnerName,
    required String distanceText,
    required String placeName,
    required int batteryPct,
    required bool isCharging,
    required String statusText,
    required String updatedTime,
  }) async {
    if (!enablePlatformChannels) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>('updateHomeWidget', {
        'partnerName': partnerName,
        'distanceText': distanceText,
        'placeName': placeName,
        'batteryPct': batteryPct,
        'isCharging': isCharging,
        'statusText': statusText,
        'updatedTime': updatedTime,
      });
      return ok ?? true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Clears cached partner data from the native Home Screen Widget /
  /// UserDefaults snapshot and resets it to the unpaired placeholder state.
  Future<bool> clearHomeWidget() async {
    if (!enablePlatformChannels) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>('clearHomeWidget');
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Consumes and returns any initial 6-char couple invite code launched via
  /// `lvleme://pair?code=XXXXXX`, or `null` if no deep-link invite is pending.
  Future<String?> getInitialInviteCode() async {
    if (!enablePlatformChannels) return null;
    try {
      final raw =
          await _methodChannel.invokeMethod<String>('getInitialInviteCode');
      final trimmed = raw?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Requests a single OS runtime permission (`fineLocation`,
  /// `backgroundLocation`, `notifications`, `phoneState`, or
  /// `activityRecognition`) and resolves with the real grant outcome.
  Future<bool> requestSinglePermission(String permission) async {
    if (!enablePlatformChannels) return false;
    try {
      final granted = await _methodChannel.invokeMethod<bool>(
        'requestSinglePermission',
        {'permission': permission},
      );
      return granted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Checks whether the OS currently permits full-screen emergency alarm
  /// intents (Android 14+ `USE_FULL_SCREEN_INTENT`; `true` on older Android/iOS).
  Future<bool> canUseFullScreenIntent() async {
    if (!enablePlatformChannels) return true;
    try {
      final ok =
          await _methodChannel.invokeMethod<bool>('canUseFullScreenIntent');
      return ok ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  /// Opens Android 14+ full-screen intent permission settings (no-op returning
  /// `false` on unsupported platforms).
  Future<bool> openFullScreenIntentSettings() async {
    if (!enablePlatformChannels) return false;
    try {
      final ok = await _methodChannel
          .invokeMethod<bool>('openFullScreenIntentSettings');
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> requestCorePermissions() async {
    if (!enablePlatformChannels) return;
    try {
      await _methodChannel.invokeMethod<void>('requestPermissions');
    } catch (_) {}
  }

  /// Requests Android 10+ `ACCESS_BACKGROUND_LOCATION` (two-step flow) or iOS Always Location.
  Future<bool> requestBackgroundLocationPermission() async {
    if (!enablePlatformChannels) return false;
    try {
      final ok =
          await _methodChannel.invokeMethod<bool>('requestBackgroundLocation');
      return ok ?? true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> openUsageStatsSettings() async {
    if (!enablePlatformChannels) return;
    try {
      await _methodChannel.invokeMethod<void>('openUsageStatsSettings');
    } catch (_) {}
  }

  Future<void> openBatteryOptimizationSettings() async {
    if (!enablePlatformChannels) return;
    try {
      await _methodChannel
          .invokeMethod<void>('openBatteryOptimizationSettings');
    } catch (_) {}
  }

  /// Launches Android full-screen silent-bypass alarm Activity or iOS urgent alert.
  Future<void> triggerNativeEmergencyAlarm({
    required String senderName,
    required String message,
  }) async {
    if (!enablePlatformChannels) return;
    try {
      await _emergencyChannel.invokeMethod<void>('triggerAlarm', {
        'sender_name': senderName,
        'message': message,
      });
    } catch (_) {}
  }

  Future<void> stopNativeEmergencyAlarm() async {
    if (!enablePlatformChannels) return;
    try {
      await _emergencyChannel.invokeMethod<void>('stopAlarm');
    } catch (_) {}
  }

  /// Displays a local OS notification banner after decrypting an E2EE event on-device.
  Future<void> showLocalNotification({
    required String title,
    required String body,
  }) async {
    if (!enablePlatformChannels) return;
    try {
      await _methodChannel.invokeMethod<void>('showNotification', {
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }
}
