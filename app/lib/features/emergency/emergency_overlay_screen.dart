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
/// message card, and tactile dark "确认收到" button.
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
  late final AnimationController _rippleCtrl;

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
      final partner =
          ProviderScope.containerOf(context, listen: false)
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
    final timeStr = DateFormat('HH:mm').format(widget.alert.createdAt);
    final visual = _resolvePartnerVisual(context);

    return Material(
      color: Colors.transparent,
      child: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LvColors.emergencyGradient,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
            child: Column(
              children: [
                const LvPillBadge(
                  label: '紧急联系 · 静音穿透强提醒',
                  icon: Icons.notifications_active_rounded,
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: LvColors.limePrimary,
                  fontSize: 12,
                  padding: EdgeInsets.symmetric(horizontal: 15, vertical: 7),
                ),
                const Spacer(),

                // Multi-ring smooth concentric ripples + LvAvatarView + animated ringing bell
                SizedBox(
                  width: 264,
                  height: 264,
                  child: AnimatedBuilder(
                    animation: _rippleCtrl,
                    builder: (context, avatarChild) {
                      final t = _rippleCtrl.value;
                      // Gentle periodic bell shake burst in the first half of each cycle
                      final shakeEnvelope = t < 0.55
                          ? math.sin((t / 0.55) * math.pi)
                          : 0.0;
                      final bellAngle =
                          math.sin(t * math.pi * 10) * 0.19 * shakeEnvelope;

                      return Stack(
                        alignment: Alignment.center,
                        children: [
                          for (final phase in [0.0, 0.25, 0.50, 0.75])
                            _RippleRing(progress: (t + phase) % 1.0),
                          Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.center,
                            children: [
                              avatarChild!,
                              Positioned(
                                top: -18,
                                right: -20,
                                child: Transform.rotate(
                                  angle: bellAngle,
                                  child: Container(
                                    width: 62,
                                    height: 62,
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: LvColors.charcoal.withValues(
                                          alpha: 0.10,
                                        ),
                                        width: 1.5,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: LvColors.charcoal.withValues(
                                            alpha: 0.14,
                                          ),
                                          blurRadius: 14,
                                          offset: const Offset(0, 4),
                                        ),
                                      ],
                                    ),
                                    alignment: Alignment.center,
                                    child: const LvRingingBellIllustration(
                                      size: 48,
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
                      size: 118,
                      borderColor: Colors.white,
                      borderWidth: 5,
                      showShadow: true,
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const LvSparkleDoodle(size: 18, color: LvColors.coral),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '${widget.alert.senderName} 正在紧急联系你！',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w900,
                          color: LvColors.charcoal,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 18),

                // Warm crisp editorial message card
                LvSurfaceCard(
                  radius: 26,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 20,
                  ),
                  child: Column(
                    children: [
                      Text(
                        widget.alert.message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 18,
                          height: 1.4,
                          fontWeight: FontWeight.w800,
                          color: LvColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.lock_rounded,
                            size: 13,
                            color: LvColors.limeDeep,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '发送于 $timeStr · 已端到端加密送达',
                            style: const TextStyle(
                              fontSize: 12,
                              color: LvColors.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const Spacer(),

                // Warm tactile dark pill CTA: Confirm receipt
                LvTactileButton(
                  expanded: true,
                  height: 58,
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: LvColors.limePrimary,
                  icon: Icons.check_circle_rounded,
                  label: '确认收到',
                  onPressed: widget.onAcknowledge,
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RippleRing extends StatelessWidget {
  const _RippleRing({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final eased = Curves.easeOutCubic.transform(progress);
    final size = 114 + eased * 146;
    final opacity = ((1.0 - progress) * (1.0 - progress)).clamp(0.0, 1.0) * 0.62;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: opacity),
          width: 3.5,
        ),
        color: Colors.white.withValues(alpha: opacity * 0.22),
      ),
    );
  }
}
