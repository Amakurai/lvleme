import 'package:uuid/uuid.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';

/// Stateless/stateful snapshot fed into [AutoReportEngine] whenever native
/// sensors or simulated updates arrive.
class TelemetrySample {
  const TelemetrySample({
    required this.timestamp,
    required this.point,
    required this.speedKmh,
    required this.motionMode,
    required this.batteryPct,
    required this.isCharging,
    required this.networkKind,
    this.wifiSsid,
    this.isScreenOn = false,
    this.justUnlocked = false,
    this.isMockLocation = false,
    this.endedCallDurationSec,
    this.dailyScreenMinutes = 0,
    this.isWalkingWithPhone = false,
  });

  final DateTime timestamp;
  final GeoPoint point;
  final double speedKmh;
  final MotionMode motionMode;
  final int batteryPct;
  final bool isCharging;
  final NetworkKind networkKind;
  final String? wifiSsid;
  final bool isScreenOn;
  final bool justUnlocked;
  final bool isMockLocation;
  final int? endedCallDurationSec;
  final int dailyScreenMinutes;

  /// True when hardware step detector (e.g. >= 15 steps in 20s) detects active
  /// indoor/outdoor walking while the screen is on.
  final bool isWalkingWithPhone;
}

/// Generates automatic check-in events from raw device telemetry
/// with hysteresis and deduplication to avoid noisy spam.
class AutoReportEngine {
  AutoReportEngine({
    required this.senderId,
    required this.isMe,
    List<GeofencePlace> geofences = const [],
    this.useSelfPronoun = false,
  }) : _geofences = List.of(geofences);

  final String senderId;
  final bool isMe;

  /// When true (e.g. Solo personal diary mode), uses first-person `"我"`
  /// across ALL auto-report events. When false (paired couple mode), uses
  /// consistent partner-facing `"Ta"` phrasing across geofence, transit,
  /// battery, sleep, call, and screen-time reports so a timeline never mixes
  /// `"我"` and `"Ta"` for the same sender.
  final bool useSelfPronoun;
  final Uuid _uuid = const Uuid();
  List<GeofencePlace> _geofences;

  String? _currentGeofenceId;
  String? _currentGeofenceName;
  MotionMode? _lastMotionMode;
  bool? _lastCharging;
  bool _lowBatteryNotified = false;
  NetworkKind? _lastNetworkKind;
  String? _lastWifiSsid;
  int _lastScreenMilestoneHour = 0;
  String? _lastScreenMilestoneDayKey;
  DateTime? _lastWalkingPhoneAlertAt;
  DateTime? _lastMockAlertAt;
  DateTime? _lastInactivityAlertAt;

  void updateGeofences(List<GeofencePlace> geofences) {
    _geofences = List.of(geofences);
  }

  /// Resets daily-scoped milestone state (invoked automatically across local
  /// midnight, and callable manually when switching days or modes).
  void resetDailyState() {
    _lastScreenMilestoneHour = 0;
    _lastScreenMilestoneDayKey = null;
  }

  /// Clears all stateful tracking and throttle windows (e.g. on unpairing).
  void reset() {
    _currentGeofenceId = null;
    _currentGeofenceName = null;
    _lastMotionMode = null;
    _lastCharging = null;
    _lowBatteryNotified = false;
    _lastNetworkKind = null;
    _lastWifiSsid = null;
    _lastScreenMilestoneHour = 0;
    _lastScreenMilestoneDayKey = null;
    _lastWalkingPhoneAlertAt = null;
    _lastMockAlertAt = null;
    _lastInactivityAlertAt = null;
  }

