import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/lv_models.dart';
import '../../core/plugins/activity_plugin.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/pairing_screen.dart';
import '../auth_pairing/permission_wizard_screen.dart';

/// Settings, profile/avatar editor, permission health center, home widget guide,
/// geofence places, map engine switcher, E2EE ciphertext auditor, bidirectional
/// privacy toggles, planned extensions, and Supabase cloud/self-host config.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _anonCtrl = TextEditingController();
  final TextEditingController _amapCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  bool _loadedConfig = false;
  bool _extensionsExpanded = false;
  bool _cloudConfigExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(lvAppProvider.notifier).refreshPermissionHealth();
    });
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _anonCtrl.dispose();
    _amapCtrl.dispose();
    super.dispose();
  }

  Future<void> _showProfileEditorSheet(
    BuildContext context,
    LvAppState app,
  ) async {
    final nameCtrl = TextEditingController(text: app.myState.nickname);
    var selectedKey = LvBrandCatalog.normalizeAvatarKey(app.myState.avatarKey);
    var uploading = false;
    var clearPhoto = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: LvColors.cardWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final currentState = modalRef.watch(lvAppProvider);
            final hasPhoto = !clearPhoto && currentState.myState.hasAvatarPhoto;

          Future<void> pickPhoto(ImageSource source) async {
            if (uploading) return;
            setSheetState(() => uploading = true);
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
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('照片压缩后仍超过 45KB，换一张简洁些的照片试试吧'),
                    ),
                  );
                }
                return;
              }
              await ref.read(lvAppProvider.notifier).updateMyAvatarPhoto(bytes);
              setSheetState(() => clearPhoto = false);
            } on FormatException catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(e.message)),
                );
              }
            } catch (_) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('无法读取相册或相机，请检查权限')),
                );
              }
            } finally {
              setSheetState(() => uploading = false);
            }
          }

          return SafeArea(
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
                          color: LvColors.divider,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '编辑我的资料与头像',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        LvAvatarView(
                          imageBase64: hasPhoto
                              ? currentState.myState.avatarImageB64
                              : null,
                          avatarKey: selectedKey,
                          size: 66,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 2.5,
                          showShadow: true,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              LvTactileButton(
                                label: '相册传照片',
                                icon: Icons.photo_library_rounded,
                                loading: uploading,
                                backgroundColor: LvColors.limePrimary,
                                foregroundColor: LvColors.charcoal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                onPressed: () => pickPhoto(ImageSource.gallery),
                              ),
                              LvTactileButton(
                                label: '拍照',
                                icon: Icons.photo_camera_rounded,
                                loading: uploading,
                                backgroundColor: LvColors.surfaceBg,
                                foregroundColor: LvColors.charcoal,
                                borderColor: LvColors.cardBorder,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                onPressed: () => pickPhoto(ImageSource.camera),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '或选择插画萌宠头像',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: LvColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 76,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: LvBrandCatalog.avatars.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final preset = LvBrandCatalog.avatars[idx];
                          final active = !hasPhoto && selectedKey == preset.key;
                          return GestureDetector(
                            onTap: () {
                              setSheetState(() {
                                selectedKey = preset.key;
                                clearPhoto = true;
                              });
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              width: 66,
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              decoration: BoxDecoration(
                                color: active
                                    ? LvColors.limeTint
                                    : LvColors.surfaceBg,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: active
                                      ? LvColors.charcoal
                                      : LvColors.cardBorder,
                                  width: active ? 1.8 : 1.0,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  LvAvatarView(
                                    avatarKey: preset.key,
                                    size: 38,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    preset.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: nameCtrl,
                      maxLength: 12,
                      decoration: const InputDecoration(
                        labelText: '我的昵称',
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 16),
                    LvTactileButton(
                      expanded: true,
                      height: 48,
                      label: '保存并加密同步给对方',
                      backgroundColor: LvColors.charcoal,
                      foregroundColor: LvColors.limePrimary,
                      onPressed: () async {
                        final trimmed = nameCtrl.text.trim();
                        await ref
                            .read(lvAppProvider.notifier)
                            .updateMyIdentityProfile(
                              nickname: trimmed.isEmpty ? '我' : trimmed,
                              avatarKey: selectedKey,
                              avatarEmoji: emojiForAvatarKey(selectedKey),
                              clearAvatarImage: clearPhoto,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('个人资料已更新并同步')),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
          },
        ),
      ),
    );
    nameCtrl.dispose();
  }

  Future<void> _addGeofenceDialog(BuildContext context, LvAppState app) async {
    final nameCtrl = TextEditingController();
    var category = 'home';

    const categories = [
      ('home', '家'),
      ('company', '公司'),
      ('school', '学校'),
      ('park', '公园'),
      ('cafe', '咖啡馆'),
      ('custom', '其他'),
    ];

    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: const Text('添加常用地点围栏'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in categories)
                    GestureDetector(
                      onTap: () => setDialogState(() => category = entry.$1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: category == entry.$1
                              ? LvColors.limeTint
                              : LvColors.surfaceBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: category == entry.$1
                                ? LvColors.charcoal
                                : LvColors.cardBorder,
                            width: category == entry.$1 ? 1.5 : 1.0,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LvPlaceCategoryIcon(
                              category: entry.$1,
                              size: 24,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              entry.$2,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  hintText: '例如：健身房 / 学校图书馆（默认取当前坐标）',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (added == true && nameCtrl.text.trim().isNotEmpty) {
      ref.read(lvAppProvider.notifier).addGeofence(
            GeofencePlace(
              id: const Uuid().v4(),
              name: nameCtrl.text.trim(),
              category: category,
              center: app.myState.point,
              radiusMeters: 160,
            ),
          );
    }
    nameCtrl.dispose();
  }

  void _showE2eeAuditSheet(BuildContext context, LvAppState app) {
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
                Icon(Icons.lock_rounded, color: LvColors.limeDeep),
                SizedBox(width: 8),
                Text(
                  '端到端加密 (E2EE) 密文审计',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '采用 X25519 密钥交换 + HKDF-SHA256 + AES-256-GCM 端侧加密。安全指纹：${app.session.safetyFingerprint}',
              style: const TextStyle(
                fontSize: 13,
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
                    ? '触发一条定位更新、报备或聊天消息后，这里会展示最新上传云端中继的真实密文信封。'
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
    if (!_loadedConfig) {
      _urlCtrl.text = app.config.supabaseUrl;
      _anonCtrl.text = app.config.supabaseAnonKey;
      _amapCtrl.text = app.config.amapWebKey;
      _loadedConfig = true;
    }

    final isPaused = app.session.status == PairingStatus.paused;
    final health = app.permissionHealth;

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      appBar: AppBar(title: const Text('设置与双向隐私中心')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          // 1. Profile & Avatar quick editor card
          LvSurfaceCard(
            radius: 24,
            padding: const EdgeInsets.all(16),
            onTap: () => _showProfileEditorSheet(context, app),
            child: Row(
              children: [
                LvAvatarView(
                  imageBase64: app.myState.avatarImageB64,
                  avatarKey: app.myState.avatarKey,
                  size: 56,
                  borderColor: LvColors.limePrimary,
                  borderWidth: 2.5,
                  showShadow: true,
                  badge: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: LvColors.charcoal,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: const Icon(
                      Icons.edit_rounded,
                      size: 12,
                      color: LvColors.limePrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              app.myState.nickname,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                                color: LvColors.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          LvPillBadge(
                            label: app.myState.hasAvatarPhoto
                                ? '真实照片'
                                : LvBrandCatalog.avatarPresetFor(
                                    app.myState.avatarKey,
                                  ).label,
                            backgroundColor: LvColors.limeTint,
                            foregroundColor: LvColors.limeDeep,
                            fontSize: 10,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '点击更换真实照片、插画萌宠或修改昵称',
                        style: TextStyle(
                          fontSize: 12,
                          color: LvColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: LvColors.textMuted,
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // 2. Pairing & E2EE Fingerprint entry
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(15),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const PairingScreen()),
            ),
            child: Row(
              children: [
                LvAvatarView(
                  imageBase64: app.partnerState.avatarImageB64,
                  avatarKey: app.partnerState.avatarKey,
                  size: 46,
                  borderColor: LvColors.limePrimary,
                  borderWidth: 2,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '已绑定：${app.partnerState.nickname} (${app.session.isDemoMode ? "本地演示" : "云端同步"})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '安全指纹 ${app.session.safetyFingerprint} · 管理配对码',
                        style: const TextStyle(
                          fontSize: 12,
                          color: LvColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const LvCoupleHeartsDoodle(size: 36),
                const SizedBox(width: 4),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: LvColors.textMuted,
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 3. Prominent Permission Health Checkup Card + Background Guard Switch
          LvSurfaceCard(
            radius: 24,
            gradient: LvColors.warmPaperGradient,
            borderColor: LvColors.limeDeep.withValues(alpha: 0.22),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const PermissionWizardScreen(),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: LvColors.charcoal,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(
                            Icons.health_and_safety_rounded,
                            color: LvColors.limePrimary,
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Text(
                                    '权限守护体检',
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w900,
                                      color: LvColors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  LvPillBadge(
                                    label:
                                        '${health.grantedCount}/${health.totalCount}',
                                    backgroundColor: health.isAllGranted
                                        ? LvColors.limePrimary
                                        : LvColors.coralSoft,
                                    foregroundColor: health.isAllGranted
                                        ? LvColors.charcoal
                                        : LvColors.coral,
                                    fontSize: 11,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                health.isAllGranted
                                    ? '6 项守护权限全部就绪，点此复查详情'
                                    : '还有 ${health.totalCount - health.grantedCount} 项未开启，一键跟着指引点亮',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: LvColors.textSecondary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: LvColors.charcoal,
                        ),
                      ],
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Divider(height: 1),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    '后台实时守护服务',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: const Text(
                    'Android 通知栏将透明常驻显示「绿了么正在守护」',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: app.backgroundGuardRunning,
                  onChanged: (v) =>
                      ref.read(lvAppProvider.notifier).toggleBackgroundGuard(v),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 4. Android 4x2 Home Screen Widget Guide Card
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '桌面小组件',
                  subtitle: '把彼此的距离和电量贴在手机桌面上，解锁一眼就能看到',
                  badge: '4×2',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                // Stylized compact 4x2 widget preview
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    gradient: LvColors.limeBannerGradient,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: LvColors.charcoal.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    children: [
                      LvAvatarView(
                        imageBase64: app.partnerState.avatarImageB64,
                        avatarKey: app.partnerState.avatarKey,
                        size: 42,
                        borderColor: Colors.white,
                        borderWidth: 2,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '我们相距 ${app.formattedDistance}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w900,
                                color: LvColors.charcoal,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${app.partnerState.nickname} · ${app.partnerState.placeName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: LvColors.charcoalSoft,
                              ),
                            ),
                          ],
                        ),
                      ),
                      LvPillBadge(
                        label: '${app.partnerState.batteryPct}%',
                        icon: Icons.battery_charging_full_rounded,
                        backgroundColor: LvColors.charcoal,
                        foregroundColor: LvColors.limePrimary,
                        fontSize: 10.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  '添加方式：长按 Android 手机桌面空白处 → 点击「添加小组件 / 挂件」→ 找到「绿了么」4×2 实时距离卡片拖到桌面即可。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: LvColors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 5. Dual Map Engine Switcher
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '地图引擎切换',
                  subtitle: '底层统一 WGS-84 加密存储，切换引擎时自动纠偏无漂移',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<MapEngineType>(
                    segments: const [
                      ButtonSegment(
                        value: MapEngineType.amap,
                        label: Text('高德中文 (GCJ-02)'),
                        icon: Icon(Icons.map_rounded),
                      ),
                      ButtonSegment(
                        value: MapEngineType.osm,
                        label: Text('OSM 开源零Key'),
                        icon: Icon(Icons.public_rounded),
                      ),
                    ],
                    selected: {app.session.mapEngine},
                    onSelectionChanged: (s) => ref
                        .read(lvAppProvider.notifier)
                        .switchMapEngine(s.first),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 6. Geofence Manager using LvPlaceCategoryIcon
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '常用地点自动报备围栏',
                  subtitle: '进出这些熟悉地点时会自动轻声报备',
                  padding: const EdgeInsets.only(bottom: 8),
                  trailing: TextButton.icon(
                    onPressed: () => _addGeofenceDialog(context, app),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('添加'),
                  ),
                ),
                if (app.geofences.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '还没有添加常用地点，点右上角「添加」把家、公司或学校加进来吧。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: LvColors.textSecondary,
                      ),
                    ),
                  )
                else
                  for (final fence in app.geofences)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          LvPlaceCategoryIcon(
                            category: fence.category,
                            size: 40,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  fence.name,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: LvColors.textPrimary,
                                  ),
                                ),
                                Text(
                                  '触发半径 ${fence.radiusMeters.round()} 米',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: LvColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '删除围栏',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: LvColors.textMuted,
                            ),
                            onPressed: () => ref
                                .read(lvAppProvider.notifier)
                                .removeGeofence(fence.id),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 7. Bidirectional Privacy Toggles + E2EE Ciphertext Auditor
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '双向透明共享开关',
                  subtitle: '关闭任意开关都会诚实发送一条「敏感记录」通知对方',
                  padding: EdgeInsets.only(bottom: 4),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '共享实时定位与足迹',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: app.session.shareLocation,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(shareLocation: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '共享自动报备事件',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: app.session.shareAutoReport,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(shareAutoReport: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '共享手机使用报告',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: app.session.sharePhoneReport,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(sharePhoneReport: v),
                ),
                const Divider(height: 16),
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _showE2eeAuditSheet(context, app),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          Icons.enhanced_encryption_rounded,
                          size: 19,
                          color: LvColors.limeDeep,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'E2EE 密文审计器',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '随时抽检最新上传到中继服务器的原始 AES-GCM 密文',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: LvColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: LvColors.textMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 8. Expandable Planned Extensions (Bilibili / Douyin Phase 2 slots)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(
                    () => _extensionsExpanded = !_extensionsExpanded,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: LvColors.surfaceBg,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.extension_rounded,
                          size: 19,
                          color: LvColors.charcoal,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '扩展能力',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '哔哩哔哩、抖音等第三方活动插件预留接口',
                              style: TextStyle(
                                fontSize: 12,
                                color: LvColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        _extensionsExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: LvColors.textMuted,
                      ),
                    ],
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _extensionsExpanded
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(
                            children: [
                              for (final slot
                                  in ActivityPluginRegistry.plannedPhase2Slots)
                                Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: LvColors.surfaceBg,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: LvColors.cardBorder,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        slot.displayName,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: LvColors.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        slot.plannedCapabilities,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          height: 1.4,
                                          color: LvColors.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        slot.authApproach,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: LvColors.limeDeep,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 9. Zero-Cost Supabase / Self-Hosted Relay Configuration
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(
                    () => _cloudConfigExpanded = !_cloudConfigExpanded,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: LvColors.surfaceBg,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.cloud_outlined,
                          size: 19,
                          color: LvColors.charcoal,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '云端 / 自托管后端配置',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              app.config.hasSupabaseConfig
                                  ? '已连接自定义 Supabase 节点'
                                  : '当前未填配置（本地演示模式）',
                              style: const TextStyle(
                                fontSize: 12,
                                color: LvColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        _cloudConfigExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: LvColors.textMuted,
                      ),
                    ],
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _cloudConfigExpanded
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '留空则运行本地 E2EE 演示模式；填入你的 Supabase 项目或自托管地址即可启用真实双机实时密文同步。',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: LvColors.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _urlCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'SUPABASE_URL',
                                  hintText: 'https://xxxx.supabase.co',
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _anonCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'SUPABASE_ANON_KEY',
                                  hintText: 'eyJhbGciOi...',
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _amapCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'AMAP_WEB_KEY (可选：增强中文地址解析)',
                                  hintText: '高德开放平台 Web 服务 Key',
                                ),
                              ),
                              const SizedBox(height: 12),
                              LvTactileButton(
                                expanded: true,
                                height: 46,
                                label: '保存并应用配置',
                                backgroundColor: LvColors.charcoal,
                                foregroundColor: Colors.white,
                                onPressed: () async {
                                  await ref
                                      .read(lvAppProvider.notifier)
                                      .saveCloudConfig(
                                        supabaseUrl: _urlCtrl.text,
                                        supabaseAnonKey: _anonCtrl.text,
                                        amapWebKey: _amapCtrl.text,
                                      );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('同步后端配置已保存并重新连接'),
                                      ),
                                    );
                                  }
                                },
                              ),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),

          // 10. Pause & Dissolve + Wipe actions
          Row(
            children: [
              Expanded(
                child: LvTactileButton(
                  expanded: true,
                  height: 48,
                  backgroundColor: LvColors.cardWhite,
                  foregroundColor: LvColors.charcoal,
                  borderColor: LvColors.cardBorder,
                  label: isPaused ? '恢复双向共享' : '暂停全部共享',
                  onPressed: () =>
                      ref.read(lvAppProvider.notifier).togglePauseAllSharing(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: LvTactileButton(
                  expanded: true,
                  height: 48,
                  backgroundColor: LvColors.dangerRed,
                  foregroundColor: Colors.white,
                  label: '解绑并销毁数据',
                  onPressed: () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('确认解绑并销毁密文？'),
                        content: const Text(
                          '将立即删除本地配对密钥并清除中继服务器上你们双方的全部密文记录，无法恢复。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('取消'),
                          ),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: LvColors.dangerRed,
                            ),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('彻底销毁'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      await ref
                          .read(lvAppProvider.notifier)
                          .dissolvePairingAndWipe();
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
