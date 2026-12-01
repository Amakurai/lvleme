import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/derived_providers.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/pairing_screen.dart';
import '../auth_pairing/permission_wizard_screen.dart';
import '../settings/advanced_security_screen.dart';
import 'map_provider_adapter.dart';

/// Formats a warm, human-readable freshness subtitle for a partner GPS fix
/// (e.g. `"刚刚更新"`, `"3分钟前更新"`, `"2小时前更新"`).
String formatLocationFreshness(DateTime updatedAt, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final diff = reference.difference(updatedAt);
  if (diff.isNegative || diff.inSeconds < 60) return '刚刚更新';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前更新';
  if (diff.inHours < 24) return '${diff.inHours}小时前更新';
  return '${diff.inDays}天前更新';
}

/// Distance threshold in meters under which paired partners with real fixes
/// merge into the warm "在一起啦" combined couple pin.
const double _kTogetherDistanceMeters = 35.0;

/// Primary live couple location map screen with intimate top floating bar,
/// tactile animated avatar pins, "在一起啦" proximity easter egg, zero-rebuild
/// draggable bottom sheet tracking, and full light/dark theme support.
class LiveMapScreen extends ConsumerStatefulWidget {
  const LiveMapScreen({
    super.key,
    required this.onOpenChat,
    required this.onOpenSettings,
    this.enableNetworkTiles = true,
  });

  final VoidCallback onOpenChat;
  final VoidCallback onOpenSettings;
  final bool enableNetworkTiles;

  @override
  ConsumerState<LiveMapScreen> createState() => _LiveMapScreenState();
}

