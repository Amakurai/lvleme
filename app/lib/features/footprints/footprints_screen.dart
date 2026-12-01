import 'dart:async';

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/geo/stay_clusterer.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/permission_wizard_screen.dart';
import '../map_live/map_provider_adapter.dart';

/// Footprints / Route History timeline with real dual-partner switching,
/// floating white place-callout bubbles, camera-following trajectory playback,
/// and warm empty states.
class FootprintsScreen extends ConsumerStatefulWidget {
  const FootprintsScreen({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

  @override
  ConsumerState<FootprintsScreen> createState() => _FootprintsScreenState();
}

class _FootprintsScreenState extends ConsumerState<FootprintsScreen>
    with TickerProviderStateMixin {
  final MapController _mapController = MapController();
  AnimationController? _cameraAnimController;
  Timer? _playbackTimer;

  int _playbackIndex = 0;
  bool _isPlaying = false;
  bool _showPlaybackBar = false;
  int _playbackSpeed = 1; // 1x or 2x
  bool _viewingPartner = true;
  int? _highlightedSegmentIndex;
  bool _isRefreshing = false;

  @override
  void dispose() {
    _playbackTimer?.cancel();
    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;
    super.dispose();
  }

  /// Glides the route map camera smoothly to [dest] and [destZoom].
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

  void _moveCameraTo(
    GeoPoint wgsPoint,
    MapEngineType engine, {
    double zoom = 14.2,
    Duration duration = const Duration(milliseconds: 420),
  }) {
    final adapter = MapProviderAdapter.forEngine(engine);
    _animateMapMove(
      adapter.toDisplayLatLng(wgsPoint),
      zoom,
      duration: duration,
    );
  }

  Duration get _tickDuration =>
      Duration(milliseconds: _playbackSpeed == 2 ? 320 : 650);

  void _startPlaybackTimer(List<TrackPoint> points, MapEngineType engine) {
    _playbackTimer?.cancel();
    _playbackTimer = Timer.periodic(_tickDuration, (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_playbackIndex >= points.length - 1) {
        timer.cancel();
        setState(() => _isPlaying = false);
        return;
      }
      final nextIdx = _playbackIndex + 1;
      setState(() => _playbackIndex = nextIdx);
      _moveCameraTo(
        points[nextIdx].point,
        engine,
        zoom: 14.3,
        duration: Duration(milliseconds: _playbackSpeed == 2 ? 240 : 480),
      );
    });
  }

  void _togglePlayback(List<TrackPoint> points, MapEngineType engine) {
    if (points.length < 2) return;
    if (_isPlaying) {
      _playbackTimer?.cancel();
      setState(() => _isPlaying = false);
      return;
    }

    final startIdx = _playbackIndex >= points.length - 1 ? 0 : _playbackIndex;
    setState(() {
      _isPlaying = true;
      _showPlaybackBar = true;
      _playbackIndex = startIdx;
    });
    _moveCameraTo(points[startIdx].point, engine, zoom: 14.3);
    _startPlaybackTimer(points, engine);
  }

  void _togglePlaybackSpeed(List<TrackPoint> points, MapEngineType engine) {
    setState(() => _playbackSpeed = _playbackSpeed == 1 ? 2 : 1);
    if (_isPlaying && points.length >= 2) {
      _startPlaybackTimer(points, engine);
    }
  }

  void _stopAndResetPlayback() {
    _playbackTimer?.cancel();
    setState(() {
      _isPlaying = false;
      _showPlaybackBar = false;
      _playbackIndex = 0;
    });
  }

  void _switchViewingPerson(bool partner, LvAppState app) {
    if (_viewingPartner == partner) return;
    _playbackTimer?.cancel();

    final targetKeys = app.sortedDayKeysFor(partner: partner);
    final effectiveDay = targetKeys.contains(app.selectedDayKey)
        ? app.selectedDayKey
        : targetKeys.last;
    if (effectiveDay != app.selectedDayKey) {
      ref.read(lvAppProvider.notifier).selectDayKey(effectiveDay);
    }

    final nextReport = app.reportFor(partner: partner, dayKey: effectiveDay);
    setState(() {
      _viewingPartner = partner;
      _isPlaying = false;
      _showPlaybackBar = false;
      _playbackIndex = 0;
      _highlightedSegmentIndex = null;
    });

    if (nextReport.trackPoints.isNotEmpty) {
      final mid = nextReport.trackPoints[nextReport.trackPoints.length ~/ 2];
      _moveCameraTo(mid.point, app.session.mapEngine, zoom: 13.4);
    } else {
      final fallback = partner ? app.partnerState.point : app.myState.point;
      _moveCameraTo(fallback, app.session.mapEngine, zoom: 13.6);
    }
  }

  void _selectDay(String dayKey, LvAppState app) {
    _playbackTimer?.cancel();
    setState(() {
      _isPlaying = false;
      _showPlaybackBar = false;
      _playbackIndex = 0;
      _highlightedSegmentIndex = null;
    });
    ref.read(lvAppProvider.notifier).selectDayKey(dayKey);

    final viewingPartner = app.session.hasPartner ? _viewingPartner : false;
    final nextReport = app.reportFor(partner: viewingPartner, dayKey: dayKey);
    if (nextReport.trackPoints.isNotEmpty) {
      final mid = nextReport.trackPoints[nextReport.trackPoints.length ~/ 2];
      _moveCameraTo(mid.point, app.session.mapEngine, zoom: 13.4);
    }
  }

  Future<void> _refreshFootprints() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      final isSolo = ref.read(lvAppProvider).session.isSoloMode;
      if (isSolo) {
        await ref.read(lvAppProvider.notifier).refreshMyTelemetryNow();
      } else {
        await ref.read(lvAppProvider.notifier).refreshPartnerSnapshots();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(isSolo ? '已刷新本机足迹与位置' : '已同步最新足迹记录'),
          duration: const Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  static String _toDayKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  String _formatDateLabel(String dayKey, int idx, int total) {
    final now = DateTime.now();
    final todayKey = _toDayKey(now);
    final yesterdayKey = _toDayKey(now.subtract(const Duration(days: 1)));
    if (dayKey == todayKey) return '今天';
    if (dayKey == yesterdayKey) return '昨天';
    if (idx == total - 1 && total == 1) return '今天';
    return dayKey.length >= 10 ? dayKey.substring(5) : dayKey;
  }

  List<MapPlaceCallout> _buildPlaceCallouts({
    required List<JourneySegment> segments,
    required List<GeofencePlace> geofences,
    required MapEngineType engine,
  }) {
    final callouts = <MapPlaceCallout>[];
    final seenCenters = <GeoPoint>[];

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.type != JourneySegmentType.stay) continue;

      final tooClose = seenCenters.any(
        (existing) =>
            CoordConverter.haversineMeters(existing, seg.startPoint) < 75,
      );
      if (tooClose) continue;
      seenCenters.add(seg.startPoint);

      final category = inferPlaceCategory(
        seg.placeLabel,
        geofences: geofences,
        point: seg.startPoint,
      );
      final segIdx = i;
      callouts.add(
        MapPlaceCallout(
          pointWgs: seg.startPoint,
          label: shortenPlaceLabel(seg.placeLabel),
          category: category,
          subtitle: seg.duration.inMinutes >= 1 ? seg.formattedDuration : null,
          isHighlighted: _highlightedSegmentIndex == segIdx,
          onTap: () {
            setState(() => _highlightedSegmentIndex = segIdx);
            _moveCameraTo(seg.startPoint, engine, zoom: 14.8);
          },
        ),
      );
    }

    return callouts;
  }

