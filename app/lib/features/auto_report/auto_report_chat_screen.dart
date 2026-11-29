import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Auto-Report & Private Encrypted Couple Chat chronological feed with
/// E2EE photo bubbles, cute illustrated sticker tray, typing indicator,
/// and deep-link navigation into Footprints & Phone Report.
class AutoReportChatScreen extends ConsumerStatefulWidget {
  const AutoReportChatScreen({super.key});

  @override
  ConsumerState<AutoReportChatScreen> createState() =>
      _AutoReportChatScreenState();
}

class _AutoReportChatScreenState extends ConsumerState<AutoReportChatScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _picker = ImagePicker();

  bool _showStickerTray = false;
  bool _sendingPhoto = false;
  bool _isTypingSent = false;
  Timer? _typingIdleTimer;

  @override
  void dispose() {
    _typingIdleTimer?.cancel();
    if (_isTypingSent) {
      unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(false));
    }
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onTextChanged(String value) {
    final hasText = value.trim().isNotEmpty;
    _typingIdleTimer?.cancel();
    if (hasText) {
      if (!_isTypingSent) {
        _isTypingSent = true;
        unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(true));
      }
      _typingIdleTimer = Timer(const Duration(seconds: 3), () {
        if (_isTypingSent) {
          _isTypingSent = false;
          unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(false));
        }
      });
    } else if (_isTypingSent) {
      _isTypingSent = false;
      unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(false));
    }
  }

  Future<void> _handleSend() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    _inputCtrl.clear();
    _typingIdleTimer?.cancel();
    if (_isTypingSent) {
      _isTypingSent = false;
      unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(false));
    }
    await ref.read(lvAppProvider.notifier).sendChatMessage(text);
    _scrollToBottom();
  }

  Future<void> _handlePickAndSendPhoto() async {
    if (_sendingPhoto) return;
    setState(() => _sendingPhoto = true);
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 960,
        imageQuality: 72,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > LvAppController.maxChatPhotoBytes) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('这张照片加密前超过 160KB，换一张清晰度稍低的照片试试吧'),
            ),
          );
        }
        return;
      }
      await ref.read(lvAppProvider.notifier).sendPhotoMessage(bytes);
      if (mounted && _showStickerTray) {
        setState(() => _showStickerTray = false);
      }
      _scrollToBottom();
    } on FormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂时无法读取相册，请确认相册权限已开启')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingPhoto = false);
    }
  }

  Future<void> _handleSendSticker(LvStickerPreset sticker) async {
    await ref
        .read(lvAppProvider.notifier)
        .sendQuickSticker(sticker.id, sticker.defaultMessage);
    if (mounted) {
      setState(() => _showStickerTray = false);
    }
    _scrollToBottom();
  }

  void _handleDeepLink(TimelineItem item) {
    final targetTab =
        item.linkedTabIndex ?? (item.linkedPlace != null ? 2 : null);
    if (targetTab == null) return;
    ref.read(lvAppProvider.notifier).requestTabNavigation(
          targetTab,
          focusPlace: item.linkedPlace,
        );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent + 160,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _openPhotoLightbox(
    BuildContext context, {
    required Uint8List bytes,
    required String timeLabel,
    String? caption,
  }) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.black.withValues(alpha: 0.92),
        pageBuilder: (ctx, _, _) => _PhotoLightboxViewer(
          bytes: bytes,
          timeLabel: timeLabel,
          caption: caption,
        ),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: animation,
          child: child,
        ),
      ),
    );
  }

  void _showE2eeInspector(BuildContext context, LvAppState app) {
    final env = app.lastCiphertextPreview;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: LvColors.cardWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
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
            const Row(
              children: [
                Icon(Icons.lock_rounded, color: LvColors.limeDeep, size: 20),
                SizedBox(width: 8),
                Text(
                  '端到端加密 (E2EE) 密文审计',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '所有消息、照片和动态都在你们两台手机本地加解密。安全指纹：${app.session.safetyFingerprint}',
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                color: LvColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: LvColors.charcoal,
                borderRadius: BorderRadius.circular(16),
              ),
              child: SelectableText(
                env == null
                    ? '发一条消息、照片或贴纸后，这里会展示最新上传中继服务器的真实密文信封。'
                    : 'ciphertext_b64:\n${env.ciphertextB64}\n\n'
                        'nonce_b64: ${env.nonceB64}\n'
                        'mac_b64: ${env.macB64}',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: LvColors.limeLight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    final fmt = DateFormat('HH:mm');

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
              size: 38,
              borderColor: LvColors.limePrimary,
              borderWidth: 2,
              showShadow: true,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${app.partnerState.nickname} · 自动报备',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: LvColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: app.isPartnerTyping
                              ? LvColors.coral
                              : LvColors.limeDeep,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          app.isPartnerTyping
                              ? '对方正在打字...'
                              : '你们俩的私密加密对话',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: app.isPartnerTyping
                                ? LvColors.coral
                                : LvColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '查看加密审计',
            icon: const Icon(
              Icons.lock_outline_rounded,
              size: 21,
              color: LvColors.textSecondary,
            ),
            onPressed: () => _showE2eeInspector(context, app),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              tooltip: '紧急联系对方',
              icon: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: LvColors.coralSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: LvColors.coral.withValues(alpha: 0.25),
                  ),
                ),
                child: const Icon(
                  Icons.notifications_active_rounded,
                  size: 18,
                  color: LvColors.coral,
                ),
              ),
              onPressed: () {
                ref
                    .read(lvAppProvider.notifier)
                    .sendEmergencyAlert('在干嘛呢？请马上回复我！');
                _scrollToBottom();
              },
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Compact demo helper bar (visible only in demo showcase mode)
          if (app.session.isDemoMode)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: LvColors.limeTint,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: LvColors.limeDeep.withValues(alpha: 0.16),
                ),
              ),
              child: Row(
                children: [
                  const LvSparkleDoodle(size: 16, color: LvColors.limeDeep),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '体验模式：点右侧体验对方到达、充电或通话报备',
                      style: TextStyle(
                        fontSize: 12,
                        color: LvColors.charcoal,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  LvTactileButton(
                    label: '触发一条',
                    backgroundColor: LvColors.charcoal,
                    foregroundColor: LvColors.limePrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    onPressed: () async {
                      await ref
                          .read(lvAppProvider.notifier)
                          .simulatePartnerNextEvent();
                      _scrollToBottom();
                    },
                  ),
                ],
              ),
            ),

          Expanded(
            child: RefreshIndicator(
              color: LvColors.charcoal,
              backgroundColor: LvColors.limePrimary,
              onRefresh: () =>
                  ref.read(lvAppProvider.notifier).refreshPartnerSnapshots(),
              child: app.timeline.isEmpty
                  ? _EmptyChatPlaceholder(
                      partnerName: app.partnerState.nickname,
                      onPickSticker: _handleSendSticker,
                    )
                  : ListView.separated(
                      controller: _scrollCtrl,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                      itemCount: app.timeline.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (ctx, idx) {
                        final item = app.timeline[idx];
                        final timeLabel = fmt.format(item.timestamp);

                        return switch (item.kind) {
                          TimelineKind.highlightCard => _HighlightEventCard(
                              item: item,
                              timeLabel: timeLabel,
                              onDeepLink: item.hasDeepLink
                                  ? () => _handleDeepLink(item)
                                  : null,
                            ),
                          TimelineKind.autoReport => _SystemAutoReportPill(
                              item: item,
                              timeLabel: timeLabel,
                              onDeepLink: item.hasDeepLink
                                  ? () => _handleDeepLink(item)
                                  : null,
                            ),
                          TimelineKind.chat => _ChatMessageBubble(
                              item: item,
                              timeLabel: timeLabel,
                              avatarKey: item.isMe
                                  ? app.myState.avatarKey
                                  : app.partnerState.avatarKey,
                              avatarImageB64: item.isMe
                                  ? app.myState.avatarImageB64
                                  : app.partnerState.avatarImageB64,
                              onOpenPhoto: (bytes, caption) =>
                                  _openPhotoLightbox(
                                context,
                                bytes: bytes,
                                timeLabel: timeLabel,
                                caption: caption,
                              ),
                            ),
                        };
                      },
                    ),
            ),
          ),

          // Toggleable Cute Sticker & Care Poke Tray
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: _showStickerTray
                ? _StickerPokeTray(onSelect: _handleSendSticker)
                : const SizedBox.shrink(),
          ),

          // Tactile bottom composer dock
          Container(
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
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (app.isPartnerTyping)
                      Padding(
                        padding: const EdgeInsets.only(left: 6, bottom: 6),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.more_horiz_rounded,
                              size: 16,
                              color: LvColors.limeDeep,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${app.partnerState.nickname} 正在认真回复你...',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: LvColors.limeDeep,
                              ),
                            ),
                          ],
                        ),
                      ),
                    Row(
                      children: [
                        _ComposerIconButton(
                          tooltip: '发送加密照片',
                          icon: Icons.photo_library_rounded,
                          loading: _sendingPhoto,
                          active: false,
                          onTap: _handlePickAndSendPhoto,
                        ),
                        const SizedBox(width: 6),
                        _ComposerIconButton(
                          tooltip: '贴纸与戳一戳',
                          icon: Icons.sentiment_satisfied_alt_rounded,
                          active: _showStickerTray,
                          onTap: () {
                            setState(
                              () => _showStickerTray = !_showStickerTray,
                            );
                          },
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _inputCtrl,
                            onChanged: _onTextChanged,
                            textInputAction: TextInputAction.send,
                            onTap: () {
                              if (_showStickerTray) {
                                setState(() => _showStickerTray = false);
                              }
                            },
                            onSubmitted: (_) => _handleSend(),
                            decoration: InputDecoration(
                              hintText: '和 Ta 说句悄悄话...',
                              fillColor: LvColors.surfaceBg,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 11,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: const BorderSide(
                                  color: LvColors.cardBorder,
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: const BorderSide(
                                  color: LvColors.cardBorder,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: const BorderSide(
                                  color: LvColors.charcoal,
                                  width: 1.4,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        LvTactileButton(
                          label: '发送',
                          height: 42,
                          backgroundColor: LvColors.limePrimary,
                          foregroundColor: LvColors.charcoal,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          onPressed: _handleSend,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ComposerIconButton extends StatelessWidget {
  const _ComposerIconButton({
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.onTap,
    this.loading = false,
  });

  final String tooltip;
  final IconData icon;
  final bool active;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: loading ? null : onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: active ? LvColors.limePrimary : LvColors.surfaceBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? LvColors.charcoal : LvColors.cardBorder,
              width: active ? 1.3 : 1.0,
            ),
          ),
          alignment: Alignment.center,
          child: loading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: LvColors.charcoal,
                  ),
                )
              : Icon(
                  icon,
                  size: 20,
                  color: LvColors.charcoal,
                ),
        ),
      ),
    );
  }
}