class _LiveMapScreenState extends ConsumerState<LiveMapScreen>
    with TickerProviderStateMixin {
  final MapController _mapController = MapController();
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();
  final ValueNotifier<double> _sheetHeightPxNotifier =
      ValueNotifier<double>(318.0);
  AnimationController? _cameraAnimController;

  bool _hasUserDraggedSheet = false;
  bool _demoStripExpanded = true;
  bool _isRefreshingPartner = false;
  bool _isRefreshingSelf = false;
  bool _isPoking = false;
  String? _pokingStickerId;
  bool _isConfirmingKeyChange = false;

  @override
  void dispose() {
    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;
    _sheetController.dispose();
    _sheetHeightPxNotifier.dispose();
    super.dispose();
  }

  /// Glides the map camera smoothly from its current center/zoom to [dest]
  /// and [destZoom] using an ease-out cubic trajectory.
  void _animateMapMove(
    LatLng dest,
    double destZoom, {
    Duration duration = const Duration(milliseconds: 420),
  }) {
    if (!mounted) return;
    late final LatLng startCenter;
    late final double startZoom;
    try {
      startCenter = _mapController.camera.center;
      startZoom = _mapController.camera.zoom;
    } catch (_) {
      // MapController may not be attached before first layout frame.
      return;
    }

    final clampedZoom = destZoom.clamp(3.0, 18.0);
    final sameCenter = (startCenter.latitude - dest.latitude).abs() < 1e-6 &&
        (startCenter.longitude - dest.longitude).abs() < 1e-6;
    if (sameCenter && (startZoom - clampedZoom).abs() < 0.02) {
      return;
    }

    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;

    if (!TickerMode.valuesOf(context).enabled) {
      try {
        _mapController.move(dest, clampedZoom);
      } catch (_) {}
      return;
    }

    final latTween = Tween<double>(
      begin: startCenter.latitude,
      end: dest.latitude,
    );
    final lngTween = Tween<double>(
      begin: startCenter.longitude,
      end: dest.longitude,
    );
    final zoomTween = Tween<double>(
      begin: startZoom,
      end: clampedZoom,
    );

    final controller = AnimationController(
      duration: duration,
      vsync: this,
    );
    _cameraAnimController = controller;

    controller.addListener(() {
      if (!mounted) return;
      final t = Curves.easeOutCubic.transform(controller.value);
      try {
        _mapController.move(
          LatLng(latTween.transform(t), lngTween.transform(t)),
          zoomTween.transform(t),
        );
      } catch (_) {}
    });

    controller.addStatusListener((status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        if (_cameraAnimController == controller) {
          _cameraAnimController = null;
        }
        controller.dispose();
      }
    });

    controller.forward();
  }

  void _recenterTo(
    GeoPoint target,
    MapEngineType engine, {
    double zoom = 15.5,
  }) {
    final adapter = MapProviderAdapter.forEngine(engine);
    _animateMapMove(adapter.toDisplayLatLng(target), zoom);
  }

  /// Smoothly frames both self & partner avatar pins inside the visible map
  /// area cleanly above the draggable bottom sheet.
  void _fitBothPartners({required double topPadding}) {
    final app = ref.read(lvAppProvider);
    final isSolo = app.session.isSoloMode;
    final isPartnerReady =
        !isSolo && (app.session.isDemoMode || app.hasReceivedPartnerLocation);
    final showMyPin = isSolo || app.session.isDemoMode || app.hasMyRealLocation;
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);

    if (!isPartnerReady || !showMyPin) {
      final fallback =
          isPartnerReady ? app.partnerState.point : app.myState.point;
      _recenterTo(fallback, app.session.mapEngine, zoom: 15.2);
      return;
    }

    late final MapCamera camera;
    try {
      camera = _mapController.camera;
    } catch (_) {
      return;
    }

    final myLatLng = adapter.toDisplayLatLng(app.myState.point);
    final partnerLatLng = adapter.toDisplayLatLng(app.partnerState.point);

    final LatLngBounds bounds;
    if (CoordConverter.haversineMeters(
          app.myState.point,
          app.partnerState.point,
        ) <
        15) {
      const delta = 0.0008;
      bounds = LatLngBounds(
        LatLng(partnerLatLng.latitude - delta, partnerLatLng.longitude - delta),
        LatLng(partnerLatLng.latitude + delta, partnerLatLng.longitude + delta),
      );
    } else {
      bounds = LatLngBounds.fromPoints([myLatLng, partnerLatLng]);
    }

    final viewportH = camera.nonRotatedSize.height;
    final viewportW = camera.nonRotatedSize.width;
    final safeTop = math.min(
      topPadding + (app.session.isDemoMode && _demoStripExpanded ? 114.0 : 82.0),
      viewportH * 0.28,
    );
    final sheetHeight = _sheetHeightPxNotifier.value;
    final safeBottom = math.min(
      sheetHeight + 52.0,
      math.max(0.0, viewportH - safeTop - 96.0),
    );
    final safeSide = math.min(58.0, viewportW * 0.18);

    final fitted = CameraFit.bounds(
      bounds: bounds,
      padding: EdgeInsets.fromLTRB(safeSide, safeTop, safeSide, safeBottom),
      minZoom: 4.0,
      maxZoom: 16.2,
    ).fit(camera);

    if (fitted.center.latitude.isFinite &&
        fitted.center.longitude.isFinite &&
        fitted.zoom.isFinite) {
      _animateMapMove(
        fitted.center,
        fitted.zoom,
        duration: const Duration(milliseconds: 460),
      );
    }
  }

  void _locateMe() {
    final app = ref.read(lvAppProvider);
    if (!app.hasMyRealLocation && !app.session.isDemoMode) {
      _refreshMyLocation();
      return;
    }
    _recenterTo(app.myState.point, app.session.mapEngine, zoom: 15.6);
  }

  void _locatePartner() {
    final app = ref.read(lvAppProvider);
    final isPartnerReady =
        !app.session.isSoloMode &&
            (app.session.isDemoMode || app.hasReceivedPartnerLocation);
    if (!isPartnerReady) {
      _remindPartnerToRefresh();
      return;
    }
    _recenterTo(app.partnerState.point, app.session.mapEngine, zoom: 15.6);
  }

  Future<void> _launchNavigation(
    BuildContext context,
    PartnerLiveState partner,
  ) async {
    final platform = Theme.of(context).platform;
    final gcj =
        CoordConverter.wgs84ToGcj02(partner.point.lat, partner.point.lng);
    final encodedName = Uri.encodeComponent(partner.placeName);
    final webAmapUri = Uri.parse(
      'https://uri.amap.com/marker?position=${gcj.lng},${gcj.lat}&name=$encodedName',
    );

    final List<Uri> candidates;
    if (platform == TargetPlatform.iOS) {
      candidates = [
        Uri.parse(
          'iosamap://navi?sourceApplication=lvleme&lat=${gcj.lat}&lon=${gcj.lng}&dev=0&style=2',
        ),
        Uri.parse(
          'https://maps.apple.com/?daddr=${partner.point.lat},${partner.point.lng}&q=$encodedName',
        ),
        webAmapUri,
      ];
    } else {
      candidates = [
        Uri.parse(
          'androidamap://navi?sourceApplication=lvleme&lat=${gcj.lat}&lon=${gcj.lng}&dev=0&style=2',
        ),
        webAmapUri,
      ];
    }

    var launched = false;
    for (final uri in candidates) {
      try {
        if (await canLaunchUrl(uri)) {
          final ok = await launchUrl(
            uri,
            mode: LaunchMode.externalApplication,
          );
          if (ok) {
            launched = true;
            break;
          }
        }
      } catch (_) {
        // Continue to next navigation fallback URI.
      }
    }

    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('未能打开外部地图导航，请确认已安装高德地图或系统地图应用'),
          duration: Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _sendQuickPoke(
    String stickerId, {
    required String partnerName,
  }) async {
    if (_isPoking) return;
    setState(() {
      _isPoking = true;
      _pokingStickerId = stickerId;
    });
    try {
      final isSolo = ref.read(lvAppProvider).session.isSoloMode;
      await ref.read(lvAppProvider.notifier).pokePartner(stickerId);
      if (!mounted) return;
      final preset = LvBrandCatalog.stickerPresetFor(stickerId);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isSolo
                ? '已记录「${preset.label}」到个人报备本'
                : '已向 $partnerName 发送「${preset.label}」',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isPoking = false;
          _pokingStickerId = null;
        });
      }
    }
  }

  Future<void> _refreshMyLocation() async {
    if (_isRefreshingSelf) return;
    setState(() => _isRefreshingSelf = true);
    try {
      await ref.read(lvAppProvider.notifier).refreshMyTelemetryNow();
      if (!mounted) return;
      final latest = ref.read(lvAppProvider);
      if (latest.hasMyRealLocation || latest.session.isDemoMode) {
        _recenterTo(latest.myState.point, latest.session.mapEngine);
      }
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            latest.hasMyRealLocation
                ? '已刷新本机定位与设备状态'
                : '尚未获取到本机定位，可在「权限体检」中开启定位权限',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isRefreshingSelf = false);
      }
    }
  }

  Future<void> _remindPartnerToRefresh() async {
    if (_isRefreshingPartner) return;
    setState(() => _isRefreshingPartner = true);
    try {
      await ref.read(lvAppProvider.notifier).refreshPartnerSnapshots();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已向对方发出位置同步提醒，稍等片刻哦'),
          duration: Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isRefreshingPartner = false);
      }
    }
  }

  Color _freshnessDotColor(DateTime updatedAt, LvAdaptiveColors adaptive) {
    final diff = DateTime.now().difference(updatedAt);
    if (diff.isNegative || diff.inMinutes < 5) {
      return adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep;
    }
    if (diff.inMinutes < 60) return LvColors.warningAmber;
    return adaptive.textMuted;
  }

  void _expandBottomSheet(double targetExtent) {
    if (!_sheetController.isAttached) return;
    _sheetController.animateTo(
      targetExtent,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _triggerEmergencyCall(BuildContext context) async {
    final partnerName = ref.read(lvAppProvider).partnerState.nickname;
    final sent = await showLvEmergencyConfirmDialog(
      context,
      partnerName: partnerName,
      onConfirm: (message) =>
          ref.read(lvAppProvider.notifier).sendEmergencyAlert(message),
    );
    if (sent && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已向对方发出紧急强提醒')),
      );
    }
  }

  Future<void> _showKeyMismatchVerifyDialog(BuildContext context) async {
    final app = ref.read(lvAppProvider);
    final warning = app.partnerKeyMismatchWarning;
    if (warning == null) return;
    final extendedCode = app.extendedSafetyFingerprint.trim();
    final shortCode = app.session.safetyFingerprint;
    final partnerName = app.partnerState.nickname;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final adaptive = ctx.lvColors;
        return Dialog(
          backgroundColor: adaptive.card,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: adaptive.hairline),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: adaptive.dangerSoft,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.gpp_maybe_rounded,
                          color: adaptive.dangerText,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '核对加密安全码',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '$warning\n\n如果 $partnerName 刚刚更换了新手机或重装了应用，请当面或通过电话核对下方安全码一致后再确认恢复同步。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.48,
                      color: adaptive.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: adaptive.cardElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: adaptive.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          extendedCode.isNotEmpty
                              ? '60 位扩展安全核对码'
                              : '双人安全核对码',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: adaptive.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SelectableText(
                          extendedCode.isNotEmpty ? extendedCode : shortCode,
                          style: TextStyle(
                            fontSize: extendedCode.isNotEmpty ? 13.5 : 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: extendedCode.isNotEmpty ? 1.1 : 2.2,
                            height: 1.55,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: LvTactileButton(
                          expanded: true,
                          label: '暂不确认',
                          backgroundColor: adaptive.cardElevated,
                          foregroundColor: adaptive.textPrimary,
                          borderColor: adaptive.hairline,
                          onPressed: () => Navigator.of(ctx).pop(false),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: LvTactileButton(
                          expanded: true,
                          label: '已核对，信任新密钥',
                          backgroundColor: LvColors.limePrimary,
                          foregroundColor: LvColors.charcoal,
                          onPressed: () => Navigator.of(ctx).pop(true),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (confirmed == true && mounted) {
      setState(() => _isConfirmingKeyChange = true);
      try {
        await ref.read(lvAppProvider.notifier).confirmPartnerKeyChange();
        if (mounted) {
          ScaffoldMessenger.of(this.context).showSnackBar(
            const SnackBar(
              content: Text('已确认伴侣新密钥，恢复端到端加密同步'),
              duration: Duration(seconds: 2),
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isConfirmingKeyChange = false);
        }
      }
    }
  }

  Future<void> _showMyMoodPickerSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: context.lvSurfaceBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final adaptive = ctx.lvColors;
          final snap = modalRef.watch(
            lvAppProvider.select(
              (s) => (
                moodId: s.myState.moodId,
                avatarImageB64: s.myState.avatarImageB64,
                avatarKey: s.myState.avatarKey,
                partnerName: s.partnerState.nickname,
                isSolo: s.session.isSoloMode,
              ),
            ),
          );

          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      LvAvatarView(
                        imageBase64: snap.avatarImageB64,
                        avatarKey: snap.avatarKey,
                        size: 42,
                        borderColor: LvColors.coral,
                        borderWidth: 2,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '更新我的此刻状态',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                                color: adaptive.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              snap.isSolo
                                  ? '选一个小心情，记录到我的个人时间线'
                                  : '选一个小心情，加密同步给 ${snap.partnerName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: adaptive.textSecondary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const spacing = 10.0;
                      final itemWidth =
                          (constraints.maxWidth - spacing * 2 - 1) / 3;
                      return Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: [
                          for (final mood in LvBrandCatalog.moods)
                            _MoodPickerTile(
                              preset: mood,
                              width: itemWidth,
                              selected: snap.moodId == mood.id,
                              onTap: () async {
                                await ref
                                    .read(lvAppProvider.notifier)
                                    .updateMyMood(mood.id);
                                if (ctx.mounted) Navigator.of(ctx).pop();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        '已更新我的状态为「${mood.label}」',
                                      ),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                }
                              },
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showSafetySheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: context.lvSurfaceBg,
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final adaptive = ctx.lvColors;
          final snap = modalRef.watch(
            lvAppProvider.select(
              (s) => (
                isDemo: s.session.isDemoMode,
                isSolo: s.session.isSoloMode,
                safetyFingerprint: s.session.safetyFingerprint,
                daysTogether: s.daysTogether,
                myAvatarKey: s.myState.avatarKey,
                myAvatarB64: s.myState.avatarImageB64,
                partnerAvatarKey: s.partnerState.avatarKey,
                partnerAvatarB64: s.partnerState.avatarImageB64,
              ),
            ),
          );

          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (snap.isSolo)
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        LvAvatarView(
                          imageBase64: snap.myAvatarB64,
                          avatarKey: snap.myAvatarKey,
                          size: 62,
                          borderColor: LvColors.limePrimary,
                          borderWidth: 3,
                          showShadow: true,
                        ),
                        const Positioned(
                          top: -4,
                          right: -8,
                          child: LvSparkleDoodle(
                            size: 20,
                            color: LvColors.coral,
                          ),
                        ),
                      ],
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        LvAvatarView(
                          imageBase64: snap.myAvatarB64,
                          avatarKey: snap.myAvatarKey,
                          size: 52,
                          borderColor: LvColors.coral,
                          borderWidth: 2.5,
                          showShadow: true,
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: LvCoupleHeartsDoodle(size: 46),
                        ),
                        LvAvatarView(
                          imageBase64: snap.partnerAvatarB64,
                          avatarKey: snap.partnerAvatarKey,
                          size: 52,
                          borderColor: LvColors.limeBright,
                          borderWidth: 2.5,
                          showShadow: true,
                        ),
                      ],
                    ),
                  const SizedBox(height: 14),
                  Text(
                    snap.isSolo
                        ? '单人本地守护中'
                        : (snap.isDemo ? '本地体验空间' : '在一起守护中'),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: adaptive.textPrimary,
                    ),
                  ),
                  if (!snap.isSolo && snap.daysTogether != null) ...[
                    const SizedBox(height: 6),
                    LvPillBadge(
                      label: '在一起第 ${snap.daysTogether} 天',
                      icon: Icons.favorite_rounded,
                      backgroundColor: adaptive.limeTint,
                      foregroundColor: adaptive.limeText,
                      fontSize: 11.5,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 4,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    snap.isSolo
                        ? '你的定位、足迹与手机使用记录均仅保存在本机，随时可绑定另一半开启端到端加密双人守护。'
                        : (snap.isDemo
                            ? '当前为体验模式，随时可切为单人真实模式，或在设置中连接真实双人同步。'
                            : '你们的位置、报备、聊天与照片均仅在彼此设备端加密与解密。'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: adaptive.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 16),
                  LvSurfaceCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: adaptive.limeTint,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            snap.isSolo
                                ? Icons.shield_rounded
                                : Icons.verified_user_rounded,
                            color: adaptive.limeText,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                snap.isSolo ? '本地隐私守护' : '双人安全核对码',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: adaptive.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                snap.isSolo
                                    ? '100% 本机存储'
                                    : snap.safetyFingerprint,
                                style: TextStyle(
                                  fontSize: snap.isSolo ? 16 : 18,
                                  fontWeight: FontWeight.w900,
                                  color: adaptive.textPrimary,
                                  letterSpacing: snap.isSolo ? 0.2 : 2.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                        LvPillBadge(
                          label: snap.isSolo
                              ? '单人模式'
                              : (snap.isDemo ? '体验' : '已验证'),
                          backgroundColor: adaptive.limeTint,
                          foregroundColor: adaptive.limeText,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (snap.isSolo) ...[
                    LvTactileButton(
                      expanded: true,
                      icon: Icons.favorite_rounded,
                      label: '邀请另一半配对',
                      backgroundColor: LvColors.limePrimary,
                      foregroundColor: LvColors.charcoal,
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const PairingScreen(),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                  ],
                  LvTactileButton(
                    expanded: true,
                    icon: Icons.tune_rounded,
                    label: '前往设置与隐私管理',
                    backgroundColor: snap.isSolo
                        ? adaptive.cardElevated
                        : (adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal),
                    foregroundColor: snap.isSolo
                        ? adaptive.textPrimary
                        : (adaptive.isDark ? LvColors.charcoal : Colors.white),
                    borderColor: snap.isSolo ? adaptive.hairline : null,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      widget.onOpenSettings();
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Narrow camera-recenter listener so unrelated state changes (chat, reports,
    // unread badge, typing) never run camera checks.
    ref.listen(
      lvAppProvider.select(
        (s) => (
          mapEngine: s.session.mapEngine,
          isSoloMode: s.session.isSoloMode,
          isDemoMode: s.session.isDemoMode,
          hasMyRealLocation: s.hasMyRealLocation,
          hasReceivedPartnerLocation: s.hasReceivedPartnerLocation,
        ),
      ),
      (previous, next) {
        if (previous == null) return;
        final latest = ref.read(lvAppProvider);
        if (previous.mapEngine != next.mapEngine ||
            previous.isSoloMode != next.isSoloMode) {
          final target = next.isSoloMode
              ? latest.myState.point
              : (next.isDemoMode || next.hasReceivedPartnerLocation
                  ? latest.partnerState.point
                  : latest.myState.point);
          _recenterTo(target, next.mapEngine, zoom: 15.0);
          return;
        }
        if (!previous.hasMyRealLocation &&
            next.hasMyRealLocation &&
            (next.isSoloMode || !next.hasReceivedPartnerLocation)) {
          _recenterTo(latest.myState.point, next.mapEngine, zoom: 15.5);
          return;
        }
        if (!previous.hasReceivedPartnerLocation &&
            next.hasReceivedPartnerLocation &&
            !next.isSoloMode) {
          _recenterTo(latest.partnerState.point, next.mapEngine, zoom: 15.2);
        }
      },
    );

    final adaptive = context.lvColors;
    final topPadding = MediaQuery.paddingOf(context).top;
    final modeSnap = ref.watch(
      lvAppProvider.select(
        (s) => (
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final double maxHeight = math.max(360.0, constraints.maxHeight);
        final double minSize = (114.0 / maxHeight).clamp(0.16, 0.25).toDouble();
        final double initialSize = (318.0 / maxHeight)
            .clamp(math.max(minSize + 0.10, 0.36), 0.52)
            .toDouble();
        final double maxSize = (500.0 / maxHeight)
            .clamp(math.max(initialSize + 0.14, 0.60), 0.78)
            .toDouble();

        // Sync initial height after the current frame so notifying
        // ValueListenableBuilder listeners never triggers markNeedsBuild during build.
        final double defaultPx = initialSize * maxHeight;
        if (!_hasUserDraggedSheet &&
            (_sheetHeightPxNotifier.value - defaultPx).abs() > 1.0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                !_hasUserDraggedSheet &&
                (_sheetHeightPxNotifier.value - defaultPx).abs() > 1.0) {
              _sheetHeightPxNotifier.value = defaultPx;
            }
          });
        }

        return Stack(
          children: [
            // 1. Full-bleed interactive dual-engine map (isolated from sheet drag
            //    & unread badge rebuilds!)
            Positioned.fill(
              child: _LiveMapCanvasSection(
                mapController: _mapController,
                enableNetworkTiles: widget.enableNetworkTiles,
                topErrorPadding: topPadding + (modeSnap.isDemo ? 116.0 : 66.0),
                bottomOverlayHeightListenable: _sheetHeightPxNotifier,
                onTapMyPin: (pt, engine) {
                  _recenterTo(pt, engine);
                  _showMyMoodPickerSheet(context);
                },
                onTapPartnerPin: (pt, engine) {
                  _recenterTo(pt, engine);
                  _expandBottomSheet(maxSize);
                },
                onTapTogetherPin: (pt, engine) {
                  _recenterTo(pt, engine, zoom: 16.0);
                  _expandBottomSheet(maxSize);
                },
              ),
            ),

            // 2. Top floating bar + collapsible demo strip + optional key-mismatch banner
            Positioned(
              top: topPadding + 10,
              left: 16,
              right: 16,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _LiveMapTopBar(
                    onTapStatus: () => _showSafetySheet(context),
                    onTapEmergency: () => _triggerEmergencyCall(context),
                    onTapChat: widget.onOpenChat,
                    onTapSettings: widget.onOpenSettings,
                  ),
                  if (modeSnap.isDemo) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: _demoStripExpanded
                            ? Container(
                                key: const ValueKey('demo-expanded'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: adaptive.card,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: adaptive.hairline,
                                    width: 1,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: (adaptive.isDark
                                              ? Colors.black
                                              : LvColors.charcoal)
                                          .withValues(
                                        alpha: adaptive.isDark ? 0.30 : 0.06,
                                      ),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _DemoActionPill(
                                        key: const ValueKey(
                                          'demo-connect-cloud-pill',
                                        ),
                                        icon: Icons.cloud_done_outlined,
                                        label: '连接云端双人配对',
                                        backgroundColor: adaptive.limeTint,
                                        foregroundColor: adaptive.limeText,
                                        iconColor: adaptive.limeText,
                                        onTap: () => Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                const AdvancedSecurityScreen(),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      _DemoActionPill(
                                        icon: Icons.play_arrow_rounded,
                                        label: '模拟对方移动/报备',
                                        backgroundColor: adaptive.surfaceBg,
                                        foregroundColor: adaptive.textPrimary,
                                        iconColor: adaptive.limeText,
                                        onTap: () async {
                                          await ref
                                              .read(lvAppProvider.notifier)
                                              .simulatePartnerNextEvent();
                                          if (!mounted) return;
                                          final latest =
                                              ref.read(lvAppProvider);
                                          _recenterTo(
                                            latest.partnerState.point,
                                            latest.session.mapEngine,
                                          );
                                        },
                                      ),
                                      const SizedBox(width: 5),
                                      _DemoActionPill(
                                        icon: Icons.notifications_active_outlined,
                                        label: '测试收到紧急响铃',
                                        backgroundColor: adaptive.surfaceBg,
                                        foregroundColor: adaptive.textPrimary,
                                        iconColor: LvColors.coral,
                                        onTap: () => ref
                                            .read(lvAppProvider.notifier)
                                            .simulateIncomingEmergency(),
                                      ),
                                      const SizedBox(width: 5),
                                      _DemoActionPill(
                                        key: const ValueKey(
                                          'demo-switch-solo-pill',
                                        ),
                                        icon: Icons.person_outline_rounded,
                                        label: '单人真实模式',
                                        backgroundColor: adaptive.surfaceBg,
                                        foregroundColor: adaptive.textPrimary,
                                        iconColor: adaptive.textSecondary,
                                        onTap: () => ref
                                            .read(lvAppProvider.notifier)
                                            .enterSoloMode(),
                                      ),
                                      const SizedBox(width: 4),
                                      GestureDetector(
                                        onTap: () => setState(
                                          () => _demoStripExpanded = false,
                                        ),
                                        child: Container(
                                          width: 24,
                                          height: 24,
                                          decoration: BoxDecoration(
                                            color: adaptive.surfaceBg,
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            Icons.keyboard_arrow_up_rounded,
                                            size: 16,
                                            color: adaptive.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : GestureDetector(
                                key: const ValueKey('demo-collapsed'),
                                onTap: () =>
                                    setState(() => _demoStripExpanded = true),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: adaptive.card,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: adaptive.hairline,
                                      width: 1,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: (adaptive.isDark
                                                ? Colors.black
                                                : LvColors.charcoal)
                                            .withValues(
                                          alpha: adaptive.isDark ? 0.28 : 0.06,
                                        ),
                                        blurRadius: 6,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.tune_rounded,
                                        size: 13,
                                        color: adaptive.limeText,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        '互动演示',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: adaptive.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        size: 15,
                                        color: adaptive.textSecondary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ],
                  _KeyMismatchSecurityBanner(
                    isConfirming: _isConfirmingKeyChange,
                    onTapVerify: () => _showKeyMismatchVerifyDialog(context),
                  ),
                ],
              ),
            ),

            // 3. Floating camera controls organically anchored above bottom sheet
            //    via ValueListenableBuilder -> ZERO FlutterMap rebuild on drag!
            ValueListenableBuilder<double>(
              valueListenable: _sheetHeightPxNotifier,
              builder: (context, sheetPx, child) {
                final clampedBottom = (sheetPx + 12.0)
                    .clamp(minSize * maxHeight + 12.0, maxHeight - 120.0)
                    .toDouble();
                return Positioned(
                  right: 16,
                  bottom: clampedBottom,
                  child: child!,
                );
              },
              child: _LiveMapCameraButtons(
                isSolo: modeSnap.isSolo,
                onFitBoth: () => _fitBothPartners(topPadding: topPadding),
                onLocatePartner: _locatePartner,
                onLocateMe: _locateMe,
              ),
            ),

            // 4. Silky DraggableScrollableSheet for Distance Banner,
            //    Partner/Self Card & Quick Pokes
            NotificationListener<DraggableScrollableNotification>(
              onNotification: (notification) {
                _hasUserDraggedSheet = true;
                final nextPx = notification.extent * maxHeight;
                if ((nextPx - _sheetHeightPxNotifier.value).abs() > 0.5) {
                  _sheetHeightPxNotifier.value = nextPx;
                }
                return false;
              },
              child: DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: initialSize,
                minChildSize: minSize,
                maxChildSize: maxSize,
                snap: true,
                snapSizes: [minSize, initialSize, maxSize],
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: adaptive.surfaceBg,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(26),
                      ),
                      border: Border(
                        top: BorderSide(
                          color: adaptive.hairline,
                          width: 1,
                        ),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: (adaptive.isDark
                                  ? Colors.black
                                  : LvColors.charcoal)
                              .withValues(
                            alpha: adaptive.isDark ? 0.35 : 0.07,
                          ),
                          blurRadius: 14,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
                    child: _LiveMapSheetBody(
                      scrollController: scrollController,
                      isRefreshingSelf: _isRefreshingSelf,
                      isRefreshingPartner: _isRefreshingPartner,
                      isPoking: _isPoking,
                      pokingStickerId: _pokingStickerId,
                      freshnessColorResolver: (dt) =>
                          _freshnessDotColor(dt, adaptive),
                      onOpenSafetySheet: () => _showSafetySheet(context),
                      onOpenMoodPicker: () => _showMyMoodPickerSheet(context),
                      onOpenChat: widget.onOpenChat,
                      onRefreshMyLocation: _refreshMyLocation,
                      onRemindPartner: _remindPartnerToRefresh,
                      onNavigateToPartner: (partner) =>
                          _launchNavigation(context, partner),
                      onSendQuickPoke: (stickerId, partnerName) =>
                          _sendQuickPoke(stickerId, partnerName: partnerName),
                      onRecenter: (pt, engine) => _recenterTo(pt, engine),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LiveMapCanvasSection extends ConsumerWidget {
  const _LiveMapCanvasSection({
    required this.mapController,
    required this.enableNetworkTiles,
    required this.topErrorPadding,
    required this.bottomOverlayHeightListenable,
    required this.onTapMyPin,
    required this.onTapPartnerPin,
    required this.onTapTogetherPin,
  });

  final MapController mapController;
  final bool enableNetworkTiles;
  final double topErrorPadding;
  final ValueListenable<double> bottomOverlayHeightListenable;
  final void Function(GeoPoint point, MapEngineType engine) onTapMyPin;
  final void Function(GeoPoint point, MapEngineType engine) onTapPartnerPin;
  final void Function(GeoPoint point, MapEngineType engine) onTapTogetherPin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snap = ref.watch(
      lvAppProvider.select(
        (s) => (
          engine: s.session.mapEngine,
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
          hasMyReal: s.hasMyRealLocation,
          hasPartnerLoc: s.hasReceivedPartnerLocation,
          myState: s.myState,
          partnerState: s.partnerState,
          geofences: s.geofences,
        ),
      ),
    );
    final distanceMeters = ref.watch(partnerDistanceMetersProvider);

    final adapter = MapProviderAdapter.forEngine(snap.engine);
    final isPartnerReady = !snap.isSolo && (snap.isDemo || snap.hasPartnerLoc);
    final showMyPin = snap.isSolo || snap.isDemo || snap.hasMyReal;
    final isTogether = !snap.isSolo &&
        isPartnerReady &&
        showMyPin &&
        distanceMeters != null &&
        distanceMeters < _kTogetherDistanceMeters;

    final GeoPoint mapCenterWgs;
    final double mapZoom;
    if (isPartnerReady && showMyPin) {
      mapCenterWgs = GeoPoint(
        (snap.myState.point.lat + snap.partnerState.point.lat) / 2,
        (snap.myState.point.lng + snap.partnerState.point.lng) / 2,
      );
      mapZoom = estimateZoomForDistance(distanceMeters ?? 0);
    } else if (isPartnerReady) {
      mapCenterWgs = snap.partnerState.point;
      mapZoom = 15.0;
    } else {
      mapCenterWgs = snap.myState.point;
      mapZoom = 14.8;
    }

    final markers = <Marker>[
      if (isTogether)
        Marker(
          point: adapter.toDisplayLatLng(mapCenterWgs),
          width: 148,
          height: 108,
          child: LvTogetherMapPin(
            key: const ValueKey('together-map-pin'),
            myState: snap.myState,
            partnerState: snap.partnerState,
            animateHalo: enableNetworkTiles,
            onTap: () => onTapTogetherPin(mapCenterWgs, snap.engine),
          ),
        )
      else ...[
        if (showMyPin)
          Marker(
            point: adapter.toDisplayLatLng(snap.myState.point),
            width: 152,
            height: 132,
            child: LvPartnerMapPin(
              state: snap.myState,
              isPartner: false,
              animateHalo: enableNetworkTiles,
              onTap: () => onTapMyPin(snap.myState.point, snap.engine),
            ),
          ),
        if (isPartnerReady)
          Marker(
            point: adapter.toDisplayLatLng(snap.partnerState.point),
            width: 152,
            height: 132,
            child: LvPartnerMapPin(
              state: snap.partnerState,
              isPartner: true,
              animateHalo: enableNetworkTiles,
              onTap: () =>
                  onTapPartnerPin(snap.partnerState.point, snap.engine),
            ),
          ),
      ],
    ];

    return LvMapCanvas(
      engineType: snap.engine,
      centerWgs: mapCenterWgs,
      zoom: mapZoom,
      mapController: mapController,
      markers: markers,
      geofences: snap.geofences,
      enableTiles: enableNetworkTiles,
      attributionPadding: const EdgeInsets.only(left: 14, bottom: 8),
      tileErrorBannerPadding: EdgeInsets.only(top: topErrorPadding),
      bottomOverlayHeightListenable: bottomOverlayHeightListenable,
    );
  }
}

class _LiveMapTopBar extends ConsumerWidget {
  const _LiveMapTopBar({
    required this.onTapStatus,
    required this.onTapEmergency,
    required this.onTapChat,
    required this.onTapSettings,
  });

  final VoidCallback onTapStatus;
  final VoidCallback onTapEmergency;
  final VoidCallback onTapChat;
  final VoidCallback onTapSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final adaptive = context.lvColors;
    final snap = ref.watch(
      lvAppProvider.select(
        (s) => (
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
          status: s.session.status,
          pausedUntil: s.session.pausedUntil,
          hasMyReal: s.hasMyRealLocation,
          hasPartnerLoc: s.hasReceivedPartnerLocation,
          myAvatarKey: s.myState.avatarKey,
          myAvatarB64: s.myState.avatarImageB64,
          partnerAvatarKey: s.partnerState.avatarKey,
          partnerAvatarB64: s.partnerState.avatarImageB64,
          unreadCount: s.unreadTimelineCount,
        ),
      ),
    );

    final isPaused = !snap.isSolo && snap.status == PairingStatus.paused;
    final pausedUntilLocal = snap.pausedUntil?.toLocal();
    final pausedUntilClock = pausedUntilLocal == null
        ? null
        : '${pausedUntilLocal.hour.toString().padLeft(2, '0')}:${pausedUntilLocal.minute.toString().padLeft(2, '0')}';

    final isPartnerReady = !snap.isSolo && (snap.isDemo || snap.hasPartnerLoc);
    final topStatusLabel = isPaused
        ? (pausedUntilClock != null
            ? '已暂停共享（至 $pausedUntilClock）'
            : '已暂停共享')
        : (snap.isSolo
            ? '个人守护'
            : (snap.isDemo ? '演示体验' : (isPartnerReady ? '已守护' : '等待同步')));
    final liveDotColor = isPaused
        ? LvColors.coral
        : (snap.isSolo
            ? (snap.hasMyReal ? LvColors.limeBright : LvColors.warningAmber)
            : (isPartnerReady ? LvColors.limeBright : LvColors.warningAmber));

    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: GestureDetector(
              key: isPaused ? const ValueKey('map-paused-status-pill') : null,
              onTap: isPaused ? onTapSettings : onTapStatus,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
                decoration: BoxDecoration(
                  color: isPaused ? adaptive.coralSoft : adaptive.card,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: isPaused
                        ? LvColors.coral
                            .withValues(alpha: adaptive.isDark ? 0.50 : 0.40)
                        : adaptive.hairline,
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                          .withValues(alpha: adaptive.isDark ? 0.30 : 0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (snap.isSolo)
                      LvAvatarView(
                        imageBase64: snap.myAvatarB64,
                        avatarKey: snap.myAvatarKey,
                        size: 26,
                        borderColor: adaptive.isDark
                            ? LvColors.limePrimary
                            : LvColors.limeDeep,
                        borderWidth: 1.5,
                        badge: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: liveDotColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: adaptive.card,
                              width: 1.5,
                            ),
                          ),
                        ),
                      )
                    else
                      LvCoupleAvatarStack(
                        myAvatarKey: snap.myAvatarKey,
                        myAvatarImageB64: snap.myAvatarB64,
                        partnerAvatarKey: snap.partnerAvatarKey,
                        partnerAvatarImageB64: snap.partnerAvatarB64,
                        avatarSize: 26,
                        statusDotColor: liveDotColor,
                      ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        topStatusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isPaused
                              ? adaptive.coralText
                              : adaptive.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Icon(
                      isPaused
                          ? Icons.pause_circle_rounded
                          : (snap.isSolo
                              ? Icons.shield_rounded
                              : Icons.verified_user_rounded),
                      color: isPaused ? adaptive.coralText : adaptive.limeText,
                      size: 15,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (snap.isSolo)
          _FloatingCircleBtn(
            key: const ValueKey('solo-map-pair-btn'),
            icon: Icons.favorite_rounded,
            iconColor: LvColors.coral,
            tooltip: '绑定另一半',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const PairingScreen(),
              ),
            ),
          )
        else
          _FloatingCircleBtn(
            icon: Icons.notifications_active_rounded,
            iconColor: LvColors.coral,
            tooltip: '紧急联系',
            onTap: onTapEmergency,
          ),
        const SizedBox(width: 8),
        _FloatingCircleBtn(
          icon: Icons.chat_bubble_outline_rounded,
          badgeCount: snap.unreadCount,
          tooltip: snap.isSolo ? '个人报备本' : '报备与聊天',
          onTap: onTapChat,
        ),
        const SizedBox(width: 8),
        _FloatingCircleBtn(
          icon: Icons.settings_outlined,
          tooltip: '设置与隐私',
          onTap: onTapSettings,
        ),
      ],
    );
  }
}

class _KeyMismatchSecurityBanner extends ConsumerWidget {
  const _KeyMismatchSecurityBanner({
    required this.isConfirming,
    required this.onTapVerify,
  });

  final bool isConfirming;
  final VoidCallback onTapVerify;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final warning = ref.watch(
      lvAppProvider.select((s) => s.partnerKeyMismatchWarning),
    );
    if (warning == null || warning.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    final adaptive = context.lvColors;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        key: const ValueKey('partner-key-mismatch-banner'),
        padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
        decoration: BoxDecoration(
          color: adaptive.dangerSoft,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: adaptive.dangerText.withValues(alpha: 0.35),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                  .withValues(alpha: adaptive.isDark ? 0.32 : 0.08),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            Icon(
              Icons.gpp_maybe_rounded,
              size: 18,
              color: adaptive.dangerText,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                warning,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: adaptive.dangerText,
                  height: 1.3,
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: isConfirming ? null : onTapVerify,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: adaptive.dangerText,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  isConfirming ? '确认中...' : '核对安全码',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: adaptive.isDark ? LvColors.charcoal : Colors.white,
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

class _LiveMapCameraButtons extends StatelessWidget {
  const _LiveMapCameraButtons({
    required this.isSolo,
    required this.onFitBoth,
    required this.onLocatePartner,
    required this.onLocateMe,
  });

  final bool isSolo;
  final VoidCallback onFitBoth;
  final VoidCallback onLocatePartner;
  final VoidCallback onLocateMe;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isSolo) ...[
          _FloatingCircleBtn(
            size: 48,
            icon: Icons.people_alt_rounded,
            backgroundColor: adaptive.card,
            iconColor: adaptive.textPrimary,
            borderColor: adaptive.hairline,
            tooltip: '双人同框',
            onTap: onFitBoth,
          ),
          const SizedBox(height: 10),
          _FloatingCircleBtn(
            key: const ValueKey('locate-partner-btn'),
            size: 48,
            icon: Icons.person_pin_circle_rounded,
            backgroundColor: adaptive.card,
            iconColor: adaptive.limeText,
            borderColor: adaptive.hairline,
            tooltip: '回到另一半位置',
            onTap: onLocatePartner,
          ),
          const SizedBox(height: 10),
        ],
        _FloatingCircleBtn(
          key: const ValueKey('locate-me-btn'),
          size: 48,
          icon: Icons.my_location_rounded,
          backgroundColor: adaptive.card,
          iconColor: adaptive.textPrimary,
          borderColor: adaptive.hairline,
          tooltip: '回到我的位置',
          onTap: onLocateMe,
        ),
      ],
    );
  }
}

class _LiveMapSheetBody extends ConsumerWidget {
  const _LiveMapSheetBody({
    required this.scrollController,
    required this.isRefreshingSelf,
    required this.isRefreshingPartner,
    required this.isPoking,
    required this.pokingStickerId,
    required this.freshnessColorResolver,
    required this.onOpenSafetySheet,
    required this.onOpenMoodPicker,
    required this.onOpenChat,
    required this.onRefreshMyLocation,
    required this.onRemindPartner,
    required this.onNavigateToPartner,
    required this.onSendQuickPoke,
    required this.onRecenter,
  });

  final ScrollController scrollController;
  final bool isRefreshingSelf;
  final bool isRefreshingPartner;
  final bool isPoking;
  final String? pokingStickerId;
  final Color Function(DateTime updatedAt) freshnessColorResolver;
  final VoidCallback onOpenSafetySheet;
  final VoidCallback onOpenMoodPicker;
  final VoidCallback onOpenChat;
  final VoidCallback onRefreshMyLocation;
  final VoidCallback onRemindPartner;
  final ValueChanged<PartnerLiveState> onNavigateToPartner;
  final void Function(String stickerId, String partnerName) onSendQuickPoke;
  final void Function(GeoPoint point, MapEngineType engine) onRecenter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final adaptive = context.lvColors;
    final snap = ref.watch(
      lvAppProvider.select(
        (s) => (
          isSolo: s.session.isSoloMode,
          isDemo: s.session.isDemoMode,
          status: s.session.status,
          mapEngine: s.session.mapEngine,
          safetyFingerprint: s.session.safetyFingerprint,
          daysTogether: s.daysTogether,
          hasMyRealLocation: s.hasMyRealLocation,
          hasReceivedPartnerLocation: s.hasReceivedPartnerLocation,
          myState: s.myState,
          partnerState: s.partnerState,
        ),
      ),
    );
    final distanceMeters = ref.watch(partnerDistanceMetersProvider);

    final isPaused = !snap.isSolo && snap.status == PairingStatus.paused;
    final isPartnerReady =
        !snap.isSolo && (snap.isDemo || snap.hasReceivedPartnerLocation);
    final showMyPin = snap.isSolo || snap.isDemo || snap.hasMyRealLocation;
    final isTogether = !snap.isSolo &&
        isPartnerReady &&
        showMyPin &&
        distanceMeters != null &&
        distanceMeters < _kTogetherDistanceMeters;

    final formattedDistance = snap.isSolo
        ? '个人守护中'
        : (distanceMeters == null
            ? '等待同步'
            : CoordConverter.formatDistance(distanceMeters));

    return SingleChildScrollView(
      controller: scrollController,
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Drag handle pill
          Center(
            child: Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: adaptive.textMuted.withValues(alpha: 0.32),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),

          // Signature Neon-Lime Banner (Solo Personal Guard vs Couple Distance)
          if (snap.isSolo)
            _SoloBannerCard(
              myState: snap.myState,
              hasRealLocation: snap.hasMyRealLocation,
              onTapCard: onOpenSafetySheet,
              onPairPartner: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const PairingScreen(),
                ),
              ),
            )
          else
            _DistanceBannerCard(
              distanceText: formattedDistance,
              isTogether: isTogether,
              isPaused: isPaused,
              statusLabel: isPaused
                  ? '已暂停共享'
                  : (snap.isDemo
                      ? '在一起守护中'
                      : (isPartnerReady ? '在一起守护中' : '等待同步')),
              daysTogether: snap.daysTogether,
              onTap: onOpenSafetySheet,
            ),
          const SizedBox(height: 10),

          // Solo Live Self Card OR Partner Location Card OR Warm Cloud Empty State
          if (snap.isSolo)
            _SoloMyStatusCard(
              myState: snap.myState,
              hasRealLocation: snap.hasMyRealLocation,
              updatedAgo: formatLocationFreshness(snap.myState.updatedAt),
              freshnessColor: freshnessColorResolver(snap.myState.updatedAt),
              isRefreshing: isRefreshingSelf,
              onRefresh: onRefreshMyLocation,
              onOpenChat: onOpenChat,
              onOpenPermissions: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const PermissionWizardScreen(),
                ),
              ),
              onFocusPin: snap.hasMyRealLocation || snap.isDemo
                  ? () => onRecenter(snap.myState.point, snap.mapEngine)
                  : onRefreshMyLocation,
            )
          else if (isPartnerReady)
            _PartnerStatusCard(
              partner: snap.partnerState,
              updatedAgo: formatLocationFreshness(snap.partnerState.updatedAt),
              freshnessColor:
                  freshnessColorResolver(snap.partnerState.updatedAt),
              isPoking: isPoking,
              onNavigate: () => onNavigateToPartner(snap.partnerState),
              onOpenChat: onOpenChat,
              onPoke: () =>
                  onSendQuickPoke('miss_you', snap.partnerState.nickname),
              onFocusPin: () =>
                  onRecenter(snap.partnerState.point, snap.mapEngine),
            )
          else
            _CloudWaitingPartnerCard(
              partner: snap.partnerState,
              isRefreshing: isRefreshingPartner,
              onRefresh: onRemindPartner,
              onOpenChat: onOpenChat,
            ),

          const SizedBox(height: 12),

          // Expanded section: tactile "我的状态" live mood trigger
          _MyMoodStripChip(
            myState: snap.myState,
            isSolo: snap.isSolo,
            onTap: onOpenMoodPicker,
          ),

          const SizedBox(height: 14),

          // Expanded section: tactile quick-poke / personal check-in strip
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              snap.isSolo ? '记一笔 · 快速日常打卡' : '戳一下 · 传递此刻的小关心',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: adaptive.textPrimary,
              ),
            ),
          ),
          SizedBox(
            height: 78,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: LvBrandCatalog.stickers.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, idx) {
                final sticker = LvBrandCatalog.stickers[idx];
                return _QuickPokeTile(
                  preset: sticker,
                  disabled: isPoking,
                  loading: isPoking && pokingStickerId == sticker.id,
                  onTap: () => onSendQuickPoke(
                    sticker.id,
                    snap.partnerState.nickname,
                  ),
                );
              },
            ),
          ),

          const SizedBox(height: 12),

          // Subtle privacy & fingerprint reassurance row
          GestureDetector(
            onTap: snap.isSolo
                ? () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const PairingScreen(),
                      ),
                    )
                : onOpenSafetySheet,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              decoration: BoxDecoration(
                color: adaptive.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: adaptive.hairline,
                  width: 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    snap.isSolo
                        ? Icons.favorite_outline_rounded
                        : Icons.verified_user_outlined,
                    size: 16,
                    color: snap.isSolo ? LvColors.coral : adaptive.limeText,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      snap.isSolo
                          ? '单人本地模式 · 数据仅存本机，随时可绑定另一半'
                          : '仅彼此可见 · 安全核对码 ${snap.safetyFingerprint}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: adaptive.textSecondary,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: adaptive.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SoloBannerCard extends StatelessWidget {
  const _SoloBannerCard({
    required this.myState,
    required this.hasRealLocation,
    required this.onTapCard,
    required this.onPairPartner,
  });

  final PartnerLiveState myState;
  final bool hasRealLocation;
  final VoidCallback onTapCard;
  final VoidCallback onPairPartner;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return GestureDetector(
      onTap: onTapCard,
      child: Container(
        key: const ValueKey('solo-banner-card'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          gradient: adaptive.limeBannerGradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: (adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep)
                .withValues(alpha: adaptive.isDark ? 0.28 : 0.18),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            LvAvatarView(
              imageBase64: myState.avatarImageB64,
              avatarKey: myState.avatarKey,
              size: 42,
              borderColor: adaptive.card,
              borderWidth: 2,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '${myState.nickname} · 个人守护',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: adaptive.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    hasRealLocation
                        ? myState.placeName
                        : '单人本地模式 · 开启定位即可记录实时足迹',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: adaptive.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onPairPartner,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color:
                      adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.favorite_rounded,
                      size: 12,
                      color: adaptive.isDark
                          ? LvColors.charcoal
                          : LvColors.limePrimary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '绑定另一半',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: adaptive.isDark ? LvColors.charcoal : Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SoloMyStatusCard extends StatelessWidget {
  const _SoloMyStatusCard({
    required this.myState,
    required this.hasRealLocation,
    required this.updatedAgo,
    required this.freshnessColor,
    required this.isRefreshing,
    required this.onRefresh,
    required this.onOpenChat,
    required this.onOpenPermissions,
    required this.onFocusPin,
  });

  final PartnerLiveState myState;
  final bool hasRealLocation;
  final String updatedAgo;
  final Color freshnessColor;
  final bool isRefreshing;
  final VoidCallback onRefresh;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenPermissions;
  final VoidCallback onFocusPin;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return LvSurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onFocusPin,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                LvAvatarView(
                  imageBase64: myState.avatarImageB64,
                  avatarKey: myState.avatarKey,
                  size: 42,
                  borderColor: LvColors.coral,
                  borderWidth: 2,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              hasRealLocation ? '我的实时位置' : '我的本机状态',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: adaptive.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LvPillBadge(
                            label: myState.motionMode.label,
                            backgroundColor: adaptive.limeTint,
                            foregroundColor: adaptive.limeText,
                            fontSize: 10,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          const Icon(
                            Icons.location_on_rounded,
                            size: 13,
                            color: LvColors.coral,
                          ),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              myState.placeName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: adaptive.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: freshnessColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              updatedAgo,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: adaptive.textMuted,
                                height: 1.1,
                              ),
                            ),
                          ),
                          if (myState.moodId != null &&
                              myState.moodId!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            LvMoodBadge(
                              moodId: myState.moodId!,
                              size: 22,
                              showLabel: true,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 11),

          // 3-column device metrics strip: Model | Network | Battery
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: adaptive.surfaceBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: adaptive.hairline, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _DeviceMetricChip(
                    icon: Icons.phone_iphone_rounded,
                    text: myState.deviceModel,
                  ),
                ),
                Container(width: 1, height: 14, color: adaptive.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: myState.networkKind == NetworkKind.wifi
                        ? Icons.wifi_rounded
                        : Icons.signal_cellular_alt_rounded,
                    text: myState.networkDisplay,
                  ),
                ),
                Container(width: 1, height: 14, color: adaptive.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: myState.isCharging
                        ? Icons.battery_charging_full_rounded
                        : Icons.battery_std_rounded,
                    iconColor: myState.batteryPct > 0 && myState.batteryPct <= 20
                        ? adaptive.dangerText
                        : (myState.batteryPct > 0
                            ? adaptive.limeText
                            : adaptive.textMuted),
                    text: myState.batteryPct > 0
                        ? '${myState.batteryPct}%'
                        : '--%',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Action row: Refresh GPS + Personal Report Diary + Permission Health
          Row(
            children: [
              LvTactileButton(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.my_location_rounded,
                label: '刷新定位',
                backgroundColor: adaptive.surfaceBg,
                foregroundColor: adaptive.textPrimary,
                borderColor: adaptive.hairline,
                loading: isRefreshing,
                onPressed: onRefresh,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LvTactileButton(
                  height: 44,
                  expanded: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  icon: Icons.auto_stories_rounded,
                  label: '个人报备本',
                  backgroundColor:
                      adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal,
                  foregroundColor:
                      adaptive.isDark ? LvColors.charcoal : Colors.white,
                  onPressed: onOpenChat,
                ),
              ),
              const SizedBox(width: 8),
              LvTactileButton(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.health_and_safety_outlined,
                label: '权限体检',
                backgroundColor: adaptive.surfaceBg,
                foregroundColor: adaptive.textPrimary,
                borderColor: adaptive.hairline,
                onPressed: onOpenPermissions,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DistanceBannerCard extends StatelessWidget {
  const _DistanceBannerCard({
    required this.distanceText,
    required this.statusLabel,
    required this.onTap,
    this.isTogether = false,
    this.isPaused = false,
    this.daysTogether,
  });

  final String distanceText;
  final String statusLabel;
  final bool isTogether;
  final bool isPaused;
  final int? daysTogether;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final Gradient bannerGradient = isTogether
        ? LinearGradient(
            colors: adaptive.isDark
                ? const [Color(0xFF3A221A), Color(0xFF223318)]
                : const [Color(0xFFFFF1E9), Color(0xFFECFBDA)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          )
        : adaptive.limeBannerGradient;

    final Color borderColor = isTogether
        ? LvColors.coral.withValues(alpha: adaptive.isDark ? 0.36 : 0.28)
        : (adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep)
            .withValues(alpha: adaptive.isDark ? 0.26 : 0.18);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          gradient: bannerGradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: Row(
          children: [
            const LvCoupleHeartsDoodle(size: 38),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isTogether)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '在一起啦 · 就在彼此身边',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: adaptive.coralText,
                          ),
                        ),
                      ],
                    )
                  else
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          '我们相距',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: adaptive.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            distanceText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: adaptive.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (daysTogether != null) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: adaptive.card,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: adaptive.hairline,
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.favorite_rounded,
                            size: 11,
                            color: LvColors.coral,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '在一起第 $daysTogether 天',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: adaptive.textPrimary,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: adaptive.card,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: adaptive.hairline,
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: isPaused
                          ? LvColors.coral
                          : (isTogether
                              ? LvColors.coral
                              : (adaptive.isDark
                                  ? LvColors.limePrimary
                                  : LvColors.limeDeep)),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    statusLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isPaused
                          ? adaptive.coralText
                          : adaptive.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PartnerStatusCard extends StatelessWidget {
  const _PartnerStatusCard({
    required this.partner,
    required this.updatedAgo,
    required this.freshnessColor,
    required this.isPoking,
    required this.onNavigate,
    required this.onOpenChat,
    required this.onPoke,
    required this.onFocusPin,
  });

  final PartnerLiveState partner;
  final String updatedAgo;
  final Color freshnessColor;
  final bool isPoking;
  final VoidCallback onNavigate;
  final VoidCallback onOpenChat;
  final VoidCallback onPoke;
  final VoidCallback onFocusPin;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return LvSurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onFocusPin,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                LvAvatarView(
                  imageBase64: partner.avatarImageB64,
                  avatarKey: partner.avatarKey,
                  size: 42,
                  borderColor: LvColors.limePrimary,
                  borderWidth: 2,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${partner.nickname} 在这里',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: adaptive.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LvPillBadge(
                            label: partner.motionMode.label,
                            backgroundColor: adaptive.limeTint,
                            foregroundColor: adaptive.limeText,
                            fontSize: 10,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          const Icon(
                            Icons.location_on_rounded,
                            size: 13,
                            color: LvColors.coral,
                          ),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              partner.placeName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: adaptive.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: freshnessColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              updatedAgo,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: adaptive.textMuted,
                                height: 1.1,
                              ),
                            ),
                          ),
                          if (partner.moodId != null &&
                              partner.moodId!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            LvMoodBadge(
                              moodId: partner.moodId!,
                              size: 22,
                              showLabel: true,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 11),

          // 3-column device metrics strip: Model | Network | Battery
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: adaptive.surfaceBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: adaptive.hairline, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _DeviceMetricChip(
                    icon: Icons.phone_iphone_rounded,
                    text: partner.deviceModel,
                  ),
                ),
                Container(width: 1, height: 14, color: adaptive.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: partner.networkKind == NetworkKind.wifi
                        ? Icons.wifi_rounded
                        : Icons.signal_cellular_alt_rounded,
                    text: partner.networkDisplay,
                  ),
                ),
                Container(width: 1, height: 14, color: adaptive.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: partner.isCharging
                        ? Icons.battery_charging_full_rounded
                        : Icons.battery_std_rounded,
                    iconColor:
                        partner.batteryPct > 0 && partner.batteryPct <= 20
                            ? adaptive.dangerText
                            : (partner.batteryPct > 0
                                ? adaptive.limeText
                                : adaptive.textMuted),
                    text: partner.batteryPct > 0
                        ? '${partner.batteryPct}%'
                        : '--%',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Action row: Navigate + Report & Chat + Quick Poke
          Row(
            children: [
              LvTactileButton(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 13),
                icon: Icons.near_me_outlined,
                label: '导航',
                backgroundColor: adaptive.surfaceBg,
                foregroundColor: adaptive.textPrimary,
                borderColor: adaptive.hairline,
                onPressed: onNavigate,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LvTactileButton(
                  height: 44,
                  expanded: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  icon: Icons.chat_bubble_outline_rounded,
                  label: '报备 & 聊天',
                  backgroundColor:
                      adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal,
                  foregroundColor:
                      adaptive.isDark ? LvColors.charcoal : Colors.white,
                  onPressed: onOpenChat,
                ),
              ),
              const SizedBox(width: 8),
              LvTactileButton(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.favorite_border_rounded,
                label: '戳一戳',
                backgroundColor: adaptive.surfaceBg,
                foregroundColor: adaptive.textPrimary,
                borderColor: adaptive.hairline,
                loading: isPoking,
                onPressed: onPoke,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CloudWaitingPartnerCard extends StatelessWidget {
  const _CloudWaitingPartnerCard({
    required this.partner,
    required this.isRefreshing,
    required this.onRefresh,
    required this.onOpenChat,
  });

  final PartnerLiveState partner;
  final bool isRefreshing;
  final VoidCallback onRefresh;
  final VoidCallback onOpenChat;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return LvSurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              LvAvatarView(
                imageBase64: partner.avatarImageB64,
                avatarKey: partner.avatarKey,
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
                      '等待 Ta 开启实时定位...',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: adaptive.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '对方打开绿了么并开启定位权限后，位置与手机状态会自动同步到这里。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: adaptive.textSecondary,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: LvTactileButton(
                  height: 44,
                  expanded: true,
                  icon: Icons.refresh_rounded,
                  label: '提醒 Ta 刷新定位',
                  backgroundColor: LvColors.limePrimary,
                  foregroundColor: LvColors.charcoal,
                  loading: isRefreshing,
                  onPressed: onRefresh,
                ),
              ),
              const SizedBox(width: 8),
              LvTactileButton(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                icon: Icons.chat_bubble_outline_rounded,
                label: '聊一句',
                backgroundColor: adaptive.cardElevated,
                foregroundColor: adaptive.textPrimary,
                borderColor: adaptive.hairline,
                onPressed: onOpenChat,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _QuickPokeTile extends StatelessWidget {
  const _QuickPokeTile({
    required this.preset,
    required this.onTap,
    this.disabled = false,
    this.loading = false,
  });

  final LvStickerPreset preset;
  final VoidCallback onTap;
  final bool disabled;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Semantics(
      button: true,
      enabled: !disabled,
      label: loading ? '正在发送${preset.label}' : preset.label,
      child: GestureDetector(
        onTap: disabled ? null : onTap,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 140),
          opacity: disabled && !loading ? 0.52 : 1.0,
          child: Container(
            width: 78,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            decoration: BoxDecoration(
              color: loading ? adaptive.limeTint : adaptive.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: loading
                    ? adaptive.limeText.withValues(alpha: 0.4)
                    : adaptive.hairline,
                width: 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 34,
                  height: 34,
                  child: Center(
                    child: loading
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: adaptive.limeText,
                            ),
                          )
                        : LvStickerBadge(stickerId: preset.id, size: 34),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  loading ? '发送中' : preset.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: loading ? adaptive.limeText : adaptive.textPrimary,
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

class _DemoActionPill extends StatelessWidget {
  const _DemoActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.iconColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: adaptive.hairline, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: iconColor),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: foregroundColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingCircleBtn extends StatelessWidget {
  const _FloatingCircleBtn({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = 44,
    this.backgroundColor,
    this.iconColor,
    this.borderColor,
    this.badgeCount = 0,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final double size;
  final Color? backgroundColor;
  final Color? iconColor;
  final Color? borderColor;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final resolvedBg = backgroundColor ?? adaptive.card;
    final resolvedIcon = iconColor ?? adaptive.textPrimary;
    final resolvedBorder = borderColor ?? adaptive.hairline;

    return Tooltip(
      message: tooltip ?? '',
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: resolvedBg,
                  shape: BoxShape.circle,
                  border: Border.all(color: resolvedBorder, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                          .withValues(alpha: adaptive.isDark ? 0.32 : 0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Icon(icon, color: resolvedIcon, size: size >= 48 ? 21 : 19),
              ),
              if (badgeCount > 0)
                Positioned(
                  top: -2,
                  right: -3,
                  child: Container(
                    key: const ValueKey('map-chat-unread-badge'),
                    constraints: const BoxConstraints(
                      minWidth: 18,
                      minHeight: 18,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 4.5),
                    decoration: BoxDecoration(
                      color: LvColors.coral,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: adaptive.card, width: 1.8),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      badgeCount > 99 ? '99+' : '$badgeCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeviceMetricChip extends StatelessWidget {
  const _DeviceMetricChip({
    required this.icon,
    required this.text,
    this.iconColor,
  });

  final IconData icon;
  final String text;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 14, color: iconColor ?? adaptive.textPrimary),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: adaptive.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MyMoodStripChip extends StatelessWidget {
  const _MyMoodStripChip({
    required this.myState,
    required this.onTap,
    this.isSolo = false,
  });

  final PartnerLiveState myState;
  final VoidCallback onTap;
  final bool isSolo;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final hasMood = myState.moodId != null && myState.moodId!.isNotEmpty;
    return LvSurfaceCard(
      key: const ValueKey('my-mood-chip'),
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: onTap,
      child: Row(
        children: [
          LvAvatarView(
            imageBase64: myState.avatarImageB64,
            avatarKey: myState.avatarKey,
            size: 30,
            borderColor: LvColors.coral,
            borderWidth: 1.8,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '我的状态',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: adaptive.textPrimary,
                  ),
                ),
                Text(
                  isSolo
                      ? '点此更新此刻心情，记录到个人报备本'
                      : '点此更新此刻心情，让 Ta 一眼看见',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: adaptive.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (hasMood)
            LvMoodBadge(
              moodId: myState.moodId!,
              size: 22,
              showLabel: true,
            )
          else
            LvPillBadge(
              label: '去设置',
              backgroundColor: adaptive.limeTint,
              foregroundColor: adaptive.limeText,
              fontSize: 11,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            ),
          const SizedBox(width: 4),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: adaptive.textMuted,
          ),
        ],
      ),
    );
  }
}

class _MoodPickerTile extends StatelessWidget {
  const _MoodPickerTile({
    required this.preset,
    required this.width,
    required this.selected,
    required this.onTap,
  });

  final LvMoodPreset preset;
  final double width;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final selectedBg = adaptive.isDark
        ? adaptive.limeTint
        : preset.tintColor;
    final selectedBorder =
        adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? selectedBg : adaptive.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? selectedBorder : adaptive.hairline,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LvMoodBadge(
                  moodId: preset.id,
                  size: 38,
                  showLabel: false,
                ),
                const SizedBox(height: 7),
                Text(
                  preset.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected && !adaptive.isDark
                        ? LvColors.charcoal
                        : adaptive.textPrimary,
                  ),
                ),
              ],
            ),
            if (selected)
              Positioned(
                top: -4,
                right: 0,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: adaptive.isDark
                        ? LvColors.limePrimary
                        : LvColors.charcoal,
                    shape: BoxShape.circle,
                    border: Border.all(color: adaptive.card, width: 1.5),
                  ),
                  child: Icon(
                    Icons.check_rounded,
                    size: 11,
                    color: adaptive.isDark
                        ? LvColors.charcoal
                        : LvColors.limePrimary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
