import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../settings/advanced_security_screen.dart';
import 'pairing_screen.dart';

/// Full-screen first-launch onboarding & real-time mutual pairing flow shown
/// whenever connected to a live backend before pairing is completed.
class OnboardingPairingScreen extends ConsumerStatefulWidget {
  const OnboardingPairingScreen({super.key});

  @override
  ConsumerState<OnboardingPairingScreen> createState() =>
      _OnboardingPairingScreenState();
}

class _OnboardingPairingScreenState
    extends ConsumerState<OnboardingPairingScreen> {
  static const Duration _inviteValidity = Duration(minutes: 15);

  final TextEditingController _nicknameCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String _selectedAvatarKey = 'avatar_bear';
  bool _hydratedProfile = false;
  bool _userEditedProfile = false;

  // Independent loading states so actions never block unrelated buttons
  bool _creatingInvite = false;
  bool _redeemingInvite = false;
  bool _enteringSolo = false;
  bool _enteringDemo = false;
  bool _uploadingPhoto = false;

  DateTime? _inviteExpiresAt;
  Duration _inviteRemaining = Duration.zero;
  Timer? _countdownTimer;
  String? _trackedInviteCode;

  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _consumePendingDeepLinkCode();
      final existingCode = ref.read(lvAppProvider).session.inviteCode;
      if (existingCode != null && existingCode.isNotEmpty) {
        _startInviteCountdown(existingCode);
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _nicknameCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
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

  void _consumePendingDeepLinkCode() {
    final pending =
        ref.read(lvAppProvider.notifier).consumePendingDeepLinkInviteCode();
    if (pending == null || pending.isEmpty) return;
    final extracted =
        extractPairingInviteCode(pending) ?? pending.trim().toUpperCase();
    if (extracted.isEmpty) return;
    _codeCtrl.text =
        extracted.length > 6 ? extracted.substring(0, 6) : extracted;
    _codeCtrl.selection =
        TextSelection.collapsed(offset: _codeCtrl.text.length);
    setState(() => _errorMsg = null);
    _showSnack('已自动填入邀请链接中的配对码 ${_codeCtrl.text}');
  }

  void _startInviteCountdown(String code) {
    if (_trackedInviteCode == code && _inviteExpiresAt != null) return;
    _trackedInviteCode = code;
    _inviteExpiresAt = DateTime.now().add(_inviteValidity);
    _inviteRemaining = _inviteValidity;
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _inviteExpiresAt == null) {
        timer.cancel();
        return;
      }
      final left = _inviteExpiresAt!.difference(DateTime.now());
      if (left <= Duration.zero) {
        timer.cancel();
        setState(() => _inviteRemaining = Duration.zero);
      } else {
        setState(() => _inviteRemaining = left);
      }
    });
    if (mounted) setState(() {});
  }

  String _formatCountdown(Duration d) {
    final totalSec = d.inSeconds.clamp(0, _inviteValidity.inSeconds);
    final mins = (totalSec ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSec % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<void> _pasteInviteCodeFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final extracted = extractPairingInviteCode(data?.text);
      if (extracted == null) {
        _showSnack('剪贴板中未识别到 6 位配对邀请码或邀请链接');
        return;
      }
      _codeCtrl.text = extracted;
      _codeCtrl.selection = TextSelection.collapsed(offset: extracted.length);
      setState(() => _errorMsg = null);
      _showSnack('已粘贴邀请码 $extracted');
    } catch (_) {
      _showSnack('暂时无法读取剪贴板，请手动输入 6 位邀请码');
    }
  }

  Future<void> _pickAvatarPhoto(ImageSource source) async {
    if (_uploadingPhoto) return;
    setState(() {
      _uploadingPhoto = true;
      _errorMsg = null;
    });
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 256,
        maxHeight: 256,
        imageQuality: 62,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > LvAppController.maxAvatarPhotoBytes) {
        if (mounted) {
          setState(
            () => _errorMsg = '照片压缩后仍超过 45KB，换一张构图更简洁的照片试试吧',
          );
        }
        return;
      }
      _userEditedProfile = true;
      await ref.read(lvAppProvider.notifier).updateMyAvatarPhoto(bytes);
    } on FormatException catch (e) {
      if (mounted) setState(() => _errorMsg = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMsg = '无法读取照片，请检查相机或相册权限');
      }
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  Future<void> _showPhotoSourceSheet() async {
    final adaptive = context.lvColors;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: adaptive.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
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
                '选择你的真实头像',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: adaptive.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '真实照片仅加密同步给你的另一半，服务器无法查看原图',
                style: TextStyle(fontSize: 12, color: adaptive.textSecondary),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: LvTactileButton(
                      label: '从相册选一张',
                      icon: Icons.photo_library_rounded,
                      backgroundColor: LvColors.limePrimary,
                      foregroundColor: LvColors.charcoal,
                      onPressed: () {
                        Navigator.pop(ctx);
                        _pickAvatarPhoto(ImageSource.gallery);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: LvTactileButton(
                      label: '现拍一张',
                      icon: Icons.photo_camera_rounded,
                      onPressed: () {
                        Navigator.pop(ctx);
                        _pickAvatarPhoto(ImageSource.camera);
                      },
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

  Future<void> _selectMascot(String key, bool hasPhoto) async {
    setState(() {
      _selectedAvatarKey = key;
      _userEditedProfile = true;
    });
    final name = _nicknameCtrl.text.trim().isEmpty
        ? ref.read(lvAppProvider).myState.nickname
        : _nicknameCtrl.text.trim();
    await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
          nickname: name,
          avatarKey: key,
          avatarEmoji: emojiForAvatarKey(key),
          clearAvatarImage: hasPhoto,
        );
  }

  Future<void> _saveIdentity() async {
    final name = _nicknameCtrl.text.trim().isEmpty
        ? '我'
        : _nicknameCtrl.text.trim();
    await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
          nickname: name,
          avatarKey: _selectedAvatarKey,
          avatarEmoji: emojiForAvatarKey(_selectedAvatarKey),
        );
  }

  Future<void> _enterSoloMode() async {
    if (_enteringSolo) return;
    setState(() {
      _enteringSolo = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).enterSoloMode();
    } catch (_) {
      if (mounted) {
        setState(() => _errorMsg = '暂时无法进入单人模式，请重试');
      }
    } finally {
      if (mounted) setState(() => _enteringSolo = false);
    }
  }

  Future<void> _enterDemoMode() async {
    if (_enteringDemo) return;
    setState(() {
      _enteringDemo = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).enterLocalDemoMode();
    } catch (_) {
      if (mounted) {
        setState(() => _errorMsg = '暂时无法切换演示模式，请重试');
      }
    } finally {
      if (mounted) setState(() => _enteringDemo = false);
    }
  }

  Future<void> _createInvite() async {
    if (_creatingInvite) return;
    setState(() {
      _creatingInvite = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      final code =
          await ref.read(lvAppProvider.notifier).generatePairingInviteCode();
      if (!mounted) return;
      _trackedInviteCode = null;
      _startInviteCountdown(code);
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = friendlyPairingError(e, isRedeem: false));
      }
    } finally {
      if (mounted) setState(() => _creatingInvite = false);
    }
  }

  Future<void> _redeemInvite() async {
    if (_redeemingInvite) return;
    final raw = _codeCtrl.text.trim();
    final extracted = extractPairingInviteCode(raw);
    if (extracted == null || extracted.length != 6) {
      final cleanLen = raw.replaceAll(RegExp(r'\s+'), '').length;
      setState(
        () => _errorMsg = cleanLen == 0
            ? '请输入对方发来的 6 位配对邀请码'
            : '请输入完整的 6 位字母数字邀请码（当前仅输入了 $cleanLen 位）',
      );
      return;
    }

    setState(() {
      _redeemingInvite = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).redeemPairingInviteCode(extracted);
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = friendlyPairingError(e, isRedeem: true));
      }
    } finally {
      if (mounted) setState(() => _redeemingInvite = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;

    ref.listen<String?>(
      lvAppProvider.select((s) => s.pendingDeepLinkInviteCode),
      (prev, next) {
        if (next != null && next.isNotEmpty && prev != next) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _consumePendingDeepLinkCode();
          });
        }
      },
    );

    final initAndProfile = ref.watch(
      lvAppProvider.select(
        (s) => (
          isInitialized: s.isInitialized,
          nickname: s.myState.nickname,
          avatarKey: s.myState.avatarKey,
          avatarImageB64: s.myState.avatarImageB64,
          hasAvatarPhoto: s.myState.hasAvatarPhoto,
        ),
      ),
    );
    final inviteCode = ref.watch(
      lvAppProvider.select((s) => s.session.inviteCode),
    );

    if (initAndProfile.isInitialized &&
        !_hydratedProfile &&
        !_userEditedProfile) {
      _nicknameCtrl.text = initAndProfile.nickname;
      _selectedAvatarKey = LvBrandCatalog.normalizeAvatarKey(
        initAndProfile.avatarKey,
      );
      _hydratedProfile = true;
    } else if (!_hydratedProfile &&
        !_userEditedProfile &&
        _nicknameCtrl.text.isEmpty) {
      _nicknameCtrl.text = initAndProfile.nickname;
      _selectedAvatarKey = LvBrandCatalog.normalizeAvatarKey(
        initAndProfile.avatarKey,
      );
    }

    final hasPhoto = initAndProfile.hasAvatarPhoto;
    final isExpired = inviteCode != null &&
        _inviteExpiresAt != null &&
        _inviteRemaining <= Duration.zero;
    final bannerTitleColor =
        adaptive.isDark ? adaptive.textPrimary : LvColors.charcoal;
    final bannerSubColor =
        adaptive.isDark ? adaptive.textSecondary : LvColors.charcoalSoft;

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
          children: [
            // Top-right quick entry to modify cloud / self-hosted sync service config
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  const Spacer(),
                  InkWell(
                    key: const ValueKey('onboarding-sync-config-btn'),
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AdvancedSecurityScreen(),
                      ),
                    ),
                    child: LvPillBadge(
                      label: '同步服务配置',
                      icon: Icons.cloud_sync_rounded,
                      backgroundColor: adaptive.card,
                      foregroundColor: adaptive.textPrimary,
                      borderColor: adaptive.hairline,
                      fontSize: 12,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Hero brand header with custom vector couple hearts doodle
            LvSurfaceCard(
              gradient: adaptive.limeBannerGradient,
              radius: 28,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      LvPillBadge(
                        label: '端到端加密 · 双向守护',
                        icon: Icons.verified_user_rounded,
                        backgroundColor: adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal,
                        foregroundColor: adaptive.isDark
                            ? LvColors.charcoal
                            : LvColors.limePrimary,
                      ),
                      const Spacer(),
                      const LvCoupleHeartsDoodle(size: 56),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '欢迎来到绿了么',
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      color: bannerTitleColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '只属于你们两个人的小天地。位置、足迹、照片和悄悄话都在两台手机本地加解密，云端永远看不到明文。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.48,
                      color: bannerSubColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Step 1: Real Photo Avatar + 6 Illustrated Mascot Picker + Nickname
            LvSurfaceCard(
              radius: 24,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '1. 选一个地图上的自己',
                    subtitle: '上传真实照片，或者挑一只可爱萌宠当头像',
                    padding: EdgeInsets.only(bottom: 12),
                  ),
                  Row(
                    children: [
                      GestureDetector(
                        onTap: _showPhotoSourceSheet,
                        child: LvAvatarView(
                          imageBase64: initAndProfile.avatarImageB64,
                          avatarKey: _selectedAvatarKey,
                          size: 68,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 3,
                          showShadow: true,
                          badge: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: LvColors.charcoal,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white,
                                width: 1.8,
                              ),
                            ),
                            child: const Icon(
                              Icons.photo_camera_rounded,
                              size: 13,
                              color: LvColors.limePrimary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LvTactileButton(
                              label: hasPhoto ? '更换真实照片' : '上传真实照片',
                              icon: Icons.add_a_photo_rounded,
                              loading: _uploadingPhoto,
                              backgroundColor: adaptive.cardElevated,
                              foregroundColor: adaptive.textPrimary,
                              borderColor: adaptive.hairline,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              onPressed: _showPhotoSourceSheet,
                            ),
                            if (hasPhoto)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: GestureDetector(
                                  onTap: () => ref
                                      .read(lvAppProvider.notifier)
                                      .clearMyAvatarPhoto(),
                                  child: Text(
                                    '改用下方插画萌宠头像',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: adaptive.textSecondary,
                                      fontWeight: FontWeight.w600,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.only(top: 5),
                                child: Text(
                                  '照片仅端到端加密传给另一半',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: adaptive.textMuted,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  // Adaptive Wrap layout so large system fonts never clip vertically
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final tileWidth =
                          ((constraints.maxWidth - 16) / 3).clamp(84.0, 140.0);
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in LvBrandCatalog.avatars)
                            Builder(
                              builder: (context) {
                                final selected = !hasPhoto &&
                                    _selectedAvatarKey == preset.key;
                                return GestureDetector(
                                  onTap: () =>
                                      _selectMascot(preset.key, hasPhoto),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    width: tileWidth,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? adaptive.limeTint
                                          : adaptive.cardElevated,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: selected
                                            ? (adaptive.isDark
                                                ? LvColors.limePrimary
                                                : LvColors.charcoal)
                                            : adaptive.hairline,
                                        width: selected ? 1.8 : 1.0,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        LvAvatarView(
                                          avatarKey: preset.key,
                                          size: 42,
                                          borderColor: Colors.white,
                                          borderWidth: 1.5,
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          preset.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: selected
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color: selected
                                                ? adaptive.limeText
                                                : adaptive.textPrimary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _nicknameCtrl,
                    maxLength: 12,
                    onChanged: (_) => _userEditedProfile = true,
                    decoration: const InputDecoration(
                      labelText: '你的昵称（对方地图上看到的名字）',
                      counterText: '',
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Step 2A: Create invite code & wait via realtime
            LvSurfaceCard(
              radius: 24,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '2A. 生成邀请码给另一半',
                    subtitle: '发给 Ta 输入或扫码后，两台手机会自动建立专属加密通道',
                    padding: EdgeInsets.only(bottom: 12),
                  ),
                  if (inviteCode != null) ...[
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: adaptive.hairline),
                        ),
                        child: QrImageView(
                          data: 'lvleme://pair?code=$inviteCode',
                          size: 148,
                          backgroundColor: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Center(
                      child: GestureDetector(
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: inviteCode));
                          _showSnack('邀请码已复制，发给另一半即可');
                        },
                        child: LvPillBadge(
                          label: '$inviteCode  · 点此复制',
                          icon: Icons.copy_rounded,
                          backgroundColor: adaptive.isDark
                              ? LvColors.limePrimary
                              : LvColors.charcoal,
                          foregroundColor: adaptive.isDark
                              ? LvColors.charcoal
                              : LvColors.limePrimary,
                          fontSize: 15,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: isExpired
                              ? adaptive.dangerSoft
                              : adaptive.limeTint,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isExpired) ...[
                              SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: adaptive.limeText,
                                ),
                              ),
                              const SizedBox(width: 7),
                            ] else ...[
                              Icon(
                                Icons.timer_off_rounded,
                                size: 14,
                                color: adaptive.dangerText,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child: Text(
                                isExpired
                                    ? '邀请码已过 15 分钟有效期，请重新生成'
                                    : '剩余 ${_formatCountdown(_inviteRemaining)} 有效 · 等待另一半输入后自动进入...',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  color: isExpired
                                      ? adaptive.dangerText
                                      : adaptive.limeText,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  LvTactileButton(
                    expanded: true,
                    height: 48,
                    loading: _creatingInvite,
                    icon: Icons.qr_code_2_rounded,
                    label: inviteCode == null ? '生成 6 位配对码' : '重新生成配对码',
                    onPressed: _creatingInvite ? null : _createInvite,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Step 2B: Redeem partner's invite code with one-tap paste
            LvSurfaceCard(
              radius: 24,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '2B. 收到另一半的邀请码？',
                    subtitle: '输入对方的 6 位配对码，或一键粘贴邀请链接立刻牵手上线',
                    padding: EdgeInsets.only(bottom: 10),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _codeCtrl,
                          enabled: !_redeemingInvite,
                          textCapitalization: TextCapitalization.characters,
                          inputFormatters: const [
                            PairingInviteCodeInputFormatter(),
                          ],
                          onChanged: (_) {
                            if (_errorMsg != null) {
                              setState(() => _errorMsg = null);
                            }
                          },
                          decoration: const InputDecoration(
                            hintText: '输入 6 位邀请码或粘贴配对链接',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LvTactileButton(
                        height: 48,
                        label: '粘贴',
                        icon: Icons.content_paste_rounded,
                        backgroundColor: adaptive.cardElevated,
                        foregroundColor: adaptive.textPrimary,
                        borderColor: adaptive.hairline,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        onPressed: _redeemingInvite
                            ? null
                            : _pasteInviteCodeFromClipboard,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  LvTactileButton(
                    expanded: true,
                    height: 48,
                    loading: _redeemingInvite,
                    icon: Icons.favorite_rounded,
                    label: '确认双向绑定并建立加密通道',
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    onPressed: _redeemingInvite ? null : _redeemInvite,
                  ),
                ],
              ),
            ),

            if (_errorMsg != null) ...[
              const SizedBox(height: 12),
              LvSurfaceCard(
                color: adaptive.dangerSoft,
                borderColor: adaptive.dangerText.withValues(alpha: 0.25),
                elevated: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: adaptive.dangerText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMsg!,
                        style: TextStyle(
                          color: adaptive.dangerText,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),

            // Step 3: Direct Single-User Entry (Real Local Mode, Not Showcase)
            LvSurfaceCard(
              radius: 24,
              color: adaptive.cardElevated,
              borderColor: adaptive.limeText.withValues(alpha: 0.24),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '一个人也可以先用起来',
                    subtitle: '单人模式直接记录你的真实定位、今日足迹与手机报告，随时可邀请另一半配对',
                    padding: EdgeInsets.only(bottom: 12),
                  ),
                  LvTactileButton(
                    key: const ValueKey('onboarding-enter-solo-btn'),
                    expanded: true,
                    height: 48,
                    loading: _enteringSolo,
                    icon: Icons.person_pin_circle_rounded,
                    label: '先以单人模式进入应用',
                    backgroundColor: adaptive.isDark
                        ? LvColors.limePrimary
                        : LvColors.charcoal,
                    foregroundColor: adaptive.isDark
                        ? LvColors.charcoal
                        : LvColors.limePrimary,
                    onPressed: _enteringSolo ? null : _enterSoloMode,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),
            Center(
              child: TextButton(
                onPressed: _enteringDemo ? null : _enterDemoMode,
                child: Text(
                  _enteringDemo ? '正在载入演示体验...' : '或者先看看双人互动演示模式',
                  style: TextStyle(
                    color: adaptive.textSecondary,
                    fontWeight: FontWeight.w600,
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
