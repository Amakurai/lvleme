import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Full-screen neon-lime emergency takeover overlay with multi-ring pulsing
/// ripples, illustrated partner avatar, gently shaking ringing bell artwork,
/// reassuring quick-reply pills, and tactile dark "确认收到" button.
class EmergencyOverlayScreen extends StatefulWidget {
  const EmergencyOverlayScreen({
    super.key,
    required this.alert,
    this.partnerAvatarEmoji = 'avatar_cat',
    this.partnerAvatarKey,
    this.partnerAvatarImageB64,
    required this.onAcknowledge,
  });

  final EmergencyAlert alert;
  final String partnerAvatarEmoji;
  final String? partnerAvatarKey;
  final String? partnerAvatarImageB64;
  final VoidCallback onAcknowledge;

  @override
  State<EmergencyOverlayScreen> createState() => _EmergencyOverlayScreenState();
}

class _EmergencyOverlayScreenState extends State<EmergencyOverlayScreen>
    with SingleTickerProviderStateMixin {
  static final DateFormat _timeFmt = DateFormat('HH:mm');
  static const List<({String label, IconData icon})> _quickReplies = [
    (label: '马上回电', icon: Icons.call_rounded),
    (label: '平安勿念，稍后联系', icon: Icons.favorite_rounded),
  ];

  late final AnimationController _rippleCtrl;
  bool _acknowledging = false;

  @override
  void initState() {
    super.initState();
    _rippleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
  }

  @override
  void dispose() {
    _rippleCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleQuickReply(String reply) async {
    if (_acknowledging) return;
    setState(() => _acknowledging = true);
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      await container
          .read(lvAppProvider.notifier)
          .acknowledgeEmergencyWithReply(quickReply: reply);
    } catch (_) {
      widget.onAcknowledge();
    } finally {
      if (mounted) {
        setState(() => _acknowledging = false);
      }
    }
  }

  void _handlePlainAcknowledge() {
    if (_acknowledging) return;
    widget.onAcknowledge();
  }

  ({String avatarKey, String? avatarPhoto}) _resolvePartnerVisual(
    BuildContext context,
  ) {
    if (widget.partnerAvatarImageB64 != null ||
        widget.partnerAvatarKey != null) {
      return (
        avatarKey: LvBrandCatalog.normalizeAvatarKey(
          widget.partnerAvatarKey ?? widget.partnerAvatarEmoji,
        ),
        avatarPhoto: widget.partnerAvatarImageB64,
      );
    }

    try {
      final partner = ProviderScope.containerOf(context, listen: false)
          .read(lvAppProvider)
          .partnerState;
      return (
        avatarKey: LvBrandCatalog.normalizeAvatarKey(partner.avatarKey),
        avatarPhoto: partner.avatarImageB64,
      );
    } catch (_) {
      return (
        avatarKey: LvBrandCatalog.normalizeAvatarKey(widget.partnerAvatarEmoji),
        avatarPhoto: null,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final timeStr = _timeFmt.format(widget.alert.createdAt.toLocal());
    final visual = _resolvePartnerVisual(context);

    return PopScope(
      canPop: false,
      child: Semantics(
        liveRegion: true,
        label: '${widget.alert.senderName} 正在紧急联系你：${widget.alert.message}',
        child: Material(
          color: Colors.transparent,
          child: Container(
            width: double.infinity,
            height: double.infinity,
            decoration: const BoxDecoration(
              gradient: LvColors.emergencyGradient,
            ),
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxHeight < 680;
                  final rippleBoxSize = compact ? 168.0 : 244.0;
                  final avatarSize = compact ? 84.0 : 108.0;

                  return SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: compact ? 12 : 20,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: math.max(
                          0.0,
                          constraints.maxHeight - (compact ? 24 : 40),
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const LvPillBadge(
                            label: '紧急联系 · 静音穿透强提醒',
                            icon: Icons.notifications_active_rounded,
                            backgroundColor: LvColors.charcoal,
                            foregroundColor: LvColors.limePrimary,
                            fontSize: 12,
                            padding: EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 7,
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: compact ? 12 : 20,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Isolated repaint boundary for continuous concentric ripples + bell
                                RepaintBoundary(
                                  child: SizedBox(
                                    width: rippleBoxSize,
                                    height: rippleBoxSize,
                                    child: AnimatedBuilder(
                                      animation: _rippleCtrl,
                                      builder: (context, avatarChild) {
                                        final t = _rippleCtrl.value;
                                        final shakeEnvelope = t < 0.55
                                            ? math.sin((t / 0.55) * math.pi)
                                            : 0.0;
                                        final bellAngle =
                                            math.sin(t * math.pi * 10) *
                                                0.19 *
                                                shakeEnvelope;

                                        return Stack(
                                          alignment: Alignment.center,
                                          children: [
                                            for (final phase in [
                                              0.0,
                                              0.33,
                                              0.66,
                                            ])
                                              _RippleRing(
                                                progress: (t + phase) % 1.0,
                                                baseDiameter: avatarSize - 2,
                                                maxSpread: compact ? 96 : 132,
                                              ),
                                            Stack(
                                              clipBehavior: Clip.none,
                                              alignment: Alignment.center,
                                              children: [
                                                avatarChild!,
                                                Positioned(
                                                  top: -14,
                                                  right: -16,
                                                  child: Transform.rotate(
                                                    angle: bellAngle,
                                                    child: Container(
                                                      width: compact ? 50 : 56,
                                                      height: compact ? 50 : 56,
                                                      decoration: BoxDecoration(
                                                        color: Colors.white,
                                                        shape: BoxShape.circle,
                                                        border: Border.all(
                                                          color: LvColors
                                                              .charcoal
                                                              .withValues(
                                                            alpha: 0.10,
                                                          ),
                                                          width: 1.2,
                                                        ),
                                                        boxShadow: [
                                                          BoxShadow(
                                                            color: LvColors
                                                                .charcoal
                                                                .withValues(
                                                              alpha: 0.12,
                                                            ),
                                                            blurRadius: 10,
                                                            offset:
                                                                const Offset(
                                                              0,
                                                              3,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                      alignment:
                                                          Alignment.center,
                                                      child:
                                                          LvRingingBellIllustration(
                                                        size:
                                                            compact ? 38 : 44,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        );
                                      },
                                      child: LvAvatarView(
                                        imageBase64: visual.avatarPhoto,
                                        avatarKey: visual.avatarKey,
                                        size: avatarSize,
                                        borderColor: Colors.white,
                                        borderWidth: 4,
                                        showShadow: true,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '${widget.alert.senderName} 正在紧急联系你！',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: compact ? 20 : 22,
                                    fontWeight: FontWeight.w800,
                                    color: LvColors.charcoal,
                                  ),
                                ),
                                SizedBox(height: compact ? 10 : 16),
                                ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 420),
                                  child: LvSurfaceCard(
                                    color: adaptive.card,
                                    borderColor: adaptive.isDark
                                        ? LvColors.darkHairline
                                        : LvColors.charcoal
                                            .withValues(alpha: 0.10),
                                    radius: 24,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 20,
                                      vertical: compact ? 12 : 18,
                                    ),
                                    child: Column(
                                      children: [
                                        Text(
                                          widget.alert.message,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 17.5,
                                            height: 1.4,
                                            fontWeight: FontWeight.w800,
                                            color: adaptive.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.lock_rounded,
                                              size: 13,
                                              color: adaptive.limeText,
                                            ),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                '发送于 $timeStr · 已端到端加密送达',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: adaptive.textSecondary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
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
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '轻点立即停铃并给对方回个安心消息',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: LvColors.charcoal
                                        .withValues(alpha: 0.72),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    for (final option in _quickReplies)
                                      _QuickReassureChip(
                                        label: option.label,
                                        icon: option.icon,
                                        enabled: !_acknowledging,
                                        onTap: () =>
                                            _handleQuickReply(option.label),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                LvTactileButton(
                                  expanded: true,
                                  height: 56,
                                  loading: _acknowledging,
                                  backgroundColor: LvColors.charcoal,
                                  foregroundColor: LvColors.limePrimary,
                                  icon: Icons.check_circle_rounded,
                                  label: '确认收到',
                                  onPressed: _acknowledging
                                      ? null
                                      : _handlePlainAcknowledge,
                                ),
                                const SizedBox(height: 6),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickReassureChip extends StatelessWidget {
  const _QuickReassureChip({
    required this.label,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: enabled,
      label: '确认收到并回复：$label',
      child: Material(
        color: Colors.white.withValues(alpha: enabled ? 0.92 : 0.55),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: LvColors.charcoal.withValues(alpha: 0.14),
                width: 1.1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: LvColors.charcoal),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: LvColors.charcoal,
                    ),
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

class _RippleRing extends StatelessWidget {
  const _RippleRing({
    required this.progress,
    required this.baseDiameter,
    required this.maxSpread,
  });

  final double progress;
  final double baseDiameter;
  final double maxSpread;

  @override
  Widget build(BuildContext context) {
    final eased = Curves.easeOutCubic.transform(progress);
    final size = baseDiameter + eased * maxSpread;
    final opacity =
        ((1.0 - progress) * (1.0 - progress)).clamp(0.0, 1.0) * 0.52;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: opacity),
          width: 2.2,
        ),
        color: Colors.white.withValues(alpha: opacity * 0.12),
      ),
    );
  }
}
