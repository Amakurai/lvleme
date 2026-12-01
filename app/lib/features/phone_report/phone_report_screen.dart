import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/stay_clusterer.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/derived_providers.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/permission_wizard_screen.dart';

/// Editorial Daily Phone Usage, Sleep Rhythm, 7-Day Trend Chart & Frequent
/// Places Dashboard powered by memoized Wave 2A derived providers, with
/// Partner/Self switching, iOS privacy-compliant branching, adaptive large-text
/// layouts, cached chart painters, and warm light/dark mode support.
class PhoneReportScreen extends ConsumerStatefulWidget {
  const PhoneReportScreen({super.key});

  @override
  ConsumerState<PhoneReportScreen> createState() => _PhoneReportScreenState();
}

class _PhoneReportScreenState extends ConsumerState<PhoneReportScreen> {
  static final DateFormat _timeFmt = DateFormat('HH:mm');

  bool _viewingPartner = true;
  bool _chartShowUnlocks = false;
  int? _selectedTrendIndex;
  bool _isRefreshingEmpty = false;

  void _switchPerson(bool partner) {
    if (_viewingPartner == partner) return;
    final app = ref.read(lvAppProvider);
    final targetDays = app.sortedDayKeysFor(partner: partner);
    if (!targetDays.contains(app.selectedDayKey) && targetDays.isNotEmpty) {
      ref.read(lvAppProvider.notifier).selectDayKey(targetDays.last);
    }
    setState(() {
      _viewingPartner = partner;
      _selectedTrendIndex = null;
    });
  }

