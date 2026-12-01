import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/state/care_reminder_scheduler.dart';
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

    test('resets screen time milestone automatically across local midnight', () {
      final engine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        useSelfPronoun: true,
      );

      // Day 1: reaches 4h and 6h milestones
      final day1At4h = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 29, 15, 0),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 80,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 245,
        ),
      );
      expect(
        day1At4h.any(
          (e) =>
              e.reportType == AutoReportType.screenTimeMilestone &&
              e.text.contains('4 小时'),
        ),
        isTrue,
      );

      final day1At6h = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 29, 21, 0),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 60,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 370,
        ),
      );
      expect(
        day1At6h.any(
          (e) =>
              e.reportType == AutoReportType.screenTimeMilestone &&
              e.text.contains('6 小时'),
        ),
        isTrue,
      );

      // Still Day 1 at 6h30m -> must NOT duplicate
      final day1Dup = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 29, 22, 0),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 55,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 390,
        ),
      );
      expect(
        day1Dup.any((e) => e.reportType == AutoReportType.screenTimeMilestone),
        isFalse,
      );

      // Day 2 after midnight -> 4h milestone must trigger again (even if jumped to 5h)
      final day2At5h = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 30, 14, 0),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 75,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 305,
        ),
      );
      expect(
        day2At5h.any(
          (e) =>
              e.reportType == AutoReportType.screenTimeMilestone &&
              e.text.contains('4 小时'),
        ),
        isTrue,
      );

      // Day 2 later reaches 8h
      final day2At8h = engine.processSample(
        TelemetrySample(
          timestamp: DateTime(2026, 11, 30, 22, 30),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 40,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 485,
        ),
      );
      expect(
        day2At8h.any(
          (e) =>
              e.reportType == AutoReportType.screenTimeMilestone &&
              e.text.contains('8 小时'),
        ),
        isTrue,
      );
    });

    test(
        'maintains uniform pronouns in paired mode (Ta) vs solo mode (我) across all report types',
        () {
      // Paired mode: sender is me (`isMe: true`), partner-facing (`useSelfPronoun: false`)
      final pairedEngine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        geofences: const [homeFence],
        useSelfPronoun: false,
      );
      final t0 = DateTime(2026, 11, 29, 0, 30);

      final p1 = pairedEngine.processSample(
        TelemetrySample(
          timestamp: t0,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 12,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          wifiSsid: 'HomeWiFi',
          isScreenOn: true,
          justUnlocked: true,
          isWalkingWithPhone: true,
          endedCallDurationSec: 40,
          dailyScreenMinutes: 250,
        ),
      );
      final p2 = pairedEngine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 10)),
          point: farAway,
          speedKmh: 35,
          motionMode: MotionMode.driving,
          batteryPct: 50,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );
      final p3 = pairedEngine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 25)),
          point: farAway,
          speedKmh: 3,
          motionMode: MotionMode.walking,
          batteryPct: 48,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );

      final allPaired = [...p1, ...p2, ...p3];
      expect(
        allPaired.any((e) => e.text == 'Ta 到达了 家'),
        isTrue,
      );
      expect(
        allPaired.any((e) => e.text == 'Ta 离开了 家'),
        isTrue,
      );
      expect(allPaired.any((e) => e.text == 'Ta 上车出发了'), isTrue);
      expect(allPaired.any((e) => e.text == 'Ta 下车了'), isTrue);
      expect(allPaired.any((e) => e.text.startsWith('Ta 手机电量仅剩 12%')), isTrue);
      expect(allPaired.any((e) => e.text.startsWith('我')), isFalse);

      // Solo mode (`useSelfPronoun: true`): EVERY pronoun event uses "我"
      final soloEngine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        geofences: const [homeFence],
        useSelfPronoun: true,
      );
      final s1 = soloEngine.processSample(
        TelemetrySample(
          timestamp: t0,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 12,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          isScreenOn: true,
          justUnlocked: true,
          isWalkingWithPhone: true,
          endedCallDurationSec: 40,
          dailyScreenMinutes: 250,
        ),
      );
      final s2 = soloEngine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 10)),
          point: farAway,
          speedKmh: 35,
          motionMode: MotionMode.driving,
          batteryPct: 50,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );
      final s3 = soloEngine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 25)),
          point: farAway,
          speedKmh: 3,
          motionMode: MotionMode.walking,
          batteryPct: 48,
          isCharging: false,
          networkKind: NetworkKind.mobile5g,
        ),
      );

      final allSolo = [...s1, ...s2, ...s3];
      expect(allSolo.any((e) => e.text == '我到了 家'), isTrue);
      expect(allSolo.any((e) => e.text == '我离开了 家'), isTrue);
      expect(allSolo.any((e) => e.text == '我上车出发了'), isTrue);
      expect(allSolo.any((e) => e.text == '我下车了'), isTrue);
      expect(allSolo.any((e) => e.text.startsWith('我手机电量仅剩 12%')), isTrue);
      expect(allSolo.any((e) => e.text.startsWith('Ta ')), isFalse);
    });

    test('resetDailyState and reset clear stateful history cleanly', () {
      final engine = AutoReportEngine(
        senderId: 'me',
        isMe: true,
        geofences: const [homeFence],
        useSelfPronoun: true,
      );
      final t0 = DateTime(2026, 11, 29, 15, 0);

      final first = engine.processSample(
        TelemetrySample(
          timestamp: t0,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 14,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 240,
        ),
      );
      expect(first.any((e) => e.reportType == AutoReportType.arrivedPlace), isTrue);
      expect(
        first.any((e) => e.reportType == AutoReportType.screenTimeMilestone),
        isTrue,
      );

      // resetDailyState only clears daily milestone, keeping geofence state
      engine.resetDailyState();
      final afterDailyReset = engine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 5)),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 13,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 245,
        ),
      );
      expect(
        afterDailyReset.any((e) => e.reportType == AutoReportType.arrivedPlace),
        isFalse,
      );
      expect(
        afterDailyReset
            .any((e) => e.reportType == AutoReportType.screenTimeMilestone),
        isTrue,
      );

      // Full reset clears geofence & low-battery state (e.g. unpair wipe)
      engine.reset();
      final afterFullReset = engine.processSample(
        TelemetrySample(
          timestamp: t0.add(const Duration(minutes: 10)),
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 12,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          dailyScreenMinutes: 250,
        ),
      );
      expect(
        afterFullReset.any((e) => e.reportType == AutoReportType.arrivedPlace),
        isTrue,
      );
      expect(
        afterFullReset.any((e) => e.reportType == AutoReportType.lowBattery),
        isTrue,
      );
    });

    test(
        'converts UTC timestamps to local timezone before checking late-night and daytime windows',
        () {
      final engine = AutoReportEngine(senderId: 'partner', isMe: false);

      // Local 00:30 converted to UTC (e.g. 16:30Z in UTC+8) MUST trigger lateNightUnlock
      final utcLateNight = DateTime(2026, 11, 29, 0, 30).toUtc();
      expect(utcLateNight.isUtc, isTrue);
      final lateEvents = engine.processSample(
        TelemetrySample(
          timestamp: utcLateNight,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 60,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          justUnlocked: true,
        ),
      );
      expect(
        lateEvents.any((e) => e.reportType == AutoReportType.lateNightUnlock),
        isTrue,
      );

      // Local 23:35 converted to UTC MUST trigger lateNightUnlock
      final utcBeforeMidnight = DateTime(2026, 11, 29, 23, 35).toUtc();
      final beforeMidnightEvents = engine.processSample(
        TelemetrySample(
          timestamp: utcBeforeMidnight,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 55,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          justUnlocked: true,
        ),
      );
      expect(
        beforeMidnightEvents
            .any((e) => e.reportType == AutoReportType.lateNightUnlock),
        isTrue,
      );

      // Local 10:00 converted to UTC (e.g. 02:00Z in UTC+8) MUST NOT trigger
      // lateNightUnlock, AND MUST count as daytime for checkPartnerInactivity.
      final utcDaytime = DateTime(2026, 11, 30, 10, 0).toUtc();
      expect(utcDaytime.isUtc, isTrue);
      final dayEvents = engine.processSample(
        TelemetrySample(
          timestamp: utcDaytime,
          point: homeCenter,
          speedKmh: 0,
          motionMode: MotionMode.still,
          batteryPct: 80,
          isCharging: false,
          networkKind: NetworkKind.wifi,
          justUnlocked: true,
        ),
      );
      expect(
        dayEvents.any((e) => e.reportType == AutoReportType.lateNightUnlock),
        isFalse,
      );

      final daytimeAlert = engine.checkPartnerInactivity(
        partnerUserId: 'partner',
        partnerNickname: '牛油果',
        lastActivityAt: utcDaytime.subtract(const Duration(hours: 14)),
        now: utcDaytime,
      );
      expect(daytimeAlert, isNotNull);
      expect(daytimeAlert!.reportType, equals(AutoReportType.inactivityAlert));

      // Local 02:00 converted to UTC (e.g. 18:00Z in UTC+8) MUST be treated as
      // nighttime and suppress checkPartnerInactivity.
      final utcNighttime = DateTime(2026, 12, 1, 2, 0).toUtc();
      expect(
        engine.checkPartnerInactivity(
          partnerUserId: 'partner',
          partnerNickname: '牛油果',
          lastActivityAt: utcNighttime.subtract(const Duration(hours: 14)),
          now: utcNighttime,
        ),
        isNull,
      );
    });
  });

  group('CareReminderScheduler boundary determinism', () {
    const scheduler = CareReminderScheduler();

    test('respects disabled toggles, exact window edges, and year-end midnight crossover',
        () {
      // Both disabled -> never fires
      expect(
        scheduler.evaluate(
          config: const CareReminderConfig(
            waterEnabled: false,
            bedtimeEnabled: false,
          ),
          now: DateTime(2026, 12, 31, 10, 30),
          firedSlotKeys: const {},
        ),
        isEmpty,
      );

      const bedtimeCfg = CareReminderConfig(
        waterEnabled: false,
        bedtimeEnabled: true,
        bedtimeHour: 23,
        bedtimeMinute: 45,
      );

      // 1 second before scheduled -> suppressed
      expect(
        scheduler.evaluate(
          config: bedtimeCfg,
          now: DateTime(2026, 12, 31, 23, 44, 59),
          firedSlotKeys: const {},
        ),
        isEmpty,
      );

      // Crosses year-end midnight (2027-01-01 00:30 == exact +45m window end) -> fires once
      final nyFire = scheduler.evaluate(
        config: bedtimeCfg,
        now: DateTime(2027, 1, 1, 0, 30),
        firedSlotKeys: const {},
        partnerNickname: '   ',
      );
      expect(nyFire.length, equals(1));
      expect(nyFire.first.slotKey, equals('2026-12-31:bedtime:23:45'));
      expect(nyFire.first.body, contains('另一半'));

      // 1 second past +45m window -> suppressed
      expect(
        scheduler.evaluate(
          config: bedtimeCfg,
          now: DateTime(2027, 1, 1, 0, 30, 1),
          firedSlotKeys: const {},
        ),
        isEmpty,
      );

      // UTC DateTime evaluates deterministically without local timezone shift
      final utcFire = scheduler.evaluate(
        config: bedtimeCfg,
        now: DateTime.utc(2027, 1, 1, 0, 10),
        firedSlotKeys: const {},
      );
      expect(utcFire.length, equals(1));
      expect(utcFire.first.slotKey, equals('2026-12-31:bedtime:23:45'));

      // pruneFiredKeys retains only today & calendar yesterday across year rollover
      final pruned = scheduler.pruneFiredKeys(
        {
          '2026-12-29:water:10:30',
          '2026-12-30:bedtime:23:45',
          '2026-12-31:bedtime:23:45',
          '2027-01-01:water:10:30',
          '2027-01-02:water:10:30',
        },
        DateTime(2027, 1, 1, 11, 0),
      );
      expect(
        pruned,
        equals({'2026-12-31:bedtime:23:45', '2027-01-01:water:10:30'}),
      );
    });
  });
}
