import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Mutual two-way couple pairing, QR code generator, E2EE safety fingerprint
/// verification, and quick avatar customization sheet.
class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  final TextEditingController _codeCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  bool _busy = false;
  bool _uploadingPhoto = false;

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickAvatarPhoto(ImageSource source) async {
    if (_uploadingPhoto) return;
    setState(() => _uploadingPhoto = true);
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 320,
        maxHeight: 320,
        imageQuality: 68,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > LvAppController.maxAvatarPhotoBytes) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('照片压缩后超过 45KB，换一张简洁些的照片吧')),
          );
        }
        return;
      }
      await ref.read(lvAppProvider.notifier).updateMyAvatarPhoto(bytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('头像已加密更新给另一半')),
        );
      }
    } on FormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂时无法打开相册或相机，请检查权限')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  Future<void> _selectMascot(LvAppState app, String key) async {
    await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
          nickname: app.myState.nickname,
          avatarKey: key,
          avatarEmoji: emojiForAvatarKey(key),
          clearAvatarImage: true,
        );
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    final inviteCode = app.session.inviteCode;

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      appBar: AppBar(title: const Text('双向配对与安全码')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          // Safety fingerprint & couple duo banner
          LvSurfaceCard(
            gradient: LvColors.limeBannerGradient,
            radius: 26,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    LvAvatarView(
                      imageBase64: app.myState.avatarImageB64,
                      avatarKey: app.myState.avatarKey,
                      size: 54,
                      borderColor: Colors.white,
                      borderWidth: 2.5,
                      showShadow: true,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: LvCoupleHeartsDoodle(size: 52),
                    ),
                    LvAvatarView(
                      imageBase64: app.partnerState.avatarImageB64,
                      avatarKey: app.partnerState.avatarKey,
                      size: 54,
                      borderColor: Colors.white,
                      borderWidth: 2.5,
                      showShadow: true,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Row(
                  children: [
                    Icon(
                      Icons.verified_user_rounded,
                      size: 18,
                      color: LvColors.charcoal,
                    ),
                    SizedBox(width: 6),
                    Text(
                      '端到端加密安全指纹',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: LvColors.charcoal,
                      ),
                    ),
                    SizedBox(width: 6),
                    LvSparkleDoodle(size: 16, color: LvColors.coral),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  app.session.safetyFingerprint,
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 3.5,
                    color: LvColors.charcoal,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '当面或语音核对这 6 位数字。两台手机完全一致，就说明云端中继无法偷看或篡改你们的任何数据。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: LvColors.charcoalSoft,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Quick Avatar Switcher (Real Photo + 6 Mascots)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '我的地图与聊天头像',
                  subtitle: '上传照片或点选插画萌宠，立刻加密同步给对方',
                  padding: EdgeInsets.only(bottom: 10),
                ),
                Row(
                  children: [
                    Expanded(
                      child: LvTactileButton(
                        label: '相册传照片',
                        icon: Icons.photo_library_rounded,
                        loading: _uploadingPhoto,
                        backgroundColor: LvColors.limeTint,
                        foregroundColor: LvColors.charcoal,
                        borderColor: LvColors.limeDeep.withValues(alpha: 0.2),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        onPressed: () => _pickAvatarPhoto(ImageSource.gallery),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LvTactileButton(
                        label: '拍照换头像',
                        icon: Icons.photo_camera_rounded,
                        loading: _uploadingPhoto,
                        backgroundColor: LvColors.surfaceBg,
                        foregroundColor: LvColors.charcoal,
                        borderColor: LvColors.cardBorder,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        onPressed: () => _pickAvatarPhoto(ImageSource.camera),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 78,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: LvBrandCatalog.avatars.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (ctx, idx) {
                      final preset = LvBrandCatalog.avatars[idx];
                      final selected = !app.myState.hasAvatarPhoto &&
                          LvBrandCatalog.normalizeAvatarKey(
                                app.myState.avatarKey,
                              ) ==
                              preset.key;
                      return GestureDetector(
                        onTap: () => _selectMascot(app, preset.key),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: 68,
                          padding: const EdgeInsets.symmetric(vertical: 6),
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
                              LvAvatarView(avatarKey: preset.key, size: 40),
                              const SizedBox(height: 4),
                              Text(
                                preset.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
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
          ),

          const SizedBox(height: 14),

          // Create invite code & QR
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '方式一：生成 6 位邀请码给另一半',
                  subtitle: '邀请码 15 分钟内有效，双方确认后自动完成密钥握手',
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
                        size: 160,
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
                          const SnackBar(content: Text('邀请码已复制到剪贴板')),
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
                  const SizedBox(height: 14),
                ],
                LvTactileButton(
                  expanded: true,
                  height: 48,
                  loading: _busy,
                  icon: Icons.qr_code_2_rounded,
                  label: inviteCode == null ? '生成配对二维码与邀请码' : '重新生成邀请码',
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: Colors.white,
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          await ref
                              .read(lvAppProvider.notifier)
                              .generatePairingInviteCode();
                          if (mounted) setState(() => _busy = false);
                        },
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Redeem partner's invite code
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '方式二：输入另一半的邀请码',
                  subtitle: '输入对方发来的 6 位字母数字码即可绑定',
                  padding: EdgeInsets.only(bottom: 10),
                ),
                TextField(
                  controller: _codeCtrl,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    hintText: '例如：AB7K9P',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                LvTactileButton(
                  expanded: true,
                  height: 48,
                  loading: _busy,
                  icon: Icons.favorite_rounded,
                  label: '确认双向绑定',
                  backgroundColor: LvColors.limePrimary,
                  foregroundColor: LvColors.charcoal,
                  onPressed: _busy
                      ? null
                      : () async {
                          if (_codeCtrl.text.trim().length < 4) return;
                          setState(() => _busy = true);
                          try {
                            await ref
                                .read(lvAppProvider.notifier)
                                .redeemPairingInviteCode(_codeCtrl.text);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('双向配对成功！')),
                              );
                              Navigator.pop(context);
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('配对失败：$e')),
                              );
                            }
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
