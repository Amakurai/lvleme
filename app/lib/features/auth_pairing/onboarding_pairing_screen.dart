import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Full-screen first-launch onboarding & real-time mutual pairing flow shown
/// whenever connected to a live Supabase backend before pairing is completed.
class OnboardingPairingScreen extends ConsumerStatefulWidget {
  const OnboardingPairingScreen({super.key});

  @override
  ConsumerState<OnboardingPairingScreen> createState() =>
      _OnboardingPairingScreenState();
}

class _OnboardingPairingScreenState
    extends ConsumerState<OnboardingPairingScreen> {
  final TextEditingController _nicknameCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String _selectedAvatarKey = 'avatar_bear';
  bool _hydratedProfile = false;
  bool _userEditedProfile = false;
  bool _busy = false;
  bool _uploadingPhoto = false;
  String? _errorMsg;

  @override
  void dispose() {
    _nicknameCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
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
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: LvColors.cardWhite,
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
                  color: LvColors.divider,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                '选择你的真实头像',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              const Text(
                '真实照片仅加密同步给你的另一半，服务器无法查看原图',
                style: TextStyle(fontSize: 12, color: LvColors.textSecondary),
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
                      backgroundColor: LvColors.charcoal,
                      foregroundColor: Colors.white,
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
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).enterSoloMode();
    } catch (e) {
      if (mounted) setState(() => _errorMsg = '进入单人模式失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enterDemoMode() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).enterLocalDemoMode();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createInvite() async {
    setState(() {
      _busy = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).generatePairingInviteCode();
    } catch (e) {
      setState(() => _errorMsg = '生成邀请码失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _redeemInvite() async {
    final code = _codeCtrl.text.trim().toUpperCase();
    if (code.length < 4) {
      setState(() => _errorMsg = '请输入完整的 6 位配对邀请码');
      return;
    }
    setState(() {
      _busy = true;
      _errorMsg = null;
    });
    try {
      await _saveIdentity();
      await ref.read(lvAppProvider.notifier).redeemPairingInviteCode(code);
    } catch (e) {
      setState(() => _errorMsg = '配对失败（请确认邀请码未过期且非本人创建）：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    if (app.isInitialized && !_hydratedProfile && !_userEditedProfile) {
      _nicknameCtrl.text = app.myState.nickname;
      _selectedAvatarKey = LvBrandCatalog.normalizeAvatarKey(
        app.myState.avatarKey,
      );
      _hydratedProfile = true;
    } else if (!_hydratedProfile &&
        !_userEditedProfile &&
        _nicknameCtrl.text.isEmpty) {
      _nicknameCtrl.text = app.myState.nickname;
      _selectedAvatarKey = LvBrandCatalog.normalizeAvatarKey(
        app.myState.avatarKey,
      );
    }

    final inviteCode = app.session.inviteCode;
    final hasPhoto = app.myState.hasAvatarPhoto;

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 32),
          children: [
            // Hero brand header with custom vector couple hearts doodle
            LvSurfaceCard(
              gradient: LvColors.limeBannerGradient,
              radius: 28,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const LvPillBadge(
                        label: '端到端加密 · 双向守护',
                        icon: Icons.verified_user_rounded,
                        backgroundColor: LvColors.charcoal,
                        foregroundColor: LvColors.limePrimary,
                      ),
                      const Spacer(),
                      const LvCoupleHeartsDoodle(size: 56),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '欢迎来到绿了么',
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      color: LvColors.charcoal,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '只属于你们两个人的小天地。位置、足迹、照片和悄悄话都在两台手机本地加解密，云端永远看不到明文。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.48,
                      color: LvColors.charcoalSoft,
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
                          imageBase64: app.myState.avatarImageB64,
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
                              backgroundColor: LvColors.surfaceBg,
                              foregroundColor: LvColors.charcoal,
                              borderColor: LvColors.cardBorder,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              onPressed: _showPhotoSourceSheet,
                            ),
                            if (hasPhoto)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: GestureDetector(
                                  onTap: () => ref
                                      .read(lvAppProvider.notifier)
                                      .clearMyAvatarPhoto(),
                                  child: const Text(
                                    '改用下方插画萌宠头像',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: LvColors.textSecondary,
                                      fontWeight: FontWeight.w600,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                              )
                            else
                              const Padding(
                                padding: EdgeInsets.only(top: 5),
                                child: Text(
                                  '照片仅端到端加密传给另一半',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: LvColors.textMuted,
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
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: LvBrandCatalog.avatars.length,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 1.15,
                    ),
                    itemBuilder: (ctx, idx) {
                      final preset = LvBrandCatalog.avatars[idx];
                      final selected =
                          !hasPhoto && _selectedAvatarKey == preset.key;
                      return GestureDetector(
                        onTap: () => _selectMascot(preset.key, hasPhoto),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? LvColors.limeTint
                                : LvColors.surfaceBg,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: selected
                                  ? LvColors.charcoal
                                  : LvColors.cardBorder,
                              width: selected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              LvAvatarView(
                                avatarKey: preset.key,
                                size: 42,
                                borderColor: Colors.white,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                preset.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: LvColors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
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
                    subtitle: '发给 Ta 输入后，你们的手机会自动完成密钥握手',
                    padding: EdgeInsets.only(bottom: 12),
                  ),
                  if (inviteCode != null) ...[
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: LvColors.cardBorder),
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
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('邀请码已复制，发给另一半即可')),
                          );
                        },
                        child: LvPillBadge(
                          label: '$inviteCode  · 点此复制',
                          icon: Icons.copy_rounded,
                          backgroundColor: LvColors.charcoal,
                          foregroundColor: LvColors.limePrimary,
                          fontSize: 15,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: LvColors.limeDeep,
                          ),
                        ),
                        SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            '正在等待另一半输入邀请码，配对成功后自动进入...',
                            style: TextStyle(
                              fontSize: 12,
                              color: LvColors.limeDeep,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  LvTactileButton(
                    expanded: true,
                    height: 48,
                    loading: _busy,
                    icon: Icons.qr_code_2_rounded,
                    label: inviteCode == null ? '生成 6 位配对码' : '重新生成配对码',
                    backgroundColor: LvColors.charcoal,
                    foregroundColor: Colors.white,
                    onPressed: _busy ? null : _createInvite,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Step 2B: Redeem partner's invite code
            LvSurfaceCard(
              radius: 24,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '2B. 收到另一半的邀请码？',
                    subtitle: '输入对方的 6 位配对码，立刻牵手上线',
                    padding: EdgeInsets.only(bottom: 10),
                  ),
                  TextField(
                    controller: _codeCtrl,
                    textCapitalization: TextCapitalization.characters,
                    maxLength: 6,
                    decoration: const InputDecoration(
                      hintText: '输入 6 位邀请码（例如 AB7K9P）',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 12),
                  LvTactileButton(
                    expanded: true,
                    height: 48,
                    loading: _busy,
                    icon: Icons.favorite_rounded,
                    label: '确认双向绑定并建立加密通道',
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    onPressed: _busy ? null : _redeemInvite,
                  ),
                ],
              ),
            ),

            if (_errorMsg != null) ...[
              const SizedBox(height: 12),
              LvSurfaceCard(
                color: LvColors.dangerSoft,
                borderColor: LvColors.dangerRed.withValues(alpha: 0.25),
                elevated: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Text(
                  _errorMsg!,
                  style: const TextStyle(
                    color: LvColors.dangerRed,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 16),

            // Step 3: Direct Single-User Entry (Real Local Mode, Not Showcase)
            LvSurfaceCard(
              radius: 24,
              color: LvColors.surfaceElevated,
              borderColor: LvColors.limeDeep.withValues(alpha: 0.24),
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
                    loading: _busy,
                    icon: Icons.person_pin_circle_rounded,
                    label: '先以单人模式进入应用',
                    backgroundColor: LvColors.charcoal,
                    foregroundColor: LvColors.limePrimary,
                    onPressed: _busy ? null : _enterSoloMode,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),
            Center(
              child: TextButton(
                onPressed: _busy ? null : _enterDemoMode,
                child: const Text(
                  '或者先看看双人互动演示模式',
                  style: TextStyle(
                    color: LvColors.textSecondary,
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
