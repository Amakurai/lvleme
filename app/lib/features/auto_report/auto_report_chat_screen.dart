import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../../native_bridge/media_bridge.dart';
import '../auth_pairing/pairing_screen.dart';

/// Auto-Report & Private Encrypted Couple Chat chronological feed with
/// E2EE voice notes, photo bubbles, illustrated sticker tray, typing indicator,
/// and deep-link navigation into Footprints & Phone Report.
class AutoReportChatScreen extends ConsumerStatefulWidget {
  const AutoReportChatScreen({super.key});

  @override
  ConsumerState<AutoReportChatScreen> createState() =>
      _AutoReportChatScreenState();
}

enum _TimelineFilter {
  all('全部'),
  chat('对话'),
  autoReport('自动报备'),
  highlight('重点提醒');

  const _TimelineFilter(this.label);
  final String label;
}

class _AutoReportChatScreenState extends ConsumerState<AutoReportChatScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _picker = ImagePicker();
  late final MediaBridge _mediaBridge;

  _TimelineFilter _selectedFilter = _TimelineFilter.all;
  bool _showStickerTray = false;
  bool _isVoiceMode = false;
  bool _sendingPhoto = false;
  bool _isTypingSent = false;
  bool _retryingOutbox = false;
  Timer? _typingIdleTimer;

  // Voice recording state
  bool _pressActive = false;
  bool _isRecording = false;
  bool _cancelRecording = false;
  bool _isStoppingRecording = false;
  int _recordingElapsedSec = 0;
  Timer? _recordingTimer;

  // Voice playback state
  String? _playingItemId;
  Timer? _playbackEndTimer;

  @override
  void initState() {
    super.initState();
    _mediaBridge = ref.read(mediaBridgeProvider);
  }

  @override
  void dispose() {
    _typingIdleTimer?.cancel();
    _recordingTimer?.cancel();
    _playbackEndTimer?.cancel();
    if (_isRecording || _pressActive) {
      unawaited(_mediaBridge.stopRecording(cancel: true));
    }
    if (_playingItemId != null) {
      unawaited(_mediaBridge.stopAudio());
    }
    if (_isTypingSent) {
      try {
        unawaited(ref.read(lvAppProvider.notifier).setMyTypingStatus(false));
      } catch (_) {}
    }
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _showHintSnackBar(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _stopVoicePlayback() async {
    _playbackEndTimer?.cancel();
    _playbackEndTimer = null;
    if (_playingItemId != null) {
      if (mounted) {
        setState(() => _playingItemId = null);
      } else {
        _playingItemId = null;
      }
      await _mediaBridge.stopAudio();
    }
  }

  Future<void> _handleTogglePlayVoice(TimelineItem item) async {
    if (_playingItemId == item.id) {
      await _stopVoicePlayback();
      return;
    }
    final audioB64 = item.audioB64;
    if (audioB64 == null || audioB64.isEmpty) return;

    _playbackEndTimer?.cancel();
    _playbackEndTimer = null;

    final ok = await _mediaBridge.playAudioBase64(audioB64);
    if (!mounted) return;
    if (!ok) {
      setState(() => _playingItemId = null);
      _showHintSnackBar('暂时无法播放这条加密语音');
      return;
    }

    final durationSec = (item.audioDurationSec ?? 1).clamp(
      1,
      MediaBridge.maxDurationSec,
    );
    setState(() => _playingItemId = item.id);
    _playbackEndTimer = Timer(
      Duration(milliseconds: durationSec * 1000 + 450),
      () {
        if (mounted && _playingItemId == item.id) {
          setState(() => _playingItemId = null);
        }
      },
    );
  }

  Future<void> _handleVoiceLongPressStart(LongPressStartDetails _) async {
    if (_isStoppingRecording || _isRecording) return;
    _pressActive = true;
    _cancelRecording = false;
    await _stopVoicePlayback();

    final started = await _mediaBridge.startRecording();
    if (!mounted) {
      if (started) {
        unawaited(_mediaBridge.stopRecording(cancel: true));
      }
      return;
    }
    if (!started) {
      _pressActive = false;
      _showHintSnackBar('无法启动录音，请先确认麦克风权限已开启');
      return;
    }

    // Handle quick press-and-release before native startRecording completed.
    if (!_pressActive) {
      await _completeVoiceRecording(cancel: _cancelRecording);
      return;
    }

    setState(() {
      _isRecording = true;
      _cancelRecording = false;
      _recordingElapsedSec = 0;
    });

    _recordingTimer?.cancel();
    _recordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isRecording) {
        timer.cancel();
        return;
      }
      final nextSec = _recordingElapsedSec + 1;
      if (nextSec >= MediaBridge.maxDurationSec) {
        timer.cancel();
        _pressActive = false;
        setState(() => _recordingElapsedSec = MediaBridge.maxDurationSec);
        unawaited(_finishRecording(cancel: false));
      } else {
        setState(() => _recordingElapsedSec = nextSec);
      }
    });
  }

  void _handleVoiceLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    final shouldCancel = details.localOffsetFromOrigin.dy < -50;
    if (shouldCancel == _cancelRecording) return;
    if (_isRecording) {
      setState(() => _cancelRecording = shouldCancel);
    } else if (_pressActive) {
      _cancelRecording = shouldCancel;
    }
  }

  void _handleVoiceLongPressEnd(LongPressEndDetails _) {
    _pressActive = false;
    if (_isRecording) {
      unawaited(_finishRecording(cancel: _cancelRecording));
    }
  }

  void _handleVoiceLongPressCancel() {
    _pressActive = false;
    if (_isRecording) {
      unawaited(_finishRecording(cancel: true));
    }
  }

  Future<void> _finishRecording({required bool cancel}) async {
    if (_isStoppingRecording || !_isRecording) return;
    _isStoppingRecording = true;
    _recordingTimer?.cancel();
    _recordingTimer = null;

    if (mounted) {
      setState(() {
        _isRecording = false;
        _cancelRecording = false;
      });
    } else {
      _isRecording = false;
      _cancelRecording = false;
    }

    try {
      await _completeVoiceRecording(cancel: cancel);
    } finally {
      _isStoppingRecording = false;
    }
  }

  Future<void> _completeVoiceRecording({required bool cancel}) async {
    try {
      final res = await _mediaBridge.stopRecording(cancel: cancel);
      if (cancel || res == null) {
        if (cancel && mounted) {
          _showHintSnackBar('已取消语音录制');
        }
        return;
      }
      await ref
          .read(lvAppProvider.notifier)
          .sendVoiceMessage(res.audioB64, res.durationSec);
      _scrollToBottom();
    } on FormatException catch (e) {
      _showHintSnackBar(e.message);
    } catch (_) {
      _showHintSnackBar('加密语音发送失败，请稍后重试');
    }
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
        maxWidth: 800,
        imageQuality: 65,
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
    final isSolo = ref.read(lvAppProvider).session.isSoloMode;
    ref.read(lvAppProvider.notifier).requestTabNavigation(
          targetTab,
          focusPlace: item.linkedPlace,
          focusIsPartner: isSolo ? false : !item.isMe,
        );
  }

  bool _matchesFilter(TimelineItem item) {
    return switch (_selectedFilter) {
      _TimelineFilter.all => true,
      _TimelineFilter.chat => item.kind == TimelineKind.chat,
      _TimelineFilter.autoReport => item.kind == TimelineKind.autoReport,
      _TimelineFilter.highlight => item.kind == TimelineKind.highlightCard,
    };
  }

  Future<void> _handleRetryOutbox() async {
    if (_retryingOutbox) return;
    setState(() => _retryingOutbox = true);
    try {
      final flushed =
          await ref.read(lvAppProvider.notifier).flushPendingOutbox();
      if (!mounted) return;
      _showHintSnackBar(
        flushed > 0 ? '已补传 $flushed 条加密消息' : '当前网络仍不稳定，联网后会自动继续补传',
      );
    } finally {
      if (mounted) {
        setState(() => _retryingOutbox = false);
      }
    }
  }

  Future<void> _showBubbleActions(
    BuildContext context,
    TimelineItem item, {
    required bool isSolo,
  }) async {
    final hasCopyableText =
        item.text.trim().isNotEmpty && !item.hasAudio && item.text != '[加密照片]';
    if (!hasCopyableText && !isSolo) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: LvColors.cardWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: LvColors.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              if (hasCopyableText)
                ListTile(
                  leading: const Icon(
                    Icons.copy_rounded,
                    color: LvColors.charcoal,
                  ),
                  title: const Text(
                    '复制文字内容',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: item.text));
                    if (ctx.mounted) Navigator.pop(ctx);
                    _showHintSnackBar('已复制到剪贴板');
                  },
                ),
              if (isSolo)
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: LvColors.dangerRed,
                  ),
                  title: const Text(
                    '删除这条本地记录',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: LvColors.dangerRed,
                    ),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await ref
                        .read(lvAppProvider.notifier)
                        .deleteSoloTimelineItem(item.id);
                    _showHintSnackBar('已删除该条本地记录');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _confirmSendEmergency(BuildContext context) async {
    final ctrl = TextEditingController(text: '在干嘛呢？请马上回复我！');
    try {
      final send = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: const Row(
            children: [
              LvRingingBellIllustration(size: 36),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  '发起紧急响铃联系',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17.5),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '对方手机即使处于静音状态，也会收到全屏响铃提醒，确认现在呼叫吗？',
                style: TextStyle(
                  fontSize: 13,
                  color: LvColors.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                maxLength: 40,
                decoration: const InputDecoration(hintText: '写一句简短的紧急留言...'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('先不发'),
            ),
            LvTactileButton(
              backgroundColor: LvColors.limePrimary,
              foregroundColor: LvColors.charcoal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              label: '立即呼叫',
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (send == true) {
        await ref.read(lvAppProvider.notifier).sendEmergencyAlert(ctrl.text);
        _scrollToBottom();
        if (context.mounted) {
          _showHintSnackBar('已向对方发出紧急强提醒');
        }
      }
    } finally {
      ctrl.dispose();
    }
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
              '所有消息、语音、照片和动态都在你们两台手机本地加解密。安全指纹：${app.session.safetyFingerprint}',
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
                    ? '发一条消息、语音、照片或贴纸后，这里会展示最新上传中继服务器的真实密文信封。'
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
    ref.listen<LvAppState>(lvAppProvider, (previous, next) {
      if (previous != null &&
          next.timeline.length > previous.timeline.length &&
          _scrollCtrl.hasClients) {
        final distanceFromBottom =
            _scrollCtrl.position.maxScrollExtent - _scrollCtrl.position.pixels;
        if (distanceFromBottom < 140) {
          _scrollToBottom();
        }
      }
    });

    final app = ref.watch(lvAppProvider);
    final isSolo = app.session.isSoloMode;
    final fmt = DateFormat('HH:mm');
    final visibleTimeline = app.timeline.where(_matchesFilter).toList();

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 16,
        title: Row(
          children: [
            if (isSolo)
              LvAvatarView(
                imageBase64: app.myState.avatarImageB64,
                avatarKey: app.myState.avatarKey,
                size: 38,
                borderColor: LvColors.limePrimary,
                borderWidth: 2,
                showShadow: true,
              )
            else
              LvCoupleAvatarStack(
                myAvatarKey: app.myState.avatarKey,
                myAvatarImageB64: app.myState.avatarImageB64,
                partnerAvatarKey: app.partnerState.avatarKey,
                partnerAvatarImageB64: app.partnerState.avatarImageB64,
                avatarSize: 34,
                statusDotColor:
                    app.isPartnerTyping ? LvColors.coral : LvColors.limeBright,
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isSolo
                        ? '${app.myState.nickname} · 个人报备本'
                        : '${app.partnerState.nickname} · 自动报备',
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
                          color: !isSolo && app.isPartnerTyping
                              ? LvColors.coral
                              : LvColors.limeDeep,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          isSolo
                              ? '本地日常手账 · 绑定另一半后开启双人私聊'
                              : (app.isPartnerTyping
                                  ? '对方正在打字...'
                                  : '你们俩的私密加密对话'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: !isSolo && app.isPartnerTyping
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
          if (isSolo)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const PairingScreen()),
                  ),
                  child: const LvPillBadge(
                    label: '绑定另一半',
                    icon: Icons.favorite_rounded,
                    backgroundColor: LvColors.limeTint,
                    foregroundColor: LvColors.charcoal,
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                ),
              ),
            )
          else ...[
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
                onPressed: () => _confirmSendEmergency(context),
              ),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          // Compact timeline filter chips (All / Chat / Auto-Report / Highlights)
          if (app.timeline.isNotEmpty)
            SizedBox(
              height: 32,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Row(
                  children: [
                    for (var idx = 0; idx < _TimelineFilter.values.length; idx++) ...[
                      if (idx > 0) const SizedBox(width: 8),
                      Builder(
                        builder: (context) {
                          final filter = _TimelineFilter.values[idx];
                          final selected = _selectedFilter == filter;
                          return Semantics(
                            button: true,
                            selected: selected,
                            label: '筛选${filter.label}',
                            child: GestureDetector(
                              key: ValueKey('chat-filter-${filter.name}'),
                              onTap: () =>
                                  setState(() => _selectedFilter = filter),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? LvColors.charcoal
                                      : LvColors.cardWhite,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: selected
                                        ? LvColors.charcoal
                                        : LvColors.cardBorder,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  filter.label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: selected
                                        ? LvColors.limePrimary
                                        : LvColors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),

          // Weak-network / offline encrypted outbox retry banner
          if (!isSolo && app.pendingOutboxCount > 0)
            Container(
              key: const ValueKey('chat-outbox-banner'),
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: LvColors.coralSoft,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: LvColors.coral.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.cloud_upload_outlined,
                    size: 16,
                    color: LvColors.coral,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '待补传 ${app.pendingOutboxCount} 条加密消息 · 联网后自动补传',
                      style: const TextStyle(
                        fontSize: 12,
                        color: LvColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  LvTactileButton(
                    label: '立即重试',
                    loading: _retryingOutbox,
                    backgroundColor: LvColors.charcoal,
                    foregroundColor: LvColors.limePrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    onPressed: _handleRetryOutbox,
                  ),
                ],
              ),
            ),

          // Compact demo helper bar (visible only in demo showcase mode)
          if (app.session.isDemoMode)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: LvColors.cardWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: LvColors.cardBorder),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: LvColors.limeDeep,
                  ),
                  const SizedBox(width: 7),
                  const Expanded(
                    child: Text(
                      '体验模式：点右侧体验对方到达、充电或通话报备',
                      style: TextStyle(
                        fontSize: 12,
                        color: LvColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  LvTactileButton(
                    label: '触发一条',
                    backgroundColor: LvColors.surfaceBg,
                    foregroundColor: LvColors.charcoal,
                    borderColor: LvColors.cardBorder,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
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
            child: Stack(
              children: [
                RefreshIndicator(
                  color: LvColors.charcoal,
                  backgroundColor: LvColors.limePrimary,
                  onRefresh: () => isSolo
                      ? ref
                          .read(lvAppProvider.notifier)
                          .refreshMyTelemetryNow()
                      : ref
                          .read(lvAppProvider.notifier)
                          .refreshPartnerSnapshots(),
                  child: app.timeline.isEmpty
                      ? _EmptyChatPlaceholder(
                          isSolo: isSolo,
                          myState: app.myState,
                          partnerName: app.partnerState.nickname,
                          onPickSticker: _handleSendSticker,
                          onPairPartner: isSolo
                              ? () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => const PairingScreen(),
                                    ),
                                  )
                              : null,
                        )
                      : visibleTimeline.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(28),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.filter_list_off_rounded,
                                      size: 32,
                                      color: LvColors.textMuted,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      '当前「${_selectedFilter.label}」下还没有记录',
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: LvColors.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    LvTactileButton(
                                      label: '查看全部',
                                      backgroundColor: LvColors.cardWhite,
                                      foregroundColor: LvColors.charcoal,
                                      borderColor: LvColors.cardBorder,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 7,
                                      ),
                                      onPressed: () => setState(
                                        () => _selectedFilter =
                                            _TimelineFilter.all,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.separated(
                              controller: _scrollCtrl,
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 16, 20),
                              itemCount: visibleTimeline.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 12),
                              itemBuilder: (ctx, idx) {
                                final item = visibleTimeline[idx];
                                final timeLabel = fmt.format(item.timestamp);
                                final isPending =
                                    app.pendingTimelineItemIds.contains(item.id);

                                return switch (item.kind) {
                                  TimelineKind.highlightCard =>
                                    _HighlightEventCard(
                                      item: item,
                                      timeLabel: timeLabel,
                                      onDeepLink: item.hasDeepLink
                                          ? () => _handleDeepLink(item)
                                          : null,
                                    ),
                                  TimelineKind.autoReport =>
                                    _SystemAutoReportPill(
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
                                      isPlayingAudio: _playingItemId == item.id,
                                      isPendingUpload: isPending,
                                      onLongPress: () => _showBubbleActions(
                                        context,
                                        item,
                                        isSolo: isSolo,
                                      ),
                                      onTogglePlayAudio: item.hasAudio
                                          ? () => _handleTogglePlayVoice(item)
                                          : null,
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
                if (_isRecording)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 14,
                    child: Center(
                      child: _VoiceRecordingOverlayPill(
                        elapsedSec: _recordingElapsedSec,
                        cancelIntent: _cancelRecording,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Toggleable Cute Sticker & Care Poke Tray
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: _showStickerTray
                ? _StickerPokeTray(
                    isSolo: isSolo,
                    onSelect: _handleSendSticker,
                  )
                : const SizedBox.shrink(),
          ),

          // Tactile bottom composer dock
          Container(
            decoration: const BoxDecoration(
              color: LvColors.cardWhite,
              border: Border(
                top: BorderSide(color: LvColors.cardBorder),
              ),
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
                          tooltip: _isVoiceMode ? '切换键盘输入' : '语音消息',
                          icon: _isVoiceMode
                              ? Icons.keyboard_rounded
                              : Icons.mic_none_rounded,
                          active: _isVoiceMode,
                          onTap: () {
                            if (!_isVoiceMode) {
                              FocusScope.of(context).unfocus();
                            }
                            setState(() {
                              _isVoiceMode = !_isVoiceMode;
                              if (_isVoiceMode) {
                                _showStickerTray = false;
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 6),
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
                            setState(() {
                              _showStickerTray = !_showStickerTray;
                              if (_showStickerTray) {
                                _isVoiceMode = false;
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 8),
                        if (_isVoiceMode)
                          Expanded(
                            child: _HoldToTalkPill(
                              isRecording: _isRecording,
                              cancelIntent: _cancelRecording,
                              onTapFallback: () =>
                                  _showHintSnackBar('长按即可录制加密语音'),
                              onLongPressStart: _handleVoiceLongPressStart,
                              onLongPressMoveUpdate:
                                  _handleVoiceLongPressMoveUpdate,
                              onLongPressEnd: _handleVoiceLongPressEnd,
                              onLongPressCancel: _handleVoiceLongPressCancel,
                            ),
                          )
                        else ...[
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
                                hintText: isSolo
                                    ? '记录此刻心情、动态，或发照片/语音...'
                                    : '和 Ta 说句悄悄话...',
                                fillColor: LvColors.surfaceBg,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 15,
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
                            height: 41,
                            backgroundColor: LvColors.charcoal,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            onPressed: _handleSend,
                          ),
                        ],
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
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: active ? LvColors.limeSoft : LvColors.surfaceBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active
                  ? LvColors.limeDeep.withValues(alpha: 0.35)
                  : LvColors.cardBorder,
              width: 1.0,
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
                  size: 19,
                  color: LvColors.charcoal,
                ),
        ),
      ),
    );
  }
}

class _HoldToTalkPill extends StatelessWidget {
  const _HoldToTalkPill({
    required this.isRecording,
    required this.cancelIntent,
    required this.onTapFallback,
    required this.onLongPressStart,
    required this.onLongPressMoveUpdate,
    required this.onLongPressEnd,
    required this.onLongPressCancel,
  });

  final bool isRecording;
  final bool cancelIntent;
  final VoidCallback onTapFallback;
  final GestureLongPressStartCallback onLongPressStart;
  final GestureLongPressMoveUpdateCallback onLongPressMoveUpdate;
  final GestureLongPressEndCallback onLongPressEnd;
  final VoidCallback onLongPressCancel;

  @override
  Widget build(BuildContext context) {
    final Color bgColor;
    final Color borderColor;
    final Color fgColor;
    final String label;
    final IconData icon;

    if (isRecording && cancelIntent) {
      bgColor = LvColors.dangerSoft;
      borderColor = LvColors.dangerRed;
      fgColor = LvColors.dangerRed;
      label = '松手取消发送';
      icon = Icons.close_rounded;
    } else if (isRecording) {
      bgColor = LvColors.charcoal;
      borderColor = LvColors.charcoal;
      fgColor = LvColors.limePrimary;
      label = '松开发送 · 上滑取消';
      icon = Icons.graphic_eq_rounded;
    } else {
      bgColor = LvColors.limeTint;
      borderColor = LvColors.limeDeep.withValues(alpha: 0.32);
      fgColor = LvColors.charcoal;
      label = '按住说话';
      icon = Icons.mic_rounded;
    }

    return Tooltip(
      message: '长按即可录制加密语音',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTapFallback,
        onLongPressStart: onLongPressStart,
        onLongPressMoveUpdate: onLongPressMoveUpdate,
        onLongPressEnd: onLongPressEnd,
        onLongPressCancel: onLongPressCancel,
        child: AnimatedScale(
          scale: isRecording ? 0.985 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: borderColor,
                width: isRecording ? 1.4 : 1.1,
              ),
              boxShadow: isRecording
                  ? [
                      BoxShadow(
                        color: (cancelIntent
                                ? LvColors.dangerRed
                                : LvColors.charcoal)
                            .withValues(alpha: 0.16),
                        blurRadius: 12,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: fgColor),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: fgColor,
                      letterSpacing: 0.1,
                    ),
                  ),
                ),
                if (!isRecording) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.lock_rounded,
                    size: 12,
                    color: LvColors.limeDeep.withValues(alpha: 0.85),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VoiceRecordingOverlayPill extends StatefulWidget {
  const _VoiceRecordingOverlayPill({
    required this.elapsedSec,
    required this.cancelIntent,
  });

  final int elapsedSec;
  final bool cancelIntent;

  @override
  State<_VoiceRecordingOverlayPill> createState() =>
      _VoiceRecordingOverlayPillState();
}

class _VoiceRecordingOverlayPillState extends State<_VoiceRecordingOverlayPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  String _formatElapsed(int totalSeconds) {
    final clamped = totalSeconds.clamp(0, MediaBridge.maxDurationSec);
    final mins = (clamped ~/ 60).toString().padLeft(2, '0');
    final secs = (clamped % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final accentColor =
        widget.cancelIntent ? LvColors.dangerRed : LvColors.coral;
    final bgColor =
        widget.cancelIntent ? const Color(0xFF311616) : LvColors.charcoal;

    return AnimatedBuilder(
      animation: _pulseCtrl,
      builder: (context, _) {
        final t = _pulseCtrl.value;
        return Container(
          constraints: const BoxConstraints(maxWidth: 344),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: bgColor.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: widget.cancelIntent
                  ? LvColors.dangerRed.withValues(alpha: 0.65)
                  : LvColors.limePrimary.withValues(alpha: 0.28),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: LvColors.charcoal.withValues(alpha: 0.24),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Pulsing coral mic dot with outer ring
              SizedBox(
                width: 24,
                height: 24,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 14 + t * 10,
                      height: 14 + t * 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accentColor.withValues(alpha: 0.34 - t * 0.20),
                      ),
                    ),
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accentColor,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatElapsed(widget.elapsedSec),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 34,
                height: 18,
                child: CustomPaint(
                  painter: _AcousticWaveformPainter(
                    seed: 7,
                    phase: t,
                    isAnimating: !widget.cancelIntent,
                    barCount: 5,
                    activeColor: widget.cancelIntent
                        ? LvColors.dangerRed.withValues(alpha: 0.7)
                        : LvColors.limePrimary,
                    inactiveColor: Colors.white.withValues(alpha: 0.35),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.cancelIntent ? '松手取消录音' : '松开发送 · 上滑取消',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: widget.cancelIntent
                            ? LvColors.dangerSoft
                            : LvColors.limeLight,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.lock_rounded,
                          size: 10,
                          color: Colors.white.withValues(alpha: 0.65),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '端到端加密语音 · 上限 ${MediaBridge.maxDurationSec}秒',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _StickerPokeTray extends StatelessWidget {
  const _StickerPokeTray({
    required this.onSelect,
    this.isSolo = false,
  });

  final Future<void> Function(LvStickerPreset sticker) onSelect;
  final bool isSolo;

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
          Row(
            children: [
              const LvSparkleDoodle(size: 16, color: LvColors.coral),
              const SizedBox(width: 6),
              Text(
                isSolo ? '轻点记录此刻小状态' : '轻点送出贴心小贴纸',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: LvColors.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                isSolo ? '仅存本机' : '端到端加密直达',
                style: const TextStyle(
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
    required this.isSolo,
    required this.myState,
    required this.partnerName,
    required this.onPickSticker,
    this.onPairPartner,
  });

  final bool isSolo;
  final PartnerLiveState myState;
  final String partnerName;
  final Future<void> Function(LvStickerPreset sticker) onPickSticker;
  final VoidCallback? onPairPartner;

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
                  if (isSolo)
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        LvAvatarView(
                          imageBase64: myState.avatarImageB64,
                          avatarKey: myState.avatarKey,
                          size: 62,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 2.5,
                          showShadow: true,
                        ),
                        const Positioned(
                          top: -4,
                          right: -8,
                          child: LvSparkleDoodle(
                            size: 18,
                            color: LvColors.coral,
                          ),
                        ),
                      ],
                    )
                  else
                    const LvCoupleHeartsDoodle(size: 70),
                  const SizedBox(height: 14),
                  Text(
                    isSolo
                        ? '${myState.nickname} 的个人报备手账'
                        : '和 $partnerName 的私密报备时间线',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: LvColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isSolo
                        ? '到达常去地点、开始充电或切换网络时会自动记录在本地；你也可以随时发照片、语音或小贴纸打卡。'
                        : '到达地点、开始充电、通话结束都会自动轻声报备，现在也可以先发个贴纸打声招呼。',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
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
                  if (isSolo && onPairPartner != null) ...[
                    const SizedBox(height: 16),
                    LvTactileButton(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      icon: Icons.favorite_rounded,
                      label: '邀请另一半开启双人私聊',
                      backgroundColor: LvColors.limePrimary,
                      foregroundColor: LvColors.charcoal,
                      onPressed: onPairPartner,
                    ),
                  ],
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
    AutoReportType.lowBattery => '低电量提醒',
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
    final isLowBattery = item.reportType == AutoReportType.lowBattery;
    final isCare = item.reportType == AutoReportType.inactivityAlert ||
        item.reportType == AutoReportType.walkingUsingPhone;

    final IconData icon = isCall
        ? Icons.call_rounded
        : isSensitive
            ? Icons.shield_outlined
            : isLowBattery
                ? Icons.battery_alert_rounded
                : isLateNight
                    ? Icons.nightlight_round
                    : isCare
                        ? Icons.favorite_rounded
                        : Icons.auto_awesome_rounded;

    final Color bgColor = isSensitive
        ? LvColors.dangerSoft
        : LvColors.cardWhite;

    final Color iconBg = isCall
        ? LvColors.limeSoft
        : isSensitive
            ? LvColors.dangerRed.withValues(alpha: 0.14)
            : LvColors.coralSoft;

    final Color iconFg = isCall
        ? LvColors.limeDeep
        : isSensitive
            ? LvColors.dangerRed
            : LvColors.coral;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 356),
        child: LvSurfaceCard(
          color: bgColor,
          radius: 18,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          borderColor: isSensitive
              ? LvColors.dangerRed.withValues(alpha: 0.22)
              : LvColors.cardBorder,
          onTap: onDeepLink,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: iconFg, size: 18),
              ),
              const SizedBox(width: 11),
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
                            fontWeight: FontWeight.w600,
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
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.text,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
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
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: LvColors.surfaceBg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: LvColors.cardBorder,
                            ),
                          ),
                          child: Text(
                            _deepLinkChipLabel(item),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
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
      AutoReportType.lowBattery => Icons.battery_alert_rounded,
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
    required this.isPlayingAudio,
    required this.onTogglePlayAudio,
    required this.onOpenPhoto,
    this.isPendingUpload = false,
    this.onLongPress,
  });

  final TimelineItem item;
  final String timeLabel;
  final String avatarKey;
  final String? avatarImageB64;
  final bool isPlayingAudio;
  final bool isPendingUpload;
  final VoidCallback? onTogglePlayAudio;
  final VoidCallback? onLongPress;
  final void Function(Uint8List bytes, String? caption) onOpenPhoto;

  Widget _buildMetaRow(Color mutedColor) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isPendingUpload) ...[
          const Icon(
            Icons.schedule_rounded,
            size: 11,
            color: LvColors.coral,
          ),
          const SizedBox(width: 2),
          const Text(
            '待补传 · ',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: LvColors.coral,
            ),
          ),
        ],
        Text(
          timeLabel,
          style: TextStyle(
            fontSize: 10,
            color: mutedColor,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final photoBytes =
        item.hasImage ? LvDecodedImageCache.decode(item.imageB64) : null;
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
            color: item.isMe ? LvColors.limeBubble : LvColors.cardWhite,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(20),
              topRight: const Radius.circular(20),
              bottomLeft: Radius.circular(item.isMe ? 20 : 6),
              bottomRight: Radius.circular(item.isMe ? 6 : 20),
            ),
            border: Border.all(
              color: item.isMe
                  ? LvColors.limeDeep.withValues(alpha: 0.16)
                  : LvColors.cardBorder,
            ),
          ),
          child: Column(
            crossAxisAlignment:
                item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LvStickerBadge(stickerId: preset.id, size: 60),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          preset.label,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: LvColors.charcoal,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.text,
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.38,
                            fontWeight: FontWeight.w500,
                            color: LvColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              _buildMetaRow(LvColors.textSecondary),
            ],
          ),
        ),
      );
    } else if (item.hasAudio) {
      content = Flexible(
        child: _VoiceMessageBubble(
          item: item,
          timeLabel: isPendingUpload ? '待补传 · $timeLabel' : timeLabel,
          isPlaying: isPlayingAudio,
          onTogglePlay: onTogglePlayAudio,
        ),
      );
    } else if (photoBytes != null) {
      content = Flexible(
        child: GestureDetector(
          onTap: () => onOpenPhoto(photoBytes, caption),
          onLongPress: onLongPress,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 236),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: item.isMe ? LvColors.limeBubble : LvColors.cardWhite,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(item.isMe ? 18 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 18),
              ),
              border: Border.all(
                color: item.isMe
                    ? LvColors.limeDeep.withValues(alpha: 0.16)
                    : LvColors.cardBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment:
                  item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.memory(
                        photoBytes,
                        key: ValueKey(
                          'chat_photo_${item.id}_${LvDecodedImageCache.cacheSignature(item.imageB64!)}',
                        ),
                        width: 222,
                        height: 186,
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.medium,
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
                                fontWeight: FontWeight.w600,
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
                        fontWeight: FontWeight.w500,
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
        child: GestureDetector(
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: item.isMe ? LvColors.limeBubble : LvColors.cardWhite,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(item.isMe ? 18 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 18),
              ),
              border: Border.all(
                color: item.isMe
                    ? LvColors.limeDeep.withValues(alpha: 0.16)
                    : LvColors.cardBorder,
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
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color: LvColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                _buildMetaRow(LvColors.textMuted),
              ],
            ),
          ),
        ),
      );
    }

    final avatar = LvAvatarView(
      imageBase64: avatarImageB64,
      avatarKey: avatarKey,
      size: 36,
      borderColor: item.isMe ? LvColors.limeDeep : LvColors.cardWhite,
      borderWidth: 1.2,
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

class _VoiceMessageBubble extends StatefulWidget {
  const _VoiceMessageBubble({
    required this.item,
    required this.timeLabel,
    required this.isPlaying,
    required this.onTogglePlay,
  });

  final TimelineItem item;
  final String timeLabel;
  final bool isPlaying;
  final VoidCallback? onTogglePlay;

  @override
  State<_VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

class _VoiceMessageBubbleState extends State<_VoiceMessageBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveCtrl;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    if (widget.isPlaying) {
      _waveCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _VoiceMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !oldWidget.isPlaying) {
      _waveCtrl.repeat();
    } else if (!widget.isPlaying && oldWidget.isPlaying) {
      _waveCtrl.stop();
      _waveCtrl.reset();
    }
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isMe = widget.item.isMe;
    final durationSec = (widget.item.audioDurationSec ?? 1).clamp(
      1,
      MediaBridge.maxDurationSec,
    );
    final targetWidth = (176.0 + ((durationSec - 1) / 29.0) * 68.0).clamp(
      176.0,
      244.0,
    );

    final Color bgColor = isMe ? LvColors.limeBubble : LvColors.cardWhite;
    final Color buttonBg = widget.isPlaying
        ? (isMe ? LvColors.charcoal : LvColors.coral)
        : (isMe ? LvColors.charcoal : LvColors.limeSoft);
    final Color buttonFg = widget.isPlaying
        ? Colors.white
        : (isMe ? Colors.white : LvColors.charcoal);
    final Color activeBarColor = widget.isPlaying
        ? (isMe ? LvColors.charcoal : LvColors.coral)
        : (isMe ? LvColors.charcoal : LvColors.limeDeep);
    final Color inactiveBarColor = isMe
        ? LvColors.charcoal.withValues(alpha: 0.30)
        : LvColors.charcoal.withValues(alpha: 0.20);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTogglePlay,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: targetWidth,
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.fromLTRB(10, 10, 13, 9),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(isMe ? 18 : 6),
              bottomRight: Radius.circular(isMe ? 6 : 18),
            ),
            border: Border.all(
              color: widget.isPlaying
                  ? (isMe
                      ? LvColors.charcoal.withValues(alpha: 0.30)
                      : LvColors.coral.withValues(alpha: 0.45))
                  : (isMe
                      ? LvColors.limeDeep.withValues(alpha: 0.16)
                      : LvColors.cardBorder),
              width: widget.isPlaying ? 1.2 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment:
                isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: buttonBg,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      widget.isPlaying
                          ? Icons.stop_rounded
                          : Icons.play_arrow_rounded,
                      size: 19,
                      color: buttonFg,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(
                      height: 24,
                      child: AnimatedBuilder(
                        animation: _waveCtrl,
                        builder: (context, _) {
                          return CustomPaint(
                            painter: _AcousticWaveformPainter(
                              seed: widget.item.id.hashCode,
                              phase: _waveCtrl.value,
                              isAnimating: widget.isPlaying,
                              barCount: 9,
                              activeColor: activeBarColor,
                              inactiveColor: inactiveBarColor,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '$durationSec"',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: isMe
                          ? LvColors.charcoal
                          : (widget.isPlaying
                              ? LvColors.coral
                              : LvColors.textPrimary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_rounded,
                    size: 10,
                    color: isMe
                        ? LvColors.charcoal.withValues(alpha: 0.62)
                        : LvColors.limeDeep,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    widget.isPlaying ? '正在播放' : '加密语音',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isMe
                          ? LvColors.charcoal.withValues(alpha: 0.65)
                          : LvColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    widget.timeLabel,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: isMe
                          ? LvColors.charcoal.withValues(alpha: 0.6)
                          : LvColors.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AcousticWaveformPainter extends CustomPainter {
  const _AcousticWaveformPainter({
    required this.seed,
    required this.phase,
    required this.isAnimating,
    required this.barCount,
    required this.activeColor,
    required this.inactiveColor,
  });

  final int seed;
  final double phase;
  final bool isAnimating;
  final int barCount;
  final Color activeColor;
  final Color inactiveColor;

  static const List<double> _baseEnvelope = [
    0.34,
    0.66,
    0.94,
    0.54,
    1.0,
    0.72,
    0.86,
    0.50,
    0.36,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (barCount <= 0 || size.width <= 0 || size.height <= 0) return;

    final spacing = barCount > 6 ? 3.5 : 3.0;
    final totalSpacing = spacing * (barCount - 1);
    final rawBarW = (size.width - totalSpacing) / barCount;
    final barW = rawBarW.clamp(2.4, 4.2);
    final contentWidth = barW * barCount + totalSpacing;
    final startX = (size.width - contentWidth) / 2;
    final centerY = size.height / 2;

    for (int i = 0; i < barCount; i++) {
      final envIdx = (i + (seed.abs() % 3)) % _baseEnvelope.length;
      final baseFactor = _baseEnvelope[envIdx];

      double factor = baseFactor;
      bool highlighted = i < (barCount * 0.65).ceil();

      if (isAnimating) {
        final wave = math.sin(phase * 2 * math.pi - i * 0.68);
        factor = (baseFactor * 0.58 + (wave * 0.5 + 0.5) * 0.48).clamp(
          0.22,
          1.0,
        );
        highlighted = wave > -0.2;
      }

      final barH = math.max(4.0, size.height * factor);
      final left = startX + i * (barW + spacing);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, centerY - barH / 2, barW, barH),
        Radius.circular(barW),
      );
      canvas.drawRRect(
        rect,
        Paint()..color = highlighted ? activeColor : inactiveColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _AcousticWaveformPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.isAnimating != isAnimating ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.inactiveColor != inactiveColor ||
      oldDelegate.seed != seed ||
      oldDelegate.barCount != barCount;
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
