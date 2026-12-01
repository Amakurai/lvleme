import '../geo/coord_converter.dart';
import '../geo/stay_clusterer.dart';
import '../models/lv_models.dart';

/// Default fallback WGS-84 coordinate used only as an initial map camera center
/// before real GPS telemetry arrives (never transmitted as a real location).
const GeoPoint kFallbackDefaultCenter = GeoPoint(30.6574, 104.0658);

/// Formats [dt] into a canonical local calendar day key (`YYYY-MM-DD`).
///
/// Always normalizes UTC timestamps via [DateTime.toLocal] so regions such as
/// UTC+8 never drift across midnight boundaries.
String formatLocalDayKey(DateTime dt) {
  final local = dt.toLocal();
  return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

/// Scripted partner telemetry & auto-report step used in Demo Mode simulation.
class DemoPartnerSimulationStep {
  const DemoPartnerSimulationStep({
    required this.point,
    required this.speedKmh,
    required this.motionMode,
    required this.placeName,
    required this.wifiSsid,
    required this.networkKind,
    required this.batteryPct,
    required this.isCharging,
    required this.eventText,
    required this.reportType,
    required this.kind,
    this.linkedPlace,
    required this.linkedTabIndex,
  });

  final GeoPoint point;
  final double speedKmh;
  final MotionMode motionMode;
  final String placeName;
  final String? wifiSsid;
  final NetworkKind networkKind;
  final int batteryPct;
  final bool isCharging;
  final String eventText;
  final AutoReportType reportType;
  final TimelineKind kind;
  final String? linkedPlace;
  final int linkedTabIndex;
}

/// Curated 4-step Chengdu showcase loop used by `simulatePartnerNextEvent`.
const List<DemoPartnerSimulationStep> kDemoPartnerSimulationSteps = [
  DemoPartnerSimulationStep(
    point: GeoPoint(30.6312, 104.0672),
    speedKmh: 4.5,
    motionMode: MotionMode.walking,
    placeName: '武侯区广和二街南站公园',
    wifiSsid: 'sweet_cafe',
    networkKind: NetworkKind.wifi,
    batteryPct: 88,
    isCharging: false,
    eventText: 'Ta 到达了 广和二街南站公园',
    reportType: AutoReportType.arrivedPlace,
    kind: TimelineKind.autoReport,
    linkedPlace: '武侯区广和二街南站公园',
    linkedTabIndex: 2,
  ),
  DemoPartnerSimulationStep(
    point: GeoPoint(30.6425, 104.0724),
    speedKmh: 34.0,
    motionMode: MotionMode.driving,
    placeName: '二环高架 · 正在乘车移动',
    wifiSsid: null,
    networkKind: NetworkKind.mobile5g,
    batteryPct: 84,
    isCharging: true,
    eventText: '手机开始充电 84% · 切换到了 5G 流量',
    reportType: AutoReportType.chargingStarted,
    kind: TimelineKind.autoReport,
    linkedPlace: null,
    linkedTabIndex: 3,
  ),
  DemoPartnerSimulationStep(
    point: GeoPoint(30.6548, 104.0785),
    speedKmh: 0.0,
    motionMode: MotionMode.still,
    placeName: '春熙路 · 财富中心',
    wifiSsid: 'Office_5G',
    networkKind: NetworkKind.wifi,
    batteryPct: 94,
    isCharging: false,
    eventText: 'Ta 结束了接打电话 1分05秒',
    reportType: AutoReportType.callEnded,
    kind: TimelineKind.highlightCard,
    linkedPlace: null,
    linkedTabIndex: 3,
  ),
  DemoPartnerSimulationStep(
    point: GeoPoint(30.6562, 104.0698),
    speedKmh: 3.8,
    motionMode: MotionMode.walking,
    placeName: '天府广场西侧步道',
    wifiSsid: null,
    networkKind: NetworkKind.mobile5g,
    batteryPct: 79,
    isCharging: false,
    eventText: 'Ta 还没入睡，刚刚解锁了手机',
    reportType: AutoReportType.lateNightUnlock,
    kind: TimelineKind.highlightCard,
    linkedPlace: null,
    linkedTabIndex: 3,
  ),
];

/// Immutable seed bundle for Demo Mode showcase state.
///
/// Strictly isolated from Solo Mode and live Supabase Cloud Mode so zero fake
/// Chengdu fixtures ever bleed into real user sessions.
class DemoShowcaseFixture {
  const DemoShowcaseFixture({
    required this.session,
    required this.myState,
    required this.partnerState,
    required this.timeline,
    required this.geofences,
    required this.partnerDailyReports,
    required this.myDailyReports,
    required this.selectedDayKey,
  });

  final CoupleSession session;
  final PartnerLiveState myState;
  final PartnerLiveState partnerState;
  final List<TimelineItem> timeline;
  final List<GeofencePlace> geofences;
  final Map<String, DailyPhoneReport> partnerDailyReports;
  final Map<String, DailyPhoneReport> myDailyReports;
  final String selectedDayKey;
}

/// Builds the complete 7-day Chengdu showcase fixture for Demo Mode only.
DemoShowcaseFixture buildDemoShowcaseFixture({
  required DateTime now,
  required String todayKey,
}) {
  final localNow = now.toLocal();
  final dayStart = DateTime(localNow.year, localNow.month, localNow.day);
  final yesterday = dayStart.subtract(const Duration(days: 1));
  final twoDaysAgo = dayStart.subtract(const Duration(days: 2));

  const myLoc = GeoPoint(30.6290, 104.0650);
  const partnerLoc = GeoPoint(30.6312, 104.0672);

  const geofences = [
    GeofencePlace(
      id: 'home',
      name: '家 · 鲁能星城外滩',
      category: 'home',
      center: GeoPoint(30.6215, 104.0598),
      radiusMeters: 180,
    ),
    GeofencePlace(
      id: 'company',
      name: '公司 · 财富中心',
      category: 'company',
      center: GeoPoint(30.6548, 104.0785),
      radiusMeters: 200,
    ),
    GeofencePlace(
      id: 'park',
      name: '南站公园',
      category: 'park',
      center: GeoPoint(30.6312, 104.0672),
      radiusMeters: 160,
    ),
  ];

  // Partner's rich trajectories
  final todayTrack = <TrackPoint>[
    TrackPoint(
      point: const GeoPoint(30.6215, 104.0598),
      timestamp: dayStart.add(const Duration(hours: 8, minutes: 10)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6216, 104.0599),
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 5)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6320, 104.0660),
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 22)),
      speedKmh: 28,
      placeName: '科华南路',
    ),
    TrackPoint(
      point: const GeoPoint(30.6445, 104.0732),
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 38)),
      speedKmh: 31,
      placeName: '人民南路三段',
    ),
    TrackPoint(
      point: const GeoPoint(30.6548, 104.0785),
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 52)),
      placeName: '公司 · 财富中心',
    ),
    TrackPoint(
      point: const GeoPoint(30.6549, 104.0786),
      timestamp: dayStart.add(const Duration(hours: 12, minutes: 15)),
      placeName: '公司 · 财富中心',
    ),
    TrackPoint(
      point: const GeoPoint(30.6435, 104.0720),
      timestamp: dayStart.add(const Duration(hours: 12, minutes: 42)),
      speedKmh: 18,
      placeName: '锦江大道',
    ),
    TrackPoint(
      point: const GeoPoint(30.6312, 104.0672),
      timestamp: dayStart.add(const Duration(hours: 13, minutes: 10)),
      placeName: '武侯区广和二街南站公园',
    ),
    TrackPoint(
      point: const GeoPoint(30.6313, 104.0673),
      timestamp: dayStart.add(const Duration(hours: 14, minutes: 15)),
      placeName: '武侯区广和二街南站公园',
    ),
  ];

  final yesterdayTrack = <TrackPoint>[
    TrackPoint(
      point: const GeoPoint(30.6215, 104.0598),
      timestamp: yesterday.add(const Duration(hours: 9, minutes: 0)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6216, 104.0599),
      timestamp: yesterday.add(const Duration(hours: 10, minutes: 30)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6574, 104.0658),
      timestamp: yesterday.add(const Duration(hours: 11, minutes: 15)),
      speedKmh: 22,
      placeName: '天府广场',
    ),
    TrackPoint(
      point: const GeoPoint(30.6575, 104.0659),
      timestamp: yesterday.add(const Duration(hours: 15, minutes: 20)),
      placeName: '天府广场商圈',
    ),
  ];

  final twoDaysAgoTrack = <TrackPoint>[
    TrackPoint(
      point: const GeoPoint(30.6215, 104.0598),
      timestamp: twoDaysAgo.add(const Duration(hours: 10, minutes: 0)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6217, 104.0597),
      timestamp: twoDaysAgo.add(const Duration(hours: 14, minutes: 10)),
      placeName: '家 · 鲁能星城外滩',
    ),
  ];

  // My own distinct trajectories so "Ta / 我" toggle showcases real dual tracks
  final myTodayTrack = <TrackPoint>[
    TrackPoint(
      point: const GeoPoint(30.6215, 104.0598),
      timestamp: dayStart.add(const Duration(hours: 8, minutes: 0)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6216, 104.0599),
      timestamp: dayStart.add(const Duration(hours: 8, minutes: 40)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.5902, 104.0641),
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 12)),
      speedKmh: 36,
      placeName: '交子大道金融城',
    ),
    TrackPoint(
      point: const GeoPoint(30.5904, 104.0643),
      timestamp: dayStart.add(const Duration(hours: 12, minutes: 25)),
      placeName: '金融城双子塔工作室',
    ),
    TrackPoint(
      point: const GeoPoint(30.6140, 104.0648),
      timestamp: dayStart.add(const Duration(hours: 12, minutes: 52)),
      speedKmh: 24,
      placeName: '天府大道北段',
    ),
    TrackPoint(
      point: myLoc,
      timestamp: dayStart.add(const Duration(hours: 13, minutes: 8)),
      speedKmh: 3.2,
      placeName: '武侯区广和一街步道',
    ),
    TrackPoint(
      point: const GeoPoint(30.6291, 104.0651),
      timestamp: dayStart.add(const Duration(hours: 13, minutes: 48)),
      placeName: '武侯区广和一街步道',
    ),
  ];

  final myYesterdayTrack = <TrackPoint>[
    TrackPoint(
      point: const GeoPoint(30.6215, 104.0598),
      timestamp: yesterday.add(const Duration(hours: 9, minutes: 30)),
      placeName: '家 · 鲁能星城外滩',
    ),
    TrackPoint(
      point: const GeoPoint(30.6382, 104.0412),
      timestamp: yesterday.add(const Duration(hours: 14, minutes: 10)),
      speedKmh: 16,
      placeName: '玉林西路手冲咖啡馆',
    ),
    TrackPoint(
      point: const GeoPoint(30.6383, 104.0413),
      timestamp: yesterday.add(const Duration(hours: 16, minutes: 40)),
      placeName: '玉林西路手冲咖啡馆',
    ),
  ];

  final todayReport = DailyPhoneReport(
    dayKey: todayKey,
    screenTimeMinutes: 525, // 8h 45m
    unlockCount: 24,
    lastUnlockAt: localNow.subtract(const Duration(minutes: 18)),
    appOpenCount: 38,
    sensitiveCount: 2,
    sensitiveEvents: const [
      '11:04 定位信号短暂离线 3 分钟（地下车库）',
      '13:20 切换网络：WiFi:Office_5G → 5G 流量',
    ],
    networkIntervals: [
      NetworkInterval(
        label: 'WiFi:home999',
        startTime: dayStart,
        endTime: dayStart.add(const Duration(hours: 9, minutes: 5)),
        isWifi: true,
      ),
      NetworkInterval(
        label: '5G 移动网络',
        startTime: dayStart.add(const Duration(hours: 9, minutes: 5)),
        endTime: dayStart.add(const Duration(hours: 9, minutes: 52)),
        isWifi: false,
      ),
      NetworkInterval(
        label: 'WiFi:Office_5G',
        startTime: dayStart.add(const Duration(hours: 9, minutes: 52)),
        endTime: dayStart.add(const Duration(hours: 12, minutes: 15)),
        isWifi: true,
      ),
      NetworkInterval(
        label: 'WiFi:sweet_cafe',
        startTime: dayStart.add(const Duration(hours: 13, minutes: 10)),
        endTime: localNow,
        isWifi: true,
      ),
    ],
    appUsages: const [
      AppUsageEntry(
        packageName: 'com.tencent.mm',
        appName: '微信',
        durationMinutes: 148,
        openCount: 42,
      ),
      AppUsageEntry(
        packageName: 'tv.danmaku.bili',
        appName: '哔哩哔哩',
        durationMinutes: 96,
        openCount: 11,
        isVideoOrSocial: true,
      ),
      AppUsageEntry(
        packageName: 'com.ss.android.ugc.aweme',
        appName: '抖音',
        durationMinutes: 82,
        openCount: 15,
        isVideoOrSocial: true,
      ),
      AppUsageEntry(
        packageName: 'top.lvleme.lvleme',
        appName: '绿了么',
        durationMinutes: 35,
        openCount: 19,
      ),
    ],
    trackPoints: todayTrack,
  );

  final yesterdayReport = DailyPhoneReport(
    dayKey: formatLocalDayKey(yesterday),
    screenTimeMinutes: 410,
    unlockCount: 19,
    lastUnlockAt: yesterday.add(const Duration(hours: 23, minutes: 42)),
    appOpenCount: 29,
    sensitiveCount: 0,
    sensitiveEvents: const [],
    networkIntervals: [
      NetworkInterval(
        label: 'WiFi:home999',
        startTime: yesterday,
        endTime: yesterday.add(const Duration(hours: 10, minutes: 30)),
        isWifi: true,
      ),
      NetworkInterval(
        label: '5G 移动网络',
        startTime: yesterday.add(const Duration(hours: 10, minutes: 30)),
        endTime: yesterday.add(const Duration(hours: 16, minutes: 0)),
        isWifi: false,
      ),
    ],
    appUsages: const [
      AppUsageEntry(
        packageName: 'com.tencent.mm',
        appName: '微信',
        durationMinutes: 112,
        openCount: 31,
      ),
      AppUsageEntry(
        packageName: 'tv.danmaku.bili',
        appName: '哔哩哔哩',
        durationMinutes: 64,
        openCount: 7,
        isVideoOrSocial: true,
      ),
    ],
    trackPoints: yesterdayTrack,
  );

  final twoDaysAgoReport = DailyPhoneReport(
    dayKey: formatLocalDayKey(twoDaysAgo),
    screenTimeMinutes: 365,
    unlockCount: 14,
    lastUnlockAt: twoDaysAgo.add(const Duration(hours: 22, minutes: 50)),
    appOpenCount: 21,
    sensitiveCount: 0,
    sensitiveEvents: const [],
    networkIntervals: [
      NetworkInterval(
        label: 'WiFi:home999',
        startTime: twoDaysAgo,
        endTime: twoDaysAgo.add(const Duration(hours: 23, minutes: 59)),
        isWifi: true,
      ),
    ],
    appUsages: const [
      AppUsageEntry(
        packageName: 'com.ss.android.ugc.aweme',
        appName: '抖音',
        durationMinutes: 74,
        openCount: 12,
        isVideoOrSocial: true,
      ),
    ],
    trackPoints: twoDaysAgoTrack,
  );

  final myTodayReport = DailyPhoneReport(
    dayKey: todayKey,
    screenTimeMinutes: 312, // 5h 12m
    unlockCount: 16,
    lastUnlockAt: localNow.subtract(const Duration(minutes: 4)),
    appOpenCount: 26,
    sensitiveCount: 0,
    sensitiveEvents: const [],
    networkIntervals: [
      NetworkInterval(
        label: 'WiFi:home999',
        startTime: dayStart,
        endTime: dayStart.add(const Duration(hours: 8, minutes: 40)),
        isWifi: true,
      ),
      NetworkInterval(
        label: '5G 移动网络',
        startTime: dayStart.add(const Duration(hours: 8, minutes: 40)),
        endTime: dayStart.add(const Duration(hours: 9, minutes: 12)),
        isWifi: false,
      ),
      NetworkInterval(
        label: 'WiFi:Studio_5G',
        startTime: dayStart.add(const Duration(hours: 9, minutes: 12)),
        endTime: dayStart.add(const Duration(hours: 12, minutes: 25)),
        isWifi: true,
      ),
      NetworkInterval(
        label: '5G 移动网络',
        startTime: dayStart.add(const Duration(hours: 12, minutes: 25)),
        endTime: localNow,
        isWifi: false,
      ),
    ],
    appUsages: const [
      AppUsageEntry(
        packageName: 'com.tencent.mm',
        appName: '微信',
        durationMinutes: 98,
        openCount: 28,
      ),
      AppUsageEntry(
        packageName: 'top.lvleme.lvleme',
        appName: '绿了么',
        durationMinutes: 42,
        openCount: 22,
      ),
      AppUsageEntry(
        packageName: 'tv.danmaku.bili',
        appName: '哔哩哔哩',
        durationMinutes: 54,
        openCount: 6,
        isVideoOrSocial: true,
      ),
    ],
    trackPoints: myTodayTrack,
  );

  final myYesterdayReport = DailyPhoneReport(
    dayKey: formatLocalDayKey(yesterday),
    screenTimeMinutes: 284,
    unlockCount: 15,
    lastUnlockAt: yesterday.add(const Duration(hours: 22, minutes: 48)),
    appOpenCount: 22,
    sensitiveCount: 0,
    sensitiveEvents: const [],
    networkIntervals: [
      NetworkInterval(
        label: 'WiFi:home999',
        startTime: yesterday,
        endTime: yesterday.add(const Duration(hours: 13, minutes: 30)),
        isWifi: true,
      ),
      NetworkInterval(
        label: 'WiFi:Yulin_Coffee',
        startTime: yesterday.add(const Duration(hours: 14, minutes: 10)),
        endTime: yesterday.add(const Duration(hours: 16, minutes: 40)),
        isWifi: true,
      ),
    ],
    appUsages: const [
      AppUsageEntry(
        packageName: 'com.tencent.mm',
        appName: '微信',
        durationMinutes: 88,
        openCount: 24,
      ),
    ],
    trackPoints: myYesterdayTrack,
  );

  // Seed days -6..-3 so 7-day weekly insights & top frequent places are rich immediately
  DailyPhoneReport buildPastDemoReport({
    required DateTime day,
    required int screenTimeMinutes,
    required int unlockCount,
    required int lastUnlockHour,
    required int lastUnlockMin,
    required bool forPartner,
  }) {
    const homePt = GeoPoint(30.6215, 104.0598);
    final workPt = forPartner
        ? const GeoPoint(30.6548, 104.0785)
        : const GeoPoint(30.5904, 104.0643);
    final workLabel = forPartner ? '公司 · 财富中心' : '金融城双子塔工作室';
    final thirdPt = forPartner
        ? const GeoPoint(30.6312, 104.0672)
        : const GeoPoint(30.6382, 104.0412);
    final thirdLabel = forPartner ? '武侯区广和二街南站公园' : '玉林西路手冲咖啡馆';

    return DailyPhoneReport(
      dayKey: formatLocalDayKey(day),
      screenTimeMinutes: screenTimeMinutes,
      unlockCount: unlockCount,
      lastUnlockAt: day.add(
        Duration(hours: lastUnlockHour, minutes: lastUnlockMin),
      ),
      appOpenCount: unlockCount + 9,
      sensitiveCount: 0,
      sensitiveEvents: const [],
      networkIntervals: [
        NetworkInterval(
          label: 'WiFi:home999',
          startTime: day,
          endTime: day.add(const Duration(hours: 8, minutes: 45)),
          isWifi: true,
        ),
        NetworkInterval(
          label: forPartner ? 'WiFi:Office_5G' : 'WiFi:Studio_5G',
          startTime: day.add(const Duration(hours: 9, minutes: 30)),
          endTime: day.add(const Duration(hours: 18, minutes: 10)),
          isWifi: true,
        ),
      ],
      appUsages: const [
        AppUsageEntry(
          packageName: 'com.tencent.mm',
          appName: '微信',
          durationMinutes: 95,
          openCount: 24,
        ),
        AppUsageEntry(
          packageName: 'tv.danmaku.bili',
          appName: '哔哩哔哩',
          durationMinutes: 60,
          openCount: 8,
          isVideoOrSocial: true,
        ),
      ],
      trackPoints: [
        TrackPoint(
          point: homePt,
          timestamp: day.add(const Duration(hours: 7, minutes: 50)),
          placeName: '家 · 鲁能星城外滩',
        ),
        TrackPoint(
          point: const GeoPoint(30.6216, 104.0599),
          timestamp: day.add(const Duration(hours: 8, minutes: 45)),
          placeName: '家 · 鲁能星城外滩',
        ),
        TrackPoint(
          point: workPt,
          timestamp: day.add(const Duration(hours: 9, minutes: 30)),
          placeName: workLabel,
        ),
        TrackPoint(
          point: GeoPoint(workPt.lat + 0.0001, workPt.lng + 0.0001),
          timestamp: day.add(const Duration(hours: 17, minutes: 40)),
          placeName: workLabel,
        ),
        TrackPoint(
          point: thirdPt,
          timestamp: day.add(const Duration(hours: 18, minutes: 20)),
          placeName: thirdLabel,
        ),
        TrackPoint(
          point: GeoPoint(thirdPt.lat + 0.0001, thirdPt.lng + 0.0001),
          timestamp: day.add(const Duration(hours: 19, minutes: 15)),
          placeName: thirdLabel,
        ),
      ],
    );
  }

  const partnerPastSpecs = [
    (daysAgo: 6, screen: 342, unlocks: 16, h: 22, m: 45),
    (daysAgo: 5, screen: 438, unlocks: 21, h: 23, m: 18),
    (daysAgo: 4, screen: 386, unlocks: 18, h: 22, m: 55),
    (daysAgo: 3, screen: 468, unlocks: 22, h: 23, m: 35),
  ];
  const myPastSpecs = [
    (daysAgo: 6, screen: 268, unlocks: 13, h: 22, m: 30),
    (daysAgo: 5, screen: 324, unlocks: 17, h: 22, m: 50),
    (daysAgo: 4, screen: 295, unlocks: 14, h: 22, m: 40),
    (daysAgo: 3, screen: 348, unlocks: 18, h: 23, m: 05),
  ];

  final partnerReportsMap = <String, DailyPhoneReport>{
    for (final s in partnerPastSpecs)
      formatLocalDayKey(dayStart.subtract(Duration(days: s.daysAgo))):
          buildPastDemoReport(
        day: dayStart.subtract(Duration(days: s.daysAgo)),
        screenTimeMinutes: s.screen,
        unlockCount: s.unlocks,
        lastUnlockHour: s.h,
        lastUnlockMin: s.m,
        forPartner: true,
      ),
    formatLocalDayKey(twoDaysAgo): twoDaysAgoReport,
    formatLocalDayKey(yesterday): yesterdayReport,
    todayKey: todayReport,
  };

  final myReportsMap = <String, DailyPhoneReport>{
    for (final s in myPastSpecs)
      formatLocalDayKey(dayStart.subtract(Duration(days: s.daysAgo))):
          buildPastDemoReport(
        day: dayStart.subtract(Duration(days: s.daysAgo)),
        screenTimeMinutes: s.screen,
        unlockCount: s.unlocks,
        lastUnlockHour: s.h,
        lastUnlockMin: s.m,
        forPartner: false,
      ),
    formatLocalDayKey(twoDaysAgo): twoDaysAgoReport,
    formatLocalDayKey(yesterday): myYesterdayReport,
    todayKey: myTodayReport,
  };

  final initialTimeline = <TimelineItem>[
    TimelineItem(
      id: 'init-1',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.highlightCard,
      reportType: AutoReportType.lateNightUnlock,
      text: 'Ta 还没入睡，刚刚解锁了手机',
      subLabel: '深夜作息提醒',
      timestamp: dayStart.add(const Duration(hours: 0, minutes: 56)),
      linkedTabIndex: 3,
    ),
    TimelineItem(
      id: 'init-2',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.autoReport,
      reportType: AutoReportType.leftPlace,
      text: 'Ta 离开了 家 · 鲁能星城外滩',
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 5)),
      linkedPlace: '家 · 鲁能星城外滩',
      linkedTabIndex: 2,
    ),
    TimelineItem(
      id: 'init-3',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.autoReport,
      reportType: AutoReportType.wifiConnected,
      text: '连接了 Wi-Fi：Office_5G',
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 52)),
      linkedTabIndex: 3,
    ),
    TimelineItem(
      id: 'init-4',
      senderId: 'me_local',
      isMe: true,
      kind: TimelineKind.chat,
      text: '到公司啦？中午一起吃饭吗',
      stickerId: 'miss_you',
      timestamp: dayStart.add(const Duration(hours: 9, minutes: 55)),
    ),
    TimelineItem(
      id: 'init-5',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.highlightCard,
      reportType: AutoReportType.callEnded,
      text: 'Ta 结束了接打电话 1分05秒',
      subLabel: '通话状态记录',
      timestamp: dayStart.add(const Duration(hours: 11, minutes: 34)),
      linkedTabIndex: 3,
    ),
    TimelineItem(
      id: 'init-6',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.autoReport,
      reportType: AutoReportType.exitedVehicle,
      text: 'Ta 下车了 · 到达 武侯区广和二街南站公园',
      timestamp: dayStart.add(const Duration(hours: 13, minutes: 10)),
      linkedPlace: '武侯区广和二街南站公园',
      linkedTabIndex: 2,
    ),
    TimelineItem(
      id: 'init-7',
      senderId: 'partner_local',
      isMe: false,
      kind: TimelineKind.chat,
      text: '我到南站公园门口等你啦，快来！',
      timestamp: dayStart.add(const Duration(hours: 13, minutes: 12)),
    ),
  ];

  return DemoShowcaseFixture(
    session: CoupleSession(
      coupleId: 'demo-couple-lvleme-001',
      myUserId: 'me_local',
      partnerUserId: 'partner_local',
      myNickname: '我',
      partnerNickname: 'Doris',
      status: PairingStatus.active,
      safetyFingerprint: '842-917',
      isDemoMode: true,
      anniversaryDate: dayStart.subtract(const Duration(days: 107)),
    ),
    myState: PartnerLiveState(
      userId: 'me_local',
      nickname: '我',
      avatarEmoji: '🐻',
      avatarKey: 'avatar_bear',
      moodId: 'happy',
      point: myLoc,
      speedKmh: 3.2,
      motionMode: MotionMode.walking,
      batteryPct: 86,
      isCharging: false,
      networkKind: NetworkKind.mobile5g,
      wifiSsid: null,
      deviceModel: 'Android / Flutter',
      inApp: true,
      isMockLocation: false,
      placeName: '武侯区广和一街步道',
      updatedAt: localNow,
    ),
    partnerState: PartnerLiveState(
      userId: 'partner_local',
      nickname: 'Doris',
      avatarEmoji: '🥑',
      avatarKey: 'avatar_cat',
      moodId: 'missing',
      point: partnerLoc,
      speedKmh: 4.0,
      motionMode: MotionMode.walking,
      batteryPct: 94,
      isCharging: false,
      networkKind: NetworkKind.wifi,
      wifiSsid: 'sweet_cafe',
      deviceModel: 'iPhone 15 Pro',
      inApp: true,
      isMockLocation: false,
      placeName: '武侯区广和二街南站公园',
      updatedAt: localNow,
    ),
    timeline: initialTimeline,
    geofences: geofences,
    partnerDailyReports: partnerReportsMap,
    myDailyReports: myReportsMap,
    selectedDayKey: todayKey,
  );
}
