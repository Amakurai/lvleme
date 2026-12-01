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

/// Extracts a normalized 6-character alphanumeric invite code from raw text,
/// clipboard snippets, or `lvleme://pair?code=XXXXXX` deep links.
String? extractPairingInviteCode(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  // 1. Check `lvleme://pair?code=...` or any URI containing `code=` parameter.
  final uriMatch = RegExp(
    r'[?&]code=([A-Za-z0-9]{6})\b',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (uriMatch != null) {
    return uriMatch.group(1)!.toUpperCase();
  }

  // 2. Check standalone 6-char alphanumeric token.
  final compact = trimmed.replaceAll(RegExp(r'[\s\-_]'), '');
  if (RegExp(r'^[A-Za-z0-9]{6}$').hasMatch(compact)) {
    return compact.toUpperCase();
  }

  final tokenMatch = RegExp(r'\b([A-Za-z0-9]{6})\b').firstMatch(trimmed);
  if (tokenMatch != null) {
    return tokenMatch.group(1)!.toUpperCase();
  }
  return null;
}

/// Smart [TextInputFormatter] for couple pairing invite code fields.
///
/// When the user pastes a deep link or share message longer than 6 characters
/// (such as `lvleme://pair?code=AB7K9P`), automatically extracts the 6-char
/// invite code via [extractPairingInviteCode] instead of truncating the prefix
/// to `"LVLEME"`. For normal typing, normalizes to uppercase alphanumeric up to
/// 6 characters.
class PairingInviteCodeInputFormatter extends TextInputFormatter {
  const PairingInviteCodeInputFormatter();

  static final RegExp _nonAlnum = RegExp(r'[^A-Za-z0-9]');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final raw = newValue.text;
    if (raw.isEmpty) {
      return const TextEditingValue();
    }

    if (raw.length > 6) {
      final extracted = extractPairingInviteCode(raw);
      if (extracted != null) {
        return TextEditingValue(
          text: extracted,
          selection: TextSelection.collapsed(offset: extracted.length),
        );
      }
    }

    final cleaned = raw.replaceAll(_nonAlnum, '').toUpperCase();
    final clipped = cleaned.length > 6 ? cleaned.substring(0, 6) : cleaned;
    final rawCursor = newValue.selection.end.clamp(0, raw.length);
    final cleanedBeforeCursor =
        raw.substring(0, rawCursor).replaceAll(_nonAlnum, '');
    final nextOffset = cleanedBeforeCursor.length.clamp(0, clipped.length);

    return TextEditingValue(
      text: clipped,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }
}

/// Maps low-level sync/network exceptions into warm consumer-grade Chinese copy.
String friendlyPairingError(Object error, {required bool isRedeem}) {
  final raw = error.toString();
  final lower = raw.toLowerCase();
  if (raw.contains('连接同步后端') ||
      raw.contains('配置') ||
      lower.contains('not configured')) {
    return '请先在「设置 → 高级与安全验证」连接云端同步服务后再配对';
  }
  if (lower.contains('self') ||
      raw.contains('自己') ||
      raw.contains('本人') ||
      lower.contains('own invite')) {
    return '不能输入自己生成的邀请码哦，请把它发给另一半输入';
  }
  if (lower.contains('expired') ||
      lower.contains('invalid') ||
      lower.contains('not found') ||
      lower.contains('no rows') ||
      raw.contains('过期') ||
      raw.contains('无效')) {
    return '邀请码无效或已过期，请核对后重试';
  }
  if (lower.contains('already') || raw.contains('已绑定') || raw.contains('已配对')) {
    return '当前账号已处于绑定状态，如需重新配对请先在设置中解除绑定';
  }
  if (lower.contains('socket') ||
      lower.contains('network') ||
      lower.contains('timeout') ||
      lower.contains('failed host') ||
      lower.contains('connection') ||
      lower.contains('clientexception')) {
    return '当前网络开小差啦，请检查网络后稍后再试';
  }
  return isRedeem
      ? '配对暂时未成功，请核对 6 位邀请码且确保未过期后重试'
      : '暂时无法生成邀请码，请稍后再试';
}

/// Mutual two-way couple pairing, QR code generator, E2EE safety fingerprint
/// verification, deep-link consumption, and quick avatar customization screen.
class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  static const Duration _inviteValidity = Duration(minutes: 15);

  final TextEditingController _codeCtrl = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  bool _creatingInvite = false;
  bool _redeemingInvite = false;
  bool _uploadingPhoto = false;
  bool _handledPairedAutoExit = false;

  DateTime? _inviteExpiresAt;
  Duration _inviteRemaining = Duration.zero;
  Timer? _countdownTimer;
  String? _trackedInviteCode;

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
    final extracted = extractPairingInviteCode(pending) ?? pending.trim().toUpperCase();
    if (extracted.isEmpty) return;
    _codeCtrl.text = extracted.length > 6 ? extracted.substring(0, 6) : extracted;
    _codeCtrl.selection = TextSelection.collapsed(offset: _codeCtrl.text.length);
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
      _showSnack('已粘贴邀请码 $extracted');
    } catch (_) {
      _showSnack('暂时无法读取剪贴板，请手动输入 6 位邀请码');
    }
  }

  Future<void> _pickAvatarPhoto(ImageSource source) async {
    if (_uploadingPhoto) return;
    setState(() => _uploadingPhoto = true);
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
        _showSnack('照片压缩后超过 45KB，换一张简洁些的照片吧');
        return;
      }
      final hasPartner = ref.read(lvAppProvider).session.hasPartner;
      await ref.read(lvAppProvider.notifier).updateMyAvatarPhoto(bytes);
      _showSnack(hasPartner ? '头像已加密更新给另一半' : '头像已更新，已同步到地图与本地记录');
    } on FormatException catch (e) {
      _showSnack(e.message);
    } catch (_) {
      _showSnack('暂时无法打开相册或相机，请检查权限');
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  Future<void> _selectMascot(String nickname, String key) async {
    await ref.read(lvAppProvider.notifier).updateMyIdentityProfile(
          nickname: nickname,
          avatarKey: key,
          avatarEmoji: emojiForAvatarKey(key),
          clearAvatarImage: true,
        );
  }

  Future<void> _handleGenerateInvite() async {
    if (_creatingInvite) return;
    setState(() => _creatingInvite = true);
    try {
      final code =
          await ref.read(lvAppProvider.notifier).generatePairingInviteCode();
      if (!mounted) return;
      _trackedInviteCode = null;
      _startInviteCountdown(code);
    } catch (e) {
      _showSnack(friendlyPairingError(e, isRedeem: false));
    } finally {
      if (mounted) setState(() => _creatingInvite = false);
    }
  }

  Future<void> _handleRedeemInvite() async {
    if (_redeemingInvite) return;
    final raw = _codeCtrl.text.trim();
    final extracted = extractPairingInviteCode(raw);
    if (extracted == null || extracted.length != 6) {
      final cleanLen = raw.replaceAll(RegExp(r'\s+'), '').length;
      _showSnack(
        cleanLen == 0
            ? '请输入对方发来的 6 位配对邀请码'
            : '请输入完整的 6 位字母数字邀请码（当前仅输入了 $cleanLen 位）',
      );
      return;
    }

    setState(() => _redeemingInvite = true);
    try {
      await ref.read(lvAppProvider.notifier).redeemPairingInviteCode(extracted);
      if (mounted && !_handledPairedAutoExit) {
        _handledPairedAutoExit = true;
        _countdownTimer?.cancel();
        _showSnack('双向配对成功！已建立专属加密通道');
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (e) {
      _showSnack(friendlyPairingError(e, isRedeem: true));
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

    // Auto-exit PairingScreen for Partner A as soon as Realtime confirms
    // mutual pairing (`session.isPaired: false -> true`).
    ref.listen<bool>(
      lvAppProvider.select((s) => s.session.isPaired),
      (prev, next) {
        if (prev == false && next == true && !_handledPairedAutoExit) {
          _handledPairedAutoExit = true;
          _countdownTimer?.cancel();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _showSnack('双向配对成功！已建立专属加密通道');
            Navigator.of(context).popUntil((route) => route.isFirst);
          });
        }
      },
    );

    final sessionInfo = ref.watch(
      lvAppProvider.select(
        (s) => (
          inviteCode: s.session.inviteCode,
          hasPartner: s.session.hasPartner,
          isPaired: s.session.isPaired,
          isDemoMode: s.session.isDemoMode,
          safetyFingerprint: s.session.safetyFingerprint,
          canPairOnline: s.config.hasSupabaseConfig && !s.session.isDemoMode,
        ),
      ),
    );
    final myProfile = ref.watch(
      lvAppProvider.select(
        (s) => (
          nickname: s.myState.nickname,
          avatarKey: s.myState.avatarKey,
          avatarImageB64: s.myState.avatarImageB64,
          hasAvatarPhoto: s.myState.hasAvatarPhoto,
        ),
      ),
    );
    final partnerAvatar = ref.watch(
      lvAppProvider.select(
        (s) => (
          avatarKey: s.partnerState.avatarKey,
          avatarImageB64: s.partnerState.avatarImageB64,
        ),
      ),
    );

    final inviteCode = sessionInfo.inviteCode;
    final hasPartner = sessionInfo.hasPartner;
    final canPairOnline = sessionInfo.canPairOnline;
    final isExpired = inviteCode != null &&
        _inviteExpiresAt != null &&
        _inviteRemaining <= Duration.zero;
    final bannerTitleColor =
        adaptive.isDark ? adaptive.textPrimary : LvColors.charcoal;
    final bannerSubColor =
        adaptive.isDark ? adaptive.textSecondary : LvColors.charcoalSoft;

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      appBar: AppBar(title: const Text('双向配对与安全码')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          // Safety fingerprint & couple duo banner
          LvSurfaceCard(
            gradient: adaptive.limeBannerGradient,
            radius: 26,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    LvAvatarView(
                      imageBase64: myProfile.avatarImageB64,
                      avatarKey: myProfile.avatarKey,
                      size: 54,
                      borderColor: Colors.white,
                      borderWidth: 2.5,
                      showShadow: true,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: LvCoupleHeartsDoodle(size: 52),
                    ),
                    if (hasPartner)
                      LvAvatarView(
                        imageBase64: partnerAvatar.avatarImageB64,
                        avatarKey: partnerAvatar.avatarKey,
                        size: 54,
                        borderColor: Colors.white,
                        borderWidth: 2.5,
                        showShadow: true,
                      )
                    else
                      Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: adaptive.card.withValues(alpha: 0.85),
                          border: Border.all(
                            color: adaptive.hairline,
                            width: 2,
                          ),
                        ),
                        child: Icon(
                          Icons.person_add_alt_1_rounded,
                          size: 24,
                          color: adaptive.textSecondary,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                if (hasPartner) ...[
                  Row(
                    children: [
                      Icon(
                        Icons.verified_user_rounded,
                        size: 18,
                        color: adaptive.limeText,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '端到端加密安全码',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: bannerTitleColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    sessionInfo.safetyFingerprint,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 3.0,
                      color: bannerTitleColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '当面或语音核对这 6 位数字。两台手机完全一致，就说明云端中继无法偷看或篡改你们的任何数据。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: bannerSubColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ] else ...[
                  Row(
                    children: [
                      Icon(
                        Icons.favorite_rounded,
                        size: 18,
                        color: adaptive.coralText,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '单人守护中 · 随时升级双人模式',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w900,
                            color: bannerTitleColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '你正在使用本地单人模式。配对后，两台手机会自动建立只属于你们的专属加密通道，已设置的个人资料与常去地点都会完整保留。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: bannerSubColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),

          if (!canPairOnline) ...[
            const SizedBox(height: 14),
            LvSurfaceCard(
              key: const ValueKey('pairing-cloud-required-card'),
              radius: 22,
              color: adaptive.coralSoft,
              borderColor: adaptive.coralText.withValues(alpha: 0.28),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.cloud_off_rounded,
                        size: 18,
                        color: adaptive.coralText,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          sessionInfo.isDemoMode
                              ? '演示模式不支持在线双向配对'
                              : '请先连接云端同步服务',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    sessionInfo.isDemoMode
                        ? '当前处于本地双人演示模式，无法生成或验证真实 6 位邀请码。请先前往「高级与安全验证」连接云端同步服务，即可与另一半开启真实加密配对。'
                        : '单人模式无需任何服务器即可本地使用；若要生成或输入双人 6 位邀请码，请先前往「高级与安全验证」连接云端同步服务。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: adaptive.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  LvTactileButton(
                    key: const ValueKey('pairing-open-cloud-config-btn'),
                    expanded: true,
                    height: 44,
                    icon: Icons.cloud_sync_rounded,
                    label: '前往连接云端同步服务',
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AdvancedSecurityScreen(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),

          // Quick Avatar Switcher (Real Photo + 6 Mascots)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '我的地图与聊天头像',
                  subtitle: hasPartner
                      ? '上传照片或点选插画萌宠，立刻加密同步给对方'
                      : '上传照片或点选插画萌宠，立刻生效于地图、足迹与报告',
                  padding: const EdgeInsets.only(bottom: 10),
                ),
                Row(
                  children: [
                    Expanded(
                      child: LvTactileButton(
                        label: '相册传照片',
                        icon: Icons.photo_library_rounded,
                        loading: _uploadingPhoto,
                        backgroundColor: adaptive.limeTint,
                        foregroundColor: adaptive.limeText,
                        borderColor: adaptive.limeText.withValues(alpha: 0.20),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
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
                        backgroundColor: adaptive.cardElevated,
                        foregroundColor: adaptive.textPrimary,
                        borderColor: adaptive.hairline,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        onPressed: () => _pickAvatarPhoto(ImageSource.camera),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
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
                            final selected = !myProfile.hasAvatarPhoto &&
                                LvBrandCatalog.normalizeAvatarKey(
                                      myProfile.avatarKey,
                                    ) ==
                                    preset.key;
                            return GestureDetector(
                              onTap: () => _selectMascot(
                                myProfile.nickname,
                                preset.key,
                              ),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                constraints: const BoxConstraints(minWidth: 72),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 8,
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
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    LvAvatarView(
                                      avatarKey: preset.key,
                                      size: 40,
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      preset.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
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
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          if (hasPartner) ...[
            if (sessionInfo.isPaired)
              LvSurfaceCard(
                key: const ValueKey('pairing-already-paired-card'),
                radius: 22,
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: adaptive.limeTint,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.verified_rounded,
                        size: 20,
                        color: adaptive.limeText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '已完成双向加密配对',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: adaptive.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '当前账号已与另一半绑定并建立专属加密通道。如需更换设备或重新配对，请先在「设置与双向隐私中心」解除绑定。',
                            style: TextStyle(
                              fontSize: 12.2,
                              height: 1.45,
                              color: adaptive.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ] else ...[
            // Create invite code & QR with real 15-minute live countdown
            LvSurfaceCard(
              radius: 22,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '方式一：生成 6 位邀请码给另一半',
                    subtitle: '邀请码 15 分钟内有效，对方输入或扫码后立即自动牵手',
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
                          _showSnack('邀请码已复制到剪贴板');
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
                                    ? '当前邀请码已过 15 分钟有效期，请点击下方重新生成'
                                    : '剩余 ${_formatCountdown(_inviteRemaining)} 有效 · 等待另一半扫码或输入...',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w700,
                                  color: isExpired
                                      ? adaptive.dangerText
                                      : adaptive.limeText,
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
                    label: !canPairOnline
                        ? '连接云端同步服务后即可生成邀请码'
                        : (inviteCode == null ? '生成配对二维码与邀请码' : '重新生成邀请码'),
                    onPressed: (_creatingInvite || !canPairOnline)
                        ? null
                        : _handleGenerateInvite,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Redeem partner's invite code with smart-paste formatter & one-tap Paste button
            LvSurfaceCard(
              radius: 22,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const LvSectionHeader(
                    title: '方式二：输入另一半的邀请码',
                    subtitle: '输入 6 位邀请码，或直接粘贴对方发来的配对链接',
                    padding: EdgeInsets.only(bottom: 10),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _codeCtrl,
                          enabled: canPairOnline && !_redeemingInvite,
                          textCapitalization: TextCapitalization.characters,
                          inputFormatters: const [
                            PairingInviteCodeInputFormatter(),
                          ],
                          decoration: const InputDecoration(
                            hintText: '例如：AB7K9P',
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
                        onPressed: (!canPairOnline || _redeemingInvite)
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
                    label: canPairOnline ? '确认双向绑定' : '连接云端同步服务后即可绑定',
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    onPressed: (_redeemingInvite || !canPairOnline)
                        ? null
                        : _handleRedeemInvite,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