  @override
  Widget build(BuildContext context) {
    // Handle deep-link focus requests (e.g. "查看轨迹") & map engine projection changes
    ref.listen<LvAppState>(lvAppProvider, (previous, next) {
      if (previous != null &&
          previous.session.mapEngine != next.session.mapEngine) {
        final viewingPartner =
            next.session.hasPartner ? _viewingPartner : false;
        final report = next.reportFor(partner: viewingPartner);
        final target = report.trackPoints.isNotEmpty
            ? report.trackPoints[
                    _playbackIndex.clamp(0, report.trackPoints.length - 1)]
                .point
            : (viewingPartner ? next.partnerState.point : next.myState.point);
        _moveCameraTo(target, next.session.mapEngine, zoom: 13.6);
      }

      final focus = next.pendingFocusPlace;
      if (focus != null &&
          focus.isNotEmpty &&
          (focus != previous?.pendingFocusPlace ||
              next.pendingFocusIsPartner != previous?.pendingFocusIsPartner)) {
        final targetPartner = next.session.hasPartner
            ? (next.pendingFocusIsPartner ?? true)
            : false;
        final clusterer = ref.read(stayClustererProvider);
        final report = next.reportFor(partner: targetPartner);
        final segs = clusterer.extractSegments(report.trackPoints);
        for (var i = 0; i < segs.length; i++) {
          final seg = segs[i];
          if (seg.placeLabel.contains(focus) || focus.contains(seg.placeLabel)) {
            setState(() {
              _viewingPartner = targetPartner;
              _highlightedSegmentIndex = i;
            });
            _moveCameraTo(seg.startPoint, next.session.mapEngine, zoom: 15.0);
            break;
          }
        }
      }
    });

    final app = ref.watch(lvAppProvider);
    final clusterer = ref.watch(stayClustererProvider);
    final hasPartner = app.session.hasPartner;
    final viewingPartner = hasPartner ? _viewingPartner : false;

    final dayKeys = app.sortedDayKeysFor(partner: viewingPartner);
    final effectiveDayKey = dayKeys.contains(app.selectedDayKey)
        ? app.selectedDayKey
        : dayKeys.last;
    final report =
        app.reportFor(partner: viewingPartner, dayKey: effectiveDayKey);
    final points = report.trackPoints;
    final segments = clusterer.extractSegments(points);
    final placeCallouts = _buildPlaceCallouts(
      segments: segments,
      geofences: app.geofences,
      engine: app.session.mapEngine,
    );

    final activePerson = viewingPartner ? app.partnerState : app.myState;
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);
    final safePlaybackIdx =
        points.isEmpty ? 0 : _playbackIndex.clamp(0, points.length - 1);
    final centerWgs = points.isNotEmpty
        ? points[safePlaybackIdx].point
        : activePerson.point;

