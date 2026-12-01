import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../geo/coord_converter.dart';
import '../geo/stay_clusterer.dart';
import '../models/lv_models.dart';
import 'demo_fixtures.dart';
import 'lv_app_controller.dart';

/// Semantic aliases matching Wave 2B UI documentation while remaining 100%
/// type-identical to the canonical model classes in `lv_models.dart` and
/// `stay_clusterer.dart`.
typedef WeeklyUsageDay = DailyTrendPoint;
typedef FrequentPlaceSummary = FrequentPlaceStat;
typedef TrackSegment = JourneySegment;

/// Pure calculation of the chronological last-7-days screen-time & unlock trend.
List<DailyTrendPoint> computeWeeklyTrend(
  Map<String, DailyPhoneReport> source, {
  DateTime? now,
}) {
  if (source.isEmpty) return const [];
  final keys = source.keys.toList()..sort();
  final recentKeys = keys.length > 7 ? keys.sublist(keys.length - 7) : keys;
  final todayKey = formatLocalDayKey(now ?? DateTime.now());
  return recentKeys.map((key) {
    final report = source[key]!;
    return DailyTrendPoint(
      dayKey: key,
      shortLabel: _formatTrendShortLabel(key, todayKey),
      screenTimeMinutes: report.screenTimeMinutes,
      unlockCount: report.unlockCount,
    );
  }).toList(growable: false);
}

/// Pure calculation of the top-3 frequently stayed places across available days.
List<FrequentPlaceStat> computeTopPlaces(
  Map<String, DailyPhoneReport> source, {
  List<GeofencePlace> geofences = const [],
  StayClusterer clusterer = const StayClusterer(),
}) {
  if (source.isEmpty) return const [];
  final totals = <String, _DerivedPlaceAccumulator>{};

  for (final report in source.values) {
    if (report.trackPoints.isEmpty) continue;
    final segments = clusterer.extractSegments(report.trackPoints);
    for (final seg in segments) {
      if (seg.type != JourneySegmentType.stay) continue;
      final label = seg.placeLabel.trim();
      if (label.isEmpty ||
          label == '未知地点' ||
          label == '停留点' ||
          label == '定位更新中') {
        continue;
      }
      final mins = math.max(1, seg.duration.inMinutes);
      final cat = _inferPlaceCategory(label, seg.startPoint, geofences);
      final existing = totals[label];
      if (existing == null) {
        totals[label] = _DerivedPlaceAccumulator(
          category: cat,
          totalMinutes: mins,
          visitCount: 1,
        );
      } else {
        existing.totalMinutes += mins;
        existing.visitCount += 1;
      }
    }
  }

  final stats = totals.entries
      .map(
        (e) => FrequentPlaceStat(
          placeLabel: e.key,
          category: e.value.category,
          totalMinutes: e.value.totalMinutes,
          visitCount: e.value.visitCount,
        ),
      )
      .toList()
    ..sort((a, b) {
      final byMins = b.totalMinutes.compareTo(a.totalMinutes);
      if (byMins != 0) return byMins;
      return b.visitCount.compareTo(a.visitCount);
    });

  return stats.take(3).toList(growable: false);
}

