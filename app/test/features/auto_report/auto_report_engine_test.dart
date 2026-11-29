import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/features/auto_report/auto_report_engine.dart';

void main() {
  group('AutoReportEngine', () {
    const homeCenter = GeoPoint(30.6215, 104.0598);
    const farAway = GeoPoint(30.6548, 104.0785);
    const homeFence = GeofencePlace(
      id: 'home',
      name: '家',
      category: 'home',
      center: homeCenter,
      radiusMeters: 150,
    );

    test('emits geofence arrival, departure, vehicle exit, and charging events',
        () {
      final engine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        geofences: const [homeFence],
      );
      final base = DateTime(2026, 11, 29, 18, 0);

      // 1. Arrive home on Wi-Fi
      final e1 = engine.processSample(
        TelemetrySample(
          timestamp: base,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 20,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
        ),
      );
      expect(e1.any((e) => e.reportType == AutoReportType.arrivedPlace), isTrue);

      // 2. Start charging
      final e2 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 5)),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 22,
          isCharging: true,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
        ),
      );
      expect(
        e2.any((e) => e.reportType == AutoReportType.chargingStarted),
        isTrue,
      );

      // 3. Leave home driving on 5G
      final e3 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 30)),
          point: farAway,
          speedKmh: 35,
          motionMode: MotionMode.driving,
          batteryPct: 65,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );
      expect(e3.any((e) => e.reportType == AutoReportType.leftPlace), isTrue);
      expect(
        e3.any((e) => e.reportType == AutoReportType.chargingEnded),
        isTrue,
      );
      expect(
        e3.any((e) => e.reportType == AutoReportType.mobileNetwork),
        isTrue,
      );
      expect(
        e3.any((e) => e.reportType == AutoReportType.boardedVehicle),
        isTrue,
      );

      // 4. Exit vehicle -> walking
      final e4 = engine.processSample(
        TelemetrySample(
          timestamp: base.add(const Duration(minutes: 45)),
          point: farAway,
          speedKmh: 3.5,
          motionMode: MotionMode.walking,
          batteryPct: 62,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );
      expect(
        e4.any((e) => e.reportType == AutoReportType.exitedVehicle),
        isTrue,
      );
    });

    test('emits late-night unlock, call duration, milestone, and mock alert',
        () {
      final engine = AutoReportEngine(senderId: 'partner', isMe: false);
      final lateNight = DateTime(2026, 11, 29, 0, 56);

      final events = engine.processSample(
        TelemetrySample(
          timestamp: lateNight,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 50,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
          justUnlocked: true,
          endedCallDurationSec: 65,
          dailyScreenMinutes: 360,
          isMockLocation: true,
        ),
      );

      expect(
        events.any((e) => e.reportType == AutoReportType.lateNightUnlock),
        isTrue,
      );
      expect(
        events.any(
          (e) =>
              e.reportType == AutoReportType.callEnded &&
              e.text.contains('1分05秒'),
        ),
        isTrue,
      );
      expect(
        events.any((e) => e.reportType == AutoReportType.screenTimeMilestone),
        isTrue,
      );
      expect(
        events.any((e) => e.reportType == AutoReportType.sensitiveAlert),
        isTrue,
      );
    });

    test(
        'emits walking-with-phone via step detector even indoors and throttles for 30 min',
        () {
      final engine = AutoReportEngine(senderId: 'me', isMe: true);
      final t0 = DateTime(2026, 11, 29, 15, 0);

      // Hardware step detector fires while GPS speed is 0 / still + screen on
      final first = engine.processSample(
        TelemetrySample(
          timestamp: t0,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 80,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
          isScreenOn: true,
          isWalkingWithPhone: true,
        ),
      );
      expect(
        first.any((e) => e.reportType == AutoReportType.walkingUsingPhone),
        isTrue,
      );
      expect(
        first
            .firstWhere(
              (e) => e.reportType == AutoReportType.walkingUsingPhone,
            )
            .linkedTabIndex,
        equals(0),
      );

      // Within 30-minute throttle window -> suppressed
      final throttled = engine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 15)),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 79,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
          isScreenOn: true,
          isWalkingWithPhone: true,
        ),
      );
      expect(
        throttled.any((e) => e.reportType == AutoReportType.walkingUsingPhone),
        isFalse,
      );

      // After 30 minutes -> emits again
      final afterThrottle = engine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 31)),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 78,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'home999',
          isScreenOn: true,
          isWalkingWithPhone: true,
        ),
      );
      expect(
        afterThrottle
            .any((e) => e.reportType == AutoReportType.walkingUsingPhone),
        isTrue,
      );
    });

    test('checkPartnerInactivity enforces daytime window, 12h threshold, and 6h throttle',
        () {
      final engine = AutoReportEngine(senderId: 'me', isMe: true);

      // 1. Nighttime (03:00) -> suppressed even if inactive 15h
      final nightNow = DateTime(2026, 11, 29, 3, 0);
      expect(
        engine.checkPartnerInactivity(
          partnerUserId: 'partner',
          partnerNickname: '牛油果',
          lastActivityAt: nightNow.subtract(const Duration(hours: 15)),
          now: nightNow,
        ),
        isNull,
      );

      // 2. Daytime (14:00) but inactive only 11h -> suppressed
      final dayNow = DateTime(2026, 11, 29, 14, 0);
      expect(
        engine.checkPartnerInactivity(
          partnerUserId: 'partner',
          partnerNickname: '牛油果',
          lastActivityAt: dayNow.subtract(const Duration(hours: 11)),
          now: dayNow,
        ),
        isNull,
      );

      // 3. Daytime (14:00) and inactive 13h -> emits highlightCard linked to tab 3
      final alert = engine.checkPartnerInactivity(
        partnerUserId: 'partner',
        partnerNickname: '牛油果',
        lastActivityAt: dayNow.subtract(const Duration(hours: 13)),
        now: dayNow,
      );
      expect(alert, isNotNull);
      expect(alert!.reportType, equals(AutoReportType.inactivityAlert));
      expect(alert.kind, equals(TimelineKind.highlightCard));
      expect(alert.linkedTabIndex, equals(3));
      expect(alert.text, contains('13 小时'));

      // 4. Within 6h throttle -> suppressed
      expect(
        engine.checkPartnerInactivity(
          partnerUserId: 'partner',
          partnerNickname: '牛油果',
          lastActivityAt: dayNow.subtract(const Duration(hours: 13)),
          now: dayNow.add(const Duration(hours: 2)),
        ),
        isNull,
      );

      // 5. After 6h throttle (20:30, still daytime) -> emits again
      final secondAlert = engine.checkPartnerInactivity(
        partnerUserId: 'partner',
        partnerNickname: '牛油果',
        lastActivityAt: dayNow.subtract(const Duration(hours: 13)),
        now: dayNow.add(const Duration(hours: 6, minutes: 30)),
      );
      expect(secondAlert, isNotNull);
      expect(secondAlert!.reportType, equals(AutoReportType.inactivityAlert));
    });
  });
}