    final playbackMarker = points.isNotEmpty
        ? [
            Marker(
              point: adapter.toDisplayLatLng(points[safePlaybackIdx].point),
              width: 56,
              height: 56,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: viewingPartner
                        ? LvColors.limeBright
                        : LvColors.coral,
                    width: 3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: LvColors.charcoal.withValues(alpha: 0.22),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: LvAvatarView(
                  imageBase64: activePerson.avatarImageB64,
                  avatarKey: activePerson.avatarKey,
                  size: 44,
                ),
              ),
            ),
          ]
        : const <Marker>[];

    final timeFmt = DateFormat('HH:mm');
    final canPlay = points.length >= 2;
    final stayCount =
        segments.where((s) => s.type == JourneySegmentType.stay).length;
    final totalMoveMeters = segments
        .where((s) => s.type == JourneySegmentType.move)
        .fold<double>(0, (sum, s) => sum + s.distanceMeters);

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      body: Column(
        children: [
          // Top interactive route map with couple switcher, playback & date strip
          Expanded(
            flex: 11,
            child: Stack(
              children: [
                Positioned.fill(
                  child: LvMapCanvas(
                    engineType: app.session.mapEngine,
                    centerWgs: centerWgs,
                    zoom: 13.4,
                    mapController: _mapController,
                    polylineWgs: points.map((e) => e.point).toList(),
                    placeCallouts: placeCallouts,
                    markers: playbackMarker,
                    enableTiles: widget.enableNetworkTiles,
                  ),
                ),

                // Top floating header: title pill + avatar toggle + play CTA
                Positioned(
                  top: MediaQuery.of(context).padding.top + 10,
                  left: 16,
                  right: 16,
                  child: Row(
                    children: [
                      const LvPillBadge(
                        label: '足迹时光轴',
                        icon: Icons.route_rounded,
                        backgroundColor: LvColors.cardWhite,
                        foregroundColor: LvColors.charcoal,
                        borderColor: LvColors.cardBorder,
                        elevated: true,
                        fontSize: 13,
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                      const Spacer(),
                      if (hasPartner)
                        // Couple avatar switcher (actually switches partner vs self!)
                        Container(
                          padding: const EdgeInsets.all(3),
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
                              _AvatarToggleChip(
                                imageBase64: app.partnerState.avatarImageB64,
                                avatarKey: app.partnerState.avatarKey,
                                label: 'Ta',
                                selected: viewingPartner,
                                activeColor: LvColors.limeSoft,
                                onTap: () => _switchViewingPerson(true, app),
                              ),
                              const SizedBox(width: 4),
                              _AvatarToggleChip(
                                imageBase64: app.myState.avatarImageB64,
                                avatarKey: app.myState.avatarKey,
                                label: '我',
                                selected: !viewingPartner,
                                activeColor: LvColors.coralSoft,
                                onTap: () => _switchViewingPerson(false, app),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.fromLTRB(4, 4, 11, 4),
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
                              LvAvatarView(
                                imageBase64: app.myState.avatarImageB64,
                                avatarKey: app.myState.avatarKey,
                                size: 28,
                                borderColor: LvColors.limeDeep,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(width: 6),
                              const Text(
                                '我的足迹',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: LvColors.charcoal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(width: 8),
                      // Trajectory playback trigger
                      GestureDetector(
                        onTap: canPlay
                            ? () => _togglePlayback(
                                  points,
                                  app.session.mapEngine,
                                )
                            : null,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: canPlay
                                ? (_isPlaying
                                    ? LvColors.limeSoft
                                    : LvColors.charcoal)
                                : LvColors.cardWhite,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: canPlay
                                  ? (_isPlaying
                                      ? LvColors.limeDeep.withValues(alpha: 0.35)
                                      : LvColors.charcoal)
                                  : LvColors.cardBorder,
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: LvColors.charcoal
                                    .withValues(alpha: canPlay ? 0.12 : 0.06),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Icon(
                            _isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: canPlay
                                ? (_isPlaying
                                    ? LvColors.charcoal
                                    : Colors.white)
                                : LvColors.textMuted,
                            size: 22,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Compact floating playback scrubber bar when playing/active
                if (_showPlaybackBar && canPlay)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 62,
                    child: _CompactPlaybackBar(
                      currentIndex: safePlaybackIdx,
                      totalPoints: points.length,
                      timestampLabel:
                          timeFmt.format(points[safePlaybackIdx].timestamp),
                      placeLabel: shortenPlaceLabel(
                        points[safePlaybackIdx].placeName ?? '移动途中',
                      ),
                      isPlaying: _isPlaying,
                      speed: _playbackSpeed,
                      onTogglePlay: () =>
                          _togglePlayback(points, app.session.mapEngine),
                      onToggleSpeed: () =>
                          _togglePlaybackSpeed(points, app.session.mapEngine),
                      onScrub: (idx) {
                        setState(() => _playbackIndex = idx);
                        _moveCameraTo(
                          points[idx].point,
                          app.session.mapEngine,
                          zoom: 14.3,
                          duration: const Duration(milliseconds: 140),
                        );
                      },
                      onClose: _stopAndResetPlayback,
                    ),
                  ),

                // Subtle map status pill when selected day has no GPS track
                if (points.isEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 64,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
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
                              color: LvColors.charcoal.withValues(alpha: 0.06),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 14,
                              color: LvColors.textSecondary,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '这一天还没有采集到轨迹点',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LvColors.charcoal,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Dark floating date selector strip
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: LvColors.charcoal.withValues(alpha: 0.93),
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: LvColors.charcoal.withValues(alpha: 0.20),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (var i = 0; i < dayKeys.length; i++)
                          GestureDetector(
                            onTap: () => _selectDay(dayKeys[i], app),
                            behavior: HitTestBehavior.opaque,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _formatDateLabel(
                                      dayKeys[i],
                                      i,
                                      dayKeys.length,
                                    ),
                                    style: TextStyle(
                                      color: dayKeys[i] == effectiveDayKey
                                          ? LvColors.limePrimary
                                          : Colors.white70,
                                      fontSize: 13,
                                      fontWeight: dayKeys[i] == effectiveDayKey
                                          ? FontWeight.w800
                                          : FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    width:
                                        dayKeys[i] == effectiveDayKey ? 20 : 0,
                                    height: 2.5,
                                    decoration: BoxDecoration(
                                      color: LvColors.limePrimary,
                                      borderRadius: BorderRadius.circular(99),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Bottom stay/move segmented timeline list or warm illustrated empty state
          Expanded(
            flex: 9,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: LvColors.surfaceBg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                border: Border(
                  top: BorderSide(
                    color: LvColors.charcoal.withValues(alpha: 0.06),
                    width: 1,
                  ),
                ),
              ),
              child: points.isEmpty
                  ? _EmptyFootprintsState(
                      isPartner: viewingPartner,
                      isSolo: app.session.isSoloMode,
                      person: activePerson,
                      isDemoMode: app.session.isDemoMode,
                      isRefreshing: _isRefreshing,
                      onRefresh: _refreshFootprints,
                      onOpenPermissions: app.session.isSoloMode
                          ? () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      const PermissionWizardScreen(),
                                ),
                              )
                          : null,
                    )
                  : Column(
                      children: [
                        // Compact editorial summary header above timeline
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
                          child: Row(
                            children: [
                              LvAvatarView(
                                imageBase64: activePerson.avatarImageB64,
                                avatarKey: activePerson.avatarKey,
                                size: 24,
                                borderColor: viewingPartner
                                    ? LvColors.limeBright
                                    : LvColors.coral,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${viewingPartner ? activePerson.nickname : "我"}的当日轨迹',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: LvColors.charcoal,
                                ),
                              ),
                              const Spacer(),
                              LvPillBadge(
                                label: '$stayCount 处停留',
                                backgroundColor: LvColors.coralSoft,
                                foregroundColor: LvColors.coral,
                                fontSize: 10.5,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                              ),
                              if (totalMoveMeters > 50) ...[
                                const SizedBox(width: 6),
                                LvPillBadge(
                                  label: CoordConverter.formatDistance(
                                    totalMoveMeters,
                                  ),
                                  backgroundColor: LvColors.limeTint,
                                  foregroundColor: LvColors.limeDeep,
                                  fontSize: 10.5,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Expanded(
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                            itemCount: segments.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 10),
                            itemBuilder: (ctx, idx) {
                              final seg = segments[idx];
                              final isStay =
                                  seg.type == JourneySegmentType.stay;
                              final isSelected =
                                  _highlightedSegmentIndex == idx;
                              final category = isStay
                                  ? inferPlaceCategory(
                                      seg.placeLabel,
                                      geofences: app.geofences,
                                      point: seg.startPoint,
                                    )
                                  : 'custom';

                              return LvSurfaceCard(
                                padding: const EdgeInsets.all(13),
                                radius: 18,
                                color: LvColors.cardWhite,
                                borderColor: isSelected
                                    ? LvColors.limeDeep
                                    : LvColors.cardBorder,
                                borderWidth: isSelected ? 1.5 : 1.0,
                                onTap: () {
                                  setState(
                                    () => _highlightedSegmentIndex = idx,
                                  );
                                  _moveCameraTo(
                                    seg.startPoint,
                                    app.session.mapEngine,
                                    zoom: 14.8,
                                  );
                                },
                                child: Row(
                                  children: [
                                    if (isStay)
                                      LvPlaceCategoryIcon(
                                        category: category,
                                        size: 40,
                                      )
                                    else
                                      Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: LvColors.limeSoft,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                            color: LvColors.limeDeep
                                                .withValues(alpha: 0.16),
                                          ),
                                        ),
                                        child: const Icon(
                                          Icons.directions_run_rounded,
                                          color: LvColors.limeDeep,
                                          size: 20,
                                        ),
                                      ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              LvPillBadge(
                                                label: isStay
                                                    ? '停留 ${seg.formattedDuration}'
                                                    : '移动 ${seg.formattedDuration}',
                                                backgroundColor: isStay
                                                    ? LvColors.coralSoft
                                                    : LvColors.limeSoft,
                                                foregroundColor: isStay
                                                    ? LvColors.coral
                                                    : LvColors.limeDeep,
                                                fontSize: 10.5,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                              ),
                                              if (!isStay &&
                                                  seg.distanceMeters > 0) ...[
                                                const SizedBox(width: 7),
                                                Text(
                                                  CoordConverter.formatDistance(
                                                    seg.distanceMeters,
                                                  ),
                                                  style: const TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w600,
                                                    color:
                                                        LvColors.textSecondary,
                                                  ),
                                                ),
                                              ],
                                              const Spacer(),
                                              Text(
                                                '${timeFmt.format(seg.startTime)} - ${timeFmt.format(seg.endTime)}',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: LvColors.textMuted,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            isStay
                                                ? seg.placeLabel
                                                : '${shortenPlaceLabel(seg.placeLabel)} → ${shortenPlaceLabel(seg.endPlaceLabel ?? "目的地")}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: LvColors.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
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

class _CompactPlaybackBar extends StatelessWidget {
  const _CompactPlaybackBar({
    required this.currentIndex,
    required this.totalPoints,
    required this.timestampLabel,
    required this.placeLabel,
    required this.isPlaying,
    required this.speed,
    required this.onTogglePlay,
    required this.onToggleSpeed,
    required this.onScrub,
    required this.onClose,
  });

  final int currentIndex;
  final int totalPoints;
  final String timestampLabel;
  final String placeLabel;
  final bool isPlaying;
  final int speed;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleSpeed;
  final ValueChanged<int> onScrub;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final maxIdx = (totalPoints - 1).clamp(1, 10000);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: LvColors.cardBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: LvColors.charcoal.withValues(alpha: 0.14),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: onTogglePlay,
            child: Container(
              width: 32,
              height: 32,
              decoration: const BoxDecoration(
                color: LvColors.limePrimary,
                shape: BoxShape.circle,
              ),
              child: Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: LvColors.charcoal,
                size: 20,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                timestampLabel,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w900,
                  color: LvColors.charcoal,
                  height: 1.05,
                ),
              ),
              SizedBox(
                width: 62,
                child: Text(
                  placeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: LvColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                activeTrackColor: LvColors.limeDeep,
                inactiveTrackColor: LvColors.divider,
                thumbColor: LvColors.charcoal,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: currentIndex.clamp(0, maxIdx).toDouble(),
                min: 0,
                max: maxIdx.toDouble(),
                onChanged: (v) => onScrub(v.round()),
              ),
            ),
          ),
          GestureDetector(
            onTap: onToggleSpeed,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: LvColors.charcoal,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${speed}x',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: LvColors.limePrimary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: onClose,
            child: const Icon(
              Icons.close_rounded,
              size: 18,
              color: LvColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyFootprintsState extends StatelessWidget {
  const _EmptyFootprintsState({
    required this.isPartner,
    required this.isSolo,
    required this.person,
    required this.isDemoMode,
    required this.isRefreshing,
    required this.onRefresh,
    this.onOpenPermissions,
  });

  final bool isPartner;
  final bool isSolo;
  final PartnerLiveState person;
  final bool isDemoMode;
  final bool isRefreshing;
  final VoidCallback onRefresh;
  final VoidCallback? onOpenPermissions;

  @override
  Widget build(BuildContext context) {
    final title =
        isPartner ? '${person.nickname} 这天还没有足迹记录' : '你这天还没有足迹记录';

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: LvSurfaceCard(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSolo)
              Stack(
                clipBehavior: Clip.none,
                children: [
                  LvAvatarView(
                    imageBase64: person.avatarImageB64,
                    avatarKey: person.avatarKey,
                    size: 56,
                    borderColor: LvColors.limePrimary,
                    borderWidth: 2.5,
                    showShadow: true,
                  ),
                  const Positioned(
                    top: -4,
                    right: -10,
                    child: LvSparkleDoodle(size: 18, color: LvColors.coral),
                  ),
                ],
              )
            else
              const Stack(
                clipBehavior: Clip.none,
                children: [
                  LvCoupleHeartsDoodle(size: 62),
                  Positioned(
                    top: -6,
                    right: -12,
                    child: LvSparkleDoodle(size: 18, color: LvColors.coral),
                  ),
                ],
              ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: LvColors.charcoal,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isSolo
                  ? '开启实时定位权限后，你当天去过的地点、停留时长与移动路线会自动整理保存在本机。'
                  : '开启实时定位守护后，当天去过的地点与停留时光会自动整理成专属轨迹。',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                color: LvColors.textSecondary,
                height: 1.45,
              ),
            ),
            if (!isDemoMode) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  LvTactileButton(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    icon: Icons.refresh_rounded,
                    label: isSolo ? '刷新我的定位' : '刷新最新足迹',
                    backgroundColor: LvColors.limePrimary,
                    foregroundColor: LvColors.charcoal,
                    loading: isRefreshing,
                    onPressed: onRefresh,
                  ),
                  if (onOpenPermissions != null)
                    LvTactileButton(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      icon: Icons.health_and_safety_rounded,
                      label: '权限守护体检',
                      backgroundColor: LvColors.cardWhite,
                      foregroundColor: LvColors.charcoal,
                      borderColor: LvColors.cardBorder,
                      onPressed: onOpenPermissions,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AvatarToggleChip extends StatelessWidget {
  const _AvatarToggleChip({
    required this.imageBase64,
    required this.avatarKey,
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  final String? imageBase64;
  final String avatarKey;
  final String label;
  final bool selected;
  final Color activeColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.fromLTRB(3, 3, selected ? 9 : 3, 3),
        decoration: BoxDecoration(
          color: selected ? activeColor : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LvAvatarView(
              imageBase64: imageBase64,
              avatarKey: avatarKey,
              size: 28,
              borderColor: selected ? Colors.white : Colors.transparent,
              borderWidth: selected ? 1.5 : 0,
            ),
            if (selected) ...[
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: LvColors.charcoal,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
