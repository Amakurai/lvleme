import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/plugins/activity_plugin.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/pairing_screen.dart';
import '../auth_pairing/permission_wizard_screen.dart';
import 'geofence_editor_screen.dart';

/// Settings, profile/avatar editor, permission health center, anniversary &
/// care reminders, home widget guide, visual geofence editor, map engine
/// switcher, E2EE ciphertext auditor, bidirectional privacy toggles, planned
/// extensions, and Supabase cloud/self-host config.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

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
    var uploading = false;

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
            final hasPhoto = currentState.myState.hasAvatarPhoto;
            final currentKey =
                LvBrandCatalog.normalizeAvatarKey(currentState.myState.avatarKey);
            final hasPartner = currentState.session.hasPartner;

            Future<void> pickPhoto(ImageSource source) async {
              if (uploading) return;
              if (ctx.mounted) setSheetState(() => uploading = true);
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
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('照片压缩后仍超过 45KB，换一张简洁些的照片试试吧'),
                      ),
                    );
                  }
                  return;
                }
                await ref
                    .read(lvAppProvider.notifier)
                    .updateMyAvatarPhoto(bytes);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        hasPartner ? '照片头像已更新并同步给对方' : '照片头像已更新',
                      ),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                }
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
                if (ctx.mounted) setSheetState(() => uploading = false);
              }
            }

            Future<void> selectMascotImmediately(String mascotKey) async {
              final trimmed = nameCtrl.text.trim();
              await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
                    nickname:
                        trimmed.isEmpty ? currentState.myState.nickname : trimmed,
                    avatarKey: mascotKey,
                    avatarEmoji: emojiForAvatarKey(mascotKey),
                    clearAvatarImage: true,
                  );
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
                            avatarKey: currentKey,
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
                                  onPressed: () =>
                                      pickPhoto(ImageSource.gallery),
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
                                  onPressed: () =>
                                      pickPhoto(ImageSource.camera),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        '或点选插画萌宠头像（点选即生效）',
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
                            final active =
                                !hasPhoto && currentKey == preset.key;
                            return GestureDetector(
                              onTap: () => selectMascotImmediately(preset.key),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                width: 66,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 6),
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
                        label: hasPartner ? '保存并加密同步给对方' : '保存个人资料',
                        backgroundColor: LvColors.charcoal,
                        foregroundColor: LvColors.limePrimary,
                        onPressed: () async {
                          final trimmed = nameCtrl.text.trim();
                          final latest = ref.read(lvAppProvider).myState;
                          await ref
                              .read(lvAppProvider.notifier)
                              .updateMyIdentityProfile(
                                nickname: trimmed.isEmpty ? '我' : trimmed,
                                avatarKey: latest.avatarKey,
                                avatarEmoji:
                                    emojiForAvatarKey(latest.avatarKey),
                                avatarImageB64: latest.avatarImageB64,
                                clearAvatarImage: !latest.hasAvatarPhoto,
                              );
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  hasPartner ? '个人资料已更新并同步' : '个人资料已保存',
                                ),
                              ),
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

  Future<void> _openGeofenceEditor(
    BuildContext context, {
    GeofencePlace? existingPlace,
  }) async {
    final saved = await Navigator.of(context).push<GeofencePlace>(
      MaterialPageRoute<GeofencePlace>(
        builder: (_) => GeofenceEditorScreen(
          existingPlace: existingPlace,
          enableNetworkTiles: widget.enableNetworkTiles,
        ),
      ),
    );
    if (saved != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            existingPlace != null
                ? '已更新电子围栏「${saved.name}」(${saved.radiusMeters.round()}米)'
                : '已添加电子围栏「${saved.name}」(${saved.radiusMeters.round()}米)',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  String _formatChineseDate(DateTime date) =>
      '${date.year}年${date.month.toString().padLeft(2, '0')}月${date.day.toString().padLeft(2, '0')}日';

  Future<void> _pickAnniversaryDate(
    BuildContext context,
    LvAppState app,
  ) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = app.anniversaryDate ?? today;
    final initial = current.isAfter(today) ? today : current;

    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1990, 1, 1),
      lastDate: today,
      helpText: '选择我们的恋爱纪念日',
      confirmText: '确定',
      cancelText: '取消',
    );
    if (picked != null) {
      await ref.read(lvAppProvider.notifier).updateAnniversaryDate(picked);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已将恋爱纪念日更新为 ${_formatChineseDate(picked)}'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _pickBedtime(BuildContext context, LvAppState app) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: app.careReminders.bedtimeHour,
        minute: app.careReminders.bedtimeMinute,
      ),
      helpText: '选择晚安作息提醒时间',
      confirmText: '确定',
      cancelText: '取消',
    );
    if (picked != null) {
      await ref.read(lvAppProvider.notifier).updateCareReminders(
            app.careReminders.copyWith(
              bedtimeEnabled: true,
              bedtimeHour: picked.hour,
              bedtimeMinute: picked.minute,
            ),
          );
      if (context.mounted) {
        final hh = picked.hour.toString().padLeft(2, '0');
        final mm = picked.minute.toString().padLeft(2, '0');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('晚安作息提醒时间已设为 $hh:$mm'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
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
    final isSolo = app.session.isSoloMode;
    final isDemo = app.session.isDemoMode;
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

          // 2. Pairing & Mode Switcher Card (Solo <-> Demo <-> Cloud Paired)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const PairingScreen(),
                    ),
                  ),
                  child: Row(
                    children: [
                      if (isSolo)
                        LvAvatarView(
                          imageBase64: app.myState.avatarImageB64,
                          avatarKey: app.myState.avatarKey,
                          size: 46,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 2,
                        )
                      else
                        LvCoupleAvatarStack(
                          myAvatarKey: app.myState.avatarKey,
                          myAvatarImageB64: app.myState.avatarImageB64,
                          partnerAvatarKey: app.partnerState.avatarKey,
                          partnerAvatarImageB64:
                              app.partnerState.avatarImageB64,
                          avatarSize: 38,
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isSolo
                                  ? '当前：单人守护模式（仅存本机）'
                                  : '已绑定：${app.partnerState.nickname} (${isDemo ? "本地演示" : "云端同步"})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isSolo
                                  ? '点此邀请另一半配对，随时升级双人加密守护'
                                  : '安全指纹 ${app.session.safetyFingerprint} · 管理配对码',
                              style: const TextStyle(
                                fontSize: 12,
                                color: LvColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const LvCoupleHeartsDoodle(size: 34),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: LvColors.textMuted,
                      ),
                    ],
                  ),
                ),
                if (isSolo || isDemo) ...[
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Divider(height: 1),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isSolo
                              ? '想预览双人互动与模拟报备效果？'
                              : '想脱离演示数据，直接记录自己的真实位置与足迹？',
                          style: const TextStyle(
                            fontSize: 12,
                            color: LvColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      LvTactileButton(
                        key: ValueKey(
                          isSolo
                              ? 'settings-switch-demo-btn'
                              : 'settings-switch-solo-btn',
                        ),
                        height: 36,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        icon: isSolo
                            ? Icons.auto_awesome_rounded
                            : Icons.person_rounded,
                        label: isSolo ? '切双人演示' : '切单人真实模式',
                        backgroundColor:
                            isSolo ? LvColors.surfaceBg : LvColors.limePrimary,
                        foregroundColor: LvColors.charcoal,
                        borderColor: isSolo ? LvColors.cardBorder : null,
                        onPressed: () async {
                          if (isSolo) {
                            await ref
                                .read(lvAppProvider.notifier)
                                .enterLocalDemoMode();
                          } else {
                            await ref
                                .read(lvAppProvider.notifier)
                                .enterSoloMode();
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  isSolo
                                      ? '已切换到双人互动演示模式'
                                      : '已进入单人真实守护模式，所有数据仅存本机',
                                ),
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 3. Prominent Permission Health Checkup Card + Background Guard Switch
          LvSurfaceCard(
            radius: 20,
            color: LvColors.cardWhite,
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
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: LvColors.limeSoft,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: const Icon(
                            Icons.health_and_safety_rounded,
                            color: LvColors.limeDeep,
                            size: 21,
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
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: LvColors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  LvPillBadge(
                                    label:
                                        '${health.grantedCount}/${health.totalCount}',
                                    backgroundColor: health.isAllGranted
                                        ? LvColors.limeSoft
                                        : LvColors.coralSoft,
                                    foregroundColor: health.isAllGranted
                                        ? LvColors.limeDeep
                                        : LvColors.coral,
                                    fontSize: 11,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2.5,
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
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1),
                ),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '后台定位省电策略',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: LvColors.textPrimary,
                        ),
                      ),
                    ),
                    LvPillBadge(
                      label: app.session.locationPowerMode.label,
                      backgroundColor: LvColors.limeSoft,
                      foregroundColor: LvColors.limeDeep,
                      fontSize: 10.5,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  app.session.locationPowerMode.description,
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: LvColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<LocationPowerMode>(
                    key: const ValueKey('settings-power-mode-selector'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: LocationPowerMode.adaptive,
                        label: Text('智能自适应', style: TextStyle(fontSize: 12)),
                      ),
                      ButtonSegment(
                        value: LocationPowerMode.powerSaver,
                        label: Text('极致省电', style: TextStyle(fontSize: 12)),
                      ),
                      ButtonSegment(
                        value: LocationPowerMode.highAccuracy,
                        label: Text('高精度', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                    selected: {app.session.locationPowerMode},
                    onSelectionChanged: (selected) async {
                      final mode = selected.first;
                      await ref
                          .read(lvAppProvider.notifier)
                          .updateLocationPowerMode(mode);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('后台定位策略已切换为「${mode.label}」'),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 4. Warm Couple Anniversary & Care Reminders Card
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '恋爱纪念日 & 关爱提醒',
                  subtitle: '记录相爱的每一天，温柔提醒彼此按时喝水与早睡',
                  leading: LvCoupleHeartsDoodle(size: 32),
                  padding: EdgeInsets.only(bottom: 12),
                ),
                Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(16),
                  child: Ink(
                    decoration: BoxDecoration(
                      color: LvColors.limeSoft,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: LvColors.limeDeep.withValues(alpha: 0.16),
                      ),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _pickAnniversaryDate(context, app),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.favorite_rounded,
                                color: LvColors.coral,
                                size: 19,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    app.daysTogether != null
                                        ? '在一起第 ${app.daysTogether} 天'
                                        : '设置恋爱纪念日',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: LvColors.charcoal,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    app.anniversaryDate != null
                                        ? '纪念日：${_formatChineseDate(app.anniversaryDate!)}'
                                        : '选择相恋起始日期，将在地图页展示相恋天数',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: LvColors.charcoalSoft,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            LvPillBadge(
                              label: app.anniversaryDate != null
                                  ? '修改日期'
                                  : '选择日期',
                              icon: Icons.calendar_month_rounded,
                              backgroundColor: LvColors.cardWhite,
                              foregroundColor: LvColors.charcoal,
                              borderColor: LvColors.cardBorder,
                              fontSize: 10.5,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                            ),
                          ],
                        ),
                      ),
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
                  secondary: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE1F5FF),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.water_drop_rounded,
                      size: 19,
                      color: LvColors.infoBlue,
                    ),
                  ),
                  title: const Text(
                    '每日喝水关怀提醒',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: const Text(
                    '白天轻声提醒彼此多喝温水，保持满满元气',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: app.careReminders.waterEnabled,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .updateCareReminders(
                        app.careReminders.copyWith(waterEnabled: v),
                      ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  secondary: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEDE8FF),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.bedtime_rounded,
                      size: 19,
                      color: Color(0xFF6D5DF6),
                    ),
                  ),
                  title: const Text(
                    '晚安作息提醒',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    app.careReminders.bedtimeEnabled
                        ? '每晚 ${app.careReminders.formattedBedtime} 提醒放下手机早点安睡'
                        : '开启后可在设定时间互相提醒早点休息',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: app.careReminders.bedtimeEnabled,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .updateCareReminders(
                        app.careReminders.copyWith(bedtimeEnabled: v),
                      ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: app.careReminders.bedtimeEnabled
                      ? Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () => _pickBedtime(context, app),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: LvColors.surfaceBg,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: LvColors.cardBorder),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.schedule_rounded,
                                    size: 17,
                                    color: Color(0xFF6D5DF6),
                                  ),
                                  const SizedBox(width: 8),
                                  const Expanded(
                                    child: Text(
                                      '晚安提醒时间',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: LvColors.charcoal,
                                      ),
                                    ),
                                  ),
                                  LvPillBadge(
                                    label: app.careReminders.formattedBedtime,
                                    backgroundColor: LvColors.cardWhite,
                                    foregroundColor: LvColors.charcoal,
                                    borderColor: LvColors.cardBorder,
                                    fontSize: 12,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: LvColors.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 5. Android 4x2 Home Screen Widget Guide Card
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
                        imageBase64: isSolo
                            ? app.myState.avatarImageB64
                            : app.partnerState.avatarImageB64,
                        avatarKey: isSolo
                            ? app.myState.avatarKey
                            : app.partnerState.avatarKey,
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
                              isSolo
                                  ? '个人守护 · ${app.myState.nickname}'
                                  : '我们相距 ${app.formattedDistance}',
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
                              isSolo
                                  ? app.myState.placeName
                                  : '${app.partnerState.nickname} · ${app.partnerState.placeName}',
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
                        label: isSolo
                            ? (app.myState.batteryPct > 0
                                ? '${app.myState.batteryPct}%'
                                : '--%')
                            : '${app.partnerState.batteryPct}%',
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

          // 7. Geofence Manager using LvPlaceCategoryIcon + Visual Geofence Editor
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '常用地点自动报备围栏',
                  subtitle: '进出熟悉地点时自动轻声报备，点击可进入地图可视化调整',
                  padding: const EdgeInsets.only(bottom: 8),
                  trailing: TextButton.icon(
                    onPressed: () => _openGeofenceEditor(context),
                    icon: const Icon(Icons.add_location_alt_rounded, size: 18),
                    label: const Text('地图添加'),
                  ),
                ),
                if (app.geofences.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '还没有添加常用地点，点右上角「地图添加」在地图上圈定家、公司或学校吧。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: LvColors.textSecondary,
                      ),
                    ),
                  )
                else
                  for (final fence in app.geofences)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => _openGeofenceEditor(
                            context,
                            existingPlace: fence,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                LvPlaceCategoryIcon(
                                  category: fence.category,
                                  size: 40,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        fence.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: LvColors.textPrimary,
                                        ),
                                      ),
                                      Text(
                                        '触发半径 ${fence.radiusMeters.round()} 米 · 点此编辑落点与范围',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: LvColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Icon(
                                  Icons.edit_location_alt_outlined,
                                  size: 18,
                                  color: LvColors.limeDeep,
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
                        ),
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
                LvSectionHeader(
                  title: isSolo ? '本机数据记录开关' : '双向透明共享开关',
                  subtitle: isSolo
                      ? '单人模式下数据仅存本机；绑定另一半后将作为双向透明共享开关'
                      : '关闭任意开关都会诚实发送一条「敏感记录」通知对方',
                  padding: const EdgeInsets.only(bottom: 4),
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
                if (app.pendingOutboxCount > 0 || !app.isRealtimeConnected) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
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
                          Icons.cloud_sync_rounded,
                          size: 18,
                          color: LvColors.coral,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            app.pendingOutboxCount > 0
                                ? '弱网密文队列：有 ${app.pendingOutboxCount} 条加密数据等待补传'
                                : '实时连接已断开，联网后将自动恢复同步',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: LvColors.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        LvTactileButton(
                          label: '立即重试',
                          height: 32,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          backgroundColor: LvColors.charcoal,
                          foregroundColor: LvColors.limePrimary,
                          onPressed: () async {
                            final flushed = await ref
                                .read(lvAppProvider.notifier)
                                .flushPendingOutbox();
                            await ref
                                .read(lvAppProvider.notifier)
                                .onAppResumed();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    flushed > 0
                                        ? '已成功补传 $flushed 条加密记录'
                                        : '已尝试重新连接并同步状态',
                                  ),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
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
                                  : (isSolo
                                      ? '当前未填配置（单人本地模式）'
                                      : '当前未填配置（本地演示模式）'),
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

          // 10. Mode-aware bottom actions (Solo: Pair / Clear Local Data; Paired: Pause / Dissolve)
          if (isSolo)
            Row(
              children: [
                Expanded(
                  child: LvTactileButton(
                    expanded: true,
                    height: 48,
                    icon: Icons.favorite_rounded,
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    label: '绑定另一半',
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const PairingScreen(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: LvTactileButton(
                    expanded: true,
                    height: 48,
                    backgroundColor: LvColors.cardWhite,
                    foregroundColor: LvColors.dangerRed,
                    borderColor: LvColors.dangerRed.withValues(alpha: 0.35),
                    label: '清空本地记录',
                    onPressed: () async {
                      final confirm = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('确认清空单人本地记录？'),
                          content: const Text(
                            '将清除本机的个人报备时间线与足迹统计，但会保留你的昵称、头像与电子围栏。',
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
                              child: const Text('确认清空'),
                            ),
                          ],
                        ),
                      );
                      if (confirm == true) {
                        await ref
                            .read(lvAppProvider.notifier)
                            .clearLocalSoloData();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已清空本机个人记录')),
                          );
                        }
                      }
                    },
                  ),
                ),
              ],
            )
          else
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