  /// Checks whether the partner has had no heartbeat or unlock activity for
  /// more than [threshold] (default 12h) during daytime hours (08:00 - 23:00).
  ///
  /// Throttled to at most once every 6 hours to avoid notification fatigue.
  TimelineItem? checkPartnerInactivity({
    required String partnerUserId,
    required String partnerNickname,
    required DateTime? lastActivityAt,
    DateTime? now,
    Duration threshold = const Duration(hours: 12),
  }) {
    if (lastActivityAt == null || lastActivityAt.millisecondsSinceEpoch <= 0) {
      return null;
    }
    final current = now ?? DateTime.now();
    if (!_isDaytime(current)) return null;

    final inactiveFor = current.difference(lastActivityAt);
    if (inactiveFor < threshold) return null;

    if (_lastInactivityAlertAt != null &&
        current.difference(_lastInactivityAlertAt!) <
            const Duration(hours: 6)) {
      return null;
    }

    _lastInactivityAlertAt = current;
    final hours = inactiveFor.inHours;
    return TimelineItem(
      id: _uuid.v4(),
      senderId: partnerUserId,
      isMe: false,
      kind: TimelineKind.highlightCard,
      reportType: AutoReportType.inactivityAlert,
      text: '$partnerNickname 已超过 $hours 小时未解锁手机或更新动态，记得关心一下 Ta 哦',
      subLabel: '长时间未活跃提醒',
      timestamp: current,
      linkedTabIndex: 3,
      metadata: {
        'inactive_hours': hours,
        'last_activity_at': lastActivityAt.toIso8601String(),
      },
    );
  }

