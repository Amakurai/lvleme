import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/geo/stay_clusterer.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/derived_providers.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../auth_pairing/permission_wizard_screen.dart';
import '../map_live/map_provider_adapter.dart';

/// Footprints / Route History timeline with memoized stay/move segmentation,
/// smooth interpolated 1x/2x/4x snapshot-locked trajectory playback, cross-date
/// deep-link focusing, full-route camera fitting, scrollable date strip, and
/// light/dark theme adaptation.
class FootprintsScreen extends ConsumerStatefulWidget {
  const FootprintsScreen({super.key, this.enableNetworkTiles = true});

  final bool enableNetworkTiles;

  @override
  ConsumerState<FootprintsScreen> createState() => _FootprintsScreenState();
}

class _PlaybackPose {
  const _PlaybackPose({
    required this.pointWgs,
    required this.index,
    required this.progress,
  });

  final GeoPoint pointWgs;
  final int index;
  final double progress;
}

class _FootprintsScreenState extends ConsumerState<FootprintsScreen>
    with TickerProviderStateMixin {
  static final DateFormat _timeFmt = DateFormat('HH:mm');
  static const List<int> _supportedSpeeds = [1, 2, 4];

  final MapController _mapController = MapController();
  final ScrollController _dateStripScrollCtrl = ScrollController();
  final Map<String, GlobalKey> _dateItemKeys = {};
  final ValueNotifier<_PlaybackPose?> _playbackPoseNotifier =
      ValueNotifier<_PlaybackPose?>(null);

  AnimationController? _cameraAnimController;
  late final AnimationController _playbackInterpCtrl;

  List<TrackPoint>? _playbackSnapshot;
  MapEngineType _playbackEngine = MapEngineType.amap;
  int _playbackIndex = 0;
  bool _isPlaying = false;
  bool _showPlaybackBar = false;
  int _playbackSpeed = 1; // 1x / 2x / 4x
  bool _viewingPartner = true;
  int? _highlightedSegmentIndex;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    _playbackInterpCtrl = AnimationController(
      vsync: this,
      duration: _segmentDurationForSpeed(_playbackSpeed),
    )
      ..addListener(_onPlaybackInterpTick)
      ..addStatusListener(_onPlaybackInterpStatus);

    // Handle any pending cross-tab focus already present on initial mount.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final app = ref.read(lvAppProvider);
      final focus = app.pendingFocusPlace;
      if (focus != null && focus.isNotEmpty) {
        _handleFocusPlaceRequest(focus, app.pendingFocusIsPartner);
      } else {
        _scrollDateStripTo(app.selectedDayKey, animate: false);
      }
    });
  }

  @override
  void dispose() {
    _playbackInterpCtrl
      ..removeListener(_onPlaybackInterpTick)
      ..removeStatusListener(_onPlaybackInterpStatus)
      ..dispose();
    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;
    _dateStripScrollCtrl.dispose();
    _playbackPoseNotifier.dispose();
    super.dispose();
  }

  Duration _segmentDurationForSpeed(int speed) => switch (speed) {
        4 => const Duration(milliseconds: 190),
        2 => const Duration(milliseconds: 380),
        _ => const Duration(milliseconds: 760),
      };

  void _onPlaybackInterpTick() {
    final snapshot = _playbackSnapshot;
    if (!mounted || !_isPlaying || snapshot == null || snapshot.length < 2) {
      return;
    }
    final idx = _playbackIndex.clamp(0, snapshot.length - 2);
    final a = snapshot[idx].point;
    final b = snapshot[idx + 1].point;
    final t = _playbackInterpCtrl.value.clamp(0.0, 1.0);
    final interp = GeoPoint(
      a.lat + (b.lat - a.lat) * t,
      a.lng + (b.lng - a.lng) * t,
    );

    _playbackPoseNotifier.value = _PlaybackPose(
      pointWgs: interp,
      index: idx,
      progress: idx + t,
    );

    // Keep camera smoothly gliding with the interpolated marker without
    // spawning per-frame AnimationControllers.
    final adapter = MapProviderAdapter.forEngine(_playbackEngine);
    try {
      final currentZoom = _mapController.camera.zoom;
      final targetZoom = currentZoom < 13.4 ? 14.2 : currentZoom;
      _mapController.move(adapter.toDisplayLatLng(interp), targetZoom);
    } catch (_) {}
  }

  void _onPlaybackInterpStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final snapshot = _playbackSnapshot;
    if (!mounted || !_isPlaying || snapshot == null || snapshot.length < 2) {
      return;
    }
    final nextIdx = _playbackIndex + 1;
    if (nextIdx >= snapshot.length - 1) {
      _playbackIndex = snapshot.length - 1;
      _playbackPoseNotifier.value = _PlaybackPose(
        pointWgs: snapshot.last.point,
        index: _playbackIndex,
        progress: _playbackIndex.toDouble(),
      );
      setState(() => _isPlaying = false);
      return;
    }
    _playbackIndex = nextIdx;
    _playbackPoseNotifier.value = _PlaybackPose(
      pointWgs: snapshot[nextIdx].point,
      index: nextIdx,
      progress: nextIdx.toDouble(),
    );
    _playbackInterpCtrl.duration = _segmentDurationForSpeed(_playbackSpeed);
    _playbackInterpCtrl.forward(from: 0.0);
  }

  void _cancelCameraAnimation() {
    _cameraAnimController?.stop();
    _cameraAnimController?.dispose();
    _cameraAnimController = null;
  }

  void _pausePlaybackIfPlaying() {
    if (!_isPlaying) return;
    _playbackInterpCtrl.stop();
    if (mounted) {
      setState(() => _isPlaying = false);
    } else {
      _isPlaying = false;
    }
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
      return;
    }

    final clampedZoom = destZoom.clamp(3.0, 18.0);
    final sameCenter = (startCenter.latitude - dest.latitude).abs() < 1e-6 &&
        (startCenter.longitude - dest.longitude).abs() < 1e-6;
    if (sameCenter && (startZoom - clampedZoom).abs() < 0.02) {
      return;
    }

    _cancelCameraAnimation();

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

  /// Fits the map camera smoothly around a list of WGS-84 points (used for
  /// full-day route overview and tapping a movement segment).
  void _fitPointsBounds(
    List<GeoPoint> wgsPoints,
    MapEngineType engine, {
    double? topSafePadding,
  }) {
    if (!mounted || wgsPoints.isEmpty) return;
    if (wgsPoints.length == 1) {
      _moveCameraTo(wgsPoints.first, engine, zoom: 15.0);
      return;
    }

    late final MapCamera camera;
    try {
      camera = _mapController.camera;
    } catch (_) {
      return;
    }

    final adapter = MapProviderAdapter.forEngine(engine);
    final displayPoints =
        wgsPoints.map(adapter.toDisplayLatLng).toList(growable: false);

    double minLat = displayPoints.first.latitude;
    double maxLat = displayPoints.first.latitude;
    double minLng = displayPoints.first.longitude;
    double maxLng = displayPoints.first.longitude;
    for (final p in displayPoints) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    if ((maxLat - minLat).abs() < 1e-4 && (maxLng - minLng).abs() < 1e-4) {
      _moveCameraTo(wgsPoints.first, engine, zoom: 15.0);
      return;
    }

    final bounds = LatLngBounds(
      LatLng(minLat, minLng),
      LatLng(maxLat, maxLng),
    );
    final viewportH = camera.nonRotatedSize.height;
    final viewportW = camera.nonRotatedSize.width;
    final safeTop = math.min(
      (topSafePadding ?? MediaQuery.paddingOf(context).top) + 70.0,
      viewportH * 0.28,
    );
    final safeBottom = math.min(
      _showPlaybackBar ? 124.0 : 76.0,
      math.max(0.0, viewportH - safeTop - 72.0),
    );
    final safeSide = math.min(46.0, viewportW * 0.16);

    final fitted = CameraFit.bounds(
      bounds: bounds,
      padding: EdgeInsets.fromLTRB(safeSide, safeTop, safeSide, safeBottom),
      minZoom: 4.0,
      maxZoom: 16.0,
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

  void _scrollDateStripTo(String dayKey, {bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = _dateItemKeys[dayKey];
      final ctx = key?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: animate ? const Duration(milliseconds: 260) : Duration.zero,
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _handleFocusPlaceRequest(String focus, bool? focusIsPartner) {
    final app = ref.read(lvAppProvider);
    final targetPartner =
        app.session.hasPartner ? (focusIsPartner ?? true) : false;
    final availableDays = app.sortedDayKeysFor(partner: targetPartner);

    // Search current selected day first, then scan all available days (last 7
    // days) in reverse chronological order so tapping historical Top-3 places
    // from Phone Report automatically jumps to the matching date!
    final candidateDays = <String>[
      if (availableDays.contains(app.selectedDayKey)) app.selectedDayKey,
      for (final d in availableDays.reversed)
        if (d != app.selectedDayKey) d,
    ];

    String? matchedDay;
    int? matchedSegIndex;
    JourneySegment? matchedSeg;

    for (final dayKey in candidateDays) {
      final segs = ref.read(
        dayTrackSegmentsProvider((isPartner: targetPartner, dayKey: dayKey)),
      );
      // Prefer exact/substring match on stay segments first.
      for (var i = 0; i < segs.length; i++) {
        final seg = segs[i];
        if (seg.type != JourneySegmentType.stay) continue;
        if (seg.placeLabel == focus ||
            seg.placeLabel.contains(focus) ||
            focus.contains(seg.placeLabel)) {
          matchedDay = dayKey;
          matchedSegIndex = i;
          matchedSeg = seg;
          break;
        }
      }
      if (matchedSeg != null) break;

      // Secondary match across movement endpoints if no stay matched.
      for (var i = 0; i < segs.length; i++) {
        final seg = segs[i];
        final endLabel = seg.endPlaceLabel ?? '';
        if (seg.placeLabel.contains(focus) ||
            focus.contains(seg.placeLabel) ||
            (endLabel.isNotEmpty &&
                (endLabel.contains(focus) || focus.contains(endLabel)))) {
          matchedDay = dayKey;
          matchedSegIndex = i;
          matchedSeg = seg;
          break;
        }
      }
      if (matchedSeg != null) break;
    }

    if (matchedSeg == null || matchedDay == null || matchedSegIndex == null) {
      return;
    }

    _stopPlaybackInternal(notifyUi: false);
    if (matchedDay != app.selectedDayKey) {
      ref.read(lvAppProvider.notifier).selectDayKey(matchedDay);
    }
    setState(() {
      _viewingPartner = targetPartner;
      _highlightedSegmentIndex = matchedSegIndex;
    });
    _scrollDateStripTo(matchedDay);

    final targetSeg = matchedSeg;
    final engine = app.session.mapEngine;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (targetSeg.type == JourneySegmentType.move) {
        final movePts = targetSeg.points.length >= 2
            ? targetSeg.points.map((p) => p.point).toList(growable: false)
            : [targetSeg.startPoint, targetSeg.endPoint];
        _fitPointsBounds(movePts, engine);
      } else {
        _moveCameraTo(targetSeg.startPoint, engine, zoom: 15.0);
      }
    });
  }

  void _handlePlayButtonTap(List<TrackPoint> livePoints, MapEngineType engine) {
    if (livePoints.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这一天还没有采集到轨迹点'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    if (livePoints.length == 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当天轨迹点较少，暂不支持动态回放'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    _togglePlayback(livePoints, engine);
  }

  void _togglePlayback(List<TrackPoint> livePoints, MapEngineType engine) {
    final activeSnapshot = _playbackSnapshot ?? List<TrackPoint>.unmodifiable(livePoints);
    if (activeSnapshot.length < 2) return;

    if (_isPlaying) {
      _playbackInterpCtrl.stop();
      setState(() => _isPlaying = false);
      return;
    }

    // Lock snapshot on playback start so incoming GPS points never shift indices.
    final snapshot =
        _showPlaybackBar && _playbackSnapshot != null
            ? _playbackSnapshot!
            : List<TrackPoint>.unmodifiable(livePoints);
    _playbackSnapshot = snapshot;
    _playbackEngine = engine;

    final restartFromBeginning = _playbackIndex >= snapshot.length - 1;
    final startIdx = restartFromBeginning ? 0 : _playbackIndex;
    final startFrac = restartFromBeginning
        ? 0.0
        : (_playbackPoseNotifier.value?.progress ?? startIdx.toDouble()) -
            startIdx;
    final clampedFrac = startFrac.clamp(0.0, 0.99);

    _cancelCameraAnimation();
    setState(() {
      _isPlaying = true;
      _showPlaybackBar = true;
      _playbackIndex = startIdx;
    });

    final segStart = snapshot[startIdx].point;
    final segEnd =
        snapshot[math.min(startIdx + 1, snapshot.length - 1)].point;
    final resumePoint = GeoPoint(
      segStart.lat + (segEnd.lat - segStart.lat) * clampedFrac,
      segStart.lng + (segEnd.lng - segStart.lng) * clampedFrac,
    );
    _playbackPoseNotifier.value = _PlaybackPose(
      pointWgs: resumePoint,
      index: startIdx,
      progress: startIdx + clampedFrac,
    );
    final adapter = MapProviderAdapter.forEngine(engine);
    try {
      final currentZoom = _mapController.camera.zoom;
      final targetZoom = currentZoom < 13.4 ? 14.3 : currentZoom;
      _mapController.move(adapter.toDisplayLatLng(resumePoint), targetZoom);
    } catch (_) {}
    _playbackInterpCtrl.duration = _segmentDurationForSpeed(_playbackSpeed);
    _playbackInterpCtrl.forward(from: clampedFrac);
  }

  void _cyclePlaybackSpeed() {
    final currentPos = _supportedSpeeds.indexOf(_playbackSpeed);
    final nextSpeed =
        _supportedSpeeds[(currentPos + 1) % _supportedSpeeds.length];
    setState(() => _playbackSpeed = nextSpeed);
    if (_isPlaying) {
      final curVal = _playbackInterpCtrl.value;
      _playbackInterpCtrl.stop();
      _playbackInterpCtrl.duration = _segmentDurationForSpeed(nextSpeed);
      _playbackInterpCtrl.forward(from: curVal);
    }
  }

  void _scrubPlayback(double rawProgress, MapEngineType engine) {
    final snapshot = _playbackSnapshot;
    if (snapshot == null || snapshot.length < 2) return;
    final maxIdx = snapshot.length - 1;
    final clamped = rawProgress.clamp(0.0, maxIdx.toDouble());
    final idx = clamped.floor().clamp(0, maxIdx);
    final nextIdx = math.min(idx + 1, maxIdx);
    final frac = clamped - idx;
    final a = snapshot[idx].point;
    final b = snapshot[nextIdx].point;
    final interp = GeoPoint(
      a.lat + (b.lat - a.lat) * frac,
      a.lng + (b.lng - a.lng) * frac,
    );

    _playbackIndex = idx;
    _playbackPoseNotifier.value = _PlaybackPose(
      pointWgs: interp,
      index: idx,
      progress: clamped,
    );

    _cancelCameraAnimation();
    final adapter = MapProviderAdapter.forEngine(engine);
    try {
      final currentZoom = _mapController.camera.zoom;
      final targetZoom = currentZoom < 13.4 ? 14.3 : currentZoom;
      _mapController.move(adapter.toDisplayLatLng(interp), targetZoom);
    } catch (_) {}

    if (_isPlaying) {
      _playbackInterpCtrl.stop();
      if (idx < maxIdx) {
        _playbackInterpCtrl.duration = _segmentDurationForSpeed(_playbackSpeed);
        _playbackInterpCtrl.forward(from: frac.clamp(0.0, 0.99));
      } else {
        setState(() => _isPlaying = false);
      }
    }
  }

  void _stopPlaybackInternal({bool notifyUi = true}) {
    _playbackInterpCtrl.stop();
    _playbackSnapshot = null;
    _playbackIndex = 0;
    _playbackPoseNotifier.value = null;
    if (notifyUi && mounted) {
      setState(() {
        _isPlaying = false;
        _showPlaybackBar = false;
      });
    } else {
      _isPlaying = false;
      _showPlaybackBar = false;
    }
  }

  void _switchViewingPerson(bool partner) {
    if (_viewingPartner == partner) return;
    _stopPlaybackInternal(notifyUi: false);

    final app = ref.read(lvAppProvider);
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
      _highlightedSegmentIndex = null;
    });
    _scrollDateStripTo(effectiveDay);

    if (nextReport.trackPoints.length >= 2) {
      _fitPointsBounds(
        nextReport.trackPoints.map((e) => e.point).toList(growable: false),
        app.session.mapEngine,
      );
    } else if (nextReport.trackPoints.isNotEmpty) {
      _moveCameraTo(
        nextReport.trackPoints.first.point,
        app.session.mapEngine,
        zoom: 14.2,
      );
    } else {
      final fallback = partner ? app.partnerState.point : app.myState.point;
      _moveCameraTo(fallback, app.session.mapEngine, zoom: 13.6);
    }
  }

  void _selectDay(String dayKey) {
    _stopPlaybackInternal(notifyUi: false);
    setState(() {
      _highlightedSegmentIndex = null;
    });
    ref.read(lvAppProvider.notifier).selectDayKey(dayKey);
    _scrollDateStripTo(dayKey);

    final app = ref.read(lvAppProvider);
    final viewingPartner = app.session.hasPartner ? _viewingPartner : false;
    final nextReport = app.reportFor(partner: viewingPartner, dayKey: dayKey);
    if (nextReport.trackPoints.length >= 2) {
      _fitPointsBounds(
        nextReport.trackPoints.map((e) => e.point).toList(growable: false),
        app.session.mapEngine,
      );
    } else if (nextReport.trackPoints.isNotEmpty) {
      _moveCameraTo(
        nextReport.trackPoints.first.point,
        app.session.mapEngine,
        zoom: 14.2,
      );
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
            _pausePlaybackIfPlaying();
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
    // Narrow listeners: map engine projection changes, cross-tab day/mode
    // changes & cross-tab focus requests
    ref.listen<MapEngineType>(
      lvAppProvider.select((s) => s.session.mapEngine),
      (previous, next) {
        if (previous == null || previous == next) return;
        _playbackEngine = next;
        final app = ref.read(lvAppProvider);
        final viewingPartner = app.session.hasPartner ? _viewingPartner : false;
        final report = app.reportFor(partner: viewingPartner);
        final activePose = _playbackPoseNotifier.value;
        final target = activePose?.pointWgs ??
            (report.trackPoints.isNotEmpty
                ? report.trackPoints.last.point
                : (viewingPartner
                    ? app.partnerState.point
                    : app.myState.point));
        if (_isPlaying) {
          _cancelCameraAnimation();
          try {
            final currentZoom = _mapController.camera.zoom;
            _mapController.move(
              MapProviderAdapter.forEngine(next).toDisplayLatLng(target),
              currentZoom < 13.4 ? 14.2 : currentZoom,
            );
          } catch (_) {}
        } else {
          _moveCameraTo(target, next, zoom: 13.6);
        }
      },
    );

    ref.listen(
      lvAppProvider.select(
        (s) => (
          selectedDayKey: s.selectedDayKey,
          isSoloMode: s.session.isSoloMode,
        ),
      ),
      (previous, next) {
        if (previous == null) return;
        final dayChanged = previous.selectedDayKey != next.selectedDayKey;
        final soloChanged = previous.isSoloMode != next.isSoloMode;
        if (!dayChanged && !soloChanged) return;

        if (_isPlaying || _showPlaybackBar || _playbackSnapshot != null) {
          _stopPlaybackInternal();
        }
        if (dayChanged) {
          _scrollDateStripTo(next.selectedDayKey);
        }
        if (_highlightedSegmentIndex != null &&
            (soloChanged || ref.read(lvAppProvider).pendingFocusPlace == null)) {
          setState(() => _highlightedSegmentIndex = null);
        }
      },
    );

    ref.listen(
      lvAppProvider.select(
        (s) => (
          focus: s.pendingFocusPlace,
          isPartner: s.pendingFocusIsPartner,
        ),
      ),
      (previous, next) {
        final focus = next.focus;
        if (focus != null &&
            focus.isNotEmpty &&
            (focus != previous?.focus ||
                next.isPartner != previous?.isPartner)) {
          _handleFocusPlaceRequest(focus, next.isPartner);
        }
      },
    );

    final adaptive = context.lvColors;
    final isDark = adaptive.isDark;

    final sessionSnap = ref.watch(
      lvAppProvider.select(
        (s) => (
          mapEngine: s.session.mapEngine,
          hasPartner: s.session.hasPartner,
          isSolo: s.session.isSoloMode,
          isDemoMode: s.session.isDemoMode,
          selectedDayKey: s.selectedDayKey,
        ),
      ),
    );
    final geofences = ref.watch(lvAppProvider.select((s) => s.geofences));
    final viewingPartner = sessionSnap.hasPartner ? _viewingPartner : false;

    final reportsMap = ref.watch(
      lvAppProvider.select(
        (s) => viewingPartner ? s.partnerDailyReports : s.myDailyReports,
      ),
    );
    final personSnap = ref.watch(
      lvAppProvider.select(
        (s) => (
          myState: s.myState,
          partnerState: s.partnerState,
        ),
      ),
    );

    final dayKeys = reportsMap.keys.toList()..sort();
    if (dayKeys.isEmpty) {
      dayKeys.add(sessionSnap.selectedDayKey);
    }
    final effectiveDayKey = dayKeys.contains(sessionSnap.selectedDayKey)
        ? sessionSnap.selectedDayKey
        : dayKeys.last;
    final report =
        reportsMap[effectiveDayKey] ?? DailyPhoneReport.empty(effectiveDayKey);
    final points = report.trackPoints;

    // Memoized trajectory segmentation via Wave 2A derived provider!
    final segments = ref.watch(
      dayTrackSegmentsProvider(
        (isPartner: viewingPartner, dayKey: effectiveDayKey),
      ),
    );
    final placeCallouts = _buildPlaceCallouts(
      segments: segments,
      geofences: geofences,
      engine: sessionSnap.mapEngine,
    );

    final activePerson =
        viewingPartner ? personSnap.partnerState : personSnap.myState;
    final adapter = MapProviderAdapter.forEngine(sessionSnap.mapEngine);

    final activePlaybackPoints =
        _showPlaybackBar && _playbackSnapshot != null ? _playbackSnapshot! : points;
    final centerWgs =
        points.isNotEmpty ? points.last.point : activePerson.point;
    final canPlay = points.length >= 2;
    final stayCount =
        segments.where((s) => s.type == JourneySegmentType.stay).length;
    final totalMoveMeters = segments
        .where((s) => s.type == JourneySegmentType.move)
        .fold<double>(0, (sum, s) => sum + s.distanceMeters);
    final topPadding = MediaQuery.paddingOf(context).top;

    // Reactive avatar marker layer isolated inside FlutterMap.children so
    // 60-120fps interpolated playback NEVER rebuilds FootprintsScreen!
    final playbackAvatarLayer = ValueListenableBuilder<_PlaybackPose?>(
      valueListenable: _playbackPoseNotifier,
      builder: (context, pose, _) {
        final GeoPoint? markerWgs = pose?.pointWgs ??
            (points.isNotEmpty ? points.last.point : null);
        if (markerWgs == null) {
          return const SizedBox.shrink();
        }
        return MarkerLayer(
          markers: [
            Marker(
              point: adapter.toDisplayLatLng(markerWgs),
              width: 56,
              height: 56,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: adaptive.card,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: viewingPartner
                        ? (isDark ? LvColors.limePrimary : LvColors.limeBright)
                        : LvColors.coral,
                    width: 3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (isDark ? Colors.black : LvColors.charcoal)
                          .withValues(alpha: isDark ? 0.38 : 0.22),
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
          ],
        );
      },
    );

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      body: Column(
        children: [
          // Top interactive route map with couple switcher, playback & date strip
          Expanded(
            flex: 11,
            child: Stack(
              children: [
                Positioned.fill(
                  child: LvMapCanvas(
                    engineType: sessionSnap.mapEngine,
                    centerWgs: centerWgs,
                    zoom: 13.4,
                    mapController: _mapController,
                    polylineWgs:
                        points.map((e) => e.point).toList(growable: false),
                    placeCallouts: placeCallouts,
                    extraLayers: [playbackAvatarLayer],
                    enableTiles: widget.enableNetworkTiles,
                    attributionPadding: EdgeInsets.only(
                      left: 14,
                      bottom: _showPlaybackBar ? 132 : 62,
                    ),
                    tileErrorBannerPadding: EdgeInsets.only(
                      top: topPadding + 62,
                    ),
                  ),
                ),

                // Top floating header: title pill + avatar toggle + play CTA
                Positioned(
                  top: topPadding + 10,
                  left: 16,
                  right: 16,
                  child: Row(
                    children: [
                      LvPillBadge(
                        label: '足迹时光轴',
                        icon: Icons.route_rounded,
                        backgroundColor: adaptive.card,
                        foregroundColor: adaptive.textPrimary,
                        borderColor: adaptive.hairline,
                        elevated: true,
                        fontSize: 13,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                      const Spacer(),
                      if (sessionSnap.hasPartner)
                        Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: adaptive.card,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: adaptive.hairline,
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: (isDark
                                        ? Colors.black
                                        : LvColors.charcoal)
                                    .withValues(alpha: isDark ? 0.30 : 0.08),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _AvatarToggleChip(
                                imageBase64:
                                    personSnap.partnerState.avatarImageB64,
                                avatarKey: personSnap.partnerState.avatarKey,
                                label: 'Ta',
                                selected: viewingPartner,
                                activeColor: adaptive.limeTint,
                                activeTextColor: adaptive.limeText,
                                onTap: () => _switchViewingPerson(true),
                              ),
                              const SizedBox(width: 4),
                              _AvatarToggleChip(
                                imageBase64: personSnap.myState.avatarImageB64,
                                avatarKey: personSnap.myState.avatarKey,
                                label: '我',
                                selected: !viewingPartner,
                                activeColor: adaptive.coralSoft,
                                activeTextColor: adaptive.coralText,
                                onTap: () => _switchViewingPerson(false),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.fromLTRB(4, 4, 11, 4),
                          decoration: BoxDecoration(
                            color: adaptive.card,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: adaptive.hairline,
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: (isDark
                                        ? Colors.black
                                        : LvColors.charcoal)
                                    .withValues(alpha: isDark ? 0.30 : 0.08),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LvAvatarView(
                                imageBase64: personSnap.myState.avatarImageB64,
                                avatarKey: personSnap.myState.avatarKey,
                                size: 28,
                                borderColor: isDark
                                    ? LvColors.limePrimary
                                    : LvColors.limeDeep,
                                borderWidth: 1.5,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '我的足迹',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: adaptive.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(width: 8),
                      // Trajectory playback trigger (>= 44dp touch target,
                      // shows gentle hint when only 1 point!)
                      Tooltip(
                        message: _isPlaying ? '暂停轨迹回放' : '播放当天轨迹',
                        child: Semantics(
                          button: true,
                          label: _isPlaying ? '暂停轨迹回放' : '播放当天轨迹',
                          child: GestureDetector(
                            onTap: () => _handlePlayButtonTap(
                              points,
                              sessionSnap.mapEngine,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: canPlay
                                    ? (_isPlaying
                                        ? adaptive.limeTint
                                        : (isDark
                                            ? LvColors.limePrimary
                                            : LvColors.charcoal))
                                    : adaptive.card,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: canPlay
                                      ? (_isPlaying
                                          ? adaptive.limeText
                                              .withValues(alpha: 0.40)
                                          : (isDark
                                              ? LvColors.limePrimary
                                              : LvColors.charcoal))
                                      : adaptive.hairline,
                                  width: 1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: (isDark
                                            ? Colors.black
                                            : LvColors.charcoal)
                                        .withValues(
                                      alpha: canPlay
                                          ? (isDark ? 0.34 : 0.12)
                                          : (isDark ? 0.24 : 0.06),
                                    ),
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
                                        ? adaptive.limeText
                                        : (isDark
                                            ? LvColors.charcoal
                                            : Colors.white))
                                    : adaptive.textMuted,
                                size: 22,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Full-day route overview button ("全景查看当天路线")
                if (points.isNotEmpty)
                  Positioned(
                    right: 16,
                    bottom: _showPlaybackBar ? 132 : 64,
                    child: Tooltip(
                      message: '全景查看当天路线',
                      child: Semantics(
                        button: true,
                        label: '全景查看当天路线',
                        child: GestureDetector(
                          key: const ValueKey('footprints-fit-route-btn'),
                          onTap: () {
                            _pausePlaybackIfPlaying();
                            _fitPointsBounds(
                              points.map((e) => e.point).toList(growable: false),
                              sessionSnap.mapEngine,
                              topSafePadding: topPadding,
                            );
                          },
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: adaptive.card,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: adaptive.hairline,
                                width: 1,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: (isDark
                                          ? Colors.black
                                          : LvColors.charcoal)
                                      .withValues(alpha: isDark ? 0.34 : 0.10),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.fit_screen_rounded,
                              size: 20,
                              color: adaptive.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // Compact floating playback scrubber bar when playing/active
                if (_showPlaybackBar && activePlaybackPoints.length >= 2)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 62,
                    child: _CompactPlaybackBar(
                      snapshot: activePlaybackPoints,
                      poseListenable: _playbackPoseNotifier,
                      fallbackIndex: _playbackIndex,
                      timeFmt: _timeFmt,
                      isPlaying: _isPlaying,
                      speed: _playbackSpeed,
                      onTogglePlay: () => _togglePlayback(
                        activePlaybackPoints,
                        sessionSnap.mapEngine,
                      ),
                      onToggleSpeed: _cyclePlaybackSpeed,
                      onScrub: (progress) =>
                          _scrubPlayback(progress, sessionSnap.mapEngine),
                      onClose: _stopPlaybackInternal,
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
                          color: adaptive.card,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: adaptive.hairline,
                            width: 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: (isDark ? Colors.black : LvColors.charcoal)
                                  .withValues(alpha: isDark ? 0.28 : 0.06),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 14,
                              color: adaptive.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '这一天还没有采集到轨迹点',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: adaptive.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Scrollable dark floating date selector strip (zero overflow on 360px!)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: (isDark ? LvColors.darkCardElevated : LvColors.charcoal)
                          .withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(999),
                      border: isDark
                          ? Border.all(color: adaptive.hairline, width: 1)
                          : null,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.24),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: LayoutBuilder(
                      builder: (context, stripConstraints) {
                        return SingleChildScrollView(
                          controller: _dateStripScrollCtrl,
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: stripConstraints.maxWidth,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var i = 0; i < dayKeys.length; i++)
                                  Builder(
                                    builder: (context) {
                                      final dk = dayKeys[i];
                                      final isActive = dk == effectiveDayKey;
                                      final itemKey = _dateItemKeys.putIfAbsent(
                                        dk,
                                        GlobalKey.new,
                                      );
                                      return GestureDetector(
                                        key: itemKey,
                                        onTap: () => _selectDay(dk),
                                        behavior: HitTestBehavior.opaque,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 11,
                                            vertical: 3,
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                _formatDateLabel(
                                                  dk,
                                                  i,
                                                  dayKeys.length,
                                                ),
                                                style: TextStyle(
                                                  color: isActive
                                                      ? LvColors.limePrimary
                                                      : Colors.white70,
                                                  fontSize: 13,
                                                  fontWeight: isActive
                                                      ? FontWeight.w800
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              AnimatedContainer(
                                                duration: const Duration(
                                                  milliseconds: 200,
                                                ),
                                                width: isActive ? 20 : 0,
                                                height: 2.5,
                                                decoration: BoxDecoration(
                                                  color: LvColors.limePrimary,
                                                  borderRadius:
                                                      BorderRadius.circular(99),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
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
                color: adaptive.surfaceBg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                border: Border(
                  top: BorderSide(
                    color: adaptive.hairline,
                    width: 1,
                  ),
                ),
              ),
              child: points.isEmpty
                  ? _EmptyFootprintsState(
                      isPartner: viewingPartner,
                      isSolo: sessionSnap.isSolo,
                      person: activePerson,
                      isDemoMode: sessionSnap.isDemoMode,
                      isRefreshing: _isRefreshing,
                      onRefresh: _refreshFootprints,
                      onOpenPermissions: sessionSnap.isSolo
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
                              Expanded(
                                child: Text(
                                  '${viewingPartner ? activePerson.nickname : "我"}的当日轨迹',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                    color: adaptive.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              LvPillBadge(
                                label: '$stayCount 处停留',
                                backgroundColor: adaptive.coralSoft,
                                foregroundColor: adaptive.coralText,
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
                                  backgroundColor: adaptive.limeTint,
                                  foregroundColor: adaptive.limeText,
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
                                      geofences: geofences,
                                      point: seg.startPoint,
                                    )
                                  : 'custom';

                              return LvSurfaceCard(
                                padding: const EdgeInsets.all(13),
                                radius: 18,
                                color: adaptive.card,
                                borderColor: isSelected
                                    ? (isDark
                                        ? LvColors.limePrimary
                                        : LvColors.limeDeep)
                                    : adaptive.hairline,
                                borderWidth: isSelected ? 1.5 : 1.0,
                                onTap: () {
                                  _pausePlaybackIfPlaying();
                                  setState(
                                    () => _highlightedSegmentIndex = idx,
                                  );
                                  if (isStay) {
                                    _moveCameraTo(
                                      seg.startPoint,
                                      sessionSnap.mapEngine,
                                      zoom: 14.8,
                                    );
                                  } else {
                                    final segPts = seg.points.length >= 2
                                        ? seg.points
                                            .map((p) => p.point)
                                            .toList(growable: false)
                                        : [seg.startPoint, seg.endPoint];
                                    _fitPointsBounds(
                                      segPts,
                                      sessionSnap.mapEngine,
                                      topSafePadding: topPadding,
                                    );
                                  }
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
                                          color: adaptive.limeTint,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                            color: adaptive.limeText
                                                .withValues(alpha: 0.22),
                                          ),
                                        ),
                                        child: Icon(
                                          Icons.directions_run_rounded,
                                          color: adaptive.limeText,
                                          size: 20,
                                        ),
                                      ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          SizedBox(
                                            width: double.infinity,
                                            child: Wrap(
                                              alignment:
                                                  WrapAlignment.spaceBetween,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              spacing: 8,
                                              runSpacing: 4,
                                              children: [
                                                Wrap(
                                                  spacing: 7,
                                                  runSpacing: 4,
                                                  crossAxisAlignment:
                                                      WrapCrossAlignment.center,
                                                  children: [
                                                    LvPillBadge(
                                                      label: isStay
                                                          ? '停留 ${seg.formattedDuration}'
                                                          : '移动 ${seg.formattedDuration}',
                                                      backgroundColor: isStay
                                                          ? adaptive.coralSoft
                                                          : adaptive.limeTint,
                                                      foregroundColor: isStay
                                                          ? adaptive.coralText
                                                          : adaptive.limeText,
                                                      fontSize: 10.5,
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 8,
                                                        vertical: 3,
                                                      ),
                                                    ),
                                                    if (!isStay &&
                                                        seg.distanceMeters > 0)
                                                      Text(
                                                        CoordConverter
                                                            .formatDistance(
                                                          seg.distanceMeters,
                                                        ),
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: adaptive
                                                              .textSecondary,
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                                Text(
                                                  '${_timeFmt.format(seg.startTime.toLocal())} - ${_timeFmt.format(seg.endTime.toLocal())}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: adaptive.textMuted,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            isStay
                                                ? seg.placeLabel
                                                : '${shortenPlaceLabel(seg.placeLabel)} → ${shortenPlaceLabel(seg.endPlaceLabel ?? "目的地")}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: adaptive.textPrimary,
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
    required this.snapshot,
    required this.poseListenable,
    required this.fallbackIndex,
    required this.timeFmt,
    required this.isPlaying,
    required this.speed,
    required this.onTogglePlay,
    required this.onToggleSpeed,
    required this.onScrub,
    required this.onClose,
  });

  final List<TrackPoint> snapshot;
  final ValueListenable<_PlaybackPose?> poseListenable;
  final int fallbackIndex;
  final DateFormat timeFmt;
  final bool isPlaying;
  final int speed;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleSpeed;
  final ValueChanged<double> onScrub;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final maxIdx = math.max(1, snapshot.length - 1);

    return ValueListenableBuilder<_PlaybackPose?>(
      valueListenable: poseListenable,
      builder: (context, pose, _) {
        final safeIdx = (pose?.index ?? fallbackIndex).clamp(0, maxIdx);
        final progress =
            (pose?.progress ?? safeIdx.toDouble()).clamp(0.0, maxIdx.toDouble());
        final currentPoint = snapshot[safeIdx];

        return Container(
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          decoration: BoxDecoration(
            color: adaptive.card.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: adaptive.hairline, width: 1),
            boxShadow: [
              BoxShadow(
                color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                    .withValues(alpha: adaptive.isDark ? 0.38 : 0.14),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Semantics(
                button: true,
                label: isPlaying ? '暂停回放' : '继续回放',
                child: GestureDetector(
                  onTap: onTogglePlay,
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: const BoxDecoration(
                          color: LvColors.limePrimary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: LvColors.charcoal,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    timeFmt.format(currentPoint.timestamp.toLocal()),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w900,
                      color: adaptive.textPrimary,
                      height: 1.05,
                    ),
                  ),
                  SizedBox(
                    width: 62,
                    child: Text(
                      shortenPlaceLabel(currentPoint.placeName ?? '移动途中'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: adaptive.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    activeTrackColor: adaptive.isDark
                        ? LvColors.limePrimary
                        : LvColors.limeDeep,
                    inactiveTrackColor: adaptive.divider,
                    thumbColor: adaptive.isDark
                        ? LvColors.limePrimary
                        : LvColors.charcoal,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                  ),
                  child: Slider(
                    value: progress,
                    min: 0,
                    max: maxIdx.toDouble(),
                    onChanged: onScrub,
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: '切换回放倍速，当前 $speed 倍速',
                child: GestureDetector(
                  onTap: onToggleSpeed,
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    height: 44,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: adaptive.isDark
                              ? LvColors.limePrimary
                              : LvColors.charcoal,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${speed}x',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: adaptive.isDark
                                ? LvColors.charcoal
                                : LvColors.limePrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Expanded >= 44dp touch area close button
              Semantics(
                button: true,
                label: '关闭回放',
                child: GestureDetector(
                  key: const ValueKey('playback-close-btn'),
                  onTap: onClose,
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: adaptive.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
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
    final adaptive = context.lvColors;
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
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: adaptive.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isSolo
                  ? '开启实时定位权限后，你当天去过的地点、停留时长与移动路线会自动整理保存在本机。'
                  : '开启实时定位守护后，当天去过的地点与停留时光会自动整理成专属轨迹。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: adaptive.textSecondary,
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
                    height: 44,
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
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      icon: Icons.health_and_safety_rounded,
                      label: '权限守护体检',
                      backgroundColor: adaptive.cardElevated,
                      foregroundColor: adaptive.textPrimary,
                      borderColor: adaptive.hairline,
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
    required this.activeTextColor,
    required this.onTap,
  });

  final String? imageBase64;
  final String avatarKey;
  final String label;
  final bool selected;
  final Color activeColor;
  final Color activeTextColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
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
              borderColor: selected ? adaptive.card : Colors.transparent,
              borderWidth: selected ? 1.5 : 0,
            ),
            if (selected) ...[
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: activeTextColor,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