  Future<void> _handleEmptyRefresh({required bool isSolo}) async {
    if (_isRefreshingEmpty) return;
    setState(() => _isRefreshingEmpty = true);
    try {
      if (isSolo) {
        await ref.read(lvAppProvider.notifier).refreshMyTelemetryNow();
      } else {
        await ref.read(lvAppProvider.notifier).refreshPartnerSnapshots();
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshingEmpty = false);
      }
    }
  }

  static String _formatChineseDateLabel(String dayKey, String todayKey) {
    if (dayKey == todayKey) return '今天';
    final parsed = DateTime.tryParse(dayKey);
    if (parsed != null) {
      return '${parsed.month}月${parsed.day}日';
    }
    return dayKey;
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final isDark = adaptive.isDark;
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;

    final sessionSnap = ref.watch(
      lvAppProvider.select(
        (s) => (
          isSolo: s.session.isSoloMode,
          hasPartner: s.session.hasPartner,
          isDemoMode: s.session.isDemoMode,
          hasReceivedPartnerReport: s.hasReceivedPartnerReport,
          selectedDayKey: s.selectedDayKey,
          usageStatsGranted: s.permissionHealth.usageStats,
        ),
      ),
    );
    final viewingPartner = sessionSnap.hasPartner ? _viewingPartner : false;

    final peopleSnap = ref.watch(
      lvAppProvider.select(
        (s) => (
          myNickname: s.myState.nickname,
          myAvatarKey: s.myState.avatarKey,
          myAvatarB64: s.myState.avatarImageB64,
          myMoodId: s.myState.moodId,
          partnerNickname: s.partnerState.nickname,
          partnerAvatarKey: s.partnerState.avatarKey,
          partnerAvatarB64: s.partnerState.avatarImageB64,
          partnerMoodId: s.partnerState.moodId,
          partnerDeviceModel: s.partnerState.deviceModel,
        ),
      ),
    );

    final activeReports = ref.watch(
      lvAppProvider.select(
        (s) => viewingPartner ? s.partnerDailyReports : s.myDailyReports,
      ),
    );

    final activeDays = activeReports.keys.toList()..sort();
    if (activeDays.isEmpty) {
      activeDays.add(sessionSnap.selectedDayKey);
    }
    final effectiveDayKey = activeDays.contains(sessionSnap.selectedDayKey)
        ? sessionSnap.selectedDayKey
        : activeDays.last;

    final now = DateTime.now();
    final todayKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final isToday = effectiveDayKey == todayKey;
    final dayWord = isToday ? '今天' : '当天';
    final shortDayWord = isToday ? '今日' : '当日';
    final dateTitleLabel = _formatChineseDateLabel(effectiveDayKey, todayKey);

    final report = activeReports[effectiveDayKey] ??
        DailyPhoneReport.empty(effectiveDayKey);

    // Consume memoized Wave 2A derived providers (zero clustering in build()!)
    final segments = ref.watch(
      dayTrackSegmentsProvider(
        (isPartner: viewingPartner, dayKey: effectiveDayKey),
      ),
    );
    final stays = segments
        .where((s) => s.type == JourneySegmentType.stay)
        .toList(growable: false);
    final sleepRhythm = ref.watch(sleepRhythmProvider(viewingPartner));
    final weeklyTrend = ref.watch(weeklyTrendProvider(viewingPartner));
    final topPlaces = ref.watch(topPlacesProvider(viewingPartner));

    final activeAvatarKey =
        viewingPartner ? peopleSnap.partnerAvatarKey : peopleSnap.myAvatarKey;
    final activeAvatarB64 =
        viewingPartner ? peopleSnap.partnerAvatarB64 : peopleSnap.myAvatarB64;
    final activeMoodId =
        viewingPartner ? peopleSnap.partnerMoodId : peopleSnap.myMoodId;
    final partnerModelLower = peopleSnap.partnerDeviceModel.toLowerCase();
    final isPartnerIosDevice = partnerModelLower.contains('iphone') ||
        partnerModelLower.contains('ipad') ||
        partnerModelLower.contains('ios');

    final waitingForCloudReport = viewingPartner &&
        !sessionSnap.isDemoMode &&
        !sessionSnap.hasReceivedPartnerReport;

    final hasWeeklyActivity = weeklyTrend.any(
          (p) => p.screenTimeMinutes > 0 || p.unlockCount > 0,
        ) ||
        topPlaces.isNotEmpty;
    final showLocalEmptyOnly = !waitingForCloudReport &&
        !viewingPartner &&
        report.isEmpty &&
        !hasWeeklyActivity;

    final screenProgress = report.screenTimeMinutes <= 0
        ? 0.04
        : (report.screenTimeMinutes / (12 * 60)).clamp(0.08, 1.0);
    final maxAppDuration = report.appUsages.fold<int>(
      1,
      (maxV, e) => math.max(maxV, e.durationMinutes),
    );

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 16,
        title: Row(
          children: [
            LvAvatarView(
              imageBase64: activeAvatarB64,
              avatarKey: activeAvatarKey,
              size: 34,
              borderColor:
                  viewingPartner ? LvColors.limePrimary : LvColors.coral,
              borderWidth: 1.8,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                viewingPartner
                    ? '${peopleSnap.partnerNickname} 的手机报告'
                    : '我的手机报告',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: adaptive.textPrimary,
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
                          todayKey: todayKey,
                          onSelect: (k) =>
                              ref.read(lvAppProvider.notifier).selectDayKey(k),
                        )
                    : null,
                child: LvPillBadge(
                  label: report.dayKey,
                  icon: activeDays.length > 1
                      ? Icons.calendar_today_rounded
                      : null,
                  backgroundColor:
                      isDark ? LvColors.darkCardElevated : LvColors.charcoal,
                  foregroundColor: LvColors.limePrimary,
                  borderColor: isDark ? adaptive.hairline : null,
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
                if (sessionSnap.hasPartner)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: _PartnerSelfPillSwitcher(
                        viewingPartner: viewingPartner,
                        partnerAvatarKey: peopleSnap.partnerAvatarKey,
                        partnerAvatarB64: peopleSnap.partnerAvatarB64,
                        myAvatarKey: peopleSnap.myAvatarKey,
                        myAvatarB64: peopleSnap.myAvatarB64,
                        onSelectPartner: () => _switchPerson(true),
                        onSelectSelf: () => _switchPerson(false),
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
                            color: adaptive.card,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: adaptive.hairline),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LvAvatarView(
                                imageBase64: peopleSnap.myAvatarB64,
                                avatarKey: peopleSnap.myAvatarKey,
                                size: 22,
                                borderColor: LvColors.coral,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '本机使用概览',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: adaptive.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Hide Android-only UsageStats prompt on iOS
                        if (!isIos && !sessionSnap.usageStatsGranted)
                          GestureDetector(
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) =>
                                    const PermissionWizardScreen(),
                              ),
                            ),
                            child: LvPillBadge(
                              label: '开启统计权限 ›',
                              icon: Icons.bar_chart_rounded,
                              backgroundColor: adaptive.limeTint,
                              foregroundColor: adaptive.limeText,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                if (activeMoodId != null && activeMoodId.trim().isNotEmpty) ...[
                  const SizedBox(width: 8),
                  LvMoodBadge(
                    moodId: activeMoodId,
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
              onRefresh: () => viewingPartner
                  ? ref.read(lvAppProvider.notifier).refreshPartnerSnapshots()
                  : ref.read(lvAppProvider.notifier).refreshMyTelemetryNow(),
              child: waitingForCloudReport
                  ? _WaitingPartnerReportEmptyState(
                      partnerName: peopleSnap.partnerNickname,
                      isRefreshing: _isRefreshingEmpty,
                      onRefresh: () => _handleEmptyRefresh(isSolo: false),
                    )
                  : showLocalEmptyOnly
                      ? _LocalZeroDataEmptyState(
                          avatarKey: peopleSnap.myAvatarKey,
                          avatarImageB64: peopleSnap.myAvatarB64,
                          dayLabel: dateTitleLabel,
                          isIos: isIos,
                          usageStatsGranted: sessionSnap.usageStatsGranted,
                          isRefreshing: _isRefreshingEmpty,
                          onRefresh: () => _handleEmptyRefresh(isSolo: true),
                          onOpenPermissions: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const PermissionWizardScreen(),
                            ),
                          ),
                        )
                      : ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                          children: [
                            // 1–4. Daily stays, phone usage, network & sensitive summary
                            // Show a gentle zero-data guide instead of a wall of 0时00分
                            // when viewing self on an empty day that still has weekly data.
                            if (!viewingPartner && report.isEmpty) ...[
                              LvSurfaceCard(
                                key: const ValueKey('local-zero-day-inline-card'),
                                radius: 22,
                                padding: const EdgeInsets.all(18),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        LvAvatarView(
                                          imageBase64: peopleSnap.myAvatarB64,
                                          avatarKey: peopleSnap.myAvatarKey,
                                          size: 40,
                                          borderColor: LvColors.limePrimary,
                                          borderWidth: 2,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '$dateTitleLabel还没有采集到本机使用数据',
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w800,
                                                  color: adaptive.textPrimary,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                isIos
                                                    ? 'iOS 系统沙盒限制不开放跨应用时长，已为你保留网络、足迹与步态守护'
                                                    : '稍后刷新或开启使用统计权限，即可查看当日亮屏与网络节律',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  height: 1.4,
                                                  color: adaptive.textSecondary,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        LvTactileButton(
                                          height: 44,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          icon: Icons.refresh_rounded,
                                          label: '刷新看看',
                                          backgroundColor: LvColors.limePrimary,
                                          foregroundColor: LvColors.charcoal,
                                          loading: _isRefreshingEmpty,
                                          onPressed: () =>
                                              _handleEmptyRefresh(isSolo: true),
                                        ),
                                        if (!isIos &&
                                            !sessionSnap.usageStatsGranted)
                                          LvTactileButton(
                                            height: 44,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                            ),
                                            icon: Icons
                                                .health_and_safety_outlined,
                                            label: '权限守护体检',
                                            backgroundColor:
                                                adaptive.cardElevated,
                                            foregroundColor:
                                                adaptive.textPrimary,
                                            borderColor: adaptive.hairline,
                                            onPressed: () =>
                                                Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    const PermissionWizardScreen(),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 20),
                            ] else ...[
                              // 1. Places stayed summary header + adaptive horizontal mini-route cards
                              LvSectionHeader(
                                title: viewingPartner
                                    ? '对方$dayWord停留 ${stays.length} 个地方'
                                    : '我$dayWord停留 ${stays.length} 个地方',
                                subtitle: stays.isEmpty
                                    ? '有新停留点时会自动归类到这里'
                                    : '点击卡片可直接查看当天足迹路线',
                                badge:
                                    stays.isNotEmpty ? '$shortDayWord停留' : null,
                              ),
                              if (stays.isEmpty)
                                LvSurfaceCard(
                                  elevated: false,
                                  color: adaptive.cardElevated,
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
                                          '$dateTitleLabel还没有检测到超过 5 分钟的停留点。',
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: adaptive.textSecondary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  child: IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (int idx = 0;
                                            idx < stays.length;
                                            idx++) ...[
                                          if (idx > 0)
                                            const SizedBox(width: 12),
                                          _StayMiniRouteCard(
                                            stay: stays[idx],
                                            variantIndex: idx,
                                            startTimeLabel: _timeFmt.format(
                                              stays[idx].startTime.toLocal(),
                                            ),
                                            onTap: () => ref
                                                .read(lvAppProvider.notifier)
                                                .requestTabNavigation(
                                                  2,
                                                  focusPlace:
                                                      stays[idx].placeLabel,
                                                  focusIsPartner:
                                                      viewingPartner,
                                                ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),

                              const SizedBox(height: 18),

                              // 2. Signature asymmetric phone usage grid (adaptive height, zero clipping!)
                              const LvSectionHeader(
                                title: '手机使用记录',
                                subtitle: '亮屏总时长与解锁节奏一览',
                              ),
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    // Left crisp Screen Time Donut card
                                    Expanded(
                                      flex: 11,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: 196,
                                        ),
                                        child: LvSurfaceCard(
                                          color: adaptive.card,
                                          radius: 20,
                                          padding: const EdgeInsets.all(15),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Row(
                                                children: [
                                                  _GreenDot(
                                                    color: isDark
                                                        ? LvColors.limePrimary
                                                        : LvColors.limeDeep,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Expanded(
                                                    child: Text(
                                                      '屏幕使用时间',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 12.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: adaptive
                                                            .textSecondary,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 12),
                                              Center(
                                                child: TweenAnimationBuilder<
                                                    double>(
                                                  tween: Tween<double>(
                                                    begin: 0.0,
                                                    end: screenProgress,
                                                  ),
                                                  duration: const Duration(
                                                    milliseconds: 620,
                                                  ),
                                                  curve: Curves.easeOutCubic,
                                                  builder:
                                                      (context, animVal, _) {
                                                    return SizedBox(
                                                      width: 116,
                                                      height: 116,
                                                      child: CustomPaint(
                                                        painter:
                                                            _DonutRingPainter(
                                                          progress: animVal,
                                                          trackColor:
                                                              adaptive.divider,
                                                          arcColor: isDark
                                                              ? LvColors
                                                                  .limePrimary
                                                              : LvColors
                                                                  .limeDeep,
                                                        ),
                                                        child: Center(
                                                          child: Padding(
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 12,
                                                            ),
                                                            child: FittedBox(
                                                              fit: BoxFit
                                                                  .scaleDown,
                                                              child: Column(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Text(
                                                                    report
                                                                        .formattedScreenTime,
                                                                    textAlign:
                                                                        TextAlign
                                                                            .center,
                                                                    style:
                                                                        TextStyle(
                                                                      fontSize:
                                                                          16,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w800,
                                                                      color: adaptive
                                                                          .textPrimary,
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                    height: 2,
                                                                  ),
                                                                  Text(
                                                                    '$shortDayWord亮屏',
                                                                    style:
                                                                        TextStyle(
                                                                      fontSize:
                                                                          10,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w500,
                                                                      color: adaptive
                                                                          .textMuted,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                            ],
                                          ),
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
                                              watermark:
                                                  LvWatermarkType.padlock,
                                              minHeight: 92,
                                              valueChild: Wrap(
                                                crossAxisAlignment:
                                                    WrapCrossAlignment.end,
                                                spacing: 4,
                                                children: [
                                                  Text(
                                                    '${report.unlockCount}',
                                                    style: TextStyle(
                                                      fontSize: 28,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      color:
                                                          adaptive.textPrimary,
                                                      height: 1.0,
                                                    ),
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      bottom: 2,
                                                    ),
                                                    child: Text(
                                                      '次',
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: adaptive
                                                            .textSecondary,
                                                      ),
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
                                              minHeight: 92,
                                              valueChild: Text(
                                                report.formattedLastUnlockAgo,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 21,
                                                  fontWeight: FontWeight.w900,
                                                  color: adaptive.textPrimary,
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

                              // 3. Network switch intervals card with date-aware heading & copy
                              _NetworkTimelineCard(
                                intervals: report.networkIntervals,
                                timeFmt: _timeFmt,
                                dayLabel: dateTitleLabel,
                                isToday: isToday,
                              ),

                              const SizedBox(height: 14),

                              // 4. Bottom 2-column summary: App Opens & Sensitive Records (adaptive minHeight)
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _WatermarkMetricCard(
                                        label: '打开绿了么',
                                        watermark: LvWatermarkType.eye,
                                        minHeight: 98,
                                        valueChild: Wrap(
                                          crossAxisAlignment:
                                              WrapCrossAlignment.end,
                                          spacing: 4,
                                          children: [
                                            Text(
                                              '${report.appOpenCount}',
                                              style: TextStyle(
                                                fontSize: 24,
                                                fontWeight: FontWeight.w900,
                                                color: adaptive.textPrimary,
                                              ),
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 2,
                                              ),
                                              child: Text(
                                                '次',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: adaptive.textSecondary,
                                                ),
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
                                        minHeight: 98,
                                        backgroundColor:
                                            report.sensitiveCount > 0
                                                ? adaptive.dangerSoft
                                                : adaptive.card,
                                        borderColor: report.sensitiveCount > 0
                                            ? adaptive.dangerText
                                                .withValues(alpha: 0.28)
                                            : adaptive.hairline,
                                        labelColor: report.sensitiveCount > 0
                                            ? adaptive.dangerText
                                            : adaptive.textSecondary,
                                        watermarkColor:
                                            report.sensitiveCount > 0
                                                ? adaptive.dangerText
                                                : adaptive.textPrimary,
                                        showChevron: true,
                                        onTap: () => _showSensitiveSheet(
                                          context,
                                          report.sensitiveEvents,
                                          dayLabel: dateTitleLabel,
                                          isToday: isToday,
                                        ),
                                        valueChild: Wrap(
                                          crossAxisAlignment:
                                              WrapCrossAlignment.end,
                                          spacing: 4,
                                          children: [
                                            Text(
                                              '${report.sensitiveCount}',
                                              style: TextStyle(
                                                fontSize: 24,
                                                fontWeight: FontWeight.w900,
                                                color: report.sensitiveCount > 0
                                                    ? adaptive.dangerText
                                                    : adaptive.textPrimary,
                                              ),
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 2,
                                              ),
                                              child: Text(
                                                '次',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color:
                                                      report.sensitiveCount > 0
                                                          ? adaptive.dangerText
                                                          : adaptive
                                                              .textSecondary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 22),
                            ],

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

                            // 6. OS-level App Usage distribution (with iOS privacy branching)
                            LvSurfaceCard(
                              radius: 22,
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.apps_rounded,
                                        color: adaptive.textPrimary,
                                        size: 19,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '$shortDayWord应用使用时长',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w800,
                                            color: adaptive.textPrimary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        viewingPartner
                                            ? (isPartnerIosDevice &&
                                                    report.appUsages.isEmpty
                                                ? '对方为 iOS 设备'
                                                : '对方设备统计')
                                            : (isIos && report.appUsages.isEmpty
                                                ? 'iOS 隐私沙盒'
                                                : '本机系统统计'),
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: adaptive.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 14),
                                  if (report.appUsages.isEmpty)
                                    isIos && !viewingPartner
                                        ? _IosSandboxPrivacyNotice()
                                        : Padding(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 6,
                                            ),
                                            child: Text(
                                              viewingPartner
                                                  ? (isPartnerIosDevice
                                                      ? '对方当前使用 ${peopleSnap.partnerDeviceModel}（iOS 设备受系统沙盒限制不开放跨应用统计，已保留网络、足迹与步态守护）。'
                                                      : '对方设备暂未同步应用时长明细：iOS 设备受系统沙盒限制不开放跨应用统计，Android 设备需在权限体检中开启使用统计权限。')
                                                  : '$dateTitleLabel还没有采集到应用时长明细，开启「屏幕与 App 使用时长」权限后即可看到分布。',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                height: 1.48,
                                                color: adaptive.textSecondary,
                                              ),
                                            ),
                                          )
                                  else
                                    for (int i = 0;
                                        i < report.appUsages.length;
                                        i++)
                                      _AppUsageBarRow(
                                        entry: report.appUsages[i],
                                        maxDurationMinutes: maxAppDuration,
                                        isLast:
                                            i == report.appUsages.length - 1,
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
    required String todayKey,
    required ValueChanged<String> onSelect,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.lvCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) {
        final adaptive = ctx.lvColors;
        final maxSheetHeight = MediaQuery.sizeOf(ctx).height * 0.65;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: adaptive.divider,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '选择查看日期',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final day in days.reversed)
                            ChoiceChip(
                              label: Text(
                                day == todayKey ? '$day · 今天' : day,
                              ),
                              selected: day == selected,
                              selectedColor: LvColors.limePrimary,
                              backgroundColor: adaptive.surfaceBg,
                              side: BorderSide(color: adaptive.hairline),
                              labelStyle: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: day == selected
                                    ? LvColors.charcoal
                                    : adaptive.textSecondary,
                              ),
                              onSelected: (_) {
                                onSelect(day);
                                Navigator.pop(ctx);
                              },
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
      },
    );
  }

  void _showSensitiveSheet(
    BuildContext context,
    List<String> events, {
    required String dayLabel,
    required bool isToday,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.lvCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) {
        final adaptive = ctx.lvColors;
        final maxSheetHeight = MediaQuery.sizeOf(ctx).height * 0.72;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: adaptive.divider,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    isToday ? '今天敏感记录明细' : '$dayLabel 敏感记录明细',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (events.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        '$dayLabel一切安好，没有检测到关闭共享、模拟定位或异常离线记录。',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: adaptive.textSecondary,
                          height: 1.48,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: events.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, color: adaptive.divider),
                        itemBuilder: (_, idx) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.shield_outlined,
                            color: adaptive.dangerText,
                          ),
                          title: Text(
                            events[idx],
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: adaptive.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _IosSandboxPrivacyNotice extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Container(
      key: const ValueKey('ios-usage-privacy-notice'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: adaptive.surfaceBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: adaptive.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(
              Icons.privacy_tip_outlined,
              size: 16,
              color: adaptive.limeText,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'iOS 系统沙盒限制不开放跨应用时长，已为你保留网络、足迹与步态守护',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.48,
                fontWeight: FontWeight.w500,
                color: adaptive.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WaitingPartnerReportEmptyState extends StatelessWidget {
  const _WaitingPartnerReportEmptyState({
    required this.partnerName,
    required this.isRefreshing,
    required this.onRefresh,
  });

  final String partnerName;
  final bool isRefreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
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
                  Text(
                    '正在等待 Ta 的今日手机报告同步...',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '等 $partnerName 打开绿了么并授权使用时长权限后，今天的亮屏时长、停留地点和网络记录就会悄悄汇总到这里。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: adaptive.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 20),
                  LvTactileButton(
                    label: '刷新看看',
                    icon: Icons.refresh_rounded,
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    loading: isRefreshing,
                    onPressed: onRefresh,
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

class _LocalZeroDataEmptyState extends StatelessWidget {
  const _LocalZeroDataEmptyState({
    required this.avatarKey,
    required this.avatarImageB64,
    required this.dayLabel,
    required this.isIos,
    required this.usageStatsGranted,
    required this.isRefreshing,
    required this.onRefresh,
    required this.onOpenPermissions,
  });

  final String avatarKey;
  final String? avatarImageB64;
  final String dayLabel;
  final bool isIos;
  final bool usageStatsGranted;
  final bool isRefreshing;
  final VoidCallback onRefresh;
  final VoidCallback onOpenPermissions;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0.0, constraints.maxHeight - 40),
          ),
          child: Center(
            child: LvSurfaceCard(
              key: const ValueKey('local-zero-report-empty-card'),
              radius: 26,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      LvAvatarView(
                        imageBase64: avatarImageB64,
                        avatarKey: avatarKey,
                        size: 62,
                        borderColor: LvColors.limePrimary,
                        borderWidth: 2.5,
                        showShadow: true,
                      ),
                      const Positioned(
                        top: -4,
                        right: -10,
                        child: LvSparkleDoodle(size: 18, color: LvColors.coral),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '$dayLabel还没有采集到本机使用数据',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isIos
                        ? '开启实时定位与网络守护后，你的停留足迹、网络切换和作息节律会自动沉淀在这里。'
                        : '开启使用统计与定位守护权限后，你的亮屏时长、解锁节奏、网络与足迹都会自动整理保存在本机。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: adaptive.textSecondary,
                    ),
                  ),
                  if (isIos) ...[
                    const SizedBox(height: 14),
                    _IosSandboxPrivacyNotice(),
                  ],
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      LvTactileButton(
                        label: '刷新看看',
                        icon: Icons.refresh_rounded,
                        backgroundColor: LvColors.limePrimary,
                        foregroundColor: LvColors.charcoal,
                        loading: isRefreshing,
                        onPressed: onRefresh,
                      ),
                      if (!isIos && !usageStatsGranted)
                        LvTactileButton(
                          label: '权限守护体检',
                          icon: Icons.health_and_safety_outlined,
                          backgroundColor: adaptive.cardElevated,
                          foregroundColor: adaptive.textPrimary,
                          borderColor: adaptive.hairline,
                          onPressed: onOpenPermissions,
                        ),
                    ],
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
    final adaptive = context.lvColors;
    return SizedBox(
      width: 218,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 158),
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
                            isDark: adaptive.isDark,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 10,
                        top: 9,
                        child: LvPillBadge(
                          label: '停留 ${stay.formattedDuration}',
                          backgroundColor: adaptive.card.withValues(alpha: 0.94),
                          foregroundColor: adaptive.coralText,
                          borderColor:
                              adaptive.coralText.withValues(alpha: 0.25),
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
                            color: LvColors.charcoal.withValues(alpha: 0.78),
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        stay.placeLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.28,
                          fontWeight: FontWeight.w800,
                          color: adaptive.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            '查看足迹',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: adaptive.limeText,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 14,
                            color: adaptive.limeText,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniRoutePreviewPainter extends CustomPainter {
  const _MiniRoutePreviewPainter({
    required this.variant,
    required this.isDark,
  });

  final int variant;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = isDark ? const Color(0xFF1F2722) : const Color(0xFFF1F4EC),
    );

    final blockPaint = Paint()
      ..color = isDark ? const Color(0xFF28342A) : const Color(0xFFE4EEDB);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.56, h * 0.14, w * 0.34, h * 0.44),
        const Radius.circular(6),
      ),
      blockPaint,
    );

    final gridPaint = Paint()
      ..color = (isDark ? Colors.white : Colors.white)
          .withValues(alpha: isDark ? 0.10 : 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;

    for (final yFrac in [0.34, 0.72]) {
      canvas.drawLine(Offset(0, h * yFrac), Offset(w, h * yFrac), gridPaint);
    }
    for (final xFrac in [0.24, 0.54, 0.80]) {
      canvas.drawLine(Offset(w * xFrac, 0), Offset(w * xFrac, h), gridPaint);
    }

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

    canvas.drawPath(
      routePath,
      Paint()
        ..color = isDark ? LvColors.limePrimary : LvColors.limeDeep
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );

    canvas.drawCircle(
      Offset(w * 0.08, h * 0.82),
      3.0,
      Paint()..color = isDark ? LvColors.darkTextPrimary : LvColors.charcoal,
    );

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
        ..color = isDark ? LvColors.darkCard : Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniRoutePreviewPainter oldDelegate) =>
      oldDelegate.variant != variant || oldDelegate.isDark != isDark;
}

class _WatermarkMetricCard extends StatelessWidget {
  const _WatermarkMetricCard({
    required this.label,
    required this.watermark,
    required this.valueChild,
    this.minHeight,
    this.backgroundColor,
    this.borderColor,
    this.labelColor,
    this.watermarkColor,
    this.showChevron = false,
    this.onTap,
  });

  final String label;
  final LvWatermarkType watermark;
  final Widget valueChild;
  final double? minHeight;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? labelColor;
  final Color? watermarkColor;
  final bool showChevron;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final resolvedLabelColor = labelColor ?? adaptive.textSecondary;
    final isDanger = resolvedLabelColor == adaptive.dangerText ||
        resolvedLabelColor == LvColors.dangerRed;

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
              color: watermarkColor ?? adaptive.textPrimary,
              opacity: adaptive.isDark ? 0.06 : 0.045,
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
                      color: isDanger
                          ? adaptive.dangerText
                          : (adaptive.isDark
                              ? LvColors.limePrimary
                              : LvColors.limeDeep),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: resolvedLabelColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (showChevron)
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: adaptive.textMuted,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                valueChild,
              ],
            ),
          ),
        ],
      ),
    );

    return LvSurfaceCard(
      padding: EdgeInsets.zero,
      radius: 22,
      color: backgroundColor ?? adaptive.card,
      borderColor: borderColor ?? adaptive.hairline,
      onTap: onTap,
      child: minHeight != null
          ? ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight!),
              child: inner,
            )
          : inner,
    );
  }
}

class _NetworkTimelineCard extends StatelessWidget {
  const _NetworkTimelineCard({
    required this.intervals,
    required this.timeFmt,
    required this.dayLabel,
    required this.isToday,
  });

  final List<NetworkInterval> intervals;
  final DateFormat timeFmt;
  final String dayLabel;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final wifiColor =
        adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep;

    return LvSurfaceCard(
      padding: EdgeInsets.zero,
      radius: 22,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21),
        child: Stack(
          children: [
            Positioned(
              right: -12,
              top: -12,
              child: LvWatermarkIcon(
                type: LvWatermarkType.wifi,
                size: 68,
                color: adaptive.textPrimary,
                opacity: adaptive.isDark ? 0.055 : 0.04,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.wifi_rounded,
                        color: wifiColor,
                        size: 19,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          isToday ? '网络记录' : '网络记录 · $dayLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      _LegendDot(color: wifiColor, label: 'Wi-Fi'),
                      const SizedBox(width: 10),
                      const _LegendDot(color: LvColors.coral, label: '5G/4G'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (intervals.isEmpty)
                    Text(
                      '$dayLabel还没有记录到网络切换。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: adaptive.textSecondary,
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
                                      ? wifiColor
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
                          timeFmt.format(intervals.first.startTime.toLocal()),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: adaptive.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          timeFmt.format(intervals.last.endTime.toLocal()),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: adaptive.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Divider(height: 1, color: adaptive.divider),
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
                                    ? adaptive.limeTint
                                    : adaptive.coralSoft,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                net.isWifi
                                    ? Icons.wifi_rounded
                                    : Icons.signal_cellular_alt_rounded,
                                size: 15,
                                color: net.isWifi
                                    ? adaptive.limeText
                                    : adaptive.coralText,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                net.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: adaptive.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${timeFmt.format(net.startTime.toLocal())} - ${timeFmt.format(net.endTime.toLocal())}',
                              style: TextStyle(
                                fontSize: 12,
                                color: adaptive.textMuted,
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
    final adaptive = context.lvColors;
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
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: adaptive.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _AppUsageBarRow extends StatelessWidget {
  const _AppUsageBarRow({
    required this.entry,
    required this.maxDurationMinutes,
    required this.isLast,
  });

  final AppUsageEntry entry;
  final int maxDurationMinutes;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final denominator = math.max(1, maxDurationMinutes);
    final targetRatio = (entry.durationMinutes / denominator).clamp(0.08, 1.0);
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        entry.appName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: adaptive.textPrimary,
                        ),
                      ),
                    ),
                    if (entry.isVideoOrSocial) ...[
                      const SizedBox(width: 6),
                      LvPillBadge(
                        label: '视频娱乐',
                        backgroundColor: adaptive.coralSoft,
                        foregroundColor: adaptive.coralText,
                        fontSize: 9.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${entry.durationMinutes} 分钟 · 打开 ${entry.openCount} 次',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: adaptive.textSecondary,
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
                  backgroundColor: adaptive.surfaceBg,
                  color: entry.isVideoOrSocial
                      ? LvColors.coral
                      : (adaptive.isDark
                          ? LvColors.limePrimary
                          : LvColors.limeDeep),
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
  const _DonutRingPainter({
    required this.progress,
    required this.trackColor,
    required this.arcColor,
  });

  final double progress;
  final Color trackColor;
  final Color arcColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9.5
      ..strokeCap = StrokeCap.round;

    final arcPaint = Paint()
      ..color = arcColor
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
      oldDelegate.progress != progress ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.arcColor != arcColor;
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
    final adaptive = context.lvColors;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: adaptive.card,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: adaptive.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SwitcherChip(
            selected: viewingPartner,
            label: 'Ta 的报告',
            avatarKey: partnerAvatarKey,
            avatarB64: partnerAvatarB64,
            onTap: onSelectPartner,
          ),
          const SizedBox(width: 2),
          _SwitcherChip(
            selected: !viewingPartner,
            label: '我的报告',
            avatarKey: myAvatarKey,
            avatarB64: myAvatarB64,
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
    required this.onTap,
  });

  final bool selected;
  final String label;
  final String avatarKey;
  final String? avatarB64;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final activeBg =
        adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal;
    final activeFg =
        adaptive.isDark ? LvColors.charcoal : LvColors.limePrimary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LvAvatarView(
              imageBase64: avatarB64,
              avatarKey: avatarKey,
              size: 18,
              borderColor: selected ? activeFg : adaptive.hairline,
              borderWidth: 1.2,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: selected ? activeFg : adaptive.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Editorial Sleep Rhythm Card ("昨夜作息节奏") showing last-night active time,
/// morning first unlock time, neutral empty-data badge when no data exists,
/// and WCAG AA high-contrast status chips.
class _SleepRhythmCard extends StatelessWidget {
  const _SleepRhythmCard({required this.rhythm});

  final SleepRhythmSummary rhythm;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final hasNoData = rhythm.lastNightActiveLabel == '暂无记录' &&
        rhythm.morningFirstUnlockLabel == '暂无记录';
    final isLate = !hasNoData && rhythm.isLateNight;

    final Color statusBg;
    final Color statusFg;
    final Color statusBorder;
    final String statusLabel;
    final IconData statusIcon;
    final IconData noteIcon;

    if (hasNoData) {
      statusBg = adaptive.surfaceBg;
      statusFg = adaptive.textMuted;
      statusBorder = adaptive.hairline;
      statusLabel = '暂无作息数据';
      statusIcon = Icons.schedule_rounded;
      noteIcon = Icons.info_outline_rounded;
    } else if (isLate) {
      statusBg = adaptive.coralSoft;
      statusFg = adaptive.coralText;
      statusBorder = adaptive.coralText.withValues(alpha: 0.24);
      statusLabel = '偏晚休息';
      statusIcon = Icons.bedtime_rounded;
      noteIcon = Icons.favorite_rounded;
    } else {
      statusBg = adaptive.limeTint;
      statusFg = adaptive.limeText;
      statusBorder = adaptive.limeText.withValues(alpha: 0.24);
      statusLabel = '作息规律';
      statusIcon = Icons.wb_sunny_rounded;
      noteIcon = Icons.check_circle_rounded;
    }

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
                  color: statusBg,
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
              Expanded(
                child: Text(
                  '昨夜作息节奏',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              LvPillBadge(
                label: statusLabel,
                icon: statusIcon,
                backgroundColor: statusBg,
                foregroundColor: statusFg,
                borderColor: statusBorder,
                fontSize: 10.5,
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
                      color: adaptive.surfaceBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isLate
                            ? adaptive.coralText.withValues(alpha: 0.28)
                            : adaptive.hairline,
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
                                color: adaptive.card,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: adaptive.hairline),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.nightlight_round,
                                size: 13,
                                color: isLate
                                    ? adaptive.coralText
                                    : adaptive.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '最晚亮屏',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: adaptive.textSecondary,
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
                                ? adaptive.coralText
                                : adaptive.textPrimary,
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
                      color: adaptive.surfaceBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: adaptive.hairline),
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
                                color: adaptive.card,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: adaptive.hairline),
                              ),
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.wb_sunny_rounded,
                                size: 13,
                                color: LvColors.warningAmber,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '首次解锁',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: adaptive.textSecondary,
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
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: adaptive.textPrimary,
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
              color: adaptive.surfaceBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: adaptive.hairline),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    noteIcon,
                    size: 14,
                    color: statusFg,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    rhythm.sleepQualityNote,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: adaptive.textPrimary,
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

/// Editorial 7-Day Usage Trend Bar Chart Card ("近 7 天用机趋势") with a cached
/// custom painter, collision-free dashed average line, interactive day
/// selection, and segmented toggle between screen time and unlock count.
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
    final adaptive = context.lvColors;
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
        .toList(growable: false);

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
              _GreenDot(
                color: adaptive.isDark
                    ? LvColors.limePrimary
                    : LvColors.limeDeep,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '近 7 天用机趋势',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Segmented metric toggle: 屏幕时长 vs 解锁次数
              Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: adaptive.surfaceBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: adaptive.hairline),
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
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '近 7 天还没有足够的同步记录，保持使用后会自动生成用机趋势柱状图。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: adaptive.textSecondary,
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
                        backgroundColor: adaptive.limeTint,
                        foregroundColor: adaptive.limeText,
                        borderColor: adaptive.limeText.withValues(alpha: 0.22),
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
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: adaptive.textSecondary,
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
                        height: 142,
                        width: double.infinity,
                        child: CustomPaint(
                          painter: _WeeklyTrendBarChartPainter(
                            values: rawValues,
                            highlightedIndex: highlightedIdx,
                            showUnlocks: showUnlocks,
                            averageValue: avgVal,
                            animProgress: animVal,
                            isDark: adaptive.isDark,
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
                                ? adaptive.textPrimary
                                : adaptive.textMuted,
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
    final adaptive = context.lvColors;
    final activeBg =
        adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal;
    final activeFg =
        adaptive.isDark ? LvColors.charcoal : LvColors.limePrimary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: selected ? activeFg : adaptive.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _WeeklyTrendBarChartPainter extends CustomPainter {
  _WeeklyTrendBarChartPainter({
    required this.values,
    required this.highlightedIndex,
    required this.showUnlocks,
    required this.averageValue,
    required this.animProgress,
    required this.isDark,
  });

  final List<double> values;
  final int highlightedIndex;
  final bool showUnlocks;
  final double averageValue;
  final double animProgress;
  final bool isDark;

  // Static reusable Paints & TextPainter caches so 60fps bar animation frames
  // perform zero Paint allocations and zero redundant TextPainter layouts!
  static final Paint _lightBaselinePaint = Paint()
    ..color = LvColors.divider
    ..strokeWidth = 1.0;
  static final Paint _darkBaselinePaint = Paint()
    ..color = LvColors.darkDivider
    ..strokeWidth = 1.0;

  static final Paint _lightDashPaint = Paint()
    ..color = LvColors.limeDeep.withValues(alpha: 0.45)
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;
  static final Paint _darkDashPaint = Paint()
    ..color = LvColors.limePrimary.withValues(alpha: 0.48)
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;

  static final Paint _lightAvgPillPaint = Paint()
    ..color = LvColors.limeTint.withValues(alpha: 0.94);
  static final Paint _darkAvgPillPaint = Paint()
    ..color = LvColors.darkLimeTint.withValues(alpha: 0.94);

  static final Paint _lightHighlightBarPaint = Paint()
    ..color = LvColors.charcoal;
  static final Paint _darkHighlightBarPaint = Paint()
    ..color = LvColors.limePrimary;

  static final Paint _lightNormalBarPaint = Paint()
    ..color = const Color(0xFFD6E4CA);
  static final Paint _darkNormalBarPaint = Paint()
    ..color = const Color(0xFF33442A);

  static final Paint _lightEmptyBarPaint = Paint()..color = LvColors.divider;
  static final Paint _darkEmptyBarPaint = Paint()..color = LvColors.darkDivider;

  static final TextPainter _lightAvgLabelPainter = TextPainter(
    text: const TextSpan(
      text: '均值',
      style: TextStyle(
        fontSize: 9.5,
        fontWeight: FontWeight.w800,
        color: LvColors.limeText,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  static final TextPainter _darkAvgLabelPainter = TextPainter(
    text: const TextSpan(
      text: '均值',
      style: TextStyle(
        fontSize: 9.5,
        fontWeight: FontWeight.w800,
        color: LvColors.darkLimeText,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  static final Map<String, TextPainter> _valuePainterCache = {};

  static TextPainter _cachedValuePainter(String label, {required bool isDark}) {
    final key = '${isDark ? 'd' : 'l'}:$label';
    final cached = _valuePainterCache[key];
    if (cached != null) return cached;
    if (_valuePainterCache.length > 64) {
      _valuePainterCache.clear();
    }
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: isDark ? LvColors.darkTextPrimary : LvColors.charcoal,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _valuePainterCache[key] = painter;
    return painter;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    const topPadding = 24.0;
    const bottomPadding = 6.0;
    final chartTop = topPadding;
    final chartBottom = size.height - bottomPadding;
    final chartHeight = math.max(12.0, chartBottom - chartTop);

    final rawMax = values.fold<double>(0.0, math.max);
    final minCeiling = showUnlocks ? 10.0 : 60.0;
    final maxScale = math.max(minCeiling, rawMax * 1.18);

    // Subtle baseline rule
    canvas.drawLine(
      Offset(0, chartBottom),
      Offset(size.width, chartBottom),
      isDark ? _darkBaselinePaint : _lightBaselinePaint,
    );

    // Compute average pill geometry FIRST on the side OPPOSITE the highlighted
    // bar so "均值" NEVER collides with the rightmost "今天" bar's value label!
    final placeAvgOnLeft =
        values.length >= 2 && highlightedIndex >= values.length / 2;
    RRect? avgPillRRect;

    if (averageValue > 0) {
      final avgRatio = (averageValue / maxScale).clamp(0.0, 1.0);
      final avgY = chartBottom - chartHeight * avgRatio;
      final avgPainter =
          isDark ? _darkAvgLabelPainter : _lightAvgLabelPainter;
      final pillW = avgPainter.width + 8;
      final pillH = avgPainter.height + 3;
      final pillTop = (avgY - pillH / 2).clamp(2.0, chartBottom - pillH);
      final pillLeft = placeAvgOnLeft ? 0.0 : size.width - pillW;

      final dashPaint = isDark ? _darkDashPaint : _lightDashPaint;
      const dashWidth = 5.0;
      const dashGap = 4.0;
      final double lineStart = placeAvgOnLeft ? pillW + 4.0 : 2.0;
      final double lineEnd =
          placeAvgOnLeft ? size.width - 2.0 : size.width - pillW - 4.0;

      double x = lineStart;
      while (x < lineEnd) {
        final endX = math.min(x + dashWidth, lineEnd);
        canvas.drawLine(Offset(x, avgY), Offset(endX, avgY), dashPaint);
        x += dashWidth + dashGap;
      }

      avgPillRRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(pillLeft, pillTop, pillW, pillH),
        const Radius.circular(6),
      );
      canvas.drawRRect(
        avgPillRRect,
        isDark ? _darkAvgPillPaint : _lightAvgPillPaint,
      );
      avgPainter.paint(
        canvas,
        Offset(avgPillRRect.left + 4, avgPillRRect.top + 1.5),
      );
    }

    // Bars
    final colW = size.width / values.length;
    final barW = (colW * 0.48).clamp(16.0, 28.0);
    final cornerRadius = Radius.circular(math.min(9.0, barW * 0.45));
    final highlightPaint =
        isDark ? _darkHighlightBarPaint : _lightHighlightBarPaint;
    final normalPaint = isDark ? _darkNormalBarPaint : _lightNormalBarPaint;
    final emptyPaint = isDark ? _darkEmptyBarPaint : _lightEmptyBarPaint;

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
        canvas.drawRRect(rrect, highlightPaint);

        final String valueLabel = showUnlocks
            ? '${val.round()}次'
            : (val >= 60
                ? '${(val / 60.0).toStringAsFixed(1)}h'
                : '${val.round()}m');
        final valPainter = _cachedValuePainter(valueLabel, isDark: isDark);

        final double labelX = (cx - valPainter.width / 2)
            .clamp(0.0, math.max(0.0, size.width - valPainter.width))
            .toDouble();
        double labelY = math.max(0.0, top - valPainter.height - 5);

        // Final collision safeguard for tiny 1–2 bar charts.
        if (avgPillRRect != null) {
          final labelRect = Rect.fromLTWH(
            labelX,
            labelY,
            valPainter.width,
            valPainter.height,
          );
          if (labelRect.overlaps(avgPillRRect.outerRect.inflate(2))) {
            labelY = math.max(0.0, avgPillRRect.top - valPainter.height - 3);
          }
        }
        valPainter.paint(canvas, Offset(labelX, labelY));
      } else {
        canvas.drawRRect(rrect, val <= 0 ? emptyPaint : normalPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _WeeklyTrendBarChartPainter oldDelegate) {
    if (oldDelegate.highlightedIndex != highlightedIndex ||
        oldDelegate.showUnlocks != showUnlocks ||
        oldDelegate.averageValue != averageValue ||
        oldDelegate.animProgress != animProgress ||
        oldDelegate.isDark != isDark ||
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
/// place name, visit count, high-contrast proportional stay bar, and total time.
class _WeeklyTopPlacesCard extends StatelessWidget {
  const _WeeklyTopPlacesCard({
    required this.places,
    required this.onTapPlace,
  });

  final List<FrequentPlaceStat> places;
  final ValueChanged<String> onTapPlace;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final topMinutes =
        places.isEmpty ? 1 : math.max(1, places.first.totalMinutes);

    return LvSurfaceCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.explore_rounded,
                color: adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep,
                size: 19,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '本周常去 Top 3',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '近 7 天停留统计',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: adaptive.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (places.isEmpty)
            Row(
              children: [
                const LvPlaceCategoryIcon(category: 'custom', size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '本周还没有统计到常去地点，足迹同步后会自动归类排行。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: adaptive.textSecondary,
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
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Divider(height: 1, color: adaptive.divider),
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
    final adaptive = context.lvColors;
    final Color rankBg = switch (rank) {
      1 => adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal,
      2 => adaptive.coralSoft,
      _ => adaptive.limeTint,
    };
    final Color rankFg = switch (rank) {
      1 => adaptive.isDark ? LvColors.charcoal : LvColors.limePrimary,
      2 => adaptive.coralText,
      _ => adaptive.limeText,
    };
    // High-contrast progress bar colors (Rank 3 upgraded from faint neon-lime
    // to crisp botanical green for effortless readability on light & dark!).
    final Color barColor = switch (rank) {
      1 => adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep,
      2 => LvColors.coral,
      _ => adaptive.isDark ? LvColors.darkLimeText : LvColors.limeText,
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
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Text(
                      '到访 ${stat.visitCount} 次',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: adaptive.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 5.5,
                          backgroundColor: adaptive.surfaceBg,
                          color: barColor,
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
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w900,
                  color: adaptive.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '累计停留',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: adaptive.textMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
