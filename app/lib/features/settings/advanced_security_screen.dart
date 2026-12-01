import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config/app_config.dart';
import '../../core/plugins/activity_plugin.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_theme.dart';

/// Secondary page consolidating security verification, TOFU partner identity
/// confirmation, live ciphertext envelope inspection, weak-network outbox
/// recovery, self-hosted sync backend settings, and Phase 2 activity plugins.
class AdvancedSecurityScreen extends ConsumerStatefulWidget {
  const AdvancedSecurityScreen({super.key});

  @override
  ConsumerState<AdvancedSecurityScreen> createState() =>
      _AdvancedSecurityScreenState();
}

class _AdvancedSecurityScreenState
    extends ConsumerState<AdvancedSecurityScreen> {
  static final DateFormat _pollTimeFmt = DateFormat('MM-dd HH:mm');

  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _anonCtrl = TextEditingController();
  final TextEditingController _amapCtrl = TextEditingController();

  bool _hydratedAfterInit = false;
  bool _userEditedConfig = false;
  bool _savingConfig = false;
  bool _retryingOutbox = false;
  bool _confirmingKey = false;
  bool _pollingPlugins = false;
  String? _revokingPluginId;
  String? _configErrorMessage;
  String? _configDiagnosticHint;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _anonCtrl.dispose();
    _amapCtrl.dispose();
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

  void _hydrateControllersFromConfig(AppConfig config, bool isInitialized) {
    if (_userEditedConfig) return;
    if (isInitialized) {
      if (!_hydratedAfterInit) {
        _urlCtrl.text = config.supabaseUrl;
        _anonCtrl.text = config.supabaseAnonKey;
        _amapCtrl.text = config.amapWebKey;
        _hydratedAfterInit = true;
      }
    } else if (_urlCtrl.text.isEmpty &&
        _anonCtrl.text.isEmpty &&
        _amapCtrl.text.isEmpty) {
      _urlCtrl.text = config.supabaseUrl;
      _anonCtrl.text = config.supabaseAnonKey;
      _amapCtrl.text = config.amapWebKey;
    }
  }

  Future<void> _handleConfirmPartnerKeyChange() async {
    if (_confirmingKey) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认信任伴侣的新加密身份？'),
        content: const Text(
          '伴侣换机或重装应用后密钥会重新生成。请务必先当面或语音核对下方 60 位安全码完全一致，再恢复端到端加密同步。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('再核对一下'),
          ),
          LvTactileButton(
            label: '已核对，确认信任',
            backgroundColor: LvColors.limePrimary,
            foregroundColor: LvColors.charcoal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() => _confirmingKey = true);
    try {
      await ref.read(lvAppProvider.notifier).confirmPartnerKeyChange();
      _showSnack('已确认伴侣新密钥，加密同步已恢复');
    } catch (_) {
      _showSnack('确认失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _confirmingKey = false);
    }
  }

  Future<void> _handleRetryOutbox() async {
    if (_retryingOutbox) return;
    setState(() => _retryingOutbox = true);
    try {
      final flushed =
          await ref.read(lvAppProvider.notifier).flushPendingOutbox();
      await ref.read(lvAppProvider.notifier).onAppResumed();
      _showSnack(
        flushed > 0 ? '已成功补传 $flushed 条加密记录' : '已尝试重新连接并刷新同步状态',
      );
    } finally {
      if (mounted) setState(() => _retryingOutbox = false);
    }
  }

  Future<void> _handleSaveCloudConfig() async {
    if (_savingConfig) return;
    final rawUrl = _urlCtrl.text;
    final rawKey = _anonCtrl.text;
    final rawAmap = _amapCtrl.text;

    setState(() {
      _savingConfig = true;
      _configErrorMessage = null;
      _configDiagnosticHint = null;
    });
    try {
      final result = await ref.read(lvAppProvider.notifier).saveCloudConfig(
            supabaseUrl: rawUrl,
            supabaseAnonKey: rawKey,
            amapWebKey: rawAmap,
          );
      if (!mounted) return;

      if (!result.ok) {
        final primaryError =
            result.errorMessage ?? '配置校验未通过或云端连接失败，请核对地址与密钥后重试';
        final secondaryHint =
            (result.diagnosticHint != null &&
                    result.diagnosticHint!.trim().isNotEmpty &&
                    result.diagnosticHint != primaryError)
                ? result.diagnosticHint
                : null;
        setState(() {
          _configErrorMessage = primaryError;
          _configDiagnosticHint = secondaryHint;
        });
        return;
      }

      _userEditedConfig = false;
      _hydratedAfterInit = true;
      if (result.urlWasNormalized) {
        _urlCtrl.text = result.normalizedUrl;
        _urlCtrl.selection = TextSelection.collapsed(
          offset: _urlCtrl.text.length,
        );
      }
      setState(() {
        _configErrorMessage = null;
        _configDiagnosticHint = null;
      });

      if (result.connectedToCloud) {
        _showSnack(
          result.diagnosticHint ??
              (result.urlWasNormalized
                  ? '已自动清理地址后缀并成功连接云端同步服务'
                  : '同步服务配置已保存并成功连接'),
        );
        final latestSession = ref.read(lvAppProvider).session;
        if (!latestSession.isPaired && mounted) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      } else {
        _showSnack(
          result.diagnosticHint ?? '已清除云端配置并切换为本地模式',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _configErrorMessage = '保存配置时遇到异常，请检查网络、服务器地址与访问密钥后重试';
          _configDiagnosticHint = null;
        });
      }
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  Future<void> _handlePollPlugins() async {
    if (_pollingPlugins) return;
    setState(() => _pollingPlugins = true);
    try {
      final count = await ref
          .read(lvAppProvider.notifier)
          .pollActivityPluginsNow(force: true);
      if (mounted) {
        setState(() {});
        _showSnack(count > 0 ? '已拉取 $count 条插件新动态' : '已完成检查，暂无新动态');
      }
    } finally {
      if (mounted) setState(() => _pollingPlugins = false);
    }
  }

  Future<void> _handleRevokePlugin(ActivityPlugin plugin) async {
    if (_revokingPluginId != null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('撤销「${plugin.displayName}」授权？'),
        content: const Text('将立即停止该插件同步并清除存储在本机安全区的访问凭据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          LvTactileButton(
            label: '确认撤销',
            backgroundColor: LvColors.dangerRed,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() => _revokingPluginId = plugin.pluginId);
    try {
      final ok = await ref
          .read(lvAppProvider.notifier)
          .revokeActivityPlugin(plugin.pluginId);
      _showSnack(ok ? '已撤销插件授权并清理本机凭据' : '撤销插件授权失败，请重试');
    } finally {
      if (mounted) setState(() => _revokingPluginId = null);
    }
  }

  ({String label, Color bg, Color fg}) _pluginHealthBadge(
    PluginHealthState health,
    LvAdaptiveColors adaptive,
  ) {
    return switch (health) {
      PluginHealthState.active => (
          label: '运行中',
          bg: adaptive.limeTint,
          fg: adaptive.limeText,
        ),
      PluginHealthState.authExpired => (
          label: '授权已过期',
          bg: adaptive.coralSoft,
          fg: adaptive.coralText,
        ),
      PluginHealthState.rateLimited => (
          label: '限流降级',
          bg: adaptive.coralSoft,
          fg: adaptive.coralText,
        ),
      PluginHealthState.error => (
          label: '同步异常',
          bg: adaptive.dangerSoft,
          fg: adaptive.dangerText,
        ),
      PluginHealthState.disabled => (
          label: '未启用',
          bg: adaptive.cardElevated,
          fg: adaptive.textSecondary,
        ),
    };
  }

  ({String label, Color bg, Color fg}) _connectionStatusBadge({
    required bool hasSupabaseConfig,
    required bool isRealtimeConnected,
    required bool isDemoMode,
    required bool isSoloMode,
    required LvAdaptiveColors adaptive,
  }) {
    if (hasSupabaseConfig && !isRealtimeConnected) {
      return (
        label: '连接异常 / 待检查',
        bg: LvColors.warningAmber.withValues(alpha: adaptive.isDark ? 0.22 : 0.16),
        fg: adaptive.isDark ? LvColors.warningAmber : const Color(0xFF9A6200),
      );
    }
    if (isRealtimeConnected) {
      return (
        label: '连接正常',
        bg: adaptive.limeTint,
        fg: adaptive.limeText,
      );
    }
    return (
      label: isSoloMode ? '本机模式' : (isDemoMode ? '本地演示' : '等待重连'),
      bg: adaptive.coralSoft,
      fg: adaptive.coralText,
    );
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;

    ref.listen<AppConfig>(
      lvAppProvider.select((s) => s.config),
      (_, next) {
        if (!_userEditedConfig) {
          _urlCtrl.text = next.supabaseUrl;
          _anonCtrl.text = next.supabaseAnonKey;
          _amapCtrl.text = next.amapWebKey;
          _hydratedAfterInit = true;
        }
      },
    );

    final securitySlice = ref.watch(
      lvAppProvider.select(
        (s) => (
          isInitialized: s.isInitialized,
          config: s.config,
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
          hasPartner: s.session.hasPartner,
          safetyFingerprint: s.session.safetyFingerprint,
          extendedFingerprint: s.extendedSafetyFingerprint,
          keyMismatchWarning: s.partnerKeyMismatchWarning,
          lastCiphertext: s.lastCiphertextPreview,
          pendingOutboxCount: s.pendingOutboxCount,
          isRealtimeConnected: s.isRealtimeConnected,
        ),
      ),
    );

    _hydrateControllersFromConfig(
      securitySlice.config,
      securitySlice.isInitialized,
    );

    final ctrl = ref.read(lvAppProvider.notifier);
    final registeredPlugins = ctrl.registeredActivityPlugins;
    final pluginSnapshots = ctrl.pluginStatusSnapshots;

    final connBadge = _connectionStatusBadge(
      hasSupabaseConfig: securitySlice.config.hasSupabaseConfig,
      isRealtimeConnected: securitySlice.isRealtimeConnected,
      isDemoMode: securitySlice.isDemo,
      isSoloMode: securitySlice.isSolo,
      adaptive: adaptive,
    );

    final rawUrlTrimmed = _urlCtrl.text.trim();
    final normalizedUrlPreview = AppConfig.normalizeSupabaseUrl(rawUrlTrimmed);
    final hasRestV1Suffix = rawUrlTrimmed.toLowerCase().contains('/rest/v1');
    final hasOtherApiSuffix = !hasRestV1Suffix &&
        rawUrlTrimmed.isNotEmpty &&
        normalizedUrlPreview != rawUrlTrimmed &&
        RegExp(r'/(?:auth|realtime)/v1', caseSensitive: false)
            .hasMatch(rawUrlTrimmed);
    final hasInvalidUrlFormat = rawUrlTrimmed.isNotEmpty &&
        !AppConfig.isValidHttpUrl(normalizedUrlPreview);
    final hasForbiddenSecretKey =
        AppConfig.isForbiddenSecretKey(_anonCtrl.text);

    final extendedGroups = securitySlice.extendedFingerprint
        .trim()
        .split(RegExp(r'\s+'))
        .where((g) => g.isNotEmpty)
        .toList();

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      appBar: AppBar(title: const Text('高级与安全验证')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          // 1. TOFU Partner Key Mismatch Warning (high priority when present)
          if (securitySlice.keyMismatchWarning != null) ...[
            LvSurfaceCard(
              radius: 22,
              color: adaptive.dangerSoft,
              borderColor: adaptive.dangerText.withValues(alpha: 0.35),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.gpp_maybe_rounded,
                        size: 22,
                        color: adaptive.dangerText,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '伴侣加密身份变更提醒',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: adaptive.dangerText,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    securitySlice.keyMismatchWarning!,
                    style: TextStyle(
                      fontSize: 12.8,
                      height: 1.48,
                      color: adaptive.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 12),
                  LvTactileButton(
                    expanded: true,
                    height: 46,
                    loading: _confirmingKey,
                    icon: Icons.verified_user_rounded,
                    label: '我已核对安全码，确认信任新设备',
                    backgroundColor: LvColors.dangerRed,
                    foregroundColor: Colors.white,
                    onPressed: _confirmingKey
                        ? null
                        : _handleConfirmPartnerKeyChange,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          // 2. 6-digit quick safety code + 60-digit full verification code
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LvSectionHeader(
                  title: '安全码核验',
                  subtitle: '两台手机当面或语音核对一致，即可确认没有第三方中间人窃听',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    gradient: adaptive.limeBannerGradient,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: adaptive.limeText.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '6 位快捷安全码',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: adaptive.isDark
                                    ? adaptive.textSecondary
                                    : LvColors.charcoalSoft,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              securitySlice.safetyFingerprint,
                              style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 2.5,
                                color: adaptive.isDark
                                    ? adaptive.textPrimary
                                    : LvColors.charcoal,
                              ),
                            ),
                          ],
                        ),
                      ),
                      LvTactileButton(
                        label: '复制',
                        icon: Icons.copy_rounded,
                        backgroundColor: adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal,
                        foregroundColor: adaptive.isDark
                            ? LvColors.charcoal
                            : LvColors.limePrimary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(
                              text: securitySlice.safetyFingerprint,
                            ),
                          );
                          _showSnack('6 位安全码已复制');
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '60 位完整安全核对码（12 组 × 5 位）',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: adaptive.textPrimary,
                        ),
                      ),
                    ),
                    if (extendedGroups.isNotEmpty)
                      TextButton.icon(
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(
                              text: securitySlice.extendedFingerprint,
                            ),
                          );
                          _showSnack('60 位完整安全码已复制');
                        },
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text('复制全部'),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                if (extendedGroups.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: adaptive.cardElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: adaptive.hairline),
                    ),
                    child: Text(
                      securitySlice.hasPartner
                          ? '正在等待密钥指纹计算完成...'
                          : '绑定另一半后，这里将展示双方共享的 60 位高强度安全核对码。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: adaptive.textSecondary,
                      ),
                    ),
                  )
                else
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: adaptive.cardElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: adaptive.hairline),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final cellWidth =
                            ((constraints.maxWidth - 16) / 3).clamp(72.0, 140.0);
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final group in extendedGroups)
                              Container(
                                width: cellWidth,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                  horizontal: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: adaptive.card,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: adaptive.hairline),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  group,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.1,
                                    color: adaptive.textPrimary,
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 3. Latest Ciphertext Envelope Auditor
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '最新密文信封抽检',
                  subtitle: '所有位置、消息、语音和照片均在手机端加密，中继服务器只能看到下方密文',
                  padding: const EdgeInsets.only(bottom: 10),
                  trailing: securitySlice.lastCiphertext != null
                      ? IconButton(
                          tooltip: '复制密文信封',
                          icon: const Icon(Icons.copy_rounded, size: 19),
                          onPressed: () {
                            final env = securitySlice.lastCiphertext!;
                            Clipboard.setData(
                              ClipboardData(
                                text: 'ciphertext_b64: ${env.ciphertextB64}\n'
                                    'nonce_b64: ${env.nonceB64}\n'
                                    'mac_b64: ${env.macB64}',
                              ),
                            );
                            _showSnack('最新密文信封已复制');
                          },
                        )
                      : null,
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: LvColors.charcoal,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: LvColors.limePrimary.withValues(alpha: 0.20),
                    ),
                  ),
                  child: SelectableText(
                    securitySlice.lastCiphertext == null
                        ? '发送一条消息、语音、照片或定位更新后，这里会实时展示最新上传中继服务器的密文信封。'
                        : '密文载荷 (ciphertext):\n${securitySlice.lastCiphertext!.ciphertextB64}\n\n'
                            '随机盐值 (nonce): ${securitySlice.lastCiphertext!.nonceB64}\n'
                            '防篡改校验 (mac): ${securitySlice.lastCiphertext!.macB64}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      height: 1.45,
                      color: LvColors.limeLight,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 4. Weak-Network Outbox Queue & Manual Retry
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '弱网待补传队列与连接状态',
                  subtitle: '电梯或地铁断网时，消息会先在本地加密暂存，联网后自动按序补传',
                  padding: const EdgeInsets.only(bottom: 10),
                  trailing: LvPillBadge(
                    key: const ValueKey('cloud-connection-status-badge'),
                    label: connBadge.label,
                    backgroundColor: connBadge.bg,
                    foregroundColor: connBadge.fg,
                    fontSize: 10.5,
                  ),
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: securitySlice.pendingOutboxCount > 0
                        ? adaptive.coralSoft
                        : adaptive.cardElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: securitySlice.pendingOutboxCount > 0
                          ? adaptive.coralText.withValues(alpha: 0.28)
                          : adaptive.hairline,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        securitySlice.pendingOutboxCount > 0
                            ? Icons.cloud_upload_rounded
                            : Icons.cloud_done_rounded,
                        size: 20,
                        color: securitySlice.pendingOutboxCount > 0
                            ? adaptive.coralText
                            : adaptive.limeText,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          securitySlice.pendingOutboxCount > 0
                              ? '当前有 ${securitySlice.pendingOutboxCount} 条已加密记录等待补传'
                              : '全部加密消息均已同步，当前无积压队列',
                          style: TextStyle(
                            fontSize: 12.8,
                            fontWeight: FontWeight.w700,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LvTactileButton(
                        label: '手动重传',
                        loading: _retryingOutbox,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        onPressed: _retryingOutbox ? null : _handleRetryOutbox,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 5. Cloud / Self-Hosted Sync Server Configuration (friendly labels, async-safe hydration)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '云端 / 自托管同步服务',
                  subtitle: securitySlice.config.hasSupabaseConfig
                      ? (securitySlice.isRealtimeConnected
                          ? '当前已接入自定义同步服务节点'
                          : '已填写同步服务配置，但当前实时连接异常，请核对地址、密钥或网络后重连')
                      : (securitySlice.isSolo
                          ? '当前为单人本机模式；填写后即可开启双人云端加密同步'
                          : '留空将运行本地演示模式；填写后即可开启双机加密同步'),
                  padding: const EdgeInsets.only(bottom: 12),
                  trailing: securitySlice.config.hasSupabaseConfig
                      ? LvPillBadge(
                          label: connBadge.label,
                          backgroundColor: connBadge.bg,
                          foregroundColor: connBadge.fg,
                          fontSize: 10.5,
                        )
                      : null,
                ),
                TextField(
                  key: const ValueKey('cloud-url-field'),
                  controller: _urlCtrl,
                  onChanged: (_) => setState(() {
                    _userEditedConfig = true;
                    _configErrorMessage = null;
                    _configDiagnosticHint = null;
                  }),
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '同步服务器地址',
                    hintText: 'https://xxxx.supabase.co',
                  ),
                ),
                if (hasRestV1Suffix || hasOtherApiSuffix) ...[
                  const SizedBox(height: 6),
                  Container(
                    key: const ValueKey('cloud-url-normalize-hint'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: adaptive.limeTint,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: adaptive.limeText.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.auto_fix_high_rounded,
                          size: 15,
                          color: adaptive.limeText,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            hasRestV1Suffix
                                ? '检测到 /rest/v1/ 后缀，保存时将自动帮你清理干净'
                                : '检测到多余的接口后缀，保存时将自动帮你清理干净',
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.38,
                              fontWeight: FontWeight.w700,
                              color: adaptive.limeText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (hasInvalidUrlFormat) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: adaptive.coralText,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '服务器地址需要以 https:// 或 http:// 开头并包含完整域名',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: adaptive.coralText,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('cloud-anon-key-field'),
                  controller: _anonCtrl,
                  onChanged: (_) => setState(() {
                    _userEditedConfig = true;
                    _configErrorMessage = null;
                    _configDiagnosticHint = null;
                  }),
                  decoration: const InputDecoration(
                    labelText: '服务访问密钥（公开 Publishable / Anon Key）',
                    hintText: '粘贴同步项目提供的公开 Publishable / Anon Key',
                  ),
                ),
                if (hasForbiddenSecretKey) ...[
                  const SizedBox(height: 6),
                  Container(
                    key: const ValueKey('cloud-secret-key-warning'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: adaptive.dangerSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: LvColors.dangerRed.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.gpp_bad_rounded,
                          size: 16,
                          color: LvColors.dangerRed,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            '禁止填入 Secret / service_role 管理员私钥！请复制中部的 Publishable key',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              fontWeight: FontWeight.w800,
                              color: adaptive.dangerText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _amapCtrl,
                  onChanged: (_) => setState(() {
                    _userEditedConfig = true;
                    _configErrorMessage = null;
                    _configDiagnosticHint = null;
                  }),
                  decoration: const InputDecoration(
                    labelText: '高德中文地址解析密钥（可选）',
                    hintText: '用于增强国内街道名称解析，留空也可正常使用',
                  ),
                ),
                if (_configErrorMessage != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const ValueKey('cloud-config-error-box'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: adaptive.dangerSoft,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: LvColors.dangerRed.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_rounded,
                          size: 18,
                          color: LvColors.dangerRed,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _configErrorMessage!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.42,
                                  fontWeight: FontWeight.w800,
                                  color: adaptive.dangerText,
                                ),
                              ),
                              if (_configDiagnosticHint != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  _configDiagnosticHint!,
                                  style: TextStyle(
                                    fontSize: 11.8,
                                    height: 1.4,
                                    fontWeight: FontWeight.w600,
                                    color: adaptive.textPrimary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                LvTactileButton(
                  key: const ValueKey('cloud-config-save-btn'),
                  expanded: true,
                  height: 46,
                  loading: _savingConfig,
                  icon: Icons.cloud_sync_rounded,
                  label: '保存并连接同步服务',
                  onPressed: _savingConfig ? null : _handleSaveCloudConfig,
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 6. Phase 2 Activity Plugins Management (real pluginStatusSnapshots + revokeActivityPlugin)
          LvSurfaceCard(
            radius: 22,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LvSectionHeader(
                  title: '活动扩展插件管理',
                  subtitle: '所有第三方授权凭据仅存本机安全区，仅同步端到端加密后的精简摘要',
                  padding: const EdgeInsets.only(bottom: 10),
                  trailing: registeredPlugins.isNotEmpty
                      ? TextButton.icon(
                          onPressed: _pollingPlugins ? null : _handlePollPlugins,
                          icon: _pollingPlugins
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded, size: 16),
                          label: const Text('刷新状态'),
                        )
                      : null,
                ),
                if (registeredPlugins.isNotEmpty) ...[
                  for (final plugin in registeredPlugins) ...[
                    Builder(
                      builder: (context) {
                        final snap = pluginSnapshots[plugin.pluginId] ??
                            PluginStatusSnapshot(
                              pluginId: plugin.pluginId,
                              health: PluginHealthState.disabled,
                            );
                        final badge = _pluginHealthBadge(snap.health, adaptive);
                        final isRevoking = _revokingPluginId == plugin.pluginId;
                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: adaptive.cardElevated,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: adaptive.hairline),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      plugin.displayName,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: adaptive.textPrimary,
                                      ),
                                    ),
                                  ),
                                  LvPillBadge(
                                    label: badge.label,
                                    backgroundColor: badge.bg,
                                    foregroundColor: badge.fg,
                                    fontSize: 10.5,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                plugin.consentDescription,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: adaptive.textSecondary,
                                ),
                              ),
                              if (snap.accountHint != null ||
                                  snap.lastPolledAt != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  [
                                    if (snap.accountHint != null)
                                      '账号：${snap.accountHint}',
                                    if (snap.lastPolledAt != null)
                                      '最近同步：${_pollTimeFmt.format(snap.lastPolledAt!.toLocal())}',
                                  ].join(' · '),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: adaptive.textMuted,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                              if (snap.errorSummary != null &&
                                  snap.errorSummary!.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  '状态提示：${snap.errorSummary}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: adaptive.dangerText,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                              if (snap.isAuthorized ||
                                  snap.health != PluginHealthState.disabled) ...[
                                const SizedBox(height: 10),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: LvTactileButton(
                                    label: '撤销本机授权',
                                    loading: isRevoking,
                                    backgroundColor: adaptive.dangerSoft,
                                    foregroundColor: adaptive.dangerText,
                                    borderColor: adaptive.dangerText
                                        .withValues(alpha: 0.25),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    onPressed: isRevoking
                                        ? null
                                        : () => _handleRevokePlugin(plugin),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 4),
                ],
                Text(
                  '规划中的扩展槽位',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                for (final slot in ActivityPluginRegistry.plannedPhase2Slots)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: adaptive.cardElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: adaptive.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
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
          ),
        ],
      ),
    );
  }
}
