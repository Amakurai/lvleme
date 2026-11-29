import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Foolproof one-tap permission health checklist guiding users to grant
/// location, background location, notifications, phone state, usage stats,
/// and battery optimization whitelist with live auto-refresh on app resume.
class PermissionWizardScreen extends ConsumerStatefulWidget {
  const PermissionWizardScreen({super.key, this.isModal = false});

  /// When true, renders as a full-screen post-pairing onboarding overlay whose
  /// completion calls [LvAppController.dismissPermissionWizard]. When false,
  /// renders as a pushed route from Settings.
  final bool isModal;

  @override
  ConsumerState<PermissionWizardScreen> createState() =>
      _PermissionWizardScreenState();
}

class _PermissionWizardScreenState extends ConsumerState<PermissionWizardScreen>
    with WidgetsBindingObserver {
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshHealth();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshHealth();
    }
  }

  Future<void> _refreshHealth() async {
    if (!mounted || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(lvAppProvider.notifier).refreshPermissionHealth();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _handleComplete() async {
    if (widget.isModal) {
      await ref.read(lvAppProvider.notifier).dismissPermissionWizard();
    } else if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    final health = app.permissionHealth;
    final bridge = ref.read(telemetryBridgeProvider);

    final items = <_PermissionChecklistItem>[
      _PermissionChecklistItem(
        title: '实时定位',
        subtitle: '在地图上精准呈现你们的位置与距离，支持到家、到公司自动报备',
        icon: Icons.my_location_rounded,
        tintBg: LvColors.limeTint,
        tintFg: LvColors.limeDeep,
        granted: health.fineLocation,
        onRequest: () async {
          await bridge.requestCorePermissions();
          await _refreshHealth();
        },
      ),
      _PermissionChecklistItem(
        title: '后台持续定位',
        subtitle: '锁屏或切到其他应用时也能顺畅记录足迹，请在系统弹窗选「始终允许」',
        icon: Icons.explore_rounded,
        tintBg: const Color(0xFFE4F0FF),
        tintFg: LvColors.infoBlue,
        granted: health.backgroundLocation,
        onRequest: () async {
          await bridge.requestBackgroundLocationPermission();
          await _refreshHealth();
        },
      ),
      _PermissionChecklistItem(
        title: '报备与消息通知',
        subtitle: '收到 Ta 发来的照片、拍一拍或到家提醒时，第一时间轻柔通知你',
        icon: Icons.notifications_active_rounded,
        tintBg: LvColors.coralSoft,
        tintFg: LvColors.coral,
        granted: health.notifications,
        onRequest: () async {
          await bridge.requestCorePermissions();
          await _refreshHealth();
        },
      ),
      _PermissionChecklistItem(
        title: '通话状态时长',
        subtitle: '仅在通话结束时记录通话时长用于贴心报备，绝不读取联系人或录音',
        icon: Icons.call_rounded,
        tintBg: const Color(0xFFEEE8FF),
        tintFg: const Color(0xFF6E56CF),
        granted: health.phoneState,
        onRequest: () async {
          await bridge.requestCorePermissions();
          await _refreshHealth();
        },
      ),
      _PermissionChecklistItem(
        title: '屏幕与 App 使用时长',
        subtitle: '汇总每日亮屏时长与常用应用分布，前往系统列表勾选「绿了么」即可',
        icon: Icons.bar_chart_rounded,
        tintBg: const Color(0xFFFFF4DC),
        tintFg: const Color(0xFFC97A00),
        granted: health.usageStats,
        onRequest: () async {
          await bridge.openUsageStatsSettings();
        },
      ),
      _PermissionChecklistItem(
        title: '电池后台防杀白名单',
        subtitle: '允许绿了么在后台轻量化常驻，防止息屏后实时位置与紧急响铃掉线',
        icon: Icons.battery_saver_rounded,
        tintBg: LvColors.limeTint,
        tintFg: LvColors.limeDeep,
        granted: health.batteryOptimizationIgnored,
        onRequest: () async {
          await bridge.openBatteryOptimizationSettings();
        },
      ),
    ];

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.isModal,
        title: const Text('权限守护体检'),
        actions: [
          if (widget.isModal)
            TextButton(
              onPressed: _handleComplete,
              child: const Text(
                '稍后再说',
                style: TextStyle(
                  color: LvColors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          else
            IconButton(
              tooltip: '重新检测',
              onPressed: _refreshing ? null : _refreshHealth,
              icon: _refreshing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: LvColors.charcoal,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                _HealthProgressHeroCard(
                  health: health,
                  refreshing: _refreshing,
                  onRefresh: _refreshHealth,
                ),
                const SizedBox(height: 16),
                const LvSectionHeader(
                  title: '逐项点亮守护权限',
                  subtitle: '前往系统设置开启后，切回绿了么会自动更新状态',
                ),
                for (int i = 0; i < items.length; i++) ...[
                  _PermissionStepCard(
                    index: i + 1,
                    item: items[i],
                  ),
                  if (i < items.length - 1) const SizedBox(height: 10),
                ],
                const SizedBox(height: 16),
                const _DomesticRomKeepAliveCard(),
                const SizedBox(height: 12),
                LvSurfaceCard(
                  color: LvColors.surfaceElevated,
                  elevated: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        size: 18,
                        color: LvColors.limeDeep,
                      ),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '所有权限仅在你们双方知情且配对的前提下运行，随时可在「设置」里透明暂停或关闭任意一项。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.45,
                            color: LvColors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Sticky bottom CTA dock
          Container(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              16,
              MediaQuery.of(context).padding.bottom + 14,
            ),
            decoration: BoxDecoration(
              color: LvColors.cardWhite,
              border: const Border(
                top: BorderSide(color: LvColors.cardBorder),
              ),
              boxShadow: [
                BoxShadow(
                  color: LvColors.charcoal.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, -3),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LvTactileButton(
                  expanded: true,
                  height: 50,
                  backgroundColor: health.isAllGranted
                      ? LvColors.limePrimary
                      : LvColors.charcoal,
                  foregroundColor: health.isAllGranted
                      ? LvColors.charcoal
                      : LvColors.limePrimary,
                  icon: health.isAllGranted
                      ? Icons.check_circle_rounded
                      : Icons.arrow_forward_rounded,
                  label: widget.isModal ? '完成并进入主屏' : '完成并返回',
                  onPressed: _handleComplete,
                ),
                if (widget.isModal && !health.isAllGranted) ...[
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: _handleComplete,
                    child: const Text(
                      '稍后再说，先进入主屏看看',
                      style: TextStyle(
                        fontSize: 13,
                        color: LvColors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HealthProgressHeroCard extends StatelessWidget {
  const _HealthProgressHeroCard({
    required this.health,
    required this.refreshing,
    required this.onRefresh,
  });

  final PermissionHealthSnapshot health;
  final bool refreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final allReady = health.isAllGranted;

    return LvSurfaceCard(
      gradient: LvColors.limeBannerGradient,
      radius: 26,
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween<double>(end: health.completionRatio.clamp(0.0, 1.0)),
            duration: const Duration(milliseconds: 520),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) {
              return SizedBox(
                width: 82,
                height: 82,
                child: CustomPaint(
                  painter: _HealthRingPainter(progress: value),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${health.grantedCount}/${health.totalCount}',
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: LvColors.charcoal,
                            height: 1.0,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          allReady ? '已满分' : '已就绪',
                          style: const TextStyle(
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
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${health.grantedCount}/${health.totalCount} 项守护已就绪',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          color: LvColors.charcoal,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const LvSparkleDoodle(size: 18, color: LvColors.coral),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  allReady
                      ? '所有权限都已稳妥就位，后台定位、每日报告与紧急响铃都会顺畅工作。'
                      : '顺手把下面几项打开，就能放心把到家提醒和足迹记录交给绿了么。',
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: LvColors.charcoalSoft,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: refreshing ? null : onRefresh,
                  child: LvPillBadge(
                    label: refreshing ? '正在检测权限...' : '点此刷新检测结果',
                    icon: Icons.refresh_rounded,
                    backgroundColor: LvColors.charcoal,
                    foregroundColor: LvColors.limePrimary,
                    fontSize: 11,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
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

class _PermissionChecklistItem {
  const _PermissionChecklistItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.tintBg,
    required this.tintFg,
    required this.granted,
    required this.onRequest,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color tintBg;
  final Color tintFg;
  final bool granted;
  final Future<void> Function() onRequest;
}

class _PermissionStepCard extends StatelessWidget {
  const _PermissionStepCard({
    required this.index,
    required this.item,
  });

  final int index;
  final _PermissionChecklistItem item;

  @override
  Widget build(BuildContext context) {
    return LvSurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      radius: 20,
      color: item.granted ? LvColors.surfaceElevated : LvColors.cardWhite,
      borderColor: item.granted
          ? LvColors.limeDeep.withValues(alpha: 0.24)
          : LvColors.cardBorder,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: item.granted ? LvColors.limeTint : item.tintBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: LvColors.charcoal.withValues(alpha: 0.06),
              ),
            ),
            child: Icon(
              item.granted ? Icons.check_rounded : item.icon,
              size: 22,
              color: item.granted ? LvColors.limeDeep : item.tintFg,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '$index. ${item.title}',
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: LvColors.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  item.subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.38,
                    color: LvColors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (item.granted)
            const LvPillBadge(
              label: '已开启',
              icon: Icons.check_circle_rounded,
              backgroundColor: LvColors.limeTint,
              foregroundColor: LvColors.limeDeep,
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              fontSize: 11.5,
            )
          else
            LvTactileButton(
              label: '去开启',
              backgroundColor: LvColors.limePrimary,
              foregroundColor: LvColors.charcoal,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              onPressed: () => item.onRequest(),
            ),
        ],
      ),
    );
  }
}

class _DomesticRomKeepAliveCard extends StatefulWidget {
  const _DomesticRomKeepAliveCard();

  @override
  State<_DomesticRomKeepAliveCard> createState() =>
      _DomesticRomKeepAliveCardState();
}

class _DomesticRomKeepAliveCardState extends State<_DomesticRomKeepAliveCard> {
  bool _expanded = false;

  static const _generalSteps = [
    (
      step: '1',
      title: '后台任务卡片上锁',
      detail: '上滑进入最近任务列表，下拉或长按「绿了么」卡片点一下小锁图标，防止一键清理把定位服务清掉。',
    ),
    (
      step: '2',
      title: '打开「允许自启动」',
      detail: '在系统「应用管理 → 绿了么」里开启自启动与后台关联启动，重启手机后也能安静恢复守护。',
    ),
    (
      step: '3',
      title: '关闭智能省电限制',
      detail: '把电池省电策略从「智能限制」改成「无限制 / 允许完全后台行为」，息屏一整晚也不会断连。',
    ),
  ];

  static const _brandGuides = [
    (
      brand: '小米 / Redmi',
      os: '澎湃 OS / MIUI',
      steps: '手机管家 → 应用管理 → 绿了么 → 打开「自启动」，省电策略选「无限制」，多任务卡片长按点小锁。',
    ),
    (
      brand: '华为 / 荣耀',
      os: 'HarmonyOS / MagicOS',
      steps: '设置 → 应用和服务 → 应用启动管理 → 关闭绿了么的「自动管理」，手动勾选「允许自启动」与「允许后台活动」。',
    ),
    (
      brand: 'OPPO / 一加 / 真我',
      os: 'ColorOS',
      steps: '设置 → 应用 → 自启动勾选绿了么；电池 → 应用耗电管理设为「允许完全后台行为」，多任务右上角点「锁定」。',
    ),
    (
      brand: 'vivo / iQOO',
      os: 'OriginOS',
      steps: 'i 管家 → 应用管理 → 权限管理 → 开启「自启动」；电池 → 后台耗电管理设为「允许后台高耗电」，多任务下拉加锁。',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return LvSurfaceCard(
      padding: EdgeInsets.zero,
      radius: 22,
      borderColor: _expanded
          ? LvColors.limeDeep.withValues(alpha: 0.28)
          : LvColors.cardBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: LvColors.limeTint,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(
                        color: LvColors.charcoal.withValues(alpha: 0.06),
                      ),
                    ),
                    child: const Icon(
                      Icons.tips_and_updates_rounded,
                      size: 20,
                      color: LvColors.limeDeep,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '国产手机后台保活小贴士（小米 / 华为 / OPPO / vivo）',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: LvColors.textPrimary,
                            height: 1.28,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          '多做这三步，息屏一整晚定位与报备也不掉线',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: LvColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 22,
                      color: LvColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Divider(height: 1),
                        const SizedBox(height: 12),
                        const Text(
                          '通用三步防杀设置',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: LvColors.charcoal,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final tip in _generalSteps) ...[
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 20,
                                  height: 20,
                                  margin: const EdgeInsets.only(top: 1),
                                  decoration: const BoxDecoration(
                                    color: LvColors.charcoal,
                                    shape: BoxShape.circle,
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    tip.step,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: LvColors.limePrimary,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        tip.title,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w800,
                                          color: LvColors.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        tip.detail,
                                        style: const TextStyle(
                                          fontSize: 11.8,
                                          height: 1.42,
                                          color: LvColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        const Text(
                          '常见机型直达路径',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: LvColors.charcoal,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (int i = 0; i < _brandGuides.length; i++) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 9,
                            ),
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
                                    Text(
                                      _brandGuides[i].brand,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                        color: LvColors.charcoal,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    LvPillBadge(
                                      label: _brandGuides[i].os,
                                      backgroundColor: LvColors.limeTint,
                                      foregroundColor: LvColors.limeDeep,
                                      fontSize: 9.5,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _brandGuides[i].steps,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    height: 1.42,
                                    color: LvColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (i < _brandGuides.length - 1)
                            const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _HealthRingPainter extends CustomPainter {
  const _HealthRingPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 6;

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8.5
      ..strokeCap = StrokeCap.round;

    final arcPaint = Paint()
      ..color = LvColors.charcoal
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8.5
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);
    if (progress > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HealthRingPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