/// Pure calculation of the gentle sleep rhythm summary with strict `.toLocal()`
/// normalization on every timestamp so UTC server payloads never suffer an
/// 8-hour offset in China (UTC+8) or other non-UTC zones.
SleepRhythmSummary computeSleepRhythm({
  required Map<String, DailyPhoneReport> source,
  required List<TimelineItem> timeline,
  required String selectedDayKey,
  required bool isPartner,
}) {
  final keys = source.keys.toList()..sort();
  final todayKey = keys.isNotEmpty ? keys.last : selectedDayKey;
  final todayReport = source[todayKey];
  final yesterdayReport =
      keys.length >= 2 ? source[keys[keys.length - 2]] : null;

  DateTime? lastNightActive;
  bool isLateNight = false;

  final userLateEvents = timeline
      .where(
        (item) =>
            item.isMe == !isPartner &&
            item.reportType == AutoReportType.lateNightUnlock,
      )
      .toList()
    ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

  if (userLateEvents.isNotEmpty) {
    final latest = userLateEvents.first.timestamp.toLocal();
    if (latest.hour < 5 || latest.hour >= 23) {
      lastNightActive = latest;
      isLateNight = true;
    }
  }

  if (lastNightActive == null &&
      todayReport != null &&
      todayReport.lastUnlockAt.millisecondsSinceEpoch > 0) {
    final todayLastLocal = todayReport.lastUnlockAt.toLocal();
    if (todayLastLocal.hour < 5) {
      lastNightActive = todayLastLocal;
      isLateNight = true;
    }
  }
  if (lastNightActive == null &&
      yesterdayReport != null &&
      yesterdayReport.lastUnlockAt.millisecondsSinceEpoch > 0) {
    final yesterdayLastLocal = yesterdayReport.lastUnlockAt.toLocal();
    lastNightActive = yesterdayLastLocal;
    final h = yesterdayLastLocal.hour;
    final m = yesterdayLastLocal.minute;
    isLateNight = h < 5 || h > 23 || (h == 23 && m >= 30);
  }

  final morningCandidates = <DateTime>[];
  if (todayReport != null) {
    for (final tp in todayReport.trackPoints) {
      final local = tp.timestamp.toLocal();
      if (local.hour >= 5 && local.hour <= 13) {
        morningCandidates.add(local);
      }
    }
    for (final net in todayReport.networkIntervals) {
      final local = net.startTime.toLocal();
      if (local.hour >= 5 && local.hour <= 13) {
        morningCandidates.add(local);
      }
    }
    if (todayReport.lastUnlockAt.millisecondsSinceEpoch > 0) {
      final local = todayReport.lastUnlockAt.toLocal();
      if (local.hour >= 5 && local.hour <= 13) {
        morningCandidates.add(local);
      }
    }
  }
  for (final item in timeline) {
    final local = item.timestamp.toLocal();
    if (item.isMe == !isPartner &&
        formatLocalDayKey(local) == todayKey &&
        local.hour >= 5 &&
        local.hour <= 13) {
      morningCandidates.add(local);
    }
  }
  morningCandidates.sort((a, b) => a.compareTo(b));
  final morningFirst =
      morningCandidates.isNotEmpty ? morningCandidates.first : null;

  String fmt(DateTime dt) {
    final local = dt.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  final lastNightLabel =
      lastNightActive != null ? fmt(lastNightActive) : '暂无记录';
  final morningLabel = morningFirst != null ? fmt(morningFirst) : '暂无记录';

  final subject = isPartner ? 'Ta' : '你';
  final String qualityNote;
  if (lastNightActive == null && morningFirst == null) {
    qualityNote = '等待更多作息数据同步，保持规律睡眠哦';
  } else if (isLateNight && lastNightActive != null) {
    qualityNote = lastNightActive.hour < 5
        ? '昨晚 $lastNightLabel 仍在看手机，记得提醒$subject早点放下手机休息'
        : '昨晚 $lastNightLabel 才休息，有点晚哦，今晚争取早点入睡';
  } else if (lastNightActive != null) {
    qualityNote = '昨晚 $lastNightLabel 前已安睡，作息很规律，继续保持好状态';
  } else {
    qualityNote = '今天 $morningLabel 开启新的一天，元气满满';
  }

  return SleepRhythmSummary(
    lastNightActiveLabel: lastNightLabel,
    morningFirstUnlockLabel: morningLabel,
    isLateNight: isLateNight,
    sleepQualityNote: qualityNote,
  );
}

String _formatTrendShortLabel(String dayKey, String todayKey) {
  if (dayKey == todayKey) return '今天';
  final parsed = DateTime.tryParse(dayKey);
  if (parsed == null) {
    return dayKey.length >= 5 ? dayKey.substring(5) : dayKey;
  }
  const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return weekdays[(parsed.weekday - 1).clamp(0, 6)];
}

String _inferPlaceCategory(
  String label,
  GeoPoint point,
  List<GeofencePlace> geofences,
) {
  for (final gf in geofences) {
    if (gf.name == label ||
        CoordConverter.haversineMeters(point, gf.center) <=
            gf.radiusMeters + 60) {
      return gf.category;
    }
  }
  final lower = label.toLowerCase();
  if (label.contains('家') ||
      label.contains('小区') ||
      label.contains('星城') ||
      label.contains('公寓') ||
      label.contains('苑')) {
    return 'home';
  }
  if (label.contains('公司') ||
      label.contains('中心') ||
      label.contains('大厦') ||
      label.contains('工作室') ||
      label.contains('金融城') ||
      label.contains('科技')) {
    return 'company';
  }
  if (label.contains('学校') ||
      label.contains('大学') ||
      label.contains('学院') ||
      label.contains('图书馆')) {
    return 'school';
  }
  if (label.contains('公园') ||
      label.contains('广场') ||
      label.contains('步道') ||
      label.contains('绿道')) {
    return 'park';
  }
  if (label.contains('咖啡') ||
      label.contains('茶') ||
      lower.contains('cafe') ||
      label.contains('餐厅') ||
      label.contains('美食')) {
    return 'cafe';
  }
  return 'custom';
}

class _DerivedPlaceAccumulator {
  _DerivedPlaceAccumulator({
    required this.category,
    required this.totalMinutes,
    required this.visitCount,
  });

  final String category;
  int totalMinutes;
  int visitCount;
}

/// Memoized 7-day usage trend provider scoped strictly to the target partner's
/// daily reports map so live GPS ticks never recompute weekly charts.
final weeklyTrendProvider =
    Provider.family<List<DailyTrendPoint>, bool>((ref, isPartner) {
  final reports = ref.watch(
    lvAppProvider.select(
      (s) => isPartner ? s.partnerDailyReports : s.myDailyReports,
    ),
  );
  final clock = ref.watch(lvAppClockProvider);
  return computeWeeklyTrend(reports, now: clock());
});

/// Memoized Top-3 frequent places provider backed by [StayClusterer].
/// Recomputes ONLY when the target daily reports map or geofences change.
final topPlacesProvider =
    Provider.family<List<FrequentPlaceStat>, bool>((ref, isPartner) {
  final reports = ref.watch(
    lvAppProvider.select(
      (s) => isPartner ? s.partnerDailyReports : s.myDailyReports,
    ),
  );
  final geofences = ref.watch(lvAppProvider.select((s) => s.geofences));
  final clusterer = ref.watch(stayClustererProvider);
  return computeTopPlaces(
    reports,
    geofences: geofences,
    clusterer: clusterer,
  );
});

/// Memoized sleep rhythm provider with local-timezone normalization.
final sleepRhythmProvider =
    Provider.family<SleepRhythmSummary, bool>((ref, isPartner) {
  final reports = ref.watch(
    lvAppProvider.select(
      (s) => isPartner ? s.partnerDailyReports : s.myDailyReports,
    ),
  );
  final selectedDayKey = ref.watch(
    lvAppProvider.select((s) => s.selectedDayKey),
  );
  final timeline = ref.watch(lvAppProvider.select((s) => s.timeline));
  return computeSleepRhythm(
    source: reports,
    timeline: timeline,
    selectedDayKey: selectedDayKey,
    isPartner: isPartner,
  );
});

/// Memoized stay/move trajectory segments for a single `(isPartner, dayKey)`.
/// Avoids re-running [StayClusterer] when viewing other days or on unrelated
/// state mutations.
final dayTrackSegmentsProvider = Provider.family<List<JourneySegment>,
    ({bool isPartner, String dayKey})>((ref, params) {
  final trackPoints = ref.watch(
    lvAppProvider.select((s) {
      final source =
          params.isPartner ? s.partnerDailyReports : s.myDailyReports;
      return source[params.dayKey]?.trackPoints;
    }),
  );
  if (trackPoints == null || trackPoints.isEmpty) {
    return const [];
  }
  final clusterer = ref.watch(stayClustererProvider);
  return clusterer.extractSegments(trackPoints);
});

/// Memoized straight-line distance in meters between self and partner, or
/// `null` when in Solo mode or waiting for either partner's real GPS fix.
final partnerDistanceMetersProvider = Provider<double?>((ref) {
  final snap = ref.watch(
    lvAppProvider.select(
      (s) => (
        isSoloMode: s.session.isSoloMode,
        isDemoMode: s.session.isDemoMode,
        hasMyRealLocation: s.hasMyRealLocation,
        hasPartnerLocation: s.hasReceivedPartnerLocation,
        myPoint: s.myState.point,
        partnerPoint: s.partnerState.point,
      ),
    ),
  );
  if (snap.isSoloMode) return null;
  if (!snap.isDemoMode &&
      (!snap.hasMyRealLocation || !snap.hasPartnerLocation)) {
    return null;
  }
  return CoordConverter.haversineMeters(snap.myPoint, snap.partnerPoint);
});
