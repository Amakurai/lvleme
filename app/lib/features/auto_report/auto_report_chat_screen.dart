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
/// date separators, E2EE voice notes backed by native media events, progressive
/// compressed photos with optional captions, illustrated sticker tray,
/// coral-heart micro-reactions, and deep-link navigation.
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
  static final DateFormat _timeFmt = DateFormat('HH:mm');
  static final DateFormat _monthDayFmt = DateFormat('MM月dd日');

  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _picker = ImagePicker();
  late final LvAppController _appController;
  late final MediaBridge _mediaBridge;

  StreamSubscription<MediaPlaybackEvent>? _mediaEventSub;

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

  // Voice playback state (driven by real native mediaEvents + live countdown)
  String? _playingItemId;
  int _playingDurationMs = 1000;
  int _playbackElapsedMs = 0;
  int _playbackGen = 0;
  int _activePlaybackGen = 0;
  bool _pendingStaleCompletionFromSwitch = false;
  DateTime? _playbackSwitchedAt;
  Timer? _playbackProgressTimer;

  @override
  void initState() {
    super.initState();
    _appController = ref.read(lvAppProvider.notifier);
    _mediaBridge = ref.read(mediaBridgeProvider);
    if (!_mediaBridge.enablePlatformChannels) {
      _ensureMediaEventSubscription();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) {
      if (_playingItemId != null) {
        unawaited(_stopVoicePlayback());
      }
      if (_isTypingSent) {
        _typingIdleTimer?.cancel();
        _isTypingSent = false;
        unawaited(_appController.setMyTypingStatus(false));
      }
    }
  }

  void _ensureMediaEventSubscription() {
    _mediaEventSub ??= _mediaBridge.mediaEvents.listen(
      _handleMediaEvent,
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    _mediaEventSub?.cancel();
    _typingIdleTimer?.cancel();
    _recordingTimer?.cancel();
    _playbackProgressTimer?.cancel();
    if (_isRecording || _pressActive) {
      unawaited(_mediaBridge.stopRecording(cancel: true));
    }
    if (_playingItemId != null) {
      unawaited(_mediaBridge.stopAudio());
    }
    if (_isTypingSent) {
      _isTypingSent = false;
      try {
        unawaited(_appController.setMyTypingStatus(false));
      } catch (_) {}
    }
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _handleMediaEvent(MediaPlaybackEvent event) {
    if (!mounted) return;
    switch (event.type) {
      case MediaPlaybackEventType.playbackCompleted:
        if (_activePlaybackGen != _playbackGen) {
          // Stale completion from previous voice clip arrived while switching.
          _pendingStaleCompletionFromSwitch = false;
          return;
        }
        if (_pendingStaleCompletionFromSwitch) {
          _pendingStaleCompletionFromSwitch = false;
          final switchedAt = _playbackSwitchedAt;
          _playbackSwitchedAt = null;
          if (switchedAt != null &&
              DateTime.now().difference(switchedAt) <
                  const Duration(milliseconds: 350)) {
            return;
          }
        }
        _clearPlaybackState();
      case MediaPlaybackEventType.playbackError:
        if (_activePlaybackGen != _playbackGen) {
          _pendingStaleCompletionFromSwitch = false;
          return;
        }
        _pendingStaleCompletionFromSwitch = false;
        _playbackSwitchedAt = null;
        _clearPlaybackState();
        _showHintSnackBar('加密语音播放中断，请稍后重试');
      case MediaPlaybackEventType.recordingMaxReached:
        if (_isRecording) {
          _pressActive = false;
          setState(() => _recordingElapsedSec = MediaBridge.maxDurationSec);
          unawaited(_finishRecording(cancel: false));
        }
    }
  }

  void _clearPlaybackState() {
    _playbackProgressTimer?.cancel();
    _playbackProgressTimer = null;
    if (_playingItemId == null) return;
    if (mounted) {
      setState(() {
        _playingItemId = null;
        _playbackElapsedMs = 0;
      });
    } else {
      _playingItemId = null;
      _playbackElapsedMs = 0;
    }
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
    _playbackGen += 1;
    _pendingStaleCompletionFromSwitch = false;
    _playbackSwitchedAt = null;
    final hadActive = _playingItemId != null;
    _clearPlaybackState();
    if (hadActive) {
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

    final switchingFromAnother = _playingItemId != null;
    final gen = ++_playbackGen;
    _pendingStaleCompletionFromSwitch = switchingFromAnother;
    _playbackSwitchedAt = null;
    _playbackProgressTimer?.cancel();
    _playbackProgressTimer = null;
    _ensureMediaEventSubscription();

    final ok = await _mediaBridge.playAudioBase64(audioB64);
    if (!mounted || gen != _playbackGen) return;
    if (!ok) {
      _pendingStaleCompletionFromSwitch = false;
      _playbackSwitchedAt = null;
      _clearPlaybackState();
      _showHintSnackBar('暂时无法播放这条加密语音');
      return;
    }

    final durationSec = (item.audioDurationSec ?? 1).clamp(
      1,
      MediaBridge.maxDurationSec,
    );
    final totalMs = durationSec * 1000;
    final startedAt = DateTime.now();

    _activePlaybackGen = gen;
    _playbackSwitchedAt = _pendingStaleCompletionFromSwitch ? startedAt : null;

    setState(() {
      _playingItemId = item.id;
      _playingDurationMs = totalMs;
      _playbackElapsedMs = 0;
    });

    // Live 100ms countdown progress ticker; real completion comes from
    // `mediaEvents`, with a gentle safety ceiling for mock/offline playback.
    _playbackProgressTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (timer) {
        if (!mounted || _playingItemId != item.id || gen != _playbackGen) {
          timer.cancel();
          return;
        }
        final elapsed = DateTime.now().difference(startedAt).inMilliseconds;
        if (elapsed >= totalMs + 600) {
          timer.cancel();
          if (gen == _playbackGen) {
            _clearPlaybackState();
          }
        } else {
          setState(() => _playbackElapsedMs = elapsed.clamp(0, totalMs));
        }
      },
    );
  }

  Future<void> _handleVoiceLongPressStart(LongPressStartDetails _) async {
    if (_isStoppingRecording || _isRecording) return;
    _pressActive = true;
    _cancelRecording = false;
    await _stopVoicePlayback();
    _ensureMediaEventSubscription();

    final status = await _mediaBridge.startRecordingWithStatus();
    if (!mounted) {
      if (status == VoiceRecordStartStatus.started) {
        unawaited(_mediaBridge.stopRecording(cancel: true));
      }
      return;
    }

    switch (status) {
      case VoiceRecordStartStatus.permissionPending:
        // System mic permission dialog is being displayed: exit silently
        // without flashing a false error SnackBar.
        _pressActive = false;
        _cancelRecording = false;
        return;
      case VoiceRecordStartStatus.permissionDenied:
        _pressActive = false;
        _cancelRecording = false;
        _showHintSnackBar('需要开启麦克风权限才能录制加密语音');
        return;
      case VoiceRecordStartStatus.error:
        _pressActive = false;
        _cancelRecording = false;
        _showHintSnackBar('暂时无法启动录音，请稍后再试');
        return;
      case VoiceRecordStartStatus.started:
        break;
    }

    // Handle quick press-and-release or gesture cancel before native start completed.
    if (!_pressActive) {
      if (_isStoppingRecording) return;
      _isStoppingRecording = true;
      final shouldCancel = _cancelRecording;
      _cancelRecording = false;
      try {
        await _completeVoiceRecording(cancel: shouldCancel);
      } finally {
        _isStoppingRecording = false;
      }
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
    _cancelRecording = true;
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
      await _appController.sendVoiceMessage(res.audioB64, res.durationSec);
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
        unawaited(_appController.setMyTypingStatus(true));
      }
      _typingIdleTimer = Timer(const Duration(seconds: 3), () {
        if (_isTypingSent) {
          _isTypingSent = false;
          unawaited(_appController.setMyTypingStatus(false));
        }
      });
    } else if (_isTypingSent) {
      _isTypingSent = false;
      unawaited(_appController.setMyTypingStatus(false));
    }
  }

  Future<void> _handleSend() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    _inputCtrl.clear();
    _typingIdleTimer?.cancel();
    if (_isTypingSent) {
      _isTypingSent = false;
      unawaited(_appController.setMyTypingStatus(false));
    }
    await _appController.sendChatMessage(text);
    _scrollToBottom();
  }

  Future<void> _showPhotoSourceAndSend() async {
    if (_sendingPhoto) return;
    FocusScope.of(context).unfocus();
    final adaptive = context.lvColors;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: adaptive.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: adaptive.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '发送端到端加密照片',
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                  color: adaptive.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '照片将自动轻量化压缩并加密发送，可附带一句配文',
                style: TextStyle(
                  fontSize: 12,
                  color: adaptive.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: LvTactileButton(
                      label: '拍摄照片',
                      icon: Icons.photo_camera_rounded,
                      backgroundColor: LvColors.limePrimary,
                      foregroundColor: LvColors.charcoal,
                      onPressed: () => Navigator.pop(ctx, ImageSource.camera),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: LvTactileButton(
                      label: '从相册选取',
                      icon: Icons.photo_library_rounded,
                      onPressed: () => Navigator.pop(ctx, ImageSource.gallery),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    await _pickCompressAndConfirmPhoto(source);
  }

  Future<void> _pickCompressAndConfirmPhoto(ImageSource source) async {
    if (_sendingPhoto) return;
    setState(() => _sendingPhoto = true);
    try {
      // 1. Pick photo & read bytes in an isolated try/catch so send errors are
      //    never misreported as camera/gallery permission issues.
      final Uint8List rawBytes;
      try {
        final picked = await _picker.pickImage(
          source: source,
          maxWidth: 1280,
          maxHeight: 1280,
          imageQuality: 80,
        );
        if (picked == null || !mounted) return;
        rawBytes = await picked.readAsBytes();
      } on PlatformException catch (e) {
        final lower = e.code.toLowerCase();
        if (lower.contains('denied') || lower.contains('permission')) {
          _showHintSnackBar('需要开启相机或相册权限才能发送照片');
        } else {
          _showHintSnackBar('暂时无法读取相机或相册，请确认系统权限已开启');
        }
        return;
      } catch (_) {
        _showHintSnackBar('暂时无法读取相机或相册，请确认系统权限已开启');
        return;
      }
      if (!mounted) return;

      // 2. Native background-thread true JPEG compression (zero PNG bloat,
      //    never discards the freshly captured photo by re-opening ImagePicker).
      Uint8List? readyBytes = rawBytes;
      if (rawBytes.length > LvAppController.maxChatPhotoBytes) {
        readyBytes = await _mediaBridge.compressImageToJpeg(
          rawBytes,
          maxDimension: 1280,
          initialQuality: 78,
          maxBytes: 155 * 1024,
        );
        if (readyBytes != null &&
            readyBytes.length > LvAppController.maxChatPhotoBytes) {
          readyBytes = null;
        }
      }
      if (!mounted) return;

      if (readyBytes == null) {
        final rawKb = math.max(1, (rawBytes.length / 1024).round());
        _showHintSnackBar(
          '当前照片体积较大（${rawKb}KB），暂未能自动压缩至 160KB 以内，建议换一张照片再试',
        );
        return;
      }

      // 3. Preview + optional caption confirmation sheet before E2EE upload.
      final confirmed = await _showPhotoCaptionConfirmSheet(readyBytes);
      if (confirmed == null || !mounted) return;

      // 4. Separate try/catch for encrypting & sending the photo message.
      try {
        await _appController.sendPhotoMessage(
          readyBytes,
          caption: confirmed.caption,
        );
        if (mounted && _showStickerTray) {
          setState(() => _showStickerTray = false);
        }
        _scrollToBottom();
      } on FormatException catch (e) {
        _showHintSnackBar(e.message);
      } catch (_) {
        _showHintSnackBar('加密照片发送失败，请检查网络后稍后重试');
      }
    } finally {
      if (mounted) setState(() => _sendingPhoto = false);
    }
  }

  Future<({String? caption})?> _showPhotoCaptionConfirmSheet(
    Uint8List bytes,
  ) async {
    final adaptive = context.lvColors;
    final captionCtrl = TextEditingController();
    final sizeKb = math.max(1, (bytes.length / 1024).round());

    try {
      return await showModalBottomSheet<({String? caption})>(
        context: context,
        isScrollControlled: true,
        backgroundColor: adaptive.card,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        builder: (ctx) => SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              14,
              20,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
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
                  Row(
                    children: [
                      Text(
                        '预览并发送照片',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: adaptive.textPrimary,
                        ),
                      ),
                      const Spacer(),
                      LvPillBadge(
                        label: '$sizeKb KB · 端到端加密',
                        icon: Icons.lock_rounded,
                        backgroundColor: adaptive.limeTint,
                        foregroundColor: adaptive.limeText,
                        fontSize: 10.5,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: 220,
                          maxWidth: 320,
                        ),
                        child: Image.memory(
                          bytes,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => Container(
                            width: 200,
                            height: 140,
                            color: adaptive.cardElevated,
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.broken_image_outlined,
                              color: adaptive.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: captionCtrl,
                    maxLength: 120,
                    minLines: 1,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      hintText: '给这张照片配一句话（可选）...',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: LvTactileButton(
                          expanded: true,
                          label: '取消',
                          backgroundColor: adaptive.cardElevated,
                          foregroundColor: adaptive.textPrimary,
                          borderColor: adaptive.hairline,
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: LvTactileButton(
                          expanded: true,
                          label: '加密发送',
                          icon: Icons.send_rounded,
                          backgroundColor: LvColors.limePrimary,
                          foregroundColor: LvColors.charcoal,
                          onPressed: () {
                            final text = captionCtrl.text.trim();
                            Navigator.pop(
                              ctx,
                              (caption: text.isEmpty ? null : text),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } finally {
      captionCtrl.dispose();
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

  Future<void> _handleHeartReaction(TimelineItem item) async {
    if (item.metadata['hearted_by_me'] == true) {
      _showHintSnackBar('已经给这条报备点过小爱心啦');
      return;
    }
    await ref.read(lvAppProvider.notifier).sendHeartReaction(item);
    _showHintSnackBar('已给 Ta 回了一颗小珊瑚心');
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
    final adaptive = context.lvColors;
    final hasCopyableText =
        item.text.trim().isNotEmpty && !item.hasAudio && item.text != '[加密照片]';
    if (!hasCopyableText && !isSolo) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: adaptive.card,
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
                  color: adaptive.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              if (hasCopyableText)
                ListTile(
                  leading: Icon(
                    Icons.copy_rounded,
                    color: adaptive.textPrimary,
                  ),
                  title: Text(
                    '复制文字内容',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: item.text));
                    if (ctx.mounted) Navigator.pop(ctx);
                    _showHintSnackBar('已复制到剪贴板');
                  },
                ),
              if (isSolo)
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: adaptive.dangerText,
                  ),
                  title: Text(
                    '删除这条本地记录',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: adaptive.dangerText,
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
      if (!mounted || !_scrollCtrl.hasClients) return;
      if (_scrollCtrl.position.pixels <= 1.0) return;
      if (!TickerMode.valuesOf(context).enabled) {
        _scrollCtrl.jumpTo(0.0);
        return;
      }
      _scrollCtrl.animateTo(
        0.0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _confirmSendEmergency(
    BuildContext context,
    String partnerName,
  ) async {
    final sent = await showLvEmergencyConfirmDialog(
      context,
      partnerName: partnerName,
      initialMessage: '在干嘛呢？看到马上回我一下！',
      onConfirm: (message) async {
        await ref.read(lvAppProvider.notifier).sendEmergencyAlert(message);
      },
    );
    if (sent && mounted) {
      _scrollToBottom();
      _showHintSnackBar('已向对方发出紧急强提醒');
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

  String _dateHeaderLabel(DateTime localTime, DateTime nowLocal) {
    final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final itemDay = DateTime(localTime.year, localTime.month, localTime.day);
    final diffDays = today.difference(itemDay).inDays;
    if (diffDays == 0) return '今天';
    if (diffDays == 1) return '昨天';
    return _monthDayFmt.format(itemDay);
  }

  bool _isSameLocalCalendarDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;

    ref.listen<int>(
      lvAppProvider.select((s) => s.timeline.length),
      (previous, next) {
        if (previous != null && next > previous) {
          if (!_scrollCtrl.hasClients) return;
          final timeline = ref.read(lvAppProvider).timeline;
          final latestIsMe = timeline.isNotEmpty && timeline.last.isMe;
          // With `reverse: true`, offset 0.0 is natively anchored at the newest bottom edge.
          final distanceFromBottom = _scrollCtrl.position.pixels;
          if (latestIsMe || distanceFromBottom < 180) {
            _scrollToBottom();
          }
        }
      },
    );

    final sessionFlags = ref.watch(
      lvAppProvider.select(
        (s) => (
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
          isPartnerTyping: s.isPartnerTyping,
          pendingOutboxCount: s.pendingOutboxCount,
        ),
      ),
    );
    final myVisual = ref.watch(
      lvAppProvider.select(
        (s) => (
          nickname: s.myState.nickname,
          avatarKey: s.myState.avatarKey,
          avatarImageB64: s.myState.avatarImageB64,
        ),
      ),
    );
    final partnerVisual = ref.watch(
      lvAppProvider.select(
        (s) => (
          nickname: s.partnerState.nickname,
          avatarKey: s.partnerState.avatarKey,
          avatarImageB64: s.partnerState.avatarImageB64,
        ),
      ),
    );
    final timeline = ref.watch(lvAppProvider.select((s) => s.timeline));
    final pendingIds = ref.watch(
      lvAppProvider.select((s) => s.pendingTimelineItemIds),
    );

    final isSolo = sessionFlags.isSolo;
    final visibleTimeline = timeline.where(_matchesFilter).toList();
    final nowLocal = DateTime.now().toLocal();

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 16,
        title: Row(
          children: [
            if (isSolo)
              LvAvatarView(
                imageBase64: myVisual.avatarImageB64,
                avatarKey: myVisual.avatarKey,
                size: 38,
                borderColor: LvColors.limePrimary,
                borderWidth: 2,
                showShadow: true,
              )
            else
              LvCoupleAvatarStack(
                myAvatarKey: myVisual.avatarKey,
                myAvatarImageB64: myVisual.avatarImageB64,
                partnerAvatarKey: partnerVisual.avatarKey,
                partnerAvatarImageB64: partnerVisual.avatarImageB64,
                avatarSize: 34,
                statusDotColor: sessionFlags.isPartnerTyping
                    ? LvColors.coral
                    : LvColors.limeBright,
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isSolo
                        ? '${myVisual.nickname} · 个人报备本'
                        : '${partnerVisual.nickname} · 自动报备',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: !isSolo && sessionFlags.isPartnerTyping
                              ? LvColors.coral
                              : adaptive.limeText,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          isSolo
                              ? '本地日常手账 · 绑定另一半后开启双人私聊'
                              : (sessionFlags.isPartnerTyping
                                  ? '对方正在打字...'
                                  : '你们俩的私密加密对话'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: !isSolo && sessionFlags.isPartnerTyping
                                ? adaptive.coralText
                                : adaptive.textSecondary,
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
                    MaterialPageRoute<void>(
                      builder: (_) => const PairingScreen(),
                    ),
                  ),
                  child: LvPillBadge(
                    label: '绑定另一半',
                    icon: Icons.favorite_rounded,
                    backgroundColor: adaptive.limeTint,
                    foregroundColor: adaptive.limeText,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton(
                tooltip: '紧急联系对方',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                icon: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: adaptive.coralSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: adaptive.coralText.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Icon(
                    Icons.notifications_active_rounded,
                    size: 18,
                    color: adaptive.coralText,
                  ),
                ),
                onPressed: () => _confirmSendEmergency(
                  context,
                  partnerVisual.nickname,
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          // Compact timeline filter chips (All / Chat / Auto-Report / Highlights)
          if (timeline.isNotEmpty)
            SizedBox(
              height: 36,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
                child: Row(
                  children: [
                    for (var idx = 0;
                        idx < _TimelineFilter.values.length;
                        idx++) ...[
                      if (idx > 0) const SizedBox(width: 8),
                      Builder(
                        builder: (context) {
                          final filter = _TimelineFilter.values[idx];
                          final selected = _selectedFilter == filter;
                          final chipBg = selected
                              ? (adaptive.isDark
                                  ? LvColors.limePrimary
                                  : LvColors.charcoal)
                              : adaptive.card;
                          final chipFg = selected
                              ? (adaptive.isDark
                                  ? LvColors.charcoal
                                  : LvColors.limePrimary)
                              : adaptive.textSecondary;
                          return Semantics(
                            button: true,
                            selected: selected,
                            label: '筛选${filter.label}',
                            child: GestureDetector(
                              key: ValueKey('chat-filter-${filter.name}'),
                              onTap: () {
                                setState(() => _selectedFilter = filter);
                                if (_scrollCtrl.hasClients &&
                                    _scrollCtrl.position.pixels > 0) {
                                  _scrollCtrl.jumpTo(0.0);
                                }
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: chipBg,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color:
                                        selected ? chipBg : adaptive.hairline,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  filter.label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: chipFg,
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
          if (!isSolo && sessionFlags.pendingOutboxCount > 0)
            Container(
              key: const ValueKey('chat-outbox-banner'),
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: adaptive.coralSoft,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: adaptive.coralText.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.cloud_upload_outlined,
                    size: 16,
                    color: adaptive.coralText,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '待补传 ${sessionFlags.pendingOutboxCount} 条加密消息 · 联网后自动补传',
                      style: TextStyle(
                        fontSize: 12,
                        color: adaptive.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  LvTactileButton(
                    label: '立即重试',
                    loading: _retryingOutbox,
                    backgroundColor: adaptive.isDark
                        ? LvColors.limePrimary
                        : LvColors.charcoal,
                    foregroundColor: adaptive.isDark
                        ? LvColors.charcoal
                        : LvColors.limePrimary,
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
          if (sessionFlags.isDemo)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: adaptive.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: adaptive.hairline),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: adaptive.limeText,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '体验模式：点右侧体验对方到达、充电或通话报备',
                      style: TextStyle(
                        fontSize: 12,
                        color: adaptive.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  LvTactileButton(
                    label: '触发一条',
                    backgroundColor: adaptive.cardElevated,
                    foregroundColor: adaptive.textPrimary,
                    borderColor: adaptive.hairline,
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
                  child: timeline.isEmpty
                      ? _EmptyChatPlaceholder(
                          isSolo: isSolo,
                          myNickname: myVisual.nickname,
                          myAvatarKey: myVisual.avatarKey,
                          myAvatarImageB64: myVisual.avatarImageB64,
                          partnerName: partnerVisual.nickname,
                          onPickSticker: _handleSendSticker,
                          onPairPartner: isSolo
                              ? () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => const PairingScreen(),
                                    ),
                                  )
                              : null,
                        )
                      : visibleTimeline.isEmpty
                          ? LayoutBuilder(
                              builder: (context, constraints) =>
                                  SingleChildScrollView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.all(28),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: math.max(
                                      0.0,
                                      constraints.maxHeight - 56,
                                    ),
                                  ),
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.filter_list_off_rounded,
                                          size: 32,
                                          color: adaptive.textMuted,
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          '当前「${_selectedFilter.label}」下还没有记录',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: adaptive.textSecondary,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        LvTactileButton(
                                          label: '查看全部',
                                          backgroundColor: adaptive.card,
                                          foregroundColor: adaptive.textPrimary,
                                          borderColor: adaptive.hairline,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 9,
                                          ),
                                          onPressed: () => setState(
                                            () => _selectedFilter =
                                                _TimelineFilter.all,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            )
                          : ListView.separated(
                              controller: _scrollCtrl,
                              reverse: true,
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 16, 20),
                              itemCount: visibleTimeline.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 12),
                              itemBuilder: (ctx, idx) {
                                final chronoIdx =
                                    visibleTimeline.length - 1 - idx;
                                final item = visibleTimeline[chronoIdx];
                                final localTs = item.timestamp.toLocal();
                                final showDateHeader = chronoIdx == 0 ||
                                    !_isSameLocalCalendarDay(
                                      visibleTimeline[chronoIdx - 1]
                                          .timestamp
                                          .toLocal(),
                                      localTs,
                                    );
                                final timeLabel = _timeFmt.format(localTs);
                                final isPending = pendingIds.contains(item.id);
                                final canHeart = !isSolo && !item.isMe;
                                final isPlayingThis = _playingItemId == item.id;
                                final playbackProgress = isPlayingThis &&
                                        _playingDurationMs > 0
                                    ? (_playbackElapsedMs / _playingDurationMs)
                                        .clamp(0.0, 1.0)
                                    : 0.0;
                                final playbackRemainingSec = isPlayingThis
                                    ? ((_playingDurationMs - _playbackElapsedMs) /
                                            1000)
                                        .ceil()
                                        .clamp(1, MediaBridge.maxDurationSec)
                                    : null;

                                final entryWidget = switch (item.kind) {
                                  TimelineKind.highlightCard =>
                                    _HighlightEventCard(
                                      item: item,
                                      timeLabel: timeLabel,
                                      canHeart: canHeart,
                                      onHeart: canHeart
                                          ? () => _handleHeartReaction(item)
                                          : null,
                                      onDeepLink: item.hasDeepLink
                                          ? () => _handleDeepLink(item)
                                          : null,
                                    ),
                                  TimelineKind.autoReport =>
                                    _SystemAutoReportPill(
                                      item: item,
                                      timeLabel: timeLabel,
                                      canHeart: canHeart,
                                      onHeart: canHeart
                                          ? () => _handleHeartReaction(item)
                                          : null,
                                      onDeepLink: item.hasDeepLink
                                          ? () => _handleDeepLink(item)
                                          : null,
                                    ),
                                  TimelineKind.chat => _ChatMessageBubble(
                                      item: item,
                                      timeLabel: timeLabel,
                                      avatarKey: item.isMe
                                          ? myVisual.avatarKey
                                          : partnerVisual.avatarKey,
                                      avatarImageB64: item.isMe
                                          ? myVisual.avatarImageB64
                                          : partnerVisual.avatarImageB64,
                                      isPlayingAudio: isPlayingThis,
                                      playbackProgress: playbackProgress,
                                      playbackRemainingSec:
                                          playbackRemainingSec,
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

                                if (!showDateHeader) return entryWidget;
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _TimelineDateDivider(
                                      label: _dateHeaderLabel(
                                        localTs,
                                        nowLocal,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    entryWidget,
                                  ],
                                );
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
            decoration: BoxDecoration(
              color: adaptive.card,
              border: Border(
                top: BorderSide(color: adaptive.hairline),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (sessionFlags.isPartnerTyping)
                      Padding(
                        padding: const EdgeInsets.only(left: 6, bottom: 6),
                        child: Row(
                          children: [
                            Icon(
                              Icons.more_horiz_rounded,
                              size: 16,
                              color: adaptive.limeText,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${partnerVisual.nickname} 正在认真回复你...',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: adaptive.limeText,
                              ),
                            ),
                          ],
                        ),
                      ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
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
                        const SizedBox(width: 4),
                        _ComposerIconButton(
                          tooltip: '发送加密照片',
                          icon: Icons.photo_library_rounded,
                          loading: _sendingPhoto,
                          active: false,
                          onTap: _showPhotoSourceAndSend,
                        ),
                        const SizedBox(width: 4),
                        _ComposerIconButton(
                          tooltip: '贴纸与戳一戳',
                          icon: Icons.sentiment_satisfied_alt_rounded,
                          active: _showStickerTray,
                          onTap: () {
                            if (!_showStickerTray) {
                              FocusScope.of(context).unfocus();
                            }
                            setState(() {
                              _showStickerTray = !_showStickerTray;
                              if (_showStickerTray) {
                                _isVoiceMode = false;
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 6),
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
                              minLines: 1,
                              maxLines: 4,
                              keyboardType: TextInputType.multiline,
                              textInputAction: TextInputAction.send,
                              onTap: () {
                                if (_showStickerTray) {
                                  setState(() => _showStickerTray = false);
                                }
                              },
                              onSubmitted: (_) => _handleSend(),
                              style: TextStyle(
                                fontSize: 14.5,
                                color: adaptive.textPrimary,
                              ),
                              decoration: InputDecoration(
                                hintText: isSolo
                                    ? '记录此刻心情、动态，或发照片/语音...'
                                    : '和 Ta 说句悄悄话...',
                                fillColor: adaptive.cardElevated,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(
                                    color: adaptive.hairline,
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(
                                    color: adaptive.hairline,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(
                                    color: adaptive.isDark
                                        ? LvColors.limePrimary
                                        : LvColors.charcoal,
                                    width: 1.4,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LvTactileButton(
                            label: '发送',
                            height: 44,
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

class _TimelineDateDivider extends StatelessWidget {
  const _TimelineDateDivider({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Row(
      children: [
        Expanded(child: Divider(color: adaptive.divider, height: 1)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: adaptive.cardElevated,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: adaptive.hairline),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: adaptive.textMuted,
              ),
            ),
          ),
        ),
        Expanded(child: Divider(color: adaptive.divider, height: 1)),
      ],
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
    final adaptive = context.lvColors;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: loading ? null : onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: active ? adaptive.limeTint : adaptive.cardElevated,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: active
                      ? adaptive.limeText.withValues(alpha: 0.35)
                      : adaptive.hairline,
                  width: 1.0,
                ),
              ),
              alignment: Alignment.center,
              child: loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: adaptive.textPrimary,
                      ),
                    )
                  : Icon(
                      icon,
                      size: 20,
                      color: active ? adaptive.limeText : adaptive.textPrimary,
                    ),
            ),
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
    final adaptive = context.lvColors;
    final Color bgColor;
    final Color borderColor;
    final Color fgColor;
    final String label;
    final IconData icon;

    if (isRecording && cancelIntent) {
      bgColor = adaptive.dangerSoft;
      borderColor = adaptive.dangerText;
      fgColor = adaptive.dangerText;
      label = '松手取消发送';
      icon = Icons.close_rounded;
    } else if (isRecording) {
      bgColor = adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal;
      borderColor = bgColor;
      fgColor = adaptive.isDark ? LvColors.charcoal : LvColors.limePrimary;
      label = '松开发送 · 上滑取消';
      icon = Icons.graphic_eq_rounded;
    } else {
      bgColor = adaptive.limeTint;
      borderColor = adaptive.limeText.withValues(alpha: 0.30);
      fgColor = adaptive.limeText;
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
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                    color: fgColor.withValues(alpha: 0.85),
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
    final adaptive = context.lvColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: adaptive.cardElevated,
        border: Border(top: BorderSide(color: adaptive.hairline)),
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
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: adaptive.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                isSolo ? '仅存本机' : '端到端加密直达',
                style: TextStyle(
                  fontSize: 11,
                  color: adaptive.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var idx = 0; idx < LvBrandCatalog.stickers.length; idx++) ...[
                  if (idx > 0) const SizedBox(width: 10),
                  Builder(
                    builder: (context) {
                      final preset = LvBrandCatalog.stickers[idx];
                      return GestureDetector(
                        onTap: () => onSelect(preset),
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 78),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: adaptive.card,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: adaptive.hairline),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              LvStickerBadge(stickerId: preset.id, size: 48),
                              const SizedBox(height: 6),
                              Text(
                                preset.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: adaptive.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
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

class _EmptyChatPlaceholder extends StatelessWidget {
  const _EmptyChatPlaceholder({
    required this.isSolo,
    required this.myNickname,
    required this.myAvatarKey,
    required this.myAvatarImageB64,
    required this.partnerName,
    required this.onPickSticker,
    this.onPairPartner,
  });

  final bool isSolo;
  final String myNickname;
  final String myAvatarKey;
  final String? myAvatarImageB64;
  final String partnerName;
  final Future<void> Function(LvStickerPreset sticker) onPickSticker;
  final VoidCallback? onPairPartner;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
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
                          imageBase64: myAvatarImageB64,
                          avatarKey: myAvatarKey,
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
                        ? '$myNickname 的个人报备手账'
                        : '和 $partnerName 的私密报备时间线',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isSolo
                        ? '到达常去地点、开始充电或切换网络时会自动记录在本地；你也可以随时发照片、语音或小贴纸打卡。'
                        : '到达地点、开始充电、通话结束都会自动轻声报备，现在也可以先发个贴纸打声招呼。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: adaptive.textSecondary,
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
                              color: adaptive.isDark
                                  ? Color.lerp(
                                      sticker.tintColor,
                                      LvColors.darkCardElevated,
                                      0.78,
                                    )
                                  : sticker.tintColor,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: adaptive.hairline),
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
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: adaptive.textPrimary,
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
                      height: 44,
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

class _HeartReactionChip extends StatelessWidget {
  const _HeartReactionChip({
    required this.hearted,
    required this.count,
    required this.onTap,
  });

  final bool hearted;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Tooltip(
      message: hearted ? '已回一颗小珊瑚心' : '回一颗小珊瑚心',
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: hearted ? adaptive.coralSoft : adaptive.cardElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: hearted
                  ? adaptive.coralText.withValues(alpha: 0.32)
                  : adaptive.hairline,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hearted
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                size: 13,
                color: hearted ? LvColors.coral : adaptive.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                hearted
                    ? (count > 1 ? '已比心 $count' : '已比心')
                    : (count > 0 ? '比心 $count' : '比心'),
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: hearted ? adaptive.coralText : adaptive.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HighlightEventCard extends StatelessWidget {
  const _HighlightEventCard({
    required this.item,
    required this.timeLabel,
    this.canHeart = false,
    this.onHeart,
    this.onDeepLink,
  });

  final TimelineItem item;
  final String timeLabel;
  final bool canHeart;
  final VoidCallback? onHeart;
  final VoidCallback? onDeepLink;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final isCall = item.reportType == AutoReportType.callEnded;
    final isSensitive = item.reportType == AutoReportType.sensitiveAlert;
    final isLateNight = item.reportType == AutoReportType.lateNightUnlock;
    final isLowBattery = item.reportType == AutoReportType.lowBattery;
    final isCare = item.reportType == AutoReportType.inactivityAlert ||
        item.reportType == AutoReportType.walkingUsingPhone;

    final heartedByMe = item.metadata['hearted_by_me'] == true;
    final heartedByPartner = item.metadata['hearted_by_partner'] == true;
    final rawHeartCount = (item.metadata['heart_count'] as num?)?.toInt() ?? 0;
    final heartCount = math.max(
      rawHeartCount,
      (heartedByMe ? 1 : 0) + (heartedByPartner ? 1 : 0),
    );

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

    final Color bgColor = isSensitive ? adaptive.dangerSoft : adaptive.card;

    final Color iconBg = isCall
        ? adaptive.limeTint
        : isSensitive
            ? adaptive.dangerText.withValues(alpha: 0.14)
            : adaptive.coralSoft;

    final Color iconFg = isCall
        ? adaptive.limeText
        : isSensitive
            ? adaptive.dangerText
            : adaptive.coralText;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 356),
        child: GestureDetector(
          onDoubleTap: canHeart ? onHeart : null,
          child: LvSurfaceCard(
            color: bgColor,
            radius: 18,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            borderColor: isSensitive
                ? adaptive.dangerText.withValues(alpha: 0.24)
                : adaptive.hairline,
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
                                  ? adaptive.dangerText
                                  : adaptive.textSecondary,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            timeLabel,
                            style: TextStyle(
                              fontSize: 11,
                              color: adaptive.textMuted,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.text,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                          color: adaptive.textPrimary,
                        ),
                      ),
                      if (onDeepLink != null ||
                          (canHeart && onHeart != null) ||
                          heartedByPartner ||
                          heartCount > 0) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (canHeart && onHeart != null)
                              _HeartReactionChip(
                                hearted: heartedByMe,
                                count: heartCount,
                                onTap: onHeart!,
                              )
                            else if (heartedByPartner || heartCount > 0)
                              LvPillBadge(
                                label: heartCount > 1
                                    ? '已比心 $heartCount'
                                    : 'Ta 已比心',
                                icon: Icons.favorite_rounded,
                                backgroundColor: adaptive.coralSoft,
                                foregroundColor: adaptive.coralText,
                                fontSize: 10.5,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                              ),
                            if (onDeepLink != null) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: adaptive.cardElevated,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: adaptive.hairline),
                                ),
                                child: Text(
                                  _deepLinkChipLabel(item),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: adaptive.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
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

class _SystemAutoReportPill extends StatelessWidget {
  const _SystemAutoReportPill({
    required this.item,
    required this.timeLabel,
    this.canHeart = false,
    this.onHeart,
    this.onDeepLink,
  });

  final TimelineItem item;
  final String timeLabel;
  final bool canHeart;
  final VoidCallback? onHeart;
  final VoidCallback? onDeepLink;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final heartedByMe = item.metadata['hearted_by_me'] == true;
    final heartedByPartner = item.metadata['hearted_by_partner'] == true;
    final rawHeartCount = (item.metadata['heart_count'] as num?)?.toInt() ?? 0;
    final heartCount = math.max(
      rawHeartCount,
      (heartedByMe ? 1 : 0) + (heartedByPartner ? 1 : 0),
    );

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
        onDoubleTap: canHeart ? onHeart : null,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 356),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            color: adaptive.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: adaptive.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: adaptive.limeText),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  item.text,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: adaptive.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 7),
              Text(
                timeLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: adaptive.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (canHeart && onHeart != null) ...[
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: onHeart,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: heartedByMe ? 7 : 4,
                      vertical: 3,
                    ),
                    decoration: heartedByMe
                        ? BoxDecoration(
                            color: adaptive.coralSoft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: adaptive.coralText.withValues(alpha: 0.30),
                            ),
                          )
                        : null,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          heartedByMe
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 14,
                          color:
                              heartedByMe ? LvColors.coral : adaptive.textMuted,
                        ),
                        if (heartedByMe) ...[
                          const SizedBox(width: 3),
                          Text(
                            heartCount > 1 ? '已比心 $heartCount' : '已比心',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: adaptive.coralText,
                            ),
                          ),
                        ] else if (heartCount > 0) ...[
                          const SizedBox(width: 3),
                          Text(
                            '$heartCount',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: adaptive.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ] else if (heartedByPartner || heartCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: adaptive.coralSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.favorite_rounded,
                        size: 12,
                        color: LvColors.coral,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        heartCount > 1 ? '已比心 $heartCount' : 'Ta 已比心',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: adaptive.coralText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (onDeepLink != null) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: adaptive.limeTint,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _deepLinkChipLabel(item),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: adaptive.limeText,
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
    required this.playbackProgress,
    required this.playbackRemainingSec,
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
  final double playbackProgress;
  final int? playbackRemainingSec;
  final bool isPendingUpload;
  final VoidCallback? onTogglePlayAudio;
  final VoidCallback? onLongPress;
  final void Function(Uint8List bytes, String? caption) onOpenPhoto;

  Widget _buildMetaRow(BuildContext context, Color mutedColor) {
    final adaptive = context.lvColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isPendingUpload) ...[
          Icon(
            Icons.schedule_rounded,
            size: 11,
            color: adaptive.coralText,
          ),
          const SizedBox(width: 2),
          Text(
            '待补传 · ',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: adaptive.coralText,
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
    final adaptive = context.lvColors;
    final photoBytes =
        item.hasImage ? LvDecodedImageCache.decode(item.imageB64) : null;
    final caption =
        item.text.trim().isNotEmpty && item.text.trim() != '[加密照片]'
            ? item.text.trim()
            : null;
    final myBubbleBg = adaptive.limeBubble;
    final myBubbleBorder = adaptive.isDark
        ? LvColors.limePrimary.withValues(alpha: 0.24)
        : LvColors.limeDeep.withValues(alpha: 0.16);

    Widget content;

    if (item.hasSticker) {
      final preset = LvBrandCatalog.stickerPresetFor(item.stickerId!);
      content = Flexible(
        child: GestureDetector(
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            decoration: BoxDecoration(
              color: item.isMe ? myBubbleBg : adaptive.card,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(20),
                topRight: const Radius.circular(20),
                bottomLeft: Radius.circular(item.isMe ? 20 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 20),
              ),
              border: Border.all(
                color: item.isMe ? myBubbleBorder : adaptive.hairline,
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
                            '小贴纸 · ${preset.label}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: adaptive.limeText,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item.text,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.38,
                              fontWeight: FontWeight.w500,
                              color: adaptive.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                _buildMetaRow(context, adaptive.textSecondary),
              ],
            ),
          ),
        ),
      );
    } else if (item.hasAudio) {
      content = Flexible(
        child: _VoiceMessageBubble(
          item: item,
          timeLabel: isPendingUpload ? '待补传 · $timeLabel' : timeLabel,
          isPlaying: isPlayingAudio,
          playbackProgress: playbackProgress,
          playbackRemainingSec: playbackRemainingSec,
          onTogglePlay: onTogglePlayAudio,
          onLongPress: onLongPress,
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
              color: item.isMe ? myBubbleBg : adaptive.card,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(item.isMe ? 18 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 18),
              ),
              border: Border.all(
                color: item.isMe ? myBubbleBorder : adaptive.hairline,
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
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 224,
                          maxHeight: 240,
                          minWidth: 120,
                          minHeight: 96,
                        ),
                        child: Image.memory(
                          photoBytes,
                          key: ValueKey(
                            'chat_photo_${item.id}_${LvDecodedImageCache.cacheKey(item.imageB64)}',
                          ),
                          fit: BoxFit.cover,
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => Container(
                            width: 180,
                            height: 120,
                            color: adaptive.cardElevated,
                            alignment: Alignment.center,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.broken_image_outlined,
                                  size: 26,
                                  color: adaptive.textMuted,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '照片解码失败',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: adaptive.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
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
                          color: LvColors.charcoal.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isPendingUpload) ...[
                              const Icon(
                                Icons.schedule_rounded,
                                size: 10,
                                color: LvColors.coral,
                              ),
                              const SizedBox(width: 2),
                              const Text(
                                '待补传 · ',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: LvColors.coralSoft,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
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
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: adaptive.textPrimary,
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
              color: item.isMe ? myBubbleBg : adaptive.card,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(item.isMe ? 18 : 6),
                bottomRight: Radius.circular(item.isMe ? 6 : 18),
              ),
              border: Border.all(
                color: item.isMe ? myBubbleBorder : adaptive.hairline,
              ),
            ),
            child: Column(
              crossAxisAlignment:
                  item.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Text(
                  item.text,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color: adaptive.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                _buildMetaRow(context, adaptive.textMuted),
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
      borderColor: item.isMe ? adaptive.limeText : adaptive.card,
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
    required this.playbackProgress,
    required this.playbackRemainingSec,
    required this.onTogglePlay,
    this.onLongPress,
  });

  final TimelineItem item;
  final String timeLabel;
  final bool isPlaying;
  final double playbackProgress;
  final int? playbackRemainingSec;
  final VoidCallback? onTogglePlay;
  final VoidCallback? onLongPress;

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
    final adaptive = context.lvColors;
    final isMe = widget.item.isMe;
    final durationSec = (widget.item.audioDurationSec ?? 1).clamp(
      1,
      MediaBridge.maxDurationSec,
    );
    final displaySec =
        widget.isPlaying ? (widget.playbackRemainingSec ?? durationSec) : durationSec;
    final targetWidth = (184.0 + ((durationSec - 1) / 29.0) * 64.0).clamp(
      184.0,
      248.0,
    );

    final Color bgColor = isMe ? adaptive.limeBubble : adaptive.card;
    final Color buttonBg = widget.isPlaying
        ? (isMe
            ? (adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal)
            : LvColors.coral)
        : (isMe
            ? (adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal)
            : adaptive.limeTint);
    final Color buttonFg = widget.isPlaying
        ? (isMe
            ? (adaptive.isDark ? LvColors.charcoal : Colors.white)
            : Colors.white)
        : (isMe
            ? (adaptive.isDark ? LvColors.charcoal : Colors.white)
            : adaptive.limeText);
    final Color activeBarColor = widget.isPlaying
        ? (isMe ? adaptive.limeText : LvColors.coral)
        : adaptive.limeText;
    final Color inactiveBarColor = adaptive.textMuted.withValues(alpha: 0.32);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTogglePlay,
      onLongPress: widget.onLongPress,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: targetWidth),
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
                      ? adaptive.limeText.withValues(alpha: 0.40)
                      : LvColors.coral.withValues(alpha: 0.45))
                  : (isMe
                      ? adaptive.limeText.withValues(alpha: 0.22)
                      : adaptive.hairline),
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
                    '$displaySec"',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: widget.isPlaying
                          ? (isMe ? adaptive.limeText : adaptive.coralText)
                          : adaptive.textPrimary,
                    ),
                  ),
                ],
              ),
              if (widget.isPlaying) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: widget.playbackProgress,
                    minHeight: 3,
                    backgroundColor: adaptive.divider,
                    valueColor: AlwaysStoppedAnimation<Color>(activeBarColor),
                  ),
                ),
              ],
              const SizedBox(height: 5),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_rounded,
                    size: 10,
                    color: adaptive.limeText,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    widget.isPlaying ? '正在播放' : '加密语音',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: adaptive.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    widget.timeLabel,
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
        ),
      ),
    );
  }
}

class _AcousticWaveformPainter extends CustomPainter {
  _AcousticWaveformPainter({
    required this.seed,
    required this.phase,
    required this.isAnimating,
    required this.barCount,
    required this.activeColor,
    required this.inactiveColor,
  })  : _activePaint = Paint()..color = activeColor,
        _inactivePaint = Paint()..color = inactiveColor;

  final int seed;
  final double phase;
  final bool isAnimating;
  final int barCount;
  final Color activeColor;
  final Color inactiveColor;
  final Paint _activePaint;
  final Paint _inactivePaint;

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
      canvas.drawRRect(rect, highlighted ? _activePaint : _inactivePaint);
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

class _PhotoLightboxViewer extends StatefulWidget {
  const _PhotoLightboxViewer({
    required this.bytes,
    required this.timeLabel,
    this.caption,
  });

  final Uint8List bytes;
  final String timeLabel;
  final String? caption;

  @override
  State<_PhotoLightboxViewer> createState() => _PhotoLightboxViewerState();
}

class _PhotoLightboxViewerState extends State<_PhotoLightboxViewer> {
  final TransformationController _transformCtrl = TransformationController();
  Offset? _doubleTapLocalPos;
  bool _interacting = false;

  @override
  void dispose() {
    _transformCtrl.dispose();
    super.dispose();
  }

  bool get _isZoomed => _transformCtrl.value.getMaxScaleOnAxis() > 1.05;

  void _handleDoubleTap() {
    if (_isZoomed) {
      _transformCtrl.value = Matrix4.identity();
      return;
    }
    const targetScale = 2.5;
    final pos = _doubleTapLocalPos;
    if (pos != null) {
      final dx = -pos.dx * (targetScale - 1.0);
      final dy = -pos.dy * (targetScale - 1.0);
      _transformCtrl.value = Matrix4.identity()
        ..translateByDouble(dx, dy, 0.0, 1.0)
        ..scaleByDouble(targetScale, targetScale, 1.0, 1.0);
    } else {
      _transformCtrl.value = Matrix4.identity()
        ..scaleByDouble(targetScale, targetScale, 1.0, 1.0);
    }
  }

  void _handleBackgroundTap() {
    if (_interacting || _isZoomed) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _handleBackgroundTap,
                onDoubleTapDown: (details) =>
                    _doubleTapLocalPos = details.localPosition,
                onDoubleTap: _handleDoubleTap,
                child: InteractiveViewer(
                  transformationController: _transformCtrl,
                  minScale: 0.8,
                  maxScale: 4.0,
                  onInteractionStart: (_) => _interacting = true,
                  onInteractionEnd: (_) {
                    Future<void>.delayed(
                      const Duration(milliseconds: 80),
                      () => _interacting = false,
                    );
                  },
                  child: Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.memory(
                        widget.bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.broken_image_outlined,
                          color: Colors.white54,
                          size: 48,
                        ),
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
                    label: '加密照片 · ${widget.timeLabel}',
                    icon: Icons.lock_rounded,
                    backgroundColor: LvColors.charcoal.withValues(alpha: 0.85),
                    foregroundColor: LvColors.limePrimary,
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      width: 44,
                      height: 44,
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
            if (widget.caption != null)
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
                      widget.caption!,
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
