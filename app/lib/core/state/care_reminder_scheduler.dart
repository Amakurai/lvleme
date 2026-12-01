import '../models/lv_models.dart';

/// A single triggered gentle care reminder ready to surface as a local OS
/// notification (and optional local timeline tip).
class CareReminderTrigger {
  const CareReminderTrigger({
    required this.slotKey,
    required this.title,
    required this.body,
    required this.stickerId,
  });

  final String slotKey;
  final String title;
  final String body;
  final String stickerId;
}

/// Evaluates local hydration and bedtime care schedules without background
/// spam or network dependencies.
class CareReminderScheduler {
  const CareReminderScheduler({
    this.triggerWindow = const Duration(minutes: 45),
  });

  /// Time window after a scheduled slot during which the reminder may fire
  /// once (accommodating OS timer jitter and app foreground resumes).
  final Duration triggerWindow;

  /// Curated daytime hydration checkpoints (hour, minute).
  static const List<(int, int)> waterSlots = [
    (10, 30),
    (14, 30),
    (17, 30),
    (20, 30),
  ];

  List<CareReminderTrigger> evaluate({
    required CareReminderConfig config,
    required DateTime now,
    required Set<String> firedSlotKeys,
    bool isSoloMode = false,
    String partnerNickname = '另一半',
  }) {
    final triggered = <CareReminderTrigger>[];
    final todayKey = _dayKey(now);

    if (config.waterEnabled) {
      for (final (hour, minute) in waterSlots) {
        final scheduled = DateTime(now.year, now.month, now.day, hour, minute);
        final diff = now.difference(scheduled);
        if (!diff.isNegative && diff <= triggerWindow) {
          final hh = hour.toString().padLeft(2, '0');
          final mm = minute.toString().padLeft(2, '0');
          final slotKey = '$todayKey:water:$hh:$mm';
          if (!firedSlotKeys.contains(slotKey)) {
            triggered.add(
              CareReminderTrigger(
                slotKey: slotKey,
                title: '喝水关怀 · 绿了么',
                body: isSoloMode
                    ? '忙了一会儿啦，记得起身喝杯温水补充能量哦'
                    : '记得喝杯温水哦，也可以顺手提醒 $partnerNickname 补补水',
                stickerId: 'drink_water',
              ),
            );
          }
        }
      }
    }

    if (config.bedtimeEnabled) {
      final todayScheduled = DateTime(
        now.year,
        now.month,
        now.day,
        config.bedtimeHour,
        config.bedtimeMinute,
      );
      final yesterdayScheduled =
          todayScheduled.subtract(const Duration(days: 1));

      DateTime? matchedScheduled;
      final diffToday = now.difference(todayScheduled);
      final diffYesterday = now.difference(yesterdayScheduled);
      if (!diffToday.isNegative && diffToday <= triggerWindow) {
        matchedScheduled = todayScheduled;
      } else if (!diffYesterday.isNegative && diffYesterday <= triggerWindow) {
        matchedScheduled = yesterdayScheduled;
      }

      if (matchedScheduled != null) {
        final slotDayKey = _dayKey(matchedScheduled);
        final slotKey = '$slotDayKey:bedtime:${config.formattedBedtime}';
        if (!firedSlotKeys.contains(slotKey)) {
          triggered.add(
            CareReminderTrigger(
              slotKey: slotKey,
              title: '晚安作息提醒 · 绿了么',
              body: isSoloMode
                  ? '已经到 ${config.formattedBedtime} 啦，放下手机早点休息吧'
                  : '已经到 ${config.formattedBedtime} 啦，和 $partnerNickname 说声晚安早点安睡吧',
              stickerId: 'good_night',
            ),
          );
        }
      }
    }

    return triggered;
  }

  /// Retains only slot keys from today and yesterday so local storage never grows.
  Set<String> pruneFiredKeys(Set<String> keys, DateTime now) {
    final today = _dayKey(now);
    final yesterday = _dayKey(now.subtract(const Duration(days: 1)));
    return keys
        .where((k) => k.startsWith('$today:') || k.startsWith('$yesterday:'))
        .toSet();
  }

  static String _dayKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}
