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
    if (triggerWindow.isNegative ||
        (!config.waterEnabled && !config.bedtimeEnabled)) {
      return const [];
    }

    final displayPartner =
        partnerNickname.trim().isEmpty ? '另一半' : partnerNickname.trim();
    final triggered = <CareReminderTrigger>[];

    if (config.waterEnabled) {
      for (final (hour, minute) in waterSlots) {
        final matched = _matchSlotWindow(now, hour: hour, minute: minute);
        if (matched != null) {
          final slotDayKey = _dayKey(matched);
          final hh = hour.toString().padLeft(2, '0');
          final mm = minute.toString().padLeft(2, '0');
          final slotKey = '$slotDayKey:water:$hh:$mm';
          if (!firedSlotKeys.contains(slotKey)) {
            triggered.add(
              CareReminderTrigger(
                slotKey: slotKey,
                title: '喝水关怀 · 绿了么',
                body: isSoloMode
                    ? '忙了一会儿啦，记得起身喝杯温水补充能量哦'
                    : '记得喝杯温水哦，也可以顺手提醒 $displayPartner 补补水',
                stickerId: 'drink_water',
              ),
            );
          }
        }
      }
    }

    if (config.bedtimeEnabled) {
      final bedtimeHour = config.bedtimeHour.clamp(0, 23);
      final bedtimeMinute = config.bedtimeMinute.clamp(0, 59);
      final matchedScheduled = _matchSlotWindow(
        now,
        hour: bedtimeHour,
        minute: bedtimeMinute,
      );

      if (matchedScheduled != null) {
        final slotDayKey = _dayKey(matchedScheduled);
        final hh = bedtimeHour.toString().padLeft(2, '0');
        final mm = bedtimeMinute.toString().padLeft(2, '0');
        final formatted = '$hh:$mm';
        final slotKey = '$slotDayKey:bedtime:$formatted';
        if (!firedSlotKeys.contains(slotKey)) {
          triggered.add(
            CareReminderTrigger(
              slotKey: slotKey,
              title: '晚安作息提醒 · 绿了么',
              body: isSoloMode
                  ? '已经到 $formatted 啦，放下手机早点休息吧'
                  : '已经到 $formatted 啦，和 $displayPartner 说声晚安早点安睡吧',
              stickerId: 'good_night',
            ),
          );
        }
      }
    }

    return triggered;
  }

  /// Retains only slot keys from today and calendar yesterday so local storage
  /// stays bounded deterministically across midnight, month/year rollovers, and
  /// DST transitions.
  Set<String> pruneFiredKeys(Set<String> keys, DateTime now) {
    if (keys.isEmpty) return <String>{};
    final today = _dayKey(now);
    final yesterday = _dayKey(_atTime(now, dayOffset: -1, hour: 0, minute: 0));
    return keys
        .where((k) => k.startsWith('$today:') || k.startsWith('$yesterday:'))
        .toSet();
  }

  DateTime? _matchSlotWindow(
    DateTime now, {
    required int hour,
    required int minute,
  }) {
    final todayScheduled = _atTime(now, dayOffset: 0, hour: hour, minute: minute);
    final diffToday = now.difference(todayScheduled);
    if (!diffToday.isNegative && diffToday <= triggerWindow) {
      return todayScheduled;
    }

    final yesterdayScheduled =
        _atTime(now, dayOffset: -1, hour: hour, minute: minute);
    final diffYesterday = now.difference(yesterdayScheduled);
    if (!diffYesterday.isNegative && diffYesterday <= triggerWindow) {
      return yesterdayScheduled;
    }
    return null;
  }

  static DateTime _atTime(
    DateTime ref, {
    required int dayOffset,
    required int hour,
    required int minute,
  }) {
    return ref.isUtc
        ? DateTime.utc(ref.year, ref.month, ref.day + dayOffset, hour, minute)
        : DateTime(ref.year, ref.month, ref.day + dayOffset, hour, minute);
  }

  static String _dayKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}