class _StickerPokeTray extends StatelessWidget {
  const _StickerPokeTray({required this.onSelect});

  final Future<void> Function(LvStickerPreset sticker) onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: LvColors.surfaceElevated,
        border: Border(top: BorderSide(color: LvColors.cardBorder)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Row(
            children: [
              LvSparkleDoodle(size: 16, color: LvColors.coral),
              SizedBox(width: 6),
              Text(
                '轻点送出贴心小贴纸',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: LvColors.textPrimary,
                ),
              ),
              Spacer(),
              Text(
                '端到端加密直达',
                style: TextStyle(
                  fontSize: 11,
                  color: LvColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: LvBrandCatalog.stickers.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (ctx, idx) {
                final preset = LvBrandCatalog.stickers[idx];
                return GestureDetector(
                  onTap: () => onSelect(preset),
                  child: Container(
                    width: 78,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: LvColors.cardWhite,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: LvColors.cardBorder),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        LvStickerBadge(stickerId: preset.id, size: 48),
                        const SizedBox(height: 6),
                        Text(
                          preset.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: LvColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyChatPlaceholder extends StatelessWidget {
  const _EmptyChatPlaceholder({
    required this.partnerName,
    required this.onPickSticker,
  });

  final String partnerName;
  final Future<void> Function(LvStickerPreset sticker) onPickSticker;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 48).clamp(0.0, double.infinity),
          ),
          child: Center(
            child: LvSurfaceCard(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LvCoupleHeartsDoodle(size: 70),
                  const SizedBox(height: 14),
                  Text(
                    '和 $partnerName 的私密报备时间线',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: LvColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '到达地点、开始充电、通话结束都会自动轻声报备，现在也可以先发个贴纸打声招呼。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: LvColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final sticker in LvBrandCatalog.stickers.take(3))
                        GestureDetector(
                          onTap: () => onPickSticker(sticker),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: sticker.tintColor,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: LvColors.charcoal.withValues(alpha: 0.08),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                LvStickerBadge(
                                  stickerId: sticker.id,
                                  size: 24,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  sticker.label,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: LvColors.charcoal,
                                  ),
                                ),
                              ],
                            ),
                          ),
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

String _friendlyReportSubLabel(TimelineItem item) {
  final raw = item.subLabel?.trim();
  if (raw != null &&
      raw.isNotEmpty &&
      raw != '端到端加密自动报备' &&
      raw != '自动报备') {
    return raw;
  }
  return switch (item.reportType) {
    AutoReportType.callEnded => '通话提醒',
    AutoReportType.lateNightUnlock => '熬夜关心',
    AutoReportType.walkingUsingPhone => '走路看手机提醒',
    AutoReportType.inactivityAlert => '久未上线关心',
    AutoReportType.sensitiveAlert => '状态变动提醒',
    AutoReportType.screenTimeMilestone => '用机时长提醒',
    AutoReportType.arrivedPlace => '到达报备',
    AutoReportType.leftPlace => '离开报备',
    _ => '贴心动态',
  };
}

String _deepLinkChipLabel(TimelineItem item) {
  return switch (item.linkedTabIndex) {
    2 => '查看轨迹 ›',
    3 => '查看详情 ›',
    0 => '在地图查看 ›',
    _ => item.linkedPlace != null ? '查看轨迹 ›' : '查看详情 ›',
  };
}

class _HighlightEventCard extends StatelessWidget {
  const _HighlightEventCard({
    required this.item,
    required this.timeLabel,
    this.onDeepLink,
  });

  final TimelineItem item;
  final String timeLabel;
  final VoidCallback? onDeepLink;

  @override
  Widget build(BuildContext context) {
    final isCall = item.reportType == AutoReportType.callEnded;
    final isSensitive = item.reportType == AutoReportType.sensitiveAlert;
    final isLateNight = item.reportType == AutoReportType.lateNightUnlock;
    final isCare = item.reportType == AutoReportType.inactivityAlert ||
        item.reportType == AutoReportType.walkingUsingPhone;

    final IconData icon = isCall
        ? Icons.call_rounded
        : isSensitive
            ? Icons.shield_outlined
            : isLateNight
                ? Icons.nightlight_round
                : isCare
                    ? Icons.favorite_rounded
                    : Icons.auto_awesome_rounded;

    final Color bgColor = isCall
        ? LvColors.limeSoft
        : isSensitive
            ? LvColors.dangerSoft
            : LvColors.cardWhite;

    final Color iconBg = isCall
        ? LvColors.charcoal
        : isSensitive
            ? LvColors.dangerRed
            : LvColors.coral;

    final Color iconFg = isCall ? LvColors.limePrimary : Colors.white;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 356),
        child: LvSurfaceCard(
          color: bgColor,
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
          borderColor: isSensitive
              ? LvColors.dangerRed.withValues(alpha: 0.22)
              : isCall
                  ? LvColors.limeDeep.withValues(alpha: 0.22)
                  : LvColors.cardBorder,
          onTap: onDeepLink,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: iconFg, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          _friendlyReportSubLabel(item),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: isSensitive
                                ? LvColors.dangerRed
                                : LvColors.textSecondary,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          timeLabel,
                          style: const TextStyle(
                            fontSize: 11,
                            color: LvColors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.text,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.35,
                        fontWeight: FontWeight.w800,
                        color: LvColors.textPrimary,
                      ),
                    ),
                    if (onDeepLink != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: LvColors.cardWhite.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: LvColors.charcoal.withValues(alpha: 0.09),
                            ),
                          ),
                          child: Text(
                            _deepLinkChipLabel(item),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: LvColors.charcoal,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SystemAutoReportPill extends StatelessWidget {
  const _SystemAutoReportPill({
    required this.item,
    required this.timeLabel,
    this.onDeepLink,
  });

  final TimelineItem item;
  final String timeLabel;
  final VoidCallback? onDeepLink;

  @override
  Widget build(BuildContext context) {
    final IconData icon = switch (item.reportType) {
      AutoReportType.arrivedPlace || AutoReportType.leftPlace =>
        Icons.place_rounded,
      AutoReportType.chargingStarted || AutoReportType.chargingEnded =>
        Icons.battery_charging_full_rounded,
      AutoReportType.wifiConnected => Icons.wifi_rounded,
      AutoReportType.mobileNetwork => Icons.signal_cellular_alt_rounded,
      AutoReportType.exitedVehicle || AutoReportType.boardedVehicle =>
        Icons.directions_car_rounded,
      _ => Icons.bolt_rounded,
    };

    return Center(
      child: GestureDetector(
        onTap: onDeepLink,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 350),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            color: LvColors.cardWhite,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: LvColors.cardBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: LvColors.limeDeep),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  item.text,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: LvColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 7),
              Text(
                timeLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: LvColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (onDeepLink != null) ...[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: LvColors.limeTint,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _deepLinkChipLabel(item),
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: LvColors.limeDeep,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatMessageBubble extends StatelessWidget {
  const _ChatMessageBubble({
    required this.item,
    required this.timeLabel,
    required this.avatarKey,
    required this.avatarImageB64,
    required this.onOpenPhoto,
  });

  final TimelineItem item;
  final String timeLabel;
  final String avatarKey;
  final String? avatarImageB64;
  final void Function(Uint8List bytes, String? caption) onOpenPhoto;

  Uint8List? _decodePhoto(String? b64) {
    if (b64 == null || b64.isEmpty) return null;
    try {
      final bytes = base64Decode(b64);
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final photoBytes = item.hasImage ? _decodePhoto(item.imageB64) : null;
    final caption =
        item.text.trim().isNotEmpty && item.text.trim() != '[加密照片]'
            ? item.text.trim()
            : null;

    Widget content;

    if (item.hasSticker) {
      final preset = LvBrandCatalog.stickerPresetFor(item.stickerId!);
      content = Flexible(
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          decoration: BoxDecoration(
            color: item.isMe ? LvColors.limeTint : LvColors.cardWhite,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(22),
              topRight: const Radius.circular(22),
              bottomLeft: Radius.circular(item.isMe ? 22 : 8),
              bottomRight: Radius.circular(item.isMe ? 8 : 22),
            ),
            border: Border.all(
              color: LvColors.charcoal.withValues(alpha: 0.08),
            ),
          ),
          child: Column(
            crossAxisAlignment:
                item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LvStickerBadge(stickerId: preset.id, size: 64),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              preset.label,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                color: LvColors.charcoal,
                              ),
                            ),
                            const SizedBox(width: 4),
                            const LvSparkleDoodle(
                              size: 14,
                              color: LvColors.coral,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          item.text,
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                            color: LvColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                timeLabel,
                style: const TextStyle(
                  fontSize: 10,
                  color: LvColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    } else if (photoBytes != null) {
      content = Flexible(
        child: GestureDetector(
          onTap: () => onOpenPhoto(photoBytes, caption),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 236),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: item.isMe ? LvColors.limePrimary : LvColors.cardWhite,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(20),
                topRight: const Radius.circular(20),
                bottomLeft: Radius.circular(item.isMe ? 20 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 20),
              ),
              border: Border.all(
                color: LvColors.charcoal.withValues(alpha: 0.08),
              ),
            ),
            child: Column(
              crossAxisAlignment:
                  item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.memory(
                        photoBytes,
                        width: 222,
                        height: 186,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
                    ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: LvColors.charcoal.withValues(alpha: 0.68),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.lock_rounded,
                              size: 10,
                              color: LvColors.limePrimary,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              timeLabel,
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (caption != null) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 7, 6, 2),
                    child: Text(
                      caption,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: LvColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    } else {
      content = Flexible(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: item.isMe ? LvColors.limePrimary : LvColors.cardWhite,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(item.isMe ? 18 : 6),
              bottomRight: Radius.circular(item.isMe ? 6 : 18),
            ),
            border: Border.all(
              color: LvColors.charcoal.withValues(alpha: 0.07),
            ),
          ),
          child: Column(
            crossAxisAlignment:
                item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Text(
                item.text,
                style: const TextStyle(
                  fontSize: 14.5,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: LvColors.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                timeLabel,
                style: const TextStyle(
                  fontSize: 10,
                  color: LvColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final avatar = LvAvatarView(
      imageBase64: avatarImageB64,
      avatarKey: avatarKey,
      size: 36,
      borderColor: item.isMe ? LvColors.limeDeep : LvColors.cardWhite,
      borderWidth: 1.5,
      showShadow: true,
    );

    return Row(
      mainAxisAlignment:
          item.isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: item.isMe
          ? [const SizedBox(width: 44), content, const SizedBox(width: 8), avatar]
          : [avatar, const SizedBox(width: 8), content, const SizedBox(width: 44)],
    );
  }
}

class _PhotoLightboxViewer extends StatelessWidget {
  const _PhotoLightboxViewer({
    required this.bytes,
    required this.timeLabel,
    this.caption,
  });

  final Uint8List bytes;
  final String timeLabel;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.0,
                  child: Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.memory(
                        bytes,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 12,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  LvPillBadge(
                    label: '加密照片 · $timeLabel',
                    icon: Icons.lock_rounded,
                    backgroundColor: LvColors.charcoal.withValues(alpha: 0.85),
                    foregroundColor: LvColors.limePrimary,
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (caption != null)
              Positioned(
                left: 20,
                right: 20,
                bottom: 24,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: LvColors.charcoal.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      caption!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
