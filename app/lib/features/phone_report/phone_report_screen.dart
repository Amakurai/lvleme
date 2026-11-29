import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/geo/stay_clusterer.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Editorial Daily Phone Usage & Stay Summary Dashboard with mini-route
/// preview stay cards, animated screen-time donut, watermark metric tiles,
/// color-coded network timeline bar, and clean cloud empty states.
class PhoneReportScreen extends ConsumerWidget {
  const PhoneReportScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final app = ref.watch(lvAppProvider);
    final clusterer = ref.watch(stayClustererProvider);
    final report = app.selectedDayReport;
    final segments = clusterer.extractSegments(report.trackPoints);
    final stays =
        segments.where((s) => s.type == JourneySegmentType.stay).toList();
    final timeFmt = DateFormat('HH:mm');
    final partnerDays = app.sortedDayKeysFor(partner: true);

    final waitingForCloudReport =
        !app.session.isDemoMode && !app.hasReceivedPartnerReport;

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
              imageBase64: app.partnerState.avatarImageB64,
              avatarKey: app.partnerState.avatarKey,
              size: 34,
              borderColor: LvColors.limePrimary,
              borderWidth: 1.8,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                '${app.partnerState.nickname} 的手机报告',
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
                onTap: partnerDays.length > 1
                    ? () => _showDayPicker(
                          context,
                          days: partnerDays,
                          selected: report.dayKey,
                          onSelect: (k) =>
                              ref.read(lvAppProvider.notifier).selectDayKey(k),
                        )
                    : null,
                child: LvPillBadge(
                  label: report.dayKey,
                  icon: partnerDays.length > 1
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
      body: RefreshIndicator(
        color: LvColors.charcoal,
        backgroundColor: LvColors.limePrimary,
        onRefresh: () =>
            ref.read(lvAppProvider.notifier).refreshPartnerSnapshots(),
        child: waitingForCloudReport
            ? _WaitingPartnerReportEmptyState(
                partnerName: app.partnerState.nickname,
                onRefresh: () =>
                    ref.read(lvAppProvider.notifier).refreshPartnerSnapshots(),
              )
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                children: [
                // 1. Places stayed summary header + horizontal mini-route cards
                LvSectionHeader(
                  title: '对方今天停留 ${stays.length} 个地方',
                  subtitle: stays.isEmpty
                      ? '有新停留点时会自动归类到这里'
                      : '点击卡片可直接查看当天足迹路线',
                  badge: stays.isNotEmpty ? '今日停留' : null,
                ),
                if (stays.isEmpty)
                  LvSurfaceCard(
                    elevated: false,
                    color: LvColors.surfaceElevated,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 18,
                    ),
                    child: const Row(
                      children: [
                        LvPlaceCategoryIcon(category: 'custom', size: 38),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '今天还没有检测到超过 5 分钟的停留点。',
                            style: TextStyle(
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
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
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
                              ),
                        );
                      },
                    ),
                  ),

                const SizedBox(height: 20),

                // 2. Signature asymmetric phone usage grid
                const LvSectionHeader(
                  title: '手机使用记录',
                  subtitle: '亮屏总时长与解锁节奏一览',
                ),
                SizedBox(
                  height: 196,
                  child: Row(
                    children: [
                      // Left large lime-gradient Screen Time Donut card
                      Expanded(
                        flex: 11,
                        child: LvSurfaceCard(
                          gradient: LvColors.limeBannerGradient,
                          radius: 24,
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Row(
                                children: [
                                  _GreenDot(color: LvColors.charcoal),
                                  SizedBox(width: 6),
                                  Text(
                                    '屏幕使用时间',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: LvColors.charcoal,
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
                                  duration: const Duration(milliseconds: 680),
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
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                report.formattedScreenTime,
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                  fontSize: 16.5,
                                                  fontWeight: FontWeight.w900,
                                                  color: LvColors.charcoal,
                                                  letterSpacing: -0.3,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              const Text(
                                                '今日亮屏',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: LvColors.charcoalSoft,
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
                          crossAxisAlignment: CrossAxisAlignment.baseline,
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
                            ? LvColors.dangerRed.withValues(alpha: 0.22)
                            : LvColors.cardBorder,
                        labelColor: report.sensitiveCount > 0
                            ? LvColors.dangerRed
                            : LvColors.textSecondary,
                        watermarkColor: report.sensitiveCount > 0
                            ? LvColors.dangerRed
                            : LvColors.charcoal,
                        showChevron: true,
                        onTap: () =>
                            _showSensitiveSheet(context, report.sensitiveEvents),
                        valueChild: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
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

                const SizedBox(height: 14),

                // 5. Android OS-level App Usage distribution
                LvSurfaceCard(
                  radius: 22,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.apps_rounded,
                            color: LvColors.charcoal,
                            size: 19,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '今日应用使用时长',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: LvColors.textPrimary,
                              ),
                            ),
                          ),
                          Text(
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
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            '今天还没有同步到应用时长明细，开启「屏幕与 App 使用时长」权限后即可看到分布。',
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.45,
                              color: LvColors.textSecondary,
                            ),
                          ),
                        )
                      else
                        for (int i = 0; i < report.appUsages.length; i++)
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

    // Soft pastel warm-mint map base
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFFF0F7E6), Color(0xFFEAF3E2)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, bgPaint);

    // Subtle pastel park block & map street grid
    final blockPaint = Paint()..color = const Color(0xFFDFF0CD);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.56, h * 0.14, w * 0.34, h * 0.44),
        const Radius.circular(8),
      ),
      blockPaint,
    );

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    for (final yFrac in [0.34, 0.72]) {
      canvas.drawLine(Offset(0, h * yFrac), Offset(w, h * yFrac), gridPaint);
    }
    for (final xFrac in [0.24, 0.54, 0.80]) {
      canvas.drawLine(Offset(w * xFrac, 0), Offset(w * xFrac, h), gridPaint);
    }

    // Lime curved route approaching the stay pin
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

    // Soft route halo
    canvas.drawPath(
      routePath,
      Paint()
        ..color = LvColors.limePrimary.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round,
    );
    // Crisp lime route line
    canvas.drawPath(
      routePath,
      Paint()
        ..color = LvColors.limeDeep
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );

    // Start dot
    canvas.drawCircle(
      Offset(w * 0.08, h * 0.82),
      3.5,
      Paint()..color = LvColors.charcoal,
    );

    // Coral pin glow & marker
    final pinPos = Offset(pinX, pinY);
    canvas.drawCircle(
      pinPos,
      12,
      Paint()..color = LvColors.coral.withValues(alpha: 0.22),
    );
    canvas.drawCircle(
      pinPos,
      6.5,
      Paint()..color = LvColors.coral,
    );
    canvas.drawCircle(
      pinPos,
      6.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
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
              size: 68,
              color: watermarkColor ?? LvColors.charcoal,
              opacity: 0.11,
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
                size: 76,
                opacity: 0.08,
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
                                      ? LvColors.limePrimary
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
      ..color = Colors.white.withValues(alpha: 0.50)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 11
      ..strokeCap = StrokeCap.round;

    final arcPaint = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = 11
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