  /// Processes a new [TelemetrySample] and returns zero or more auto-report items.
  List<TimelineItem> processSample(TelemetrySample sample) {
    final events = <TimelineItem>[];

    // 1. Geofence arrival / departure with 20% exit hysteresis
    GeofencePlace? insideFence;
    for (final fence in _geofences) {
      final dist = CoordConverter.haversineMeters(sample.point, fence.center);
      final threshold = fence.id == _currentGeofenceId
          ? fence.radiusMeters * 1.2
          : fence.radiusMeters;
      if (dist <= threshold) {
        insideFence = fence;
        break;
      }
    }

    if (insideFence != null && insideFence.id != _currentGeofenceId) {
      if (_currentGeofenceId != null && _currentGeofenceName != null) {
        final leftPlaceName = _currentGeofenceName!;
        events.add(_make(
          type: AutoReportType.leftPlace,
          kind: TimelineKind.autoReport,
          text: useSelfPronoun
              ? '我离开了 $leftPlaceName'
              : 'Ta 离开了 $leftPlaceName',
          ts: sample.timestamp,
          linkedPlace: leftPlaceName,
          linkedTabIndex: 2,
        ));
      }
      _currentGeofenceId = insideFence.id;
      _currentGeofenceName = insideFence.name;
      events.add(_make(
        type: AutoReportType.arrivedPlace,
        kind: TimelineKind.autoReport,
        text: useSelfPronoun
            ? '我到了 ${insideFence.name}'
            : 'Ta 到达了 ${insideFence.name}',
        ts: sample.timestamp,
        linkedPlace: insideFence.name,
        linkedTabIndex: 2,
      ));
    } else if (insideFence == null && _currentGeofenceId != null) {
      final leftName = _currentGeofenceName ?? '地点';
      _currentGeofenceId = null;
      _currentGeofenceName = null;
      events.add(_make(
        type: AutoReportType.leftPlace,
        kind: TimelineKind.autoReport,
        text: useSelfPronoun ? '我离开了 $leftName' : 'Ta 离开了 $leftName',
        ts: sample.timestamp,
        linkedPlace: leftName,
        linkedTabIndex: 2,
      ));
    }

    // 2. Boarding / Exiting vehicle detection
    if (_lastMotionMode != null && _lastMotionMode != sample.motionMode) {
      if (_lastMotionMode == MotionMode.driving &&
          (sample.motionMode == MotionMode.walking ||
              sample.motionMode == MotionMode.still)) {
        events.add(_make(
          type: AutoReportType.exitedVehicle,
          kind: TimelineKind.autoReport,
          text: useSelfPronoun ? '我下车了' : 'Ta 下车了',
          ts: sample.timestamp,
          linkedTabIndex: 2,
        ));
      } else if (sample.motionMode == MotionMode.driving &&
          sample.speedKmh >= 20) {
        events.add(_make(
          type: AutoReportType.boardedVehicle,
          kind: TimelineKind.autoReport,
          text: useSelfPronoun ? '我上车出发了' : 'Ta 上车出发了',
          ts: sample.timestamp,
          linkedTabIndex: 2,
        ));
      }
    }
    _lastMotionMode = sample.motionMode;

    // 3. Charging start / end with battery %
    if (_lastCharging != null && _lastCharging != sample.isCharging) {
      if (sample.isCharging) {
        events.add(_make(
          type: AutoReportType.chargingStarted,
          kind: TimelineKind.autoReport,
          text: '手机开始充电 ${sample.batteryPct}%',
          ts: sample.timestamp,
          linkedTabIndex: 3,
        ));
      } else {
        events.add(_make(
          type: AutoReportType.chargingEnded,
          kind: TimelineKind.autoReport,
          text: '手机结束充电 ${sample.batteryPct}%',
          ts: sample.timestamp,
          linkedTabIndex: 3,
        ));
      }
    }
    _lastCharging = sample.isCharging;

    // 3b. Low battery alert with hysteresis (trigger <= 15% unplugged,
    //     reset once charging or >= 25% to avoid noisy repeats).
    if (sample.isCharging || sample.batteryPct >= 25) {
      _lowBatteryNotified = false;
    } else if (!sample.isCharging &&
        sample.batteryPct > 0 &&
        sample.batteryPct <= 15 &&
        !_lowBatteryNotified) {
      _lowBatteryNotified = true;
      events.add(_make(
        type: AutoReportType.lowBattery,
        kind: TimelineKind.highlightCard,
        text: useSelfPronoun
            ? '我手机电量仅剩 ${sample.batteryPct}%，记得及时充电哦'
            : 'Ta 手机电量仅剩 ${sample.batteryPct}%，记得提醒充电哦',
        ts: sample.timestamp,
        subLabel: '低电量关心提醒',
        linkedTabIndex: 3,
      ));
    }

    // 4. Wi-Fi / Mobile network switches
    if (_lastNetworkKind != null) {
      if (sample.networkKind == NetworkKind.wifi &&
          (sample.wifiSsid?.isNotEmpty ?? false) &&
          (sample.wifiSsid != _lastWifiSsid ||
              _lastNetworkKind != NetworkKind.wifi)) {
        events.add(_make(
          type: AutoReportType.wifiConnected,
          kind: TimelineKind.autoReport,
          text: '连接了 Wi-Fi：${sample.wifiSsid}',
          ts: sample.timestamp,
          linkedTabIndex: 3,
        ));
      } else if (sample.networkKind != NetworkKind.wifi &&
          _lastNetworkKind == NetworkKind.wifi &&
          sample.networkKind != NetworkKind.offline) {
        events.add(_make(
          type: AutoReportType.mobileNetwork,
          kind: TimelineKind.autoReport,
          text: '切换到了${sample.networkKind.label}',
          ts: sample.timestamp,
          linkedTabIndex: 3,
        ));
      }
    }
    _lastNetworkKind = sample.networkKind;
    _lastWifiSsid = sample.wifiSsid;

    // 5. Late-night unlock detection (23:30 - 05:00)
    if (sample.justUnlocked && _isLateNight(sample.timestamp)) {
      events.add(_make(
        type: AutoReportType.lateNightUnlock,
        kind: TimelineKind.highlightCard,
        text: useSelfPronoun
            ? '我还没入睡，刚刚解锁了手机'
            : 'Ta 还没入睡，刚刚解锁了手机',
        ts: sample.timestamp,
        subLabel: '深夜作息提醒',
        linkedTabIndex: 3,
      ));
    }

    // 6. Walking while using phone — supports both GPS speed & hardware step detector
    //    (throttled to once per 30 min)
    if ((sample.isWalkingWithPhone ||
            sample.motionMode == MotionMode.walking) &&
        sample.isScreenOn) {
      final canEmit = _lastWalkingPhoneAlertAt == null ||
          sample.timestamp.difference(_lastWalkingPhoneAlertAt!) >=
              const Duration(minutes: 30);
      if (canEmit) {
        _lastWalkingPhoneAlertAt = sample.timestamp;
        events.add(_make(
          type: AutoReportType.walkingUsingPhone,
          kind: TimelineKind.autoReport,
          text: useSelfPronoun
              ? '我正在边走边玩手机，记得注意看路哦'
              : 'Ta 正在边走边玩手机，提醒注意看路哦',
          ts: sample.timestamp,
          linkedTabIndex: 0,
        ));
      }
    }

    // 7. Call ended duration
    if ((sample.endedCallDurationSec ?? 0) >= 5) {
      final dur = _formatCallDuration(sample.endedCallDurationSec!);
      events.add(_make(
        type: AutoReportType.callEnded,
        kind: TimelineKind.highlightCard,
        text: useSelfPronoun ? '我结束了接打电话 $dur' : 'Ta 结束了接打电话 $dur',
        ts: sample.timestamp,
        subLabel: '通话状态记录',
        linkedTabIndex: 3,
      ));
    }

    // 8. Screen time milestone (every 2 hours starting at 4h; resets across local midnight)
    final sampleDayKey = _localDayKey(sample.timestamp);
    if (_lastScreenMilestoneDayKey != null &&
        _lastScreenMilestoneDayKey != sampleDayKey) {
      resetDailyState();
    }
    _lastScreenMilestoneDayKey = sampleDayKey;

    final hours = sample.dailyScreenMinutes ~/ 60;
    final milestoneHour = (hours ~/ 2) * 2;
    if (milestoneHour >= 4 && milestoneHour > _lastScreenMilestoneHour) {
      _lastScreenMilestoneHour = milestoneHour;
      events.add(_make(
        type: AutoReportType.screenTimeMilestone,
        kind: TimelineKind.autoReport,
        text: useSelfPronoun
            ? '我今天手机屏幕已使用满 $milestoneHour 小时'
            : 'Ta 今天手机屏幕已使用满 $milestoneHour 小时',
        ts: sample.timestamp,
        linkedTabIndex: 3,
      ));
    }

    // 9. Sensitive record: mock location detection (throttled to 10 min)
    if (sample.isMockLocation) {
      final canEmit = _lastMockAlertAt == null ||
          sample.timestamp.difference(_lastMockAlertAt!) >=
              const Duration(minutes: 10);
      if (canEmit) {
        _lastMockAlertAt = sample.timestamp;
        events.add(_make(
          type: AutoReportType.sensitiveAlert,
          kind: TimelineKind.highlightCard,
          text: '敏感记录：检测到系统疑似开启模拟定位',
          ts: sample.timestamp,
          subLabel: '定位异常提示',
          linkedTabIndex: 3,
        ));
      }
    }

    return events;
  }

  bool _isLateNight(DateTime ts) {
    final local = ts.isUtc ? ts.toLocal() : ts;
    final mins = local.hour * 60 + local.minute;
    return mins >= 23 * 60 + 30 || mins < 5 * 60;
  }

  bool _isDaytime(DateTime ts) {
    final local = ts.isUtc ? ts.toLocal() : ts;
    return local.hour >= 8 && local.hour < 23;
  }

  static String _localDayKey(DateTime ts) {
    final local = ts.isUtc ? ts.toLocal() : ts;
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  String _formatCallDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m == 0) return '$s秒';
    return '$m分${s.toString().padLeft(2, '0')}秒';
  }

  TimelineItem _make({
    required AutoReportType type,
    required TimelineKind kind,
    required String text,
    required DateTime ts,
    String? subLabel,
    String? linkedPlace,
    int? linkedTabIndex,
  }) {
    return TimelineItem(
      id: _uuid.v4(),
      senderId: senderId,
      isMe: isMe,
      kind: kind,
      reportType: type,
      text: text,
      subLabel: subLabel,
      timestamp: ts,
      linkedPlace: linkedPlace,
      linkedTabIndex: linkedTabIndex,
    );
  }
}
