import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/lv_models.dart';
import '../../core/plugins/activity_plugin.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/pairing_screen.dart';
import '../auth_pairing/permission_wizard_screen.dart';
import 'advanced_security_screen.dart';
import 'geofence_editor_screen.dart';

/// Consumer-grade Settings & Bidirectional Privacy Center organized into 5
/// clean groups:
/// 1. 我的资料与外观 (Profile, avatar, light/dark/system theme)
/// 2. 恋爱关系与温柔暂停 (Pairing status, anniversary, 2h timed surprise pause, dissolve)
/// 3. 守护与权限 (Platform-aware permission checkup, sharing toggles, power mode, care reminders, widget)
/// 4. 地图与常去地点 (Map style, geofences with delete confirmation)
/// 5. 高级与安全验证 (Entry to [AdvancedSecurityScreen] + expandable Phase 2 preview)
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static final DateFormat _clockFmt = DateFormat('HH:mm');

  final ImagePicker _picker = ImagePicker();
  bool _extensionsExpanded = false;
  String? _pausedByUserId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(ref.read(lvAppProvider.notifier).refreshPermissionHealth());
        unawaited(_loadPauseInitiator());
      }
    });
  }

  Future<void> _loadPauseInitiator() async {
    try {
      final prefs = await ref.read(localStoreProvider).loadPrivacyPreferences();
      if (!mounted) return;
      final nextPausedBy = prefs?.paused == true ? prefs?.pausedBy : null;
      if (_pausedByUserId != nextPausedBy) {
        setState(() => _pausedByUserId = nextPausedBy);
      }
    } catch (_) {}
  }

  Future<void> _exitDemoToSoloMode(BuildContext context) async {
    await ref.read(lvAppProvider.notifier).enterSoloMode();
    if (context.mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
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

  String _formatChineseDate(DateTime date) =>
      '${date.year}年${date.month.toString().padLeft(2, '0')}月${date.day.toString().padLeft(2, '0')}日';

  IconData _batteryIconFor(int pct, {required bool isCharging}) {
    if (isCharging) return Icons.battery_charging_full_rounded;
    if (pct <= 15) return Icons.battery_alert_rounded;
    if (pct <= 40) return Icons.battery_3_bar_rounded;
    if (pct <= 75) return Icons.battery_5_bar_rounded;
    return Icons.battery_full_rounded;
  }

  Future<void> _showProfileEditorSheet(BuildContext context) async {
    final initialName = ref.read(lvAppProvider).myState.nickname;
    final nameCtrl = TextEditingController(text: initialName);
    var uploading = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.lvCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final adaptive = ctx.lvColors;
            final profile = modalRef.watch(
              lvAppProvider.select(
                (s) => (
                  nickname: s.myState.nickname,
                  avatarKey: s.myState.avatarKey,
                  avatarImageB64: s.myState.avatarImageB64,
                  hasAvatarPhoto: s.myState.hasAvatarPhoto,
                  hasPartner: s.session.hasPartner,
                ),
              ),
            );
            final hasPhoto = profile.hasAvatarPhoto;
            final currentKey =
                LvBrandCatalog.normalizeAvatarKey(profile.avatarKey);
            final hasPartner = profile.hasPartner;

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
                  _showSnack('照片压缩后仍超过 45KB，换一张简洁些的照片试试吧');
                  return;
                }
                await ref
                    .read(lvAppProvider.notifier)
                    .updateMyAvatarPhoto(bytes);
                _showSnack(hasPartner ? '照片头像已更新并同步给对方' : '照片头像已更新');
              } on FormatException catch (e) {
                _showSnack(e.message);
              } catch (_) {
                _showSnack('无法读取相册或相机，请检查权限');
              } finally {
                if (ctx.mounted) setSheetState(() => uploading = false);
              }
            }

            Future<void> selectMascotImmediately(String mascotKey) async {
              final trimmed = nameCtrl.text.trim();
              await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
                    nickname: trimmed.isEmpty ? profile.nickname : trimmed,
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
                            color: adaptive.divider,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '编辑我的资料与头像',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: adaptive.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          LvAvatarView(
                            imageBase64:
                                hasPhoto ? profile.avatarImageB64 : null,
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
                                  backgroundColor: adaptive.cardElevated,
                                  foregroundColor: adaptive.textPrimary,
                                  borderColor: adaptive.hairline,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  onPressed: () =>
                                      pickPhoto(ImageSource.camera),
                                ),
                                if (hasPhoto)
                                  LvTactileButton(
                                    key: const ValueKey(
                                      'settings-clear-avatar-photo-btn',
                                    ),
                                    label: '清除实拍头像（切回萌宠）',
                                    icon: Icons.restart_alt_rounded,
                                    backgroundColor: adaptive.coralSoft,
                                    foregroundColor: adaptive.coralText,
                                    borderColor: adaptive.coralText
                                        .withValues(alpha: 0.25),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    onPressed: () async {
                                      await ref
                                          .read(lvAppProvider.notifier)
                                          .clearMyAvatarPhoto();
                                      _showSnack('已切回插画萌宠头像');
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '或点选插画萌宠头像（点选即生效）',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: adaptive.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (var idx = 0;
                                idx < LvBrandCatalog.avatars.length;
                                idx++) ...[
                              if (idx > 0) const SizedBox(width: 8),
                              Builder(
                                builder: (context) {
                                  final preset = LvBrandCatalog.avatars[idx];
                                  final active =
                                      !hasPhoto && currentKey == preset.key;
                                  return GestureDetector(
                                    onTap: () =>
                                        selectMascotImmediately(preset.key),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 150),
                                      constraints:
                                          const BoxConstraints(minWidth: 68),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: active
                                            ? adaptive.limeTint
                                            : adaptive.cardElevated,
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(
                                          color: active
                                              ? (adaptive.isDark
                                                  ? LvColors.limePrimary
                                                  : LvColors.charcoal)
                                              : adaptive.hairline,
                                          width: active ? 1.8 : 1.0,
                                        ),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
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
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: active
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
                          ],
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
                        backgroundColor: adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal,
                        foregroundColor: adaptive.isDark
                            ? LvColors.charcoal
                            : LvColors.limePrimary,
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
                          _showSnack(hasPartner ? '个人资料已更新并同步' : '个人资料已保存');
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
    if (saved != null && mounted) {
      _showSnack(
        existingPlace != null
            ? '已更新常去地点「${saved.name}」(${saved.radiusMeters.round()}米)'
            : '已添加常去地点「${saved.name}」(${saved.radiusMeters.round()}米)',
      );
    }
  }

  Future<void> _confirmRemoveGeofence(
    BuildContext context,
    GeofencePlace fence,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除常去地点「${fence.name}」？'),
        content: const Text('删除后进出该地点将不再自动触发到达或离开报备，随时可以重新添加。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('保留'),
          ),
          LvTactileButton(
            label: '确认删除',
            backgroundColor: LvColors.dangerRed,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      ref.read(lvAppProvider.notifier).removeGeofence(fence.id);
      _showSnack('已删除常去地点「${fence.name}」');
    }
  }

  Future<void> _pickAnniversaryDate(
    BuildContext context,
    DateTime? currentAnniversary,
  ) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = currentAnniversary ?? today;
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
      _showSnack('已将恋爱纪念日更新为 ${_formatChineseDate(picked)}');
    }
  }

  Future<void> _pickBedtime(
    BuildContext context,
    CareReminderConfig careReminders,
  ) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: careReminders.bedtimeHour,
        minute: careReminders.bedtimeMinute,
      ),
      helpText: '选择晚安作息提醒时间',
      confirmText: '确定',
      cancelText: '取消',
    );
    if (picked != null) {
      await ref.read(lvAppProvider.notifier).updateCareReminders(
            careReminders.copyWith(
              bedtimeEnabled: true,
              bedtimeHour: picked.hour,
              bedtimeMinute: picked.minute,
            ),
          );
      final hh = picked.hour.toString().padLeft(2, '0');
      final mm = picked.minute.toString().padLeft(2, '0');
      _showSnack('晚安作息提醒时间已设为 $hh:$mm');
    }
  }

  Future<void> _confirmTimedSurprisePause(BuildContext context) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('暂时隐身 2 小时 · 准备小惊喜？'),
        content: const Text(
          '接下来 2 小时将暂时停止向对方同步实时位置与手机状态，同时会温柔地通知对方你正在准备小惊喜，时间一到会自动恢复共享。也可以选择手动暂停直到你亲自恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('先不用'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'indefinite'),
            child: const Text('长期暂停'),
          ),
          LvTactileButton(
            label: '隐身 2 小时',
            backgroundColor: LvColors.limePrimary,
            foregroundColor: LvColors.charcoal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onPressed: () => Navigator.pop(ctx, '2h'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == '2h') {
      await ref
          .read(lvAppProvider.notifier)
          .setTimedPause(const Duration(hours: 2));
      _showSnack('已开启 2 小时定时隐身，到期将自动恢复共享');
    } else if (choice == 'indefinite') {
      await ref.read(lvAppProvider.notifier).togglePauseAllSharing();
      _showSnack('已暂停全部共享，随时可一键恢复');
    }
  }

  Future<void> _confirmToggleIndefinitePause(
    BuildContext context,
    bool isPaused,
  ) async {
    if (isPaused) {
      await ref.read(lvAppProvider.notifier).resumeSharing();
      _showSnack('已恢复双向状态共享');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认暂停全部共享？'),
        content: const Text(
          '暂停后将不再向对方同步实时定位、自动报备和手机报告，同时会透明通知对方。你可以随时回来恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          LvTactileButton(
            label: '确认暂停',
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await ref.read(lvAppProvider.notifier).togglePauseAllSharing();
      _showSnack('已暂停全部共享');
    }
  }

  Future<void> _confirmDissolveAndWipe(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认解绑并销毁密文？'),
        content: const Text(
          '将立即删除本地配对密钥并清除中继服务器上你们双方的全部密文记录，操作无法恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: LvColors.dangerRed,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('彻底销毁'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    await ref.read(lvAppProvider.notifier).dissolvePairingAndWipe();
    if (context.mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  Future<void> _confirmClearSoloData(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认清空单人本地记录？'),
        content: const Text(
          '将清除本机的个人报备时间线与足迹统计，但会保留你的昵称、头像与常去地点。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: LvColors.dangerRed,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await ref.read(lvAppProvider.notifier).clearLocalSoloData();
      _showSnack('已清空本机个人记录');
    }
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;

    ref.listen<({PairingStatus status, DateTime? pausedUntil})>(
      lvAppProvider.select(
        (s) => (status: s.session.status, pausedUntil: s.session.pausedUntil),
      ),
      (prev, next) {
        if (prev?.status != next.status ||
            prev?.pausedUntil != next.pausedUntil) {
          unawaited(_loadPauseInitiator());
        }
      },
    );

    final session = ref.watch(lvAppProvider.select((s) => s.session));
    final myState = ref.watch(lvAppProvider.select((s) => s.myState));
    final partnerState = ref.watch(lvAppProvider.select((s) => s.partnerState));
    final health = ref.watch(lvAppProvider.select((s) => s.permissionHealth));
    final geofences = ref.watch(lvAppProvider.select((s) => s.geofences));
    final misc = ref.watch(
      lvAppProvider.select(
        (s) => (
          themePref: s.themeModePreference,
          backgroundGuardRunning: s.backgroundGuardRunning,
          daysTogether: s.daysTogether,
          formattedDistance: s.formattedDistance,
          pendingOutboxCount: s.pendingOutboxCount,
          keyMismatchWarning: s.partnerKeyMismatchWarning,
        ),
      ),
    );
    final pauseMeta = ref.watch(
      lvAppProvider.select((s) {
        if (s.session.status != PairingStatus.paused) {
          return (statusBanner: s.statusBannerMessage, timelineByPartner: false);
        }
        bool? fromTimeline;
        for (var i = s.timeline.length - 1; i >= 0; i--) {
          final item = s.timeline[i];
          if (item.reportType == AutoReportType.sensitiveAlert) {
            if (item.text.contains('暂停共享')) {
              fromTimeline = !item.isMe;
              break;
            }
            if (item.text.contains('恢复双向状态共享')) {
              break;
            }
          }
        }
        return (
          statusBanner: s.statusBannerMessage,
          timelineByPartner: fromTimeline == true,
        );
      }),
    );

    final isSolo = session.isSoloMode;
    final isDemo = session.isDemoMode;
    final isCloudPaired = !isSolo && session.isPaired;
    final isDemoActive = isDemo && session.status != PairingStatus.unpaired;
    final hasPartner = isCloudPaired || isDemoActive;
    final isPaused = hasPartner && session.status == PairingStatus.paused;
    final pausedByPartner = isPaused &&
        ((_pausedByUserId != null && _pausedByUserId!.isNotEmpty)
            ? _pausedByUserId != session.myUserId
            : ((pauseMeta.statusBanner?.contains('对方') == true &&
                    pauseMeta.statusBanner?.contains('暂停') == true) ||
                pauseMeta.timelineByPartner));

    final grantedPermCount = health.grantedCountFor(isIos: isIos);
    final totalPermCount = health.totalCountFor(isIos: isIos);
    final allPermsGranted = health.isAllGrantedFor(isIos: isIos);

    final widgetBatteryPct =
        isSolo ? myState.batteryPct : partnerState.batteryPct;
    final widgetIsCharging =
        isSolo ? myState.isCharging : partnerState.isCharging;
    final advancedAlertCount =
        (misc.keyMismatchWarning != null ? 1 : 0) +
            (misc.pendingOutboxCount > 0 ? 1 : 0);

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      appBar: AppBar(title: const Text('设置与双向隐私中心')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 36),
        children: [
          // =================================================================
          // Group 1: 我的资料与外观 (Unified compact card)
          // =================================================================
          const _SettingsGroupLabel(title: '我的资料与外观'),
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _showProfileEditorSheet(context),
                  child: Row(
                    children: [
                      LvAvatarView(
                        imageBase64: myState.avatarImageB64,
                        avatarKey: myState.avatarKey,
                        size: 52,
                        borderColor: LvColors.limePrimary,
                        borderWidth: 2.5,
                        showShadow: true,
                        badge: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: LvColors.charcoal,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                          child: const Icon(
                            Icons.edit_rounded,
                            size: 11,
                            color: LvColors.limePrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    myState.nickname,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 16.5,
                                      fontWeight: FontWeight.w900,
                                      color: adaptive.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                LvPillBadge(
                                  label: myState.hasAvatarPhoto
                                      ? '真实照片'
                                      : LvBrandCatalog.avatarPresetFor(
                                          myState.avatarKey,
                                        ).label,
                                  backgroundColor: adaptive.limeTint,
                                  foregroundColor: adaptive.limeText,
                                  fontSize: 10,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '点击更换真实照片、插画萌宠或修改昵称',
                              style: TextStyle(
                                fontSize: 12,
                                color: adaptive.textSecondary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: adaptive.textMuted,
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Divider(height: 1),
                ),
                Row(
                  children: [
                    Text(
                      '外观主题',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: adaptive.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SegmentedButton<String>(
                        key: const ValueKey('settings-theme-mode-selector'),
                        showSelectedIcon: false,
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: WidgetStateProperty.all(
                            const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 6,
                            ),
                          ),
                          minimumSize: WidgetStateProperty.all(
                            const Size(0, 36),
                          ),
                        ),
                        segments: const [
                          ButtonSegment(
                            value: 'system',
                            label: Text('跟随系统', style: TextStyle(fontSize: 11.5)),
                          ),
                          ButtonSegment(
                            value: 'light',
                            label: Text('浅色暖纸', style: TextStyle(fontSize: 11.5)),
                          ),
                          ButtonSegment(
                            value: 'dark',
                            label: Text('暖炭黑夜间', style: TextStyle(fontSize: 11.5)),
                          ),
                        ],
                        selected: {misc.themePref},
                        onSelectionChanged: (selected) {
                          ref
                              .read(lvAppProvider.notifier)
                              .setThemeModePreference(selected.first);
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // =================================================================
          // Group 2: 恋爱关系与温柔暂停 (Unified compact card)
          // =================================================================
          const _SettingsGroupLabel(title: '恋爱关系与温柔暂停'),
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(14),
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
                      if (!hasPartner)
                        LvAvatarView(
                          imageBase64: myState.avatarImageB64,
                          avatarKey: myState.avatarKey,
                          size: 44,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 2,
                        )
                      else
                        LvCoupleAvatarStack(
                          myAvatarKey: myState.avatarKey,
                          myAvatarImageB64: myState.avatarImageB64,
                          partnerAvatarKey: partnerState.avatarKey,
                          partnerAvatarImageB64: partnerState.avatarImageB64,
                          avatarSize: 36,
                        ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isSolo
                                  ? '当前：单人守护模式（仅存本机）'
                                  : isCloudPaired
                                      ? '已绑定：${partnerState.nickname} (云端同步)'
                                      : isDemoActive
                                          ? '演示伴侣：${partnerState.nickname} (本地演示)'
                                          : '尚未绑定另一半',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: adaptive.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              hasPartner
                                  ? '安全码 ${session.safetyFingerprint} · 点此查看配对信息'
                                  : '点此生成或输入 6 位邀请码，开启双人加密守护',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: adaptive.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const LvCoupleHeartsDoodle(size: 30),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: adaptive.textMuted,
                      ),
                    ],
                  ),
                ),
                if (isSolo || isDemo) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isSolo
                              ? '想预览双人互动与模拟报备？'
                              : '想脱离演示数据，记录真实定位？',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: adaptive.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        key: ValueKey(
                          isSolo
                              ? 'settings-switch-demo-btn'
                              : 'settings-switch-solo-btn',
                        ),
                        onTap: () async {
                          if (isSolo) {
                            await ref
                                .read(lvAppProvider.notifier)
                                .enterLocalDemoMode();
                          } else {
                            await ref
                                .read(lvAppProvider.notifier)
                                .enterSoloMode();
                          }
                          _showSnack(
                            isSolo
                                ? '已切换到双人互动演示模式'
                                : '已进入单人真实守护模式，所有数据仅存本机',
                          );
                        },
                        child: LvPillBadge(
                          icon: isSolo
                              ? Icons.auto_awesome_rounded
                              : Icons.person_rounded,
                          label: isSolo ? '切双人演示' : '切单人真实模式',
                          backgroundColor: isSolo
                              ? adaptive.cardElevated
                              : LvColors.limePrimary,
                          foregroundColor: isSolo
                              ? adaptive.textPrimary
                              : LvColors.charcoal,
                          borderColor: isSolo ? adaptive.hairline : null,
                          fontSize: 11.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 7),
                  child: Divider(height: 1),
                ),
                // Anniversary row
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _pickAnniversaryDate(
                    context,
                    session.anniversaryDate,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: adaptive.limeTint,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: adaptive.limeText.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.favorite_rounded,
                          color: LvColors.coral,
                          size: 17,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            misc.daysTogether != null
                                ? (session.anniversaryDate != null
                                    ? '在一起第 ${misc.daysTogether} 天 · ${_formatChineseDate(session.anniversaryDate!)}'
                                    : '在一起第 ${misc.daysTogether} 天')
                                : '设置恋爱纪念日',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: adaptive.isDark
                                  ? adaptive.textPrimary
                                  : LvColors.charcoal,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        LvPillBadge(
                          label:
                              session.anniversaryDate != null ? '修改' : '选择日期',
                          icon: Icons.calendar_month_rounded,
                          backgroundColor: adaptive.card,
                          foregroundColor: adaptive.textPrimary,
                          borderColor: adaptive.hairline,
                          fontSize: 10.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (hasPartner) ...[
                  const SizedBox(height: 8),
                  if (isPaused)
                    Container(
                      key: const ValueKey('settings-pause-status-card'),
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: adaptive.coralSoft,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: adaptive.coralText.withValues(alpha: 0.28),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.pause_circle_rounded,
                              size: 16,
                              color: adaptive.coralText,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              pausedByPartner
                                  ? (session.pausedUntil != null
                                      ? '定时隐身中（由对方开启，可随时沟通或恢复）· 将于 ${_clockFmt.format(session.pausedUntil!.toLocal())} 自动恢复'
                                      : '当前已暂停双向状态共享（由对方开启，可随时沟通或恢复）')
                                  : (session.pausedUntil != null
                                      ? '定时隐身中（由我开启）· 将于 ${_clockFmt.format(session.pausedUntil!.toLocal())} 自动恢复'
                                      : '当前已暂停双向状态共享（由我开启），随时可恢复'),
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.4,
                                fontWeight: FontWeight.w700,
                                color: adaptive.coralText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (isDemoActive) ...[
                    LvTactileButton(
                      expanded: true,
                      height: 44,
                      icon: isPaused
                          ? Icons.play_arrow_rounded
                          : Icons.card_giftcard_rounded,
                      backgroundColor: isPaused
                          ? LvColors.limePrimary
                          : adaptive.cardElevated,
                      foregroundColor:
                          isPaused ? LvColors.charcoal : adaptive.textPrimary,
                      borderColor: isPaused ? null : adaptive.hairline,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      label: isPaused ? '恢复双向共享' : '暂时隐身 2 小时',
                      onPressed: () => isPaused
                          ? _confirmToggleIndefinitePause(context, true)
                          : _confirmTimedSurprisePause(context),
                    ),
                    const SizedBox(height: 8),
                    LvTactileButton(
                      key: const ValueKey('settings-exit-demo-solo-btn'),
                      expanded: true,
                      height: 44,
                      icon: Icons.person_pin_circle_rounded,
                      backgroundColor: adaptive.cardElevated,
                      foregroundColor: adaptive.textPrimary,
                      borderColor: adaptive.hairline,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      label: '退出体验模式（切换为单人真实守护）',
                      onPressed: () => _exitDemoToSoloMode(context),
                    ),
                  ] else
                    Row(
                      children: [
                        Expanded(
                          child: LvTactileButton(
                            expanded: true,
                            height: 44,
                            icon: isPaused
                                ? Icons.play_arrow_rounded
                                : Icons.card_giftcard_rounded,
                            backgroundColor: isPaused
                                ? LvColors.limePrimary
                                : adaptive.cardElevated,
                            foregroundColor: isPaused
                                ? LvColors.charcoal
                                : adaptive.textPrimary,
                            borderColor: isPaused ? null : adaptive.hairline,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            label: isPaused ? '恢复双向共享' : '暂时隐身 2 小时',
                            onPressed: () => isPaused
                                ? _confirmToggleIndefinitePause(context, true)
                                : _confirmTimedSurprisePause(context),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: LvTactileButton(
                            expanded: true,
                            height: 44,
                            backgroundColor: LvColors.dangerRed,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            label: '解绑并销毁数据',
                            onPressed: () => _confirmDissolveAndWipe(context),
                          ),
                        ),
                      ],
                    ),
                ] else if (isSolo) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: LvTactileButton(
                          expanded: true,
                          height: 44,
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
                      const SizedBox(width: 8),
                      Expanded(
                        child: LvTactileButton(
                          expanded: true,
                          height: 44,
                          backgroundColor: adaptive.cardElevated,
                          foregroundColor: adaptive.dangerText,
                          borderColor:
                              adaptive.dangerText.withValues(alpha: 0.30),
                          label: '清空本地记录',
                          onPressed: () => _confirmClearSoloData(context),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  LvTactileButton(
                    expanded: true,
                    height: 44,
                    icon: Icons.favorite_rounded,
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    label: '立即绑定另一半',
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const PairingScreen(),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 12),

          // =================================================================
          // Group 3: 守护与权限 (Permission health entry sits right at the top!)
          // =================================================================
          const _SettingsGroupLabel(title: '守护与权限'),
          LvSurfaceCard(
            radius: 22,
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
                            color: adaptive.limeTint,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            Icons.health_and_safety_rounded,
                            color: adaptive.limeText,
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
                                  Text(
                                    '权限守护体检',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: adaptive.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  LvPillBadge(
                                    label: '$grantedPermCount/$totalPermCount',
                                    backgroundColor: allPermsGranted
                                        ? adaptive.limeTint
                                        : adaptive.coralSoft,
                                    foregroundColor: allPermsGranted
                                        ? adaptive.limeText
                                        : adaptive.coralText,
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
                                allPermsGranted
                                    ? '$totalPermCount 项守护权限全部就绪，点此复查详情'
                                    : '还有 ${totalPermCount - grantedPermCount} 项未开启，一键跟着指引点亮',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: adaptive.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: adaptive.textMuted,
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
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    isIos
                        ? 'iOS 将通过低功耗定位与后台刷新平稳同步足迹与报备'
                        : 'Android 通知栏将透明常驻显示「绿了么正在守护」',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: misc.backgroundGuardRunning,
                  onChanged: (v) =>
                      ref.read(lvAppProvider.notifier).toggleBackgroundGuard(v),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '后台定位省电策略',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: adaptive.textPrimary,
                        ),
                      ),
                    ),
                    LvPillBadge(
                      label: session.locationPowerMode.label,
                      backgroundColor: adaptive.limeTint,
                      foregroundColor: adaptive.limeText,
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
                  session.locationPowerMode.description,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: adaptive.textSecondary,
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
                    selected: {session.locationPowerMode},
                    onSelectionChanged: (selected) async {
                      final mode = selected.first;
                      await ref
                          .read(lvAppProvider.notifier)
                          .updateLocationPowerMode(mode);
                      _showSnack('后台定位策略已切换为「${mode.label}」');
                    },
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Transparent privacy toggles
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
                      : '关闭任意开关都会诚实发送一条提醒通知对方，彼此安心',
                  padding: const EdgeInsets.only(bottom: 4),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    '共享实时定位与足迹',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: session.shareLocation,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(shareLocation: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    '共享自动报备事件',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: session.shareAutoReport,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(shareAutoReport: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    '共享手机使用报告',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  value: session.sharePhoneReport,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .toggleSharingOption(sharePhoneReport: v),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Care Reminders card (Water & Bedtime)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '温柔关爱提醒',
                  subtitle: '白天提醒多喝温水，夜晚提醒早点放下手机安心休息',
                  padding: EdgeInsets.only(bottom: 8),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  secondary: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: adaptive.isDark
                          ? LvColors.infoBlue.withValues(alpha: 0.22)
                          : LvColors.infoBlue.withValues(alpha: 0.12),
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
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    '白天轻声提醒彼此多喝温水，保持满满元气',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  value: session.careReminders.waterEnabled,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .updateCareReminders(
                        session.careReminders.copyWith(waterEnabled: v),
                      ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  secondary: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: adaptive.coralSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.bedtime_rounded,
                      size: 19,
                      color: adaptive.coralText,
                    ),
                  ),
                  title: const Text(
                    '晚安作息提醒',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    session.careReminders.bedtimeEnabled
                        ? '每晚 ${session.careReminders.formattedBedtime} 提醒放下手机早点安睡'
                        : '开启后可在设定时间互相提醒早点休息',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: session.careReminders.bedtimeEnabled,
                  onChanged: (v) => ref
                      .read(lvAppProvider.notifier)
                      .updateCareReminders(
                        session.careReminders.copyWith(bedtimeEnabled: v),
                      ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: session.careReminders.bedtimeEnabled
                      ? Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () =>
                                _pickBedtime(context, session.careReminders),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: adaptive.cardElevated,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: adaptive.hairline),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.schedule_rounded,
                                    size: 17,
                                    color: adaptive.coralText,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '晚安提醒时间',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: adaptive.textPrimary,
                                      ),
                                    ),
                                  ),
                                  LvPillBadge(
                                    label:
                                        session.careReminders.formattedBedtime,
                                    backgroundColor: adaptive.card,
                                    foregroundColor: adaptive.textPrimary,
                                    borderColor: adaptive.hairline,
                                    fontSize: 12,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: adaptive.textMuted,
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

          const SizedBox(height: 10),

          // Home Screen Widget Preview (fixed charging icon + iOS/Android copy)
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
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    gradient: adaptive.limeBannerGradient,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: adaptive.limeText.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Row(
                    children: [
                      LvAvatarView(
                        imageBase64: isSolo
                            ? myState.avatarImageB64
                            : partnerState.avatarImageB64,
                        avatarKey: isSolo
                            ? myState.avatarKey
                            : partnerState.avatarKey,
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
                                  ? '个人守护 · ${myState.nickname}'
                                  : '我们相距 ${misc.formattedDistance}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w900,
                                color: adaptive.isDark
                                    ? adaptive.textPrimary
                                    : LvColors.charcoal,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isSolo
                                  ? myState.placeName
                                  : '${partnerState.nickname} · ${partnerState.placeName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: adaptive.isDark
                                    ? adaptive.textSecondary
                                    : LvColors.charcoalSoft,
                              ),
                            ),
                          ],
                        ),
                      ),
                      LvPillBadge(
                        label: widgetBatteryPct > 0
                            ? '$widgetBatteryPct%'
                            : '--%',
                        icon: _batteryIconFor(
                          widgetBatteryPct,
                          isCharging: widgetIsCharging,
                        ),
                        backgroundColor: adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal,
                        foregroundColor: adaptive.isDark
                            ? LvColors.charcoal
                            : LvColors.limePrimary,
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
                Text(
                  isIos
                      ? '添加方式：在 iPhone 主屏幕长按空白处 → 点击左上角「+」→ 搜索「绿了么」添加实时卡片组件即可。'
                      : '添加方式：长按 Android 手机桌面空白处 → 点击「添加小组件 / 挂件」→ 找到「绿了么」4×2 实时距离卡片拖到桌面即可。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: adaptive.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // =================================================================
          // Group 4: 地图与常去地点
          // =================================================================
          const _SettingsGroupLabel(title: '地图与常去地点'),
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '地图样式',
                  subtitle: '系统会自动校准国内坐标偏移，随时切换顺滑不漂移',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<MapEngineType>(
                    segments: const [
                      ButtonSegment(
                        value: MapEngineType.amap,
                        label: Text('高德中文地图'),
                        icon: Icon(Icons.map_rounded),
                      ),
                      ButtonSegment(
                        value: MapEngineType.osm,
                        label: Text('开源地图'),
                        icon: Icon(Icons.public_rounded),
                      ),
                    ],
                    selected: {session.mapEngine},
                    onSelectionChanged: (s) => ref
                        .read(lvAppProvider.notifier)
                        .switchMapEngine(s.first),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '常去地点自动报备',
                  subtitle: '进出熟悉地点时自动轻声报备，点击可在地图上调整位置和范围',
                  padding: const EdgeInsets.only(bottom: 8),
                  trailing: TextButton.icon(
                    onPressed: () => _openGeofenceEditor(context),
                    icon: const Icon(Icons.add_location_alt_rounded, size: 18),
                    label: const Text('地图添加'),
                  ),
                ),
                if (geofences.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '还没有添加常去地点，点右上角「地图添加」在地图上圈定家、公司或学校吧。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: adaptive.textSecondary,
                      ),
                    ),
                  )
                else
                  for (final fence in geofences)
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
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: adaptive.textPrimary,
                                        ),
                                      ),
                                      Text(
                                        '提醒范围 ${fence.radiusMeters.round()} 米 · 点此编辑位置',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: adaptive.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.edit_location_alt_outlined,
                                  size: 18,
                                  color: adaptive.limeText,
                                ),
                                IconButton(
                                  tooltip: '删除围栏',
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    color: adaptive.textMuted,
                                  ),
                                  onPressed: () =>
                                      _confirmRemoveGeofence(context, fence),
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

          const SizedBox(height: 16),

          // =================================================================
          // Group 5: 高级与安全验证
          // =================================================================
          const _SettingsGroupLabel(title: '高级与安全验证'),
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  key: const ValueKey('settings-advanced-security-entry'),
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const AdvancedSecurityScreen(),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: advancedAlertCount > 0
                                ? adaptive.coralSoft
                                : adaptive.limeTint,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            Icons.enhanced_encryption_rounded,
                            size: 20,
                            color: advancedAlertCount > 0
                                ? adaptive.coralText
                                : adaptive.limeText,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    '高级与安全验证',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: adaptive.textPrimary,
                                    ),
                                  ),
                                  if (advancedAlertCount > 0) ...[
                                    const SizedBox(width: 8),
                                    LvPillBadge(
                                      label: misc.keyMismatchWarning != null
                                          ? '需核验'
                                          : '待补传 ${misc.pendingOutboxCount}',
                                      backgroundColor: adaptive.coralSoft,
                                      foregroundColor: adaptive.coralText,
                                      fontSize: 10,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '60 位安全码核验、密文抽检、自托管云端与插件管理',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: adaptive.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: adaptive.textMuted,
                        ),
                      ],
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Divider(height: 1),
                ),
                // Compact expandable preview for Phase 2 extension slots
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
                          color: adaptive.cardElevated,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.extension_rounded,
                          size: 19,
                          color: adaptive.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '扩展能力',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: adaptive.textPrimary,
                              ),
                            ),
                            Text(
                              '第三方活动插件与生态扩展预览',
                              style: TextStyle(
                                fontSize: 12,
                                color: adaptive.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        _extensionsExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: adaptive.textMuted,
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
                                    color: adaptive.cardElevated,
                                    borderRadius: BorderRadius.circular(16),
                                    border:
                                        Border.all(color: adaptive.hairline),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        slot.displayName,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: adaptive.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        slot.plannedCapabilities,
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.4,
                                          color: adaptive.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        slot.authApproach,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: adaptive.limeText,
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
        ],
      ),
    );
  }
}

class _SettingsGroupLabel extends StatelessWidget {
  const _SettingsGroupLabel({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: adaptive.textMuted,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
