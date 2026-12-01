import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/pairing_screen.dart';
import '../auth_pairing/permission_wizard_screen.dart';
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

/// Primary live couple location map screen with intimate top floating bar,
/// tactile animated avatar pins, and a silky draggable bottom sheet.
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
  AnimationController? _cameraAnimController;

  double? _currentSheetExtent;
  bool _demoStripExpanded = true;
  bool _isRefreshingPartner = false;
  bool _isRefreshingSelf = false;
  bool _isPoking = false;

  @override
  void dispose() {
    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;
    _sheetController.dispose();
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
    final sameCenter =
        (startCenter.latitude - dest.latitude).abs() < 1e-6 &&
        (startCenter.longitude - dest.longitude).abs() < 1e-6;
    if (sameCenter && (startZoom - clampedZoom).abs() < 0.02) {
      return;
    }

    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;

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
  void _fitBothPartners({
    required LvAppState app,
    required bool isPartnerReady,
    required bool showMyPin,
    required double topPadding,
    required double sheetHeight,
  }) {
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

  Future<void> _launchNavigation(PartnerLiveState partner) async {
    final gcj =
        CoordConverter.wgs84ToGcj02(partner.point.lat, partner.point.lng);
    final amapUri = Uri.parse(
      'androidamap://navi?sourceApplication=lvleme&lat=${gcj.lat}&lon=${gcj.lng}&dev=0&style=2',
    );
    final webUri = Uri.parse(
      'https://uri.amap.com/marker?position=${gcj.lng},${gcj.lat}&name=${Uri.encodeComponent(partner.placeName)}',
    );
    if (await canLaunchUrl(amapUri)) {
      await launchUrl(amapUri, mode: LaunchMode.externalApplication);
    } else if (await canLaunchUrl(webUri)) {
      await launchUrl(webUri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _sendQuickPoke(
    String stickerId, {
    required String partnerName,
  }) async {
    if (_isPoking) return;
    setState(() => _isPoking = true);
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
        setState(() => _isPoking = false);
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
      _recenterTo(latest.myState.point, latest.session.mapEngine);
      ScaffoldMessenger.of(context).showSnackBar(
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

  Color _freshnessDotColor(DateTime updatedAt) {
    final diff = DateTime.now().difference(updatedAt);
    if (diff.isNegative || diff.inMinutes < 5) return LvColors.limeDeep;
    if (diff.inMinutes < 60) return LvColors.warningAmber;
    return LvColors.textMuted;
  }

  void _expandBottomSheet(double targetExtent) {
    if (!_sheetController.isAttached) return;
    _sheetController.animateTo(
      targetExtent,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _showMyMoodPickerSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: LvColors.surfaceBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final currentApp = modalRef.watch(lvAppProvider);
          final selectedMoodId = currentApp.myState.moodId;
          final partnerName = currentApp.partnerState.nickname;

          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      LvAvatarView(
                        imageBase64: currentApp.myState.avatarImageB64,
                        avatarKey: currentApp.myState.avatarKey,
                        size: 42,
                        borderColor: LvColors.coral,
                        borderWidth: 2,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '更新我的此刻状态',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                                color: LvColors.charcoal,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              currentApp.session.isSoloMode
                                  ? '选一个小心情，记录到我的个人时间线'
                                  : '选一个小心情，加密同步给 $partnerName',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: LvColors.textSecondary,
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
                              selected: selectedMoodId == mood.id,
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
      backgroundColor: LvColors.surfaceBg,
      builder: (ctx) => Consumer(
        builder: (ctx, modalRef, _) {
          final currentApp = modalRef.watch(lvAppProvider);
          final isDemo = currentApp.session.isDemoMode;
          final isSolo = currentApp.session.isSoloMode;
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isSolo)
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        LvAvatarView(
                          imageBase64: currentApp.myState.avatarImageB64,
                          avatarKey: currentApp.myState.avatarKey,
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
                          imageBase64: currentApp.myState.avatarImageB64,
                          avatarKey: currentApp.myState.avatarKey,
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
                          imageBase64: currentApp.partnerState.avatarImageB64,
                          avatarKey: currentApp.partnerState.avatarKey,
                          size: 52,
                          borderColor: LvColors.limeBright,
                          borderWidth: 2.5,
                          showShadow: true,
                        ),
                      ],
                    ),
                  const SizedBox(height: 14),
                  Text(
                    isSolo
                        ? '单人本地守护中'
                        : (isDemo ? '本地体验空间' : '在一起守护中'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: LvColors.charcoal,
                    ),
                  ),
                  if (!isSolo && currentApp.daysTogether != null) ...[
                    const SizedBox(height: 6),
                    LvPillBadge(
                      label: '在一起第 ${currentApp.daysTogether} 天',
                      icon: Icons.favorite_rounded,
                      backgroundColor: LvColors.limeTint,
                      foregroundColor: LvColors.charcoal,
                      fontSize: 11.5,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 4,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    isSolo
                        ? '你的定位、足迹与手机使用记录均仅保存在本机，随时可绑定另一半开启端到端加密双人守护。'
                        : (isDemo
                            ? '当前为体验模式，随时可切为单人真实模式，或在设置中连接真实双人同步。'
                            : '你们的位置、报备、聊天与照片均仅在彼此设备端加密与解密。'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      color: LvColors.textSecondary,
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
                            color: LvColors.limeTint,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            isSolo
                                ? Icons.shield_rounded
                                : Icons.verified_user_rounded,
                            color: LvColors.limeDeep,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isSolo ? '本地隐私守护' : '双人安全核对码',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: LvColors.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                isSolo
                                    ? '100% 本机存储'
                                    : currentApp.session.safetyFingerprint,
                                style: TextStyle(
                                  fontSize: isSolo ? 16 : 18,
                                  fontWeight: FontWeight.w900,
                                  color: LvColors.charcoal,
                                  letterSpacing: isSolo ? 0.2 : 2.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                        LvPillBadge(
                          label: isSolo ? '单人模式' : (isDemo ? '体验' : '已验证'),
                          backgroundColor: LvColors.limeTint,
                          foregroundColor: LvColors.limeDeep,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (isSolo) ...[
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
                    backgroundColor:
                        isSolo ? LvColors.cardWhite : LvColors.charcoal,
                    foregroundColor:
                        isSolo ? LvColors.charcoal : Colors.white,
                    borderColor: isSolo ? LvColors.cardBorder : null,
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

  Future<void> _showEmergencyDialog(BuildContext context) async {
    final ctrl = TextEditingController(text: '请马上回复我！有急事找你');
    try {
      final send = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: const Row(
            children: [
              LvRingingBellIllustration(size: 38),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  '发起紧急联系',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '对方手机即使处于静音状态，也会收到全屏响铃提醒（需对方已开启通知权限）。',
                style: TextStyle(
                  fontSize: 13,
                  color: LvColors.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: ctrl,
                maxLength: 40,
                decoration: const InputDecoration(hintText: '写一句简短的紧急留言...'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('先不发'),
            ),
            LvTactileButton(
              backgroundColor: LvColors.limePrimary,
              foregroundColor: LvColors.charcoal,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              label: '立即响铃呼叫',
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (send == true) {
        await ref.read(lvAppProvider.notifier).sendEmergencyAlert(ctrl.text);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已向对方发出紧急强提醒')),
          );
        }
      }
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<LvAppState>(lvAppProvider, (previous, next) {
      if (previous == null) return;
      if (previous.session.mapEngine != next.session.mapEngine) {
        final target = next.session.isSoloMode
            ? next.myState.point
            : (next.session.isDemoMode || next.hasReceivedPartnerLocation
                ? next.partnerState.point
                : next.myState.point);
        _recenterTo(target, next.session.mapEngine, zoom: 15.0);
        return;
      }
      if (previous.session.isSoloMode != next.session.isSoloMode) {
        final target = next.session.isSoloMode
            ? next.myState.point
            : (next.session.isDemoMode || next.hasReceivedPartnerLocation
                ? next.partnerState.point
                : next.myState.point);
        _recenterTo(target, next.session.mapEngine, zoom: 15.0);
        return;
      }
      if (!previous.hasMyRealLocation &&
          next.hasMyRealLocation &&
          (next.session.isSoloMode || !next.hasReceivedPartnerLocation)) {
        _recenterTo(next.myState.point, next.session.mapEngine, zoom: 15.5);
        return;
      }
      if (!previous.hasReceivedPartnerLocation &&
          next.hasReceivedPartnerLocation &&
          !next.session.isSoloMode) {
        _recenterTo(
          next.partnerState.point,
          next.session.mapEngine,
          zoom: 15.2,
        );
      }
    });

    final app = ref.watch(lvAppProvider);
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);
    final isSolo = app.session.isSoloMode;
    final isPartnerReady =
        !isSolo && (app.session.isDemoMode || app.hasReceivedPartnerLocation);
    final showMyPin = isSolo || app.session.isDemoMode || app.hasMyRealLocation;

    final GeoPoint mapCenterWgs;
    final double mapZoom;
    if (isPartnerReady && showMyPin) {
      mapCenterWgs = GeoPoint(
        (app.myState.point.lat + app.partnerState.point.lat) / 2,
        (app.myState.point.lng + app.partnerState.point.lng) / 2,
      );
      mapZoom = estimateZoomForDistance(app.distanceMeters);
    } else if (isPartnerReady) {
      mapCenterWgs = app.partnerState.point;
      mapZoom = 15.0;
    } else {
      mapCenterWgs = app.myState.point;
      mapZoom = 14.8;
    }

    final topPadding = MediaQuery.of(context).padding.top;
    final topStatusLabel = isSolo
        ? '个人守护'
        : (app.session.isDemoMode
            ? '演示体验'
            : (isPartnerReady ? '已守护' : '等待同步'));
    final liveDotColor = isSolo
        ? (app.hasMyRealLocation ? LvColors.limeBright : LvColors.warningAmber)
        : (isPartnerReady ? LvColors.limeBright : LvColors.warningAmber);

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
        final double effectiveExtent =
            (_currentSheetExtent ?? initialSize).clamp(minSize, maxSize).toDouble();
        final recenterBottom = (effectiveExtent * maxHeight) + 12.0;

        final markers = <Marker>[
          if (showMyPin)
            Marker(
              point: adapter.toDisplayLatLng(app.myState.point),
              width: 152,
              height: 132,
              child: LvPartnerMapPin(
                state: app.myState,
                isPartner: false,
                animateHalo: widget.enableNetworkTiles,
                onTap: () {
                  _recenterTo(app.myState.point, app.session.mapEngine);
                  _showMyMoodPickerSheet(context);
                },
              ),
            ),
          if (isPartnerReady)
            Marker(
              point: adapter.toDisplayLatLng(app.partnerState.point),
              width: 152,
              height: 132,
              child: LvPartnerMapPin(
                state: app.partnerState,
                isPartner: true,
                animateHalo: widget.enableNetworkTiles,
                onTap: () {
                  _recenterTo(app.partnerState.point, app.session.mapEngine);
                  _expandBottomSheet(maxSize);
                },
              ),
            ),
        ];

        return Stack(
          children: [
            // Full-bleed interactive dual-engine map
            Positioned.fill(
              child: LvMapCanvas(
                engineType: app.session.mapEngine,
                centerWgs: mapCenterWgs,
                zoom: mapZoom,
                mapController: _mapController,
                markers: markers,
                geofences: app.geofences,
                enableTiles: widget.enableNetworkTiles,
              ),
            ),

            // Clean, intimate top floating bar (zero developer jargon)
            Positioned(
              top: topPadding + 10,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => _showSafetySheet(context),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
                      decoration: BoxDecoration(
                        color: LvColors.cardWhite,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: LvColors.cardBorder,
                          width: 1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: LvColors.charcoal.withValues(alpha: 0.08),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isSolo)
                            LvAvatarView(
                              imageBase64: app.myState.avatarImageB64,
                              avatarKey: app.myState.avatarKey,
                              size: 26,
                              borderColor: LvColors.limeDeep,
                              borderWidth: 1.5,
                              badge: Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  color: liveDotColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            )
                          else
                            LvCoupleAvatarStack(
                              myAvatarKey: app.myState.avatarKey,
                              myAvatarImageB64: app.myState.avatarImageB64,
                              partnerAvatarKey: app.partnerState.avatarKey,
                              partnerAvatarImageB64:
                                  app.partnerState.avatarImageB64,
                              avatarSize: 26,
                              statusDotColor: liveDotColor,
                            ),
                          const SizedBox(width: 8),
                          Text(
                            topStatusLabel,
                            style: const TextStyle(
                              color: LvColors.charcoal,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Icon(
                            isSolo
                                ? Icons.shield_rounded
                                : Icons.verified_user_rounded,
                            color: LvColors.limeDeep,
                            size: 15,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (isSolo)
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
                      onTap: () => _showEmergencyDialog(context),
                    ),
                  const SizedBox(width: 8),
                  _FloatingCircleBtn(
                    icon: Icons.chat_bubble_outline_rounded,
                    badgeCount: app.unreadTimelineCount,
                    tooltip: isSolo ? '个人报备本' : '报备与聊天',
                    onTap: widget.onOpenChat,
                  ),
                  const SizedBox(width: 8),
                  _FloatingCircleBtn(
                    icon: Icons.settings_outlined,
                    tooltip: '设置与隐私',
                    onTap: widget.onOpenSettings,
                  ),
                ],
              ),
            ),

            // Sleek collapsible demo showcase strip (only in demo mode)
            if (app.session.isDemoMode)
              Positioned(
                top: topPadding + 60,
                left: 16,
                right: 16,
                child: Align(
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
                              color: LvColors.cardWhite,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: LvColors.cardBorder,
                                width: 1,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: LvColors.charcoal
                                      .withValues(alpha: 0.06),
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
                                    icon: Icons.play_arrow_rounded,
                                    label: '模拟对方移动/报备',
                                    backgroundColor: LvColors.surfaceBg,
                                    foregroundColor: LvColors.charcoal,
                                    iconColor: LvColors.limeDeep,
                                    onTap: () async {
                                      await ref
                                          .read(lvAppProvider.notifier)
                                          .simulatePartnerNextEvent();
                                      if (!mounted) return;
                                      final latest = ref.read(lvAppProvider);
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
                                    backgroundColor: LvColors.surfaceBg,
                                    foregroundColor: LvColors.charcoal,
                                    iconColor: LvColors.coral,
                                    onTap: () => ref
                                        .read(lvAppProvider.notifier)
                                        .simulateIncomingEmergency(),
                                  ),
                                  const SizedBox(width: 5),
                                  _DemoActionPill(
                                    key: const ValueKey('demo-switch-solo-pill'),
                                    icon: Icons.person_outline_rounded,
                                    label: '单人真实模式',
                                    backgroundColor: LvColors.surfaceBg,
                                    foregroundColor: LvColors.charcoal,
                                    iconColor: LvColors.charcoalSoft,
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
                                      decoration: const BoxDecoration(
                                        color: LvColors.surfaceBg,
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.keyboard_arrow_up_rounded,
                                        size: 16,
                                        color: LvColors.textSecondary,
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
                                color: LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: LvColors.cardBorder,
                                  width: 1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: LvColors.charcoal
                                        .withValues(alpha: 0.06),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.tune_rounded,
                                    size: 13,
                                    color: LvColors.limeDeep,
                                  ),
                                  SizedBox(width: 5),
                                  Text(
                                    '互动演示',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: LvColors.charcoal,
                                    ),
                                  ),
                                  SizedBox(width: 2),
                                  Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 15,
                                    color: LvColors.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
              ),

            // Floating camera controls organically anchored above the bottom sheet
            Positioned(
              right: 16,
              bottom: recenterBottom,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isSolo) ...[
                    _FloatingCircleBtn(
                      icon: Icons.people_alt_rounded,
                      backgroundColor: Colors.white,
                      iconColor: LvColors.charcoal,
                      borderColor: LvColors.cardBorder,
                      tooltip: '双人同框',
                      onTap: () => _fitBothPartners(
                        app: app,
                        isPartnerReady: isPartnerReady,
                        showMyPin: showMyPin,
                        topPadding: topPadding,
                        sheetHeight: effectiveExtent * maxHeight,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  _FloatingCircleBtn(
                    icon: Icons.my_location_rounded,
                    backgroundColor: Colors.white,
                    iconColor: LvColors.charcoal,
                    borderColor: LvColors.cardBorder,
                    tooltip: isPartnerReady ? '回到另一半位置' : '回到我的位置',
                    onTap: () {
                      if (isSolo && !app.hasMyRealLocation) {
                        _refreshMyLocation();
                      } else {
                        _recenterTo(
                          isPartnerReady
                              ? app.partnerState.point
                              : app.myState.point,
                          app.session.mapEngine,
                        );
                      }
                    },
                  ),
                ],
              ),
            ),

            // Silky DraggableScrollableSheet for Distance Banner, Partner/Self Card & Quick Pokes
            NotificationListener<DraggableScrollableNotification>(
              onNotification: (notification) {
                if ((_currentSheetExtent == null) ||
                    (notification.extent - _currentSheetExtent!).abs() >
                        0.005) {
                  setState(() => _currentSheetExtent = notification.extent);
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
                      color: LvColors.surfaceBg,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(26),
                      ),
                      border: const Border(
                        top: BorderSide(
                          color: LvColors.cardBorder,
                          width: 1,
                        ),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: LvColors.charcoal.withValues(alpha: 0.07),
                          blurRadius: 14,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
                    child: SingleChildScrollView(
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
                                color: LvColors.charcoal.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                          ),

                          // Signature Neon-Lime Banner (Solo Personal Guard vs Couple Distance)
                          if (isSolo)
                            _SoloBannerCard(
                              myState: app.myState,
                              hasRealLocation: app.hasMyRealLocation,
                              onTapCard: () => _showSafetySheet(context),
                              onPairPartner: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const PairingScreen(),
                                ),
                              ),
                            )
                          else
                            _DistanceBannerCard(
                              distanceText: app.formattedDistance,
                              statusLabel: app.session.isDemoMode
                                  ? '在一起守护中'
                                  : (isPartnerReady ? '在一起守护中' : '等待同步'),
                              daysTogether: app.daysTogether,
                              onTap: () => _showSafetySheet(context),
                            ),
                          const SizedBox(height: 10),

                          // Solo Live Self Card OR Partner Location Card OR Warm Cloud Empty State
                          if (isSolo)
                            _SoloMyStatusCard(
                              myState: app.myState,
                              hasRealLocation: app.hasMyRealLocation,
                              updatedAgo: formatLocationFreshness(
                                app.myState.updatedAt,
                              ),
                              freshnessColor: _freshnessDotColor(
                                app.myState.updatedAt,
                              ),
                              isRefreshing: _isRefreshingSelf,
                              onRefresh: _refreshMyLocation,
                              onOpenChat: widget.onOpenChat,
                              onOpenPermissions: () =>
                                  Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      const PermissionWizardScreen(),
                                ),
                              ),
                              onFocusPin: () => _recenterTo(
                                app.myState.point,
                                app.session.mapEngine,
                              ),
                            )
                          else if (isPartnerReady)
                            _PartnerStatusCard(
                              partner: app.partnerState,
                              updatedAgo: formatLocationFreshness(
                                app.partnerState.updatedAt,
                              ),
                              freshnessColor: _freshnessDotColor(
                                app.partnerState.updatedAt,
                              ),
                              isPoking: _isPoking,
                              onNavigate: () =>
                                  _launchNavigation(app.partnerState),
                              onOpenChat: widget.onOpenChat,
                              onPoke: () => _sendQuickPoke(
                                'miss_you',
                                partnerName: app.partnerState.nickname,
                              ),
                              onFocusPin: () => _recenterTo(
                                app.partnerState.point,
                                app.session.mapEngine,
                              ),
                            )
                          else
                            _CloudWaitingPartnerCard(
                              partner: app.partnerState,
                              isRefreshing: _isRefreshingPartner,
                              onRefresh: _remindPartnerToRefresh,
                              onOpenChat: widget.onOpenChat,
                            ),

                          const SizedBox(height: 12),

                          // Expanded section: tactile "我的状态" live mood trigger
                          _MyMoodStripChip(
                            myState: app.myState,
                            isSolo: isSolo,
                            onTap: () => _showMyMoodPickerSheet(context),
                          ),

                          const SizedBox(height: 14),

                          // Expanded section: tactile quick-poke / personal check-in strip
                          Padding(
                            padding: const EdgeInsets.only(left: 4, bottom: 8),
                            child: Text(
                              isSolo
                                  ? '记一笔 · 快速日常打卡'
                                  : '戳一下 · 传递此刻的小关心',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: LvColors.charcoal,
                              ),
                            ),
                          ),
                          SizedBox(
                            height: 76,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: LvBrandCatalog.stickers.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (context, idx) {
                                final sticker = LvBrandCatalog.stickers[idx];
                                return _QuickPokeTile(
                                  preset: sticker,
                                  onTap: () => _sendQuickPoke(
                                    sticker.id,
                                    partnerName: app.partnerState.nickname,
                                  ),
                                );
                              },
                            ),
                          ),

                          const SizedBox(height: 12),

                          // Subtle privacy & fingerprint reassurance row
                          GestureDetector(
                            onTap: isSolo
                                ? () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => const PairingScreen(),
                                      ),
                                    )
                                : () => _showSafetySheet(context),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: LvColors.cardBorder,
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSolo
                                        ? Icons.favorite_outline_rounded
                                        : Icons.verified_user_outlined,
                                    size: 16,
                                    color: isSolo
                                        ? LvColors.coral
                                        : LvColors.limeDeep,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      isSolo
                                          ? '单人本地模式 · 数据仅存本机，随时可绑定另一半'
                                          : '仅彼此可见 · 安全核对码 ${app.session.safetyFingerprint}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: LvColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                  const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: LvColors.textMuted,
                                  ),
                                ],
                              ),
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
        );
      },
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
    return GestureDetector(
      onTap: onTapCard,
      child: Container(
        key: const ValueKey('solo-banner-card'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          gradient: LvColors.limeBannerGradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: LvColors.limeDeep.withValues(alpha: 0.18),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            LvAvatarView(
              imageBase64: myState.avatarImageB64,
              avatarKey: myState.avatarKey,
              size: 42,
              borderColor: Colors.white,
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
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: LvColors.charcoal,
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
            GestureDetector(
              onTap: onPairPartner,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: LvColors.charcoal,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.favorite_rounded,
                      size: 12,
                      color: LvColors.limePrimary,
                    ),
                    SizedBox(width: 4),
                    Text(
                      '绑定另一半',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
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
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: LvColors.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LvPillBadge(
                            label: myState.motionMode.label,
                            backgroundColor: LvColors.limeTint,
                            foregroundColor: LvColors.limeDeep,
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
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: LvColors.textSecondary,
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
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: LvColors.textMuted,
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
              color: LvColors.surfaceBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: LvColors.cardBorder, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _DeviceMetricChip(
                    icon: Icons.phone_iphone_rounded,
                    text: myState.deviceModel,
                  ),
                ),
                Container(width: 1, height: 14, color: LvColors.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: myState.networkKind == NetworkKind.wifi
                        ? Icons.wifi_rounded
                        : Icons.signal_cellular_alt_rounded,
                    text: myState.networkDisplay,
                  ),
                ),
                Container(width: 1, height: 14, color: LvColors.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: myState.isCharging
                        ? Icons.battery_charging_full_rounded
                        : Icons.battery_std_rounded,
                    iconColor: myState.batteryPct > 0 && myState.batteryPct <= 20
                        ? LvColors.dangerRed
                        : LvColors.limeDeep,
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
                height: 41,
                padding: const EdgeInsets.symmetric(horizontal: 13),
                icon: Icons.my_location_rounded,
                label: '刷新定位',
                backgroundColor: LvColors.surfaceBg,
                foregroundColor: LvColors.charcoal,
                borderColor: LvColors.cardBorder,
                loading: isRefreshing,
                onPressed: onRefresh,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LvTactileButton(
                  height: 41,
                  expanded: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  icon: Icons.auto_stories_rounded,
                  label: '个人报备本',
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: Colors.white,
                  onPressed: onOpenChat,
                ),
              ),
              const SizedBox(width: 8),
              LvTactileButton(
                height: 41,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.health_and_safety_outlined,
                label: '权限体检',
                backgroundColor: LvColors.surfaceBg,
                foregroundColor: LvColors.charcoal,
                borderColor: LvColors.cardBorder,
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
    this.daysTogether,
  });

  final String distanceText;
  final String statusLabel;
  final int? daysTogether;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          gradient: LvColors.limeBannerGradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: LvColors.limeDeep.withValues(alpha: 0.18),
            width: 1,
          ),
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
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      const Text(
                        '我们相距',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: LvColors.charcoalSoft,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          distanceText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: LvColors.charcoal,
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
                        color: LvColors.cardWhite,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: LvColors.limeDeep.withValues(alpha: 0.14),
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
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: LvColors.charcoal,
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
                color: LvColors.cardWhite,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: LvColors.limeDeep.withValues(alpha: 0.14),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: LvColors.limeDeep,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    statusLabel,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: LvColors.charcoal,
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
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: LvColors.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          LvPillBadge(
                            label: partner.motionMode.label,
                            backgroundColor: LvColors.limeTint,
                            foregroundColor: LvColors.limeDeep,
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
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: LvColors.textSecondary,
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
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: LvColors.textMuted,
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
              color: LvColors.surfaceBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: LvColors.cardBorder, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _DeviceMetricChip(
                    icon: Icons.phone_iphone_rounded,
                    text: partner.deviceModel,
                  ),
                ),
                Container(width: 1, height: 14, color: LvColors.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: partner.networkKind == NetworkKind.wifi
                        ? Icons.wifi_rounded
                        : Icons.signal_cellular_alt_rounded,
                    text: partner.networkDisplay,
                  ),
                ),
                Container(width: 1, height: 14, color: LvColors.divider),
                Expanded(
                  child: _DeviceMetricChip(
                    icon: partner.isCharging
                        ? Icons.battery_charging_full_rounded
                        : Icons.battery_std_rounded,
                    iconColor: partner.batteryPct <= 20
                        ? LvColors.dangerRed
                        : LvColors.limeDeep,
                    text: '${partner.batteryPct}%',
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
                height: 41,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                icon: Icons.near_me_outlined,
                label: '导航',
                backgroundColor: LvColors.surfaceBg,
                foregroundColor: LvColors.charcoal,
                borderColor: LvColors.cardBorder,
                onPressed: onNavigate,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LvTactileButton(
                  height: 41,
                  expanded: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  icon: Icons.chat_bubble_outline_rounded,
                  label: '报备 & 聊天',
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: Colors.white,
                  onPressed: onOpenChat,
                ),
              ),
              const SizedBox(width: 8),
              LvTactileButton(
                height: 41,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.favorite_border_rounded,
                label: '戳一戳',
                backgroundColor: LvColors.surfaceBg,
                foregroundColor: LvColors.charcoal,
                borderColor: LvColors.cardBorder,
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
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '等待 Ta 开启实时定位...',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: LvColors.charcoal,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '对方打开绿了么并开启定位权限后，位置与手机状态会自动同步到这里。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: LvColors.textSecondary,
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
                  height: 42,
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
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                icon: Icons.chat_bubble_outline_rounded,
                label: '聊一句',
                backgroundColor: LvColors.cardWhite,
                foregroundColor: LvColors.charcoal,
                borderColor: LvColors.cardBorder,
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
  });

  final LvStickerPreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 76,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: LvColors.cardWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: LvColors.cardBorder, width: 1),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            LvStickerBadge(stickerId: preset.id, size: 34),
            const SizedBox(height: 5),
            Text(
              preset.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: LvColors.charcoal,
              ),
            ),
          ],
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
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: LvColors.cardBorder, width: 0.8),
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
    this.backgroundColor = LvColors.cardWhite,
    this.iconColor = LvColors.charcoal,
    this.borderColor = LvColors.cardBorder,
    this.badgeCount = 0,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final Color backgroundColor;
  final Color iconColor;
  final Color? borderColor;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip ?? '',
      child: GestureDetector(
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: backgroundColor,
                shape: BoxShape.circle,
                border: borderColor != null
                    ? Border.all(color: borderColor!, width: 1)
                    : null,
                boxShadow: [
                  BoxShadow(
                    color: LvColors.charcoal.withValues(alpha: 0.08),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Icon(icon, color: iconColor, size: 19),
            ),
            if (badgeCount > 0)
              Positioned(
                top: -3,
                right: -4,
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
                    border: Border.all(color: Colors.white, width: 1.8),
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
    );
  }
}

class _DeviceMetricChip extends StatelessWidget {
  const _DeviceMetricChip({
    required this.icon,
    required this.text,
    this.iconColor = LvColors.charcoal,
  });

  final IconData icon;
  final String text;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 14, color: iconColor),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: LvColors.textPrimary,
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
                const Text(
                  '我的状态',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: LvColors.charcoal,
                  ),
                ),
                Text(
                  isSolo
                      ? '点此更新此刻心情，记录到个人报备本'
                      : '点此更新此刻心情，让 Ta 一眼看见',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: LvColors.textSecondary,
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
            const LvPillBadge(
              label: '去设置',
              backgroundColor: LvColors.limeTint,
              foregroundColor: LvColors.limeDeep,
              fontSize: 11,
              padding: EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            ),
          const SizedBox(width: 4),
          const Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: LvColors.textMuted,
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
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? preset.tintColor : LvColors.cardWhite,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? LvColors.charcoal : LvColors.cardBorder,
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
                    color: LvColors.charcoal,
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
                    color: LvColors.charcoal,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 1.5),
                  ),
                  child: const Icon(
                    Icons.check_rounded,
                    size: 11,
                    color: LvColors.limePrimary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
