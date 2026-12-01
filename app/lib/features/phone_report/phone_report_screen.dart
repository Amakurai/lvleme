import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/stay_clusterer.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/permission_wizard_screen.dart';

/// Editorial Daily Phone Usage, Sleep Rhythm, 7-Day Trend Chart & Frequent
/// Places Dashboard with Partner/Self switching, mini-route preview stay cards,
/// animated screen-time donut, watermark metric tiles, color-coded network
/// timeline bar, and clean cloud empty states.
class PhoneReportScreen extends ConsumerStatefulWidget {
  const PhoneReportScreen({super.key});

  @override
  ConsumerState<PhoneReportScreen> createState() => _PhoneReportScreenState();
}

class _PhoneReportScreenState extends ConsumerState<PhoneReportScreen> {
  bool _viewingPartner = true;
  bool _chartShowUnlocks = false;
  int? _selectedTrendIndex;

  void _switchPerson(bool partner, LvAppState app) {
    if (_viewingPartner == partner) return;
    final targetDays = app.sortedDayKeysFor(partner: partner);
    if (!targetDays.contains(app.selectedDayKey) && targetDays.isNotEmpty) {
      ref.read(lvAppProvider.notifier).selectDayKey(targetDays.last);
    }
    setState(() {
      _viewingPartner = partner;
      _selectedTrendIndex = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    final clusterer = ref.watch(stayClustererProvider);
    final isSolo = app.session.isSoloMode;
    final hasPartner = app.session.hasPartner;
    final viewingPartner = hasPartner ? _viewingPartner : false;

    final activePerson = viewingPartner ? app.partnerState : app.myState;
    final activeDays = app.sortedDayKeysFor(partner: viewingPartner);
    final effectiveDayKey = activeDays.contains(app.selectedDayKey)
        ? app.selectedDayKey
        : activeDays.last;
    final now = DateTime.now();
    final todayKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final isToday = effectiveDayKey == todayKey;
    final dayWord = isToday ? '今天' : '当天';
    final shortDayWord = isToday ? '今日' : '当日';

    final report = app.reportFor(
      partner: viewingPartner,
      dayKey: effectiveDayKey,
    );
    final segments = clusterer.extractSegments(report.trackPoints);
    final stays =
        segments.where((s) => s.type == JourneySegmentType.stay).toList();
    final timeFmt = DateFormat('HH:mm');

    final sleepRhythm = app.sleepRhythmFor(partner: viewingPartner);
    final weeklyTrend = app.weeklyTrendFor(partner: viewingPartner);
    final topPlaces = app.topPlacesFor(partner: viewingPartner);

    final waitingForCloudReport = viewingPartner &&
        !app.session.isDemoMode &&
        !app.hasReceivedPartnerReport;

    final screenProgress = report.screenTimeMinutes <= 0
        ? 0.04
        : (report.screenTimeMinutes / (12 * 60)).clamp(0.08, 1.0);

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 16,
        title: Row(
          children: [
            LvAvatarView(
              imageBase64: activePerson.avatarImageB64,
              avatarKey: activePerson.avatarKey,
              size: 34,
              borderColor:
                  viewingPartner ? LvColors.limePrimary : LvColors.coral,
              borderWidth: 1.8,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                viewingPartner
                    ? '${app.partnerState.nickname} 的手机报告'
                    : '我的手机报告',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: LvColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: GestureDetector(
                onTap: activeDays.length > 1
                    ? () => _showDayPicker(
                          context,
                          days: activeDays,
                          selected: report.dayKey,
                          onSelect: (k) =>
                              ref.read(lvAppProvider.notifier).selectDayKey(k),
                        )
                    : null,
                child: LvPillBadge(
                  label: report.dayKey,
                  icon: activeDays.length > 1
                      ? Icons.calendar_today_rounded
                      : null,
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: LvColors.limePrimary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 5,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Compact Partner / Self editorial pill switcher (or Solo local badge) + live mood badge
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (hasPartner)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: _PartnerSelfPillSwitcher(
                        viewingPartner: viewingPartner,
                        partnerAvatarKey: app.partnerState.avatarKey,
                        partnerAvatarB64: app.partnerState.avatarImageB64,
                        myAvatarKey: app.myState.avatarKey,
                        myAvatarB64: app.myState.avatarImageB64,
                        onSelectPartner: () => _switchPerson(true, app),
                        onSelectSelf: () => _switchPerson(false, app),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.fromLTRB(5, 4, 11, 4),
                          decoration: BoxDecoration(
                            color: LvColors.cardWhite,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: LvColors.cardBorder),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LvAvatarView(
                                imageBase64: app.myState.avatarImageB64,
                                avatarKey: app.myState.avatarKey,
                                size: 22,
                                borderColor: LvColors.coral,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(width: 6),
                              const Text(
                                '本机使用概览',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: LvColors.charcoal,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!app.permissionHealth.usageStats)
                          GestureDetector(
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) =>
                                    const PermissionWizardScreen(),
                              ),
                            ),
                            child: const LvPillBadge(
                              label: '开启统计权限 ›',
                              icon: Icons.bar_chart_rounded,
                              backgroundColor: LvColors.limeTint,
                              foregroundColor: LvColors.charcoal,
                              padding: EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                if (activePerson.moodId != null &&
                    activePerson.moodId!.trim().isNotEmpty) ...[
                  const SizedBox(width: 8),
                  LvMoodBadge(
                    moodId: activePerson.moodId!,
                    size: 24,
                    showLabel: true,
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              color: LvColors.charcoal,
              backgroundColor: LvColors.limePrimary,
              onRefresh: () => isSolo
                  ? ref.read(lvAppProvider.notifier).refreshMyTelemetryNow()
                  : ref.read(lvAppProvider.notifier).refreshPartnerSnapshots(),
              child: waitingForCloudReport
                  ? _WaitingPartnerReportEmptyState(
                      partnerName: app.partnerState.nickname,
                      onRefresh: () => ref
                          .read(lvAppProvider.notifier)
                          .refreshPartnerSnapshots(),
                    )
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                      children: [
                        // 1. Places stayed summary header + horizontal mini-route cards
                        LvSectionHeader(
                          title: viewingPartner
                              ? '对方$dayWord停留 ${stays.length} 个地方'
                              : '我$dayWord停留 ${stays.length} 个地方',
                          subtitle: stays.isEmpty
                              ? '有新停留点时会自动归类到这里'
                              : '点击卡片可直接查看当天足迹路线',
                          badge: stays.isNotEmpty ? '$shortDayWord停留' : null,
                        ),
                        if (stays.isEmpty)
                          LvSurfaceCard(
                            elevated: false,
                            color: LvColors.surfaceElevated,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 18,
                            ),
                            child: Row(
                              children: [
                                const LvPlaceCategoryIcon(
                                  category: 'custom',
                                  size: 38,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    '$dayWord还没有检测到超过 5 分钟的停留点。',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: LvColors.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          SizedBox(
                            height: 158,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: stays.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 12),
                              itemBuilder: (ctx, idx) {
                                final s = stays[idx];
                                return _StayMiniRouteCard(
                                  stay: s,
                                  variantIndex: idx,
                                  startTimeLabel: timeFmt.format(s.startTime),
                                  onTap: () => ref
                                      .read(lvAppProvider.notifier)
                                      .requestTabNavigation(
                                        2,
                                        focusPlace: s.placeLabel,
                                        focusIsPartner: viewingPartner,
                                      ),
                                );
                              },
                            ),
                          ),

                        const SizedBox(height: 18),

                        // 2. Signature asymmetric phone usage grid
                        const LvSectionHeader(
                          title: '手机使用记录',
                          subtitle: '亮屏总时长与解锁节奏一览',
                        ),
                        SizedBox(
                          height: 196,
                          child: Row(
                            children: [
                              // Left crisp Screen Time Donut card
                              Expanded(
                                flex: 11,
                                child: LvSurfaceCard(
                                  color: LvColors.cardWhite,
                                  radius: 20,
                                  padding: const EdgeInsets.all(15),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Row(
                                        children: [
                                          _GreenDot(color: LvColors.limeDeep),
                                          SizedBox(width: 6),
                                          Text(
                                            '屏幕使用时间',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: LvColors.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const Spacer(),
                                      Center(
                                        child: TweenAnimationBuilder<double>(
                                          tween: Tween<double>(
                                            begin: 0.0,
                                            end: screenProgress,
                                          ),
                                          duration:
                                              const Duration(milliseconds: 620),
                                          curve: Curves.easeOutCubic,
                                          builder: (context, animVal, _) {
                                            return SizedBox(
                                              width: 116,
                                              height: 116,
                                              child: CustomPaint(
                                                painter: _DonutRingPainter(
                                                  progress: animVal,
                                                ),
                                                child: Center(
                                                  child: Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        report
                                                            .formattedScreenTime,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: const TextStyle(
                                                          fontSize: 16,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          color:
                                                              LvColors.charcoal,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        '$shortDayWord亮屏',
                                                        style: const TextStyle(
                                                          fontSize: 10,
                                                          fontWeight:
                                                              FontWeight.w500,
                                                          color: LvColors
                                                              .textMuted,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                      const Spacer(),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),

                              // Right stacked metric cards with editorial watermarks
                              Expanded(
                                flex: 10,
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: _WatermarkMetricCard(
                                        label: '解锁手机次数',
                                        watermark: LvWatermarkType.padlock,
                                        valueChild: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.baseline,
                                          textBaseline: TextBaseline.alphabetic,
                                          children: [
                                            Text(
                                              '${report.unlockCount}',
                                              style: const TextStyle(
                                                fontSize: 28,
                                                fontWeight: FontWeight.w900,
                                                color: LvColors.textPrimary,
                                                height: 1.0,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            const Text(
                                              '次',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                color: LvColors.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Expanded(
                                      child: _WatermarkMetricCard(
                                        label: '最近解锁手机',
                                        watermark: LvWatermarkType.clock,
                                        valueChild: Text(
                                          report.formattedLastUnlockAgo,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 21,
                                            fontWeight: FontWeight.w900,
                                            color: LvColors.textPrimary,
                                            height: 1.1,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 14),

                        // 3. Network switch intervals card with color-coded timeline bar
                        _NetworkTimelineCard(
                          intervals: report.networkIntervals,
                          timeFmt: timeFmt,
                        ),

                        const SizedBox(height: 14),

                        // 4. Bottom 2-column summary: App Opens & Sensitive Records
                        Row(
                          children: [
                            Expanded(
                              child: _WatermarkMetricCard(
                                label: '打开绿了么',
                                watermark: LvWatermarkType.eye,
                                height: 98,
                                valueChild: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    Text(
                                      '${report.appOpenCount}',
                                      style: const TextStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.w900,
                                        color: LvColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    const Text(
                                      '次',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: LvColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _WatermarkMetricCard(
                                label: '敏感记录',
                                watermark: LvWatermarkType.shield,
                                height: 98,
                                backgroundColor: report.sensitiveCount > 0
                                    ? LvColors.dangerSoft
                                    : LvColors.cardWhite,
                                borderColor: report.sensitiveCount > 0
                                    ? LvColors.dangerRed
                                        .withValues(alpha: 0.22)
                                    : LvColors.cardBorder,
                                labelColor: report.sensitiveCount > 0
                                    ? LvColors.dangerRed
                                    : LvColors.textSecondary,
                                watermarkColor: report.sensitiveCount > 0
                                    ? LvColors.dangerRed
                                    : LvColors.charcoal,
                                showChevron: true,
                                onTap: () => _showSensitiveSheet(
                                  context,
                                  report.sensitiveEvents,
                                ),
                                valueChild: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    Text(
                                      '${report.sensitiveCount}',
                                      style: TextStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.w900,
                                        color: report.sensitiveCount > 0
                                            ? LvColors.dangerRed
                                            : LvColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '次',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: report.sensitiveCount > 0
                                            ? LvColors.dangerRed
                                            : LvColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 22),

                        // 5. Weekly Insights & Sleep Rhythm editorial section
                        LvSectionHeader(
                          title: '作息与周度洞察',
                          subtitle: viewingPartner
                              ? '昨晚休息节奏、近 7 天趋势与本周常去地点'
                              : '我的昨晚作息节奏、近 7 天趋势与常去地点',
                          badge: '周度统计',
                        ),

                        // 5a. Sleep Rhythm Card ("昨夜作息节奏")
                        _SleepRhythmCard(rhythm: sleepRhythm),

                        const SizedBox(height: 14),

                        // 5b. 7-Day Editorial Bar Chart ("近 7 天用机趋势")
                        _WeeklyTrendCard(
                          points: weeklyTrend,
                          showUnlocks: _chartShowUnlocks,
                          selectedIndex: _selectedTrendIndex,
                          onToggleMetric: (showUnlocks) {
                            setState(() => _chartShowUnlocks = showUnlocks);
                          },
                          onSelectIndex: (idx) {
                            setState(() => _selectedTrendIndex = idx);
                          },
                        ),

                        const SizedBox(height: 14),

                        // 5c. Weekly Top-3 Frequent Places ("本周常去 Top 3")
                        _WeeklyTopPlacesCard(
                          places: topPlaces,
                          onTapPlace: (placeLabel) => ref
                              .read(lvAppProvider.notifier)
                              .requestTabNavigation(
                                2,
                                focusPlace: placeLabel,
                                focusIsPartner: viewingPartner,
                              ),
                        ),

                        const SizedBox(height: 14),

                        // 6. Android OS-level App Usage distribution
                        LvSurfaceCard(
                          radius: 22,
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.apps_rounded,
                                    color: LvColors.charcoal,
                                    size: 19,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '$shortDayWord应用使用时长',
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: LvColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                  const Text(
                                    '本机系统统计',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: LvColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              if (report.appUsages.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  child: Text(
                                    '$dayWord还没有采集到应用时长明细，开启「屏幕与 App 使用时长」权限后即可看到分布。',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      height: 1.45,
                                      color: LvColors.textSecondary,
                                    ),
                                  ),
                                )
                              else
                                for (int i = 0;
                                    i < report.appUsages.length;
                                    i++)
                                  _AppUsageBarRow(
                                    entry: report.appUsages[i],
                                    isLast: i == report.appUsages.length - 1,
                                  ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  void _showDayPicker(
    BuildContext context, {
    required List<String> days,
    required String selected,
    required ValueChanged<String> onSelect,
  }) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: LvColors.cardWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: LvColors.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '选择查看日期',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final day in days.reversed)
                  ChoiceChip(
                    label: Text(day),
                    selected: day == selected,
                    selectedColor: LvColors.limePrimary,
                    backgroundColor: LvColors.surfaceBg,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: day == selected
                          ? LvColors.charcoal
                          : LvColors.textSecondary,
                    ),
                    onSelected: (_) {
                      onSelect(day);
                      Navigator.pop(ctx);
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showSensitiveSheet(BuildContext context, List<String> events) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: LvColors.cardWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: LvColors.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '敏感记录明细',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            if (events.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  '今天一切安好，没有检测到关闭共享、模拟定位或异常离线记录。',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: LvColors.textSecondary,
                  ),
                ),
              )
            else
              for (final e in events)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.shield_outlined,
                    color: LvColors.dangerRed,
                  ),
                  title: Text(
                    e,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

class _WaitingPartnerReportEmptyState extends StatelessWidget {
  const _WaitingPartnerReportEmptyState({
    required this.partnerName,
    required this.onRefresh,
  });

  final String partnerName;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0.0, constraints.maxHeight - 48),
          ),
          child: Center(
            child: LvSurfaceCard(
              radius: 26,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LvCoupleHeartsDoodle(size: 76),
                  const SizedBox(height: 16),
                  const Text(
                    '正在等待 Ta 的今日手机报告同步...',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: LvColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '等 $partnerName 打开绿了么并授权使用时长权限后，今天的亮屏时长、停留地点和网络记录就会悄悄汇总到这里。',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: LvColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 20),
                  LvTactileButton(
                    label: '刷新看看',
                    icon: Icons.refresh_rounded,
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    onPressed: () => onRefresh(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StayMiniRouteCard extends StatelessWidget {
  const _StayMiniRouteCard({
    required this.stay,
    required this.variantIndex,
    required this.startTimeLabel,
    required this.onTap,
  });

  final JourneySegment stay;
  final int variantIndex;
  final String startTimeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 218,
      child: LvSurfaceCard(
        padding: EdgeInsets.zero,
        radius: 22,
        onTap: onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(21),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Stylized vector mini-route preview header
              SizedBox(
                height: 68,
                width: double.infinity,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _MiniRoutePreviewPainter(
                          variant: variantIndex,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 10,
                      top: 9,
                      child: LvPillBadge(
                        label: '停留 ${stay.formattedDuration}',
                        backgroundColor: LvColors.cardWhite.withValues(
                          alpha: 0.94,
                        ),
                        foregroundColor: LvColors.coral,
                        borderColor: LvColors.coral.withValues(alpha: 0.25),
                        fontSize: 10.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                      ),
                    ),
                    Positioned(
                      right: 10,
                      top: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: LvColors.charcoal.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          startTimeLabel,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        stay.placeLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.28,
                          fontWeight: FontWeight.w800,
                          color: LvColors.textPrimary,
                        ),
                      ),
                      const Row(
                        children: [
                          Text(
                            '查看足迹',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: LvColors.limeDeep,
                            ),
                          ),
                          SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 14,
                            color: LvColors.limeDeep,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniRoutePreviewPainter extends CustomPainter {
  const _MiniRoutePreviewPainter({required this.variant});

  final int variant;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // Clean soft warm-paper map base
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFF1F4EC),
    );

    // Subtle park block & crisp street grid
    final blockPaint = Paint()..color = const Color(0xFFE4EEDB);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.56, h * 0.14, w * 0.34, h * 0.44),
        const Radius.circular(6),
      ),
      blockPaint,
    );

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;

    for (final yFrac in [0.34, 0.72]) {
      canvas.drawLine(Offset(0, h * yFrac), Offset(w, h * yFrac), gridPaint);
    }
    for (final xFrac in [0.24, 0.54, 0.80]) {
      canvas.drawLine(Offset(w * xFrac, 0), Offset(w * xFrac, h), gridPaint);
    }

    // Crisp curved route approaching the stay pin
    final pinX = w * (0.64 + (variant % 3) * 0.06);
    final pinY = h * (0.56 - (variant % 2) * 0.10);

    final routePath = Path()
      ..moveTo(w * 0.08, h * 0.82)
      ..cubicTo(
        w * 0.24,
        h * (0.28 + (variant % 2) * 0.28),
        w * 0.46,
        h * (0.84 - (variant % 2) * 0.26),
        pinX,
        pinY,
      );

    // Crisp lime route line
    canvas.drawPath(
      routePath,
      Paint()
        ..color = LvColors.limeDeep
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );

    // Start dot
    canvas.drawCircle(
      Offset(w * 0.08, h * 0.82),
      3.0,
      Paint()..color = LvColors.charcoal,
    );

    // Coral marker pin
    final pinPos = Offset(pinX, pinY);
    canvas.drawCircle(
      pinPos,
      5.5,
      Paint()..color = LvColors.coral,
    );
    canvas.drawCircle(
      pinPos,
      5.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniRoutePreviewPainter oldDelegate) =>
      oldDelegate.variant != variant;
}

class _WatermarkMetricCard extends StatelessWidget {
  const _WatermarkMetricCard({
    required this.label,
    required this.watermark,
    required this.valueChild,
    this.height,
    this.backgroundColor = LvColors.cardWhite,
    this.borderColor,
    this.labelColor = LvColors.textSecondary,
    this.watermarkColor,
    this.showChevron = false,
    this.onTap,
  });

  final String label;
  final LvWatermarkType watermark;
  final Widget valueChild;
  final double? height;
  final Color backgroundColor;
  final Color? borderColor;
  final Color labelColor;
  final Color? watermarkColor;
  final bool showChevron;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final inner = ClipRRect(
      borderRadius: BorderRadius.circular(21),
      child: Stack(
        children: [
          Positioned(
            right: -10,
            bottom: -10,
            child: LvWatermarkIcon(
              type: watermark,
              size: 62,
              color: watermarkColor ?? LvColors.charcoal,
              opacity: 0.045,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    _GreenDot(
                      color: labelColor == LvColors.dangerRed
                          ? LvColors.dangerRed
                          : LvColors.limeDeep,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: labelColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (showChevron)
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: LvColors.textMuted,
                      ),
                  ],
                ),
                valueChild,
              ],
            ),
          ),
        ],
      ),
    );

    final card = LvSurfaceCard(
      padding: EdgeInsets.zero,
      radius: 22,
      color: backgroundColor,
      borderColor: borderColor,
      onTap: onTap,
      child: height != null ? SizedBox(height: height, child: inner) : inner,
    );
    return card;
  }
}

class _NetworkTimelineCard extends StatelessWidget {
  const _NetworkTimelineCard({
    required this.intervals,
    required this.timeFmt,
  });

  final List<NetworkInterval> intervals;
  final DateFormat timeFmt;

  @override
  Widget build(BuildContext context) {
    return LvSurfaceCard(
      padding: EdgeInsets.zero,
      radius: 22,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21),
        child: Stack(
          children: [
            const Positioned(
              right: -12,
              top: -12,
              child: LvWatermarkIcon(
                type: LvWatermarkType.wifi,
                size: 68,
                opacity: 0.04,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.wifi_rounded,
                        color: LvColors.limeDeep,
                        size: 19,
                      ),
                      SizedBox(width: 8),
                      Text(
                        '网络记录',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: LvColors.textPrimary,
                        ),
                      ),
                      Spacer(),
                      _LegendDot(color: LvColors.limeDeep, label: 'Wi-Fi'),
                      SizedBox(width: 10),
                      _LegendDot(color: LvColors.coral, label: '5G/4G'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (intervals.isEmpty)
                    const Text(
                      '今天还没有记录到网络切换。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: LvColors.textSecondary,
                      ),
                    )
                  else ...[
                    // Color-coded visual timeline bar
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        height: 12,
                        child: Row(
                          children: [
                            for (int i = 0; i < intervals.length; i++) ...[
                              Expanded(
                                flex: math.max(
                                  1,
                                  intervals[i]
                                      .endTime
                                      .difference(intervals[i].startTime)
                                      .inMinutes,
                                ),
                                child: Container(
                                  color: intervals[i].isWifi
                                      ? LvColors.limeDeep
                                      : LvColors.coral,
                                ),
                              ),
                              if (i < intervals.length - 1)
                                const SizedBox(width: 2),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          timeFmt.format(intervals.first.startTime),
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: LvColors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          timeFmt.format(intervals.last.endTime),
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: LvColors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Divider(height: 1),
                    const SizedBox(height: 8),
                    for (final net in intervals)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: net.isWifi
                                    ? LvColors.limeTint
                                    : LvColors.coralSoft,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                net.isWifi
                                    ? Icons.wifi_rounded
                                    : Icons.signal_cellular_alt_rounded,
                                size: 15,
                                color: net.isWifi
                                    ? LvColors.limeDeep
                                    : LvColors.coral,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                net.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: LvColors.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${timeFmt.format(net.startTime)} - ${timeFmt.format(net.endTime)}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: LvColors.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: LvColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _AppUsageBarRow extends StatelessWidget {
  const _AppUsageBarRow({
    required this.entry,
    required this.isLast,
  });

  final AppUsageEntry entry;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final targetRatio = (entry.durationMinutes / 180).clamp(0.08, 1.0);
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                entry.appName,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: LvColors.textPrimary,
                ),
              ),
              if (entry.isVideoOrSocial) ...[
                const SizedBox(width: 6),
                const LvPillBadge(
                  label: '视频娱乐',
                  backgroundColor: LvColors.coralSoft,
                  foregroundColor: LvColors.coral,
                  fontSize: 9.5,
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                ),
              ],
              const Spacer(),
              Text(
                '${entry.durationMinutes} 分钟 · 打开 ${entry.openCount} 次',
                style: const TextStyle(
                  fontSize: 12,
                  color: LvColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0.0, end: targetRatio),
            duration: const Duration(milliseconds: 520),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) {
              return ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: value,
                  minHeight: 7,
                  backgroundColor: LvColors.surfaceBg,
                  color: entry.isVideoOrSocial
                      ? LvColors.coral
                      : LvColors.limeDeep,
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _GreenDot extends StatelessWidget {
  const _GreenDot({this.color = LvColors.limeDeep});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}

class _DonutRingPainter extends CustomPainter {
  const _DonutRingPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;

    final trackPaint = Paint()
      ..color = LvColors.divider
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9.5
      ..strokeCap = StrokeCap.round;

    final arcPaint = Paint()
      ..color = LvColors.limeDeep
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9.5
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _DonutRingPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

class _PartnerSelfPillSwitcher extends StatelessWidget {
  const _PartnerSelfPillSwitcher({
    required this.viewingPartner,
    required this.partnerAvatarKey,
    required this.partnerAvatarB64,
    required this.myAvatarKey,
    required this.myAvatarB64,
    required this.onSelectPartner,
    required this.onSelectSelf,
  });

  final bool viewingPartner;
  final String partnerAvatarKey;
  final String? partnerAvatarB64;
  final String myAvatarKey;
  final String? myAvatarB64;
  final VoidCallback onSelectPartner;
  final VoidCallback onSelectSelf;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: LvColors.cardWhite,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: LvColors.cardBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SwitcherChip(
            selected: viewingPartner,
            label: 'Ta 的报告',
            avatarKey: partnerAvatarKey,
            avatarB64: partnerAvatarB64,
            activeAccent: LvColors.limePrimary,
            onTap: onSelectPartner,
          ),
          const SizedBox(width: 2),
          _SwitcherChip(
            selected: !viewingPartner,
            label: '我的报告',
            avatarKey: myAvatarKey,
            avatarB64: myAvatarB64,
            activeAccent: LvColors.limePrimary,
            onTap: onSelectSelf,
          ),
        ],
      ),
    );
  }
}

class _SwitcherChip extends StatelessWidget {
  const _SwitcherChip({
    required this.selected,
    required this.label,
    required this.avatarKey,
    required this.avatarB64,
    required this.activeAccent,
    required this.onTap,
  });

  final bool selected;
  final String label;
  final String avatarKey;
  final String? avatarB64;
  final Color activeAccent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? LvColors.charcoal : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LvAvatarView(
              imageBase64: avatarB64,
              avatarKey: avatarKey,
              size: 18,
              borderColor: selected ? activeAccent : LvColors.cardBorder,
              borderWidth: 1.2,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: selected ? activeAccent : LvColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Editorial Sleep Rhythm Card ("昨夜作息节奏") showing last-night active time,
/// morning first unlock time, vector moon/sun badges, and a soft coral/lime
/// sleep quality summary pill.
class _SleepRhythmCard extends StatelessWidget {
  const _SleepRhythmCard({required this.rhythm});

  final SleepRhythmSummary rhythm;

  @override
  Widget build(BuildContext context) {
    final isLate = rhythm.isLateNight;
    final statusBg = isLate ? LvColors.coralSoft : LvColors.limeTint;
    final statusFg = isLate ? LvColors.coral : LvColors.limeDeep;
    final statusBorder = (isLate ? LvColors.coral : LvColors.limeDeep)
        .withValues(alpha: 0.24);

    return LvSurfaceCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: isLate ? LvColors.coralSoft : LvColors.limeTint,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.nightlight_round,
                  size: 17,
                  color: statusFg,
                ),
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Text(
                  '昨夜作息节奏',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: LvColors.textPrimary,
                  ),
                ),
              ),
              LvPillBadge(
                label: isLate ? '偏晚休息' : '作息规律',
                icon: isLate
                    ? Icons.bedtime_rounded
                    : Icons.wb_sunny_rounded,
                backgroundColor: statusBg,
                foregroundColor: statusFg,
                borderColor: statusBorder,
                fontSize: 10.5,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  label: '最晚亮屏 ${rhythm.lastNightActiveLabel}',
                  child: Container(
                    padding: const EdgeInsets.all(13),
                    decoration: BoxDecoration(
                      color: LvColors.surfaceBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isLate
                            ? LvColors.coral.withValues(alpha: 0.28)
                            : LvColors.cardBorder,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: LvColors.cardBorder),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.nightlight_round,
                                size: 13,
                                color: isLate
                                    ? LvColors.coral
                                    : LvColors.charcoal,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Flexible(
                              child: Text(
                                '最晚亮屏',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: LvColors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Text(
                          rhythm.lastNightActiveLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: isLate
                                ? LvColors.coral
                                : LvColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  label: '首次解锁 ${rhythm.morningFirstUnlockLabel}',
                  child: Container(
                    padding: const EdgeInsets.all(13),
                    decoration: BoxDecoration(
                      color: LvColors.surfaceBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: LvColors.cardBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: LvColors.cardBorder),
                              ),
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.wb_sunny_rounded,
                                size: 13,
                                color: LvColors.warningAmber,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Flexible(
                              child: Text(
                                '首次解锁',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: LvColors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Text(
                          rhythm.morningFirstUnlockLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: LvColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: LvColors.surfaceBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: LvColors.cardBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    isLate
                        ? Icons.favorite_rounded
                        : Icons.check_circle_rounded,
                    size: 14,
                    color: statusFg,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    rhythm.sleepQualityNote,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: LvColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Editorial 7-Day Usage Trend Bar Chart Card ("近 7 天用机趋势") with a custom
/// painted bar chart, dashed average line, interactive day selection, and
/// segmented toggle between screen time and unlock count.
class _WeeklyTrendCard extends StatelessWidget {
  const _WeeklyTrendCard({
    required this.points,
    required this.showUnlocks,
    required this.selectedIndex,
    required this.onToggleMetric,
    required this.onSelectIndex,
  });

  final List<DailyTrendPoint> points;
  final bool showUnlocks;
  final int? selectedIndex;
  final ValueChanged<bool> onToggleMetric;
  final ValueChanged<int> onSelectIndex;

  String _formatMinutesCompact(int totalMinutes) {
    if (totalMinutes <= 0) return '0分';
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h == 0) return '$m分';
    return m == 0 ? '$h小时' : '$h时${m.toString().padLeft(2, '0')}分';
  }

  @override
  Widget build(BuildContext context) {
    final highlightedIdx = points.isEmpty
        ? 0
        : (selectedIndex != null &&
                selectedIndex! >= 0 &&
                selectedIndex! < points.length
            ? selectedIndex!
            : points.length - 1);

    final rawValues = points
        .map(
          (p) => showUnlocks
              ? p.unlockCount.toDouble()
              : p.screenTimeMinutes.toDouble(),
        )
        .toList();

    final avgVal = rawValues.isEmpty
        ? 0.0
        : rawValues.reduce((a, b) => a + b) / rawValues.length;

    final activePoint = points.isNotEmpty ? points[highlightedIdx] : null;

    return LvSurfaceCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _GreenDot(color: LvColors.limeDeep),
              const SizedBox(width: 7),
              const Expanded(
                child: Text(
                  '近 7 天用机趋势',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: LvColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Segmented metric toggle: 屏幕时长 vs 解锁次数
              Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: LvColors.surfaceBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: LvColors.cardBorder),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _TrendSegmentTab(
                      label: '屏幕时长',
                      selected: !showUnlocks,
                      onTap: () => onToggleMetric(false),
                    ),
                    _TrendSegmentTab(
                      label: '解锁次数',
                      selected: showUnlocks,
                      onTap: () => onToggleMetric(true),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (points.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '近 7 天还没有足够的同步记录，保持使用后会自动生成用机趋势柱状图。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: LvColors.textSecondary,
                ),
              ),
            )
          else ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (activePoint != null)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: LvPillBadge(
                        label: showUnlocks
                            ? '${activePoint.shortLabel} · ${activePoint.unlockCount} 次解锁'
                            : '${activePoint.shortLabel} · ${_formatMinutesCompact(activePoint.screenTimeMinutes)}',
                        backgroundColor: LvColors.limeTint,
                        foregroundColor: LvColors.charcoal,
                        borderColor: LvColors.limeDeep.withValues(alpha: 0.22),
                        fontSize: 11,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                Text(
                  showUnlocks
                      ? '7日均值 ${avgVal.round()} 次'
                      : '7日均值 ${_formatMinutesCompact(avgVal.round())}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: LvColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TweenAnimationBuilder<double>(
              key: ValueKey('trend-${showUnlocks ? 'unlock' : 'screen'}'),
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 520),
              curve: Curves.easeOutCubic,
              builder: (context, animVal, _) {
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final chartWidth = constraints.maxWidth;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (details) {
                        if (points.isEmpty || chartWidth <= 0) return;
                        final colW = chartWidth / points.length;
                        final idx = (details.localPosition.dx / colW)
                            .floor()
                            .clamp(0, points.length - 1);
                        onSelectIndex(idx);
                      },
                      child: SizedBox(
                        height: 138,
                        width: double.infinity,
                        child: CustomPaint(
                          painter: _WeeklyTrendBarChartPainter(
                            values: rawValues,
                            highlightedIndex: highlightedIdx,
                            showUnlocks: showUnlocks,
                            averageValue: avgVal,
                            animProgress: animVal,
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 6),
            // Crisp day labels aligned identically with bar columns
            Row(
              children: [
                for (int i = 0; i < points.length; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onSelectIndex(i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          points[i].shortLabel,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: i == highlightedIdx
                                ? FontWeight.w900
                                : FontWeight.w600,
                            color: i == highlightedIdx
                                ? LvColors.charcoal
                                : LvColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _TrendSegmentTab extends StatelessWidget {
  const _TrendSegmentTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? LvColors.charcoal : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: selected ? LvColors.limePrimary : LvColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _WeeklyTrendBarChartPainter extends CustomPainter {
  const _WeeklyTrendBarChartPainter({
    required this.values,
    required this.highlightedIndex,
    required this.showUnlocks,
    required this.averageValue,
    required this.animProgress,
  });

  final List<double> values;
  final int highlightedIndex;
  final bool showUnlocks;
  final double averageValue;
  final double animProgress;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    const topPadding = 22.0;
    const bottomPadding = 6.0;
    final chartTop = topPadding;
    final chartBottom = size.height - bottomPadding;
    final chartHeight = math.max(12.0, chartBottom - chartTop);

    final rawMax = values.fold<double>(0.0, math.max);
    final minCeiling = showUnlocks ? 10.0 : 60.0;
    final maxScale = math.max(minCeiling, rawMax * 1.16);

    // Subtle baseline rule
    canvas.drawLine(
      Offset(0, chartBottom),
      Offset(size.width, chartBottom),
      Paint()
        ..color = LvColors.divider
        ..strokeWidth = 1.0,
    );

    // Dashed horizontal average line
    if (averageValue > 0) {
      final avgRatio = (averageValue / maxScale).clamp(0.0, 1.0);
      final avgY = chartBottom - chartHeight * avgRatio;
      final dashPaint = Paint()
        ..color = LvColors.limeDeep.withValues(alpha: 0.42)
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round;

      const dashWidth = 5.0;
      const dashGap = 4.0;
      double x = 2.0;
      while (x < size.width - 30) {
        final endX = math.min(x + dashWidth, size.width - 30);
        canvas.drawLine(Offset(x, avgY), Offset(endX, avgY), dashPaint);
        x += dashWidth + dashGap;
      }

      // Micro "均值" pill label at right edge of dashed line
      final avgPainter = TextPainter(
        text: const TextSpan(
          text: '均值',
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
            color: LvColors.limeDeep,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillW = avgPainter.width + 8;
      final pillH = avgPainter.height + 3;
      final pillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          size.width - pillW,
          (avgY - pillH / 2).clamp(0.0, chartBottom - pillH),
          pillW,
          pillH,
        ),
        const Radius.circular(6),
      );
      canvas.drawRRect(
        pillRect,
        Paint()..color = LvColors.limeTint.withValues(alpha: 0.92),
      );
      avgPainter.paint(
        canvas,
        Offset(pillRect.left + 4, pillRect.top + 1.5),
      );
    }

    // Bars
    final colW = size.width / values.length;
    final barW = (colW * 0.48).clamp(16.0, 28.0);
    final cornerRadius = Radius.circular(math.min(9.0, barW * 0.45));

    for (int i = 0; i < values.length; i++) {
      final val = values[i];
      final ratio = (val / maxScale).clamp(0.0, 1.0) * animProgress;
      final barH = val <= 0 ? 5.0 : math.max(8.0, chartHeight * ratio);
      final cx = colW * (i + 0.5);
      final left = cx - barW / 2;
      final top = chartBottom - barH;
      final rect = Rect.fromLTWH(left, top, barW, barH);
      final rrect = RRect.fromRectAndCorners(
        rect,
        topLeft: cornerRadius,
        topRight: cornerRadius,
        bottomLeft: const Radius.circular(4),
        bottomRight: const Radius.circular(4),
      );

      final isHighlighted = i == highlightedIndex;
      if (isHighlighted) {
        canvas.drawRRect(
          rrect,
          Paint()..color = LvColors.charcoal,
        );

        // Crisp value label centered right above highlighted bar
        final String valueLabel = showUnlocks
            ? '${val.round()}次'
            : (val >= 60
                ? '${(val / 60.0).toStringAsFixed(1)}h'
                : '${val.round()}m');
        final valPainter = TextPainter(
          text: TextSpan(
            text: valueLabel,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: LvColors.charcoal,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final double labelX = (cx - valPainter.width / 2)
            .clamp(0.0, math.max(0.0, size.width - valPainter.width))
            .toDouble();
        final double labelY = math.max(0.0, top - valPainter.height - 5);
        valPainter.paint(canvas, Offset(labelX, labelY));
      } else {
        // Calm sage bar for prior days
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = val <= 0 ? LvColors.divider : const Color(0xFFD6E4CA),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WeeklyTrendBarChartPainter oldDelegate) {
    if (oldDelegate.highlightedIndex != highlightedIndex ||
        oldDelegate.showUnlocks != showUnlocks ||
        oldDelegate.averageValue != averageValue ||
        oldDelegate.animProgress != animProgress ||
        oldDelegate.values.length != values.length) {
      return true;
    }
    for (int i = 0; i < values.length; i++) {
      if (oldDelegate.values[i] != values[i]) return true;
    }
    return false;
  }
}

/// Weekly Top-3 Frequent Places Card ("本周常去 Top 3") showing category icon,
/// place name, visit count, proportional stay bar, and formatted total duration.
class _WeeklyTopPlacesCard extends StatelessWidget {
  const _WeeklyTopPlacesCard({
    required this.places,
    required this.onTapPlace,
  });

  final List<FrequentPlaceStat> places;
  final ValueChanged<String> onTapPlace;

  @override
  Widget build(BuildContext context) {
    final topMinutes = places.isEmpty
        ? 1
        : math.max(1, places.first.totalMinutes);

    return LvSurfaceCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.explore_rounded,
                color: LvColors.limeDeep,
                size: 19,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  '本周常去 Top 3',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: LvColors.textPrimary,
                  ),
                ),
              ),
              Text(
                '近 7 天停留统计',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: LvColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (places.isEmpty)
            const Row(
              children: [
                LvPlaceCategoryIcon(category: 'custom', size: 38),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '本周还没有统计到常去地点，足迹同步后会自动归类排行。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: LvColors.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            )
          else
            for (int i = 0; i < places.length; i++) ...[
              _TopPlaceRankRow(
                rank: i + 1,
                stat: places[i],
                ratio: (places[i].totalMinutes / topMinutes).clamp(0.14, 1.0),
                onTap: () => onTapPlace(places[i].placeLabel),
              ),
              if (i < places.length - 1)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Divider(height: 1),
                ),
            ],
        ],
      ),
    );
  }
}

class _TopPlaceRankRow extends StatelessWidget {
  const _TopPlaceRankRow({
    required this.rank,
    required this.stat,
    required this.ratio,
    required this.onTap,
  });

  final int rank;
  final FrequentPlaceStat stat;
  final double ratio;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color rankBg = switch (rank) {
      1 => LvColors.charcoal,
      2 => LvColors.coralSoft,
      _ => LvColors.limeTint,
    };
    final Color rankFg = switch (rank) {
      1 => LvColors.limePrimary,
      2 => LvColors.coral,
      _ => LvColors.limeDeep,
    };

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: rankBg,
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Text(
              '$rank',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                color: rankFg,
              ),
            ),
          ),
          const SizedBox(width: 10),
          LvPlaceCategoryIcon(category: stat.category, size: 40),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stat.placeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: LvColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Text(
                      '到访 ${stat.visitCount} 次',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: LvColors.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 5,
                          backgroundColor: LvColors.surfaceBg,
                          color: rank == 1
                              ? LvColors.limeDeep
                              : (rank == 2
                                  ? LvColors.coral
                                  : LvColors.limePrimary),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                stat.formattedTotalDuration,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w900,
                  color: LvColors.charcoal,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                '累计停留',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: LvColors.textMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
