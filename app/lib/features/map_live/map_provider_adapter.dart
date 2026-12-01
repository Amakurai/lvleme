import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';

/// Abstraction over pluggable map rendering providers.
///
/// - [MapEngineType.amap]: Converts canonical WGS-84 points to GCJ-02 on-the-fly
///   and renders clean Chinese AMap road/POI tiles (with native AMap PlatformView
///   hook ready if a developer drops in the proprietary native AMap SDK).
/// - [MapEngineType.osm]: Zero-key open-source WGS-84 CartoDB Voyager / OSM tiles.
abstract class MapProviderAdapter {
  MapEngineType get engineType;
  String get displayName;
  String get tileUrlTemplate;
  List<String> get subdomains;
  String get attribution;

  /// Converts canonical WGS-84 coordinates into the display projection expected
  /// by this map engine so switching engines never causes drift.
  LatLng toDisplayLatLng(GeoPoint wgsPoint);

  static MapProviderAdapter forEngine(MapEngineType type) => switch (type) {
        MapEngineType.amap => const AMapProviderAdapter(),
        MapEngineType.osm => const OsmOpenProviderAdapter(),
      };
}

class AMapProviderAdapter implements MapProviderAdapter {
  const AMapProviderAdapter();

  @override
  MapEngineType get engineType => MapEngineType.amap;

  @override
  String get displayName => '高德中文 (GCJ-02)';

  // Standard AMap clean Chinese street/POI tile layer (style=8).
  // Intentionally omits `scale=1` so high-density `retinaMode` simulation does
  // not conflict with forced 1x tile scaling.
  @override
  String get tileUrlTemplate =>
      'https://webrd0{s}.is.autonavi.com/appmaptile?lang=zh_cn&size=1&style=8&x={x}&y={y}&z={z}';

  @override
  List<String> get subdomains => const ['1', '2', '3', '4'];

  @override
  String get attribution => '高德地图';

  @override
  LatLng toDisplayLatLng(GeoPoint wgsPoint) {
    final gcj = CoordConverter.wgs84ToGcj02(wgsPoint.lat, wgsPoint.lng);
    return LatLng(gcj.lat, gcj.lng);
  }
}

class OsmOpenProviderAdapter implements MapProviderAdapter {
  const OsmOpenProviderAdapter();

  @override
  MapEngineType get engineType => MapEngineType.osm;

  @override
  String get displayName => 'OSM 开源 (WGS-84)';

  // Clean light pastel basemap via CartoDB Voyager / OpenStreetMap with `{r}`
  // server-side retina support.
  @override
  String get tileUrlTemplate =>
      'https://{s}.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}{r}.png';

  @override
  List<String> get subdomains => const ['a', 'b', 'c', 'd'];

  @override
  String get attribution => '© OpenStreetMap';

  @override
  LatLng toDisplayLatLng(GeoPoint wgsPoint) =>
      LatLng(wgsPoint.lat, wgsPoint.lng);
}

/// Floating place-callout bubble displayed over stay points on the map.
class MapPlaceCallout {
  const MapPlaceCallout({
    required this.pointWgs,
    required this.label,
    this.category = 'custom',
    this.subtitle,
    this.isHighlighted = false,
    this.onTap,
  });

  final GeoPoint pointWgs;
  final String label;

  /// One of `home`, `company`, `school`, `park`, `cafe`, `custom`.
  final String category;
  final String? subtitle;
  final bool isHighlighted;
  final VoidCallback? onTap;
}

/// Resolves a semantic place category (`home`, `company`, `school`, `park`,
/// `cafe`, `custom`) from nearby geofences or Chinese place text.
String inferPlaceCategory(
  String placeName, {
  List<GeofencePlace> geofences = const [],
  GeoPoint? point,
}) {
  if (point != null) {
    for (final fence in geofences) {
      final dist = CoordConverter.haversineMeters(point, fence.center);
      if (dist <= math.max(fence.radiusMeters, 220)) {
        return fence.category;
      }
    }
  }
  final lower = placeName.trim().toLowerCase();
  for (final fence in geofences) {
    if (lower.contains(fence.name.toLowerCase())) {
      return fence.category;
    }
  }
  if (lower.contains('家') ||
      lower.contains('小区') ||
      lower.contains('外滩') ||
      lower.contains('公寓') ||
      lower.contains('花园')) {
    return 'home';
  }
  if (lower.contains('公司') ||
      lower.contains('中心') ||
      lower.contains('大厦') ||
      lower.contains('工作室') ||
      lower.contains('写字楼') ||
      lower.contains('科技园') ||
      lower.contains('金融城')) {
    return 'company';
  }
  if (lower.contains('学校') ||
      lower.contains('大学') ||
      lower.contains('学院') ||
      lower.contains('校园') ||
      lower.contains('图书馆')) {
    return 'school';
  }
  if (lower.contains('公园') ||
      lower.contains('步道') ||
      lower.contains('绿道') ||
      lower.contains('广场') ||
      lower.contains('湖')) {
    return 'park';
  }
  if (lower.contains('咖啡') ||
      lower.contains('cafe') ||
      lower.contains('茶') ||
      lower.contains('餐厅') ||
      lower.contains('甜品') ||
      lower.contains('奶茶')) {
    return 'cafe';
  }
  return 'custom';
}

/// Shortens verbose addresses into crisp map-callout names like `家`, `公司`,
/// `南站公园`, or `手冲咖啡馆`.
String shortenPlaceLabel(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '停留点';

  if (trimmed.contains('·')) {
    final parts = trimmed
        .split('·')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.isNotEmpty) {
      final first = parts.first;
      if (first == '家' || first == '公司' || first == '学校') {
        return first;
      }
      if (parts.length > 1 && parts.last.length <= 8) {
        return parts.last;
      }
      return first;
    }
  }

  // Strip leading administrative district + street prefix when a POI suffix exists
  // e.g. "武侯区广和二街南站公园" -> "南站公园".
  final poiMatch = RegExp(
    r'^(?:[\u4e00-\u9fa5]{2,4}[市区县])?(?:[\u4e00-\u9fa50-9]{2,6}(?:大道|街|路|巷))(.{2,10})$',
  ).firstMatch(trimmed);
  if (poiMatch != null) {
    final candidate = poiMatch.group(1)?.trim();
    if (candidate != null && candidate.length >= 2) {
      return candidate;
    }
  }

  return trimmed.length > 8 ? '${trimmed.substring(0, 7)}…' : trimmed;
}

/// Restrained map data-source attribution badge rendered cleanly in the corner.
class LvMapAttributionBadge extends StatelessWidget {
  const LvMapAttributionBadge({
    super.key,
    required this.attribution,
  });

  final String attribution;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: adaptive.card.withValues(alpha: adaptive.isDark ? 0.78 : 0.82),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: adaptive.hairline.withValues(alpha: 0.7),
            width: 0.8,
          ),
        ),
        child: Text(
          attribution,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: adaptive.textMuted,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

/// Non-intrusive offline / slow tile loading notice with one-tap retry.
class LvMapTileDegradedBanner extends StatelessWidget {
  const LvMapTileDegradedBanner({
    super.key,
    required this.onRetry,
  });

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Container(
      padding: const EdgeInsets.fromLTRB(11, 6, 8, 6),
      decoration: BoxDecoration(
        color: adaptive.card.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: adaptive.hairline, width: 1),
        boxShadow: [
          BoxShadow(
            color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                .withValues(alpha: adaptive.isDark ? 0.34 : 0.10),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 14,
            color: adaptive.coralText,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '地图加载缓慢 · 离线降级显示',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: adaptive.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: '重试加载地图',
            child: GestureDetector(
              onTap: onRetry,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: adaptive.limeTint,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '重试',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: adaptive.limeText,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Reusable interactive map canvas backed by [MapProviderAdapter], featuring
/// tile error resilience, restrained source attribution, dark-mode glare
/// softening, and optional reactive overlay layers.
class LvMapCanvas extends StatefulWidget {
  const LvMapCanvas({
    super.key,
    required this.engineType,
    required this.centerWgs,
    this.zoom = 15.0,
    this.mapController,
    this.markers = const [],
    this.polylineWgs = const [],
    this.stopPointsWgs = const [],
    this.placeCallouts = const [],
    this.geofences = const [],
    this.enableTiles = true,
    this.extraLayers = const [],
    this.showAttribution = true,
    this.attributionPadding = const EdgeInsets.only(left: 10, bottom: 8),
    this.attributionAlignment = Alignment.bottomLeft,
    this.showTileErrorBanner = true,
    this.tileErrorBannerPadding = const EdgeInsets.only(top: 12),
    this.bottomOverlayHeightListenable,
  });

  final MapEngineType engineType;
  final GeoPoint centerWgs;
  final double zoom;
  final MapController? mapController;
  final List<Marker> markers;
  final List<GeoPoint> polylineWgs;
  final List<GeoPoint> stopPointsWgs;
  final List<MapPlaceCallout> placeCallouts;
  final List<GeofencePlace> geofences;
  final bool enableTiles;

  /// Optional reactive layers mounted directly inside [FlutterMap.children]
  /// (e.g. a `ValueListenableBuilder` marker layer) so high-frequency updates
  /// never rebuild the map or tile layer.
  final List<Widget> extraLayers;

  final bool showAttribution;
  final EdgeInsets attributionPadding;
  final Alignment attributionAlignment;
  final bool showTileErrorBanner;
  final EdgeInsets tileErrorBannerPadding;

  /// Optional listenable reporting dynamic bottom sheet height in pixels so the
  /// attribution badge floats smoothly above the sheet with zero map rebuilds.
  final ValueListenable<double>? bottomOverlayHeightListenable;

  @override
  State<LvMapCanvas> createState() => _LvMapCanvasState();
}

class _LvMapCanvasState extends State<LvMapCanvas> {
  static const int _degradedErrorThreshold = 3;
  static const Duration _errorWindow = Duration(seconds: 15);

  final ValueNotifier<bool> _tileDegradedNotifier = ValueNotifier<bool>(false);
  final StreamController<void> _tileResetController =
      StreamController<void>.broadcast();

  int _recentTileErrorCount = 0;
  DateTime? _errorWindowStartedAt;

  @override
  void didUpdateWidget(covariant LvMapCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engineType != widget.engineType) {
      _resetTileErrorState();
    }
  }

  @override
  void dispose() {
    _tileDegradedNotifier.dispose();
    _tileResetController.close();
    super.dispose();
  }

  void _resetTileErrorState() {
    _recentTileErrorCount = 0;
    _errorWindowStartedAt = null;
    if (_tileDegradedNotifier.value) {
      _tileDegradedNotifier.value = false;
    }
  }

  void _handleTileError(
    TileImage tile,
    Object error,
    StackTrace? stackTrace,
  ) {
    if (!mounted) return;
    final now = DateTime.now();
    if (_errorWindowStartedAt == null ||
        now.difference(_errorWindowStartedAt!) > _errorWindow) {
      _errorWindowStartedAt = now;
      _recentTileErrorCount = 1;
    } else {
      _recentTileErrorCount += 1;
    }
    if (_recentTileErrorCount >= _degradedErrorThreshold &&
        !_tileDegradedNotifier.value) {
      _tileDegradedNotifier.value = true;
    }
  }

  void _retryTiles() {
    _resetTileErrorState();
    if (!_tileResetController.isClosed) {
      _tileResetController.add(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final isDark = adaptive.isDark;
    final adapter = MapProviderAdapter.forEngine(widget.engineType);
    final displayCenter = adapter.toDisplayLatLng(widget.centerWgs);
    final routeLatLngs =
        widget.polylineWgs.map(adapter.toDisplayLatLng).toList(growable: false);

    final fenceFill = isDark
        ? LvColors.limePrimary.withValues(alpha: 0.10)
        : LvColors.limeDeep.withValues(alpha: 0.08);
    final fenceBorder = isDark
        ? LvColors.limePrimary.withValues(alpha: 0.48)
        : LvColors.limeDeep.withValues(alpha: 0.35);

    return Stack(
      children: [
        Positioned.fill(
          child: FlutterMap(
            mapController: widget.mapController,
            options: MapOptions(
              initialCenter: displayCenter,
              initialZoom: widget.zoom,
              minZoom: 3,
              maxZoom: 18,
              backgroundColor:
                  isDark ? const Color(0xFF1A201C) : const Color(0xFFEDF3EA),
            ),
            children: [
              if (widget.enableTiles)
                TileLayer(
                  urlTemplate: adapter.tileUrlTemplate,
                  subdomains: adapter.subdomains,
                  userAgentPackageName: 'top.lvleme.lvleme',
                  maxNativeZoom: 18,
                  retinaMode: RetinaMode.isHighDensity(context),
                  reset: _tileResetController.stream,
                  evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
                  errorTileCallback: _handleTileError,
                  tileBuilder: isDark ? _darkSoftenedTileBuilder : null,
                  tileDisplay: const TileDisplay.fadeIn(
                    duration: Duration(milliseconds: 120),
                  ),
                ),
              if (widget.geofences.isNotEmpty)
                CircleLayer(
                  circles: widget.geofences
                      .map(
                        (f) => CircleMarker(
                          point: adapter.toDisplayLatLng(f.center),
                          radius: f.radiusMeters,
                          useRadiusInMeter: true,
                          color: fenceFill,
                          borderColor: fenceBorder,
                          borderStrokeWidth: 1.2,
                        ),
                      )
                      .toList(growable: false),
                ),
              if (routeLatLngs.length >= 2)
                PolylineLayer(
                  polylines: [
                    // Subtle ambient grounding shadow under the route trajectory
                    Polyline(
                      points: routeLatLngs,
                      strokeWidth: 9,
                      color: (isDark ? Colors.black : LvColors.charcoal)
                          .withValues(alpha: isDark ? 0.25 : 0.06),
                    ),
                    Polyline(
                      points: routeLatLngs,
                      strokeWidth: 5.5,
                      color: isDark ? LvColors.limePrimary : LvColors.limeDeep,
                      borderStrokeWidth: 2.0,
                      borderColor: isDark ? LvColors.darkCard : Colors.white,
                    ),
                  ],
                ),
              if (widget.placeCallouts.isNotEmpty)
                MarkerLayer(
                  markers: [
                    for (final callout in widget.placeCallouts)
                      Marker(
                        point: adapter.toDisplayLatLng(callout.pointWgs),
                        width: 152,
                        height: 70,
                        alignment: Alignment.topCenter,
                        child: _MapPlaceCalloutBubble(callout: callout),
                      ),
                  ],
                )
              else if (widget.stopPointsWgs.isNotEmpty)
                MarkerLayer(
                  markers: [
                    for (var i = 0; i < widget.stopPointsWgs.length; i++)
                      Marker(
                        point: adapter.toDisplayLatLng(widget.stopPointsWgs[i]),
                        width: 24,
                        height: 24,
                        child: Container(
                          decoration: BoxDecoration(
                            color: i == 0 ? LvColors.limeDeep : LvColors.coral,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isDark ? LvColors.darkCard : Colors.white,
                              width: 2.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: LvColors.charcoal.withValues(alpha: 0.18),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          alignment: Alignment.center,
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              if (widget.markers.isNotEmpty)
                MarkerLayer(markers: widget.markers),
              ...widget.extraLayers,
            ],
          ),
        ),
        if (widget.showTileErrorBanner && widget.enableTiles)
          Positioned(
            top: widget.tileErrorBannerPadding.top,
            left: 16,
            right: 16,
            child: ValueListenableBuilder<bool>(
              valueListenable: _tileDegradedNotifier,
              builder: (context, isDegraded, _) {
                if (!isDegraded) return const SizedBox.shrink();
                return Align(
                  alignment: Alignment.topCenter,
                  child: LvMapTileDegradedBanner(onRetry: _retryTiles),
                );
              },
            ),
          ),
        if (widget.showAttribution)
          if (widget.bottomOverlayHeightListenable != null)
            ValueListenableBuilder<double>(
              valueListenable: widget.bottomOverlayHeightListenable!,
              builder: (context, bottomHeight, _) {
                return Positioned(
                  left: widget.attributionPadding.left,
                  bottom: bottomHeight + 10,
                  child: LvMapAttributionBadge(
                    attribution: adapter.attribution,
                  ),
                );
              },
            )
          else
            Positioned.fill(
              child: Align(
                alignment: widget.attributionAlignment,
                child: Padding(
                  padding: widget.attributionPadding,
                  child: LvMapAttributionBadge(
                    attribution: adapter.attribution,
                  ),
                ),
              ),
            ),
      ],
    );
  }

  static Widget _darkSoftenedTileBuilder(
    BuildContext context,
    Widget tileWidget,
    TileImage tile,
  ) {
    return ColorFiltered(
      colorFilter: ColorFilter.mode(
        LvColors.darkSurfaceBg.withValues(alpha: 0.30),
        BlendMode.darken,
      ),
      child: tileWidget,
    );
  }
}

class _MapPlaceCalloutBubble extends StatelessWidget {
  const _MapPlaceCalloutBubble({required this.callout});

  final MapPlaceCallout callout;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final fillColor =
        callout.isHighlighted ? adaptive.cardElevated : adaptive.card;
    final highlightAccent =
        adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep;
    final borderColor = callout.isHighlighted
        ? highlightAccent
        : (adaptive.isDark
            ? adaptive.hairline
            : LvColors.charcoal.withValues(alpha: 0.12));

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Semantics(
        button: callout.onTap != null,
        label: callout.subtitle != null && callout.subtitle!.isNotEmpty
            ? '${callout.label}，停留${callout.subtitle}'
            : callout.label,
        child: GestureDetector(
          onTap: callout.onTap,
          behavior: HitTestBehavior.opaque,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.bottomCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Container(
                  constraints: const BoxConstraints(maxWidth: 146),
                  padding: const EdgeInsets.fromLTRB(5, 4, 10, 4),
                  decoration: BoxDecoration(
                    color: fillColor,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: borderColor,
                      width: callout.isHighlighted ? 1.5 : 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color:
                            (adaptive.isDark ? Colors.black : LvColors.charcoal)
                                .withValues(
                          alpha: callout.isHighlighted
                              ? (adaptive.isDark ? 0.36 : 0.12)
                              : (adaptive.isDark ? 0.28 : 0.07),
                        ),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LvPlaceCategoryIcon(category: callout.category, size: 22),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              callout.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: adaptive.textPrimary,
                                height: 1.15,
                              ),
                            ),
                            if (callout.subtitle != null &&
                                callout.subtitle!.isNotEmpty)
                              Text(
                                callout.subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w500,
                                  color: adaptive.textSecondary,
                                  height: 1.15,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Crisp downward pointer tip & anchor dot resting on the route
                CustomPaint(
                  size: const Size(12, 6),
                  painter: _PinTailPainter(
                    fillColor: fillColor,
                    strokeColor: borderColor,
                  ),
                ),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color:
                        callout.isHighlighted ? highlightAccent : LvColors.coral,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: adaptive.isDark ? LvColors.darkCard : Colors.white,
                      width: 1.8,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: LvColors.charcoal.withValues(alpha: 0.2),
                        blurRadius: 4,
                      ),
                    ],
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

/// Tactile partner/self avatar map pin featuring `LvAvatarView` inside a
/// thick-bordered rounded pointer frame, soft pulsing radar halo isolated inside
/// a [RepaintBoundary], crisp speed/motion capsule above, `在线` live badge, and
/// clean battery pill below.
class LvPartnerMapPin extends StatefulWidget {
  const LvPartnerMapPin({
    super.key,
    required this.state,
    required this.isPartner,
    this.animateHalo = true,
    this.onTap,
  });

  final PartnerLiveState state;
  final bool isPartner;

  /// Enables the continuous breathing radar pulse. Disable in headless widget
  /// tests that call `pumpAndSettle()` to avoid infinite ticker timeouts.
  final bool animateHalo;
  final VoidCallback? onTap;

  @override
  State<LvPartnerMapPin> createState() => _LvPartnerMapPinState();
}

class _LvPartnerMapPinState extends State<LvPartnerMapPin>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    if (widget.animateHalo) {
      _pulseCtrl.repeat();
    } else {
      _pulseCtrl.value = 0.35;
    }
  }

  @override
  void didUpdateWidget(covariant LvPartnerMapPin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animateHalo != oldWidget.animateHalo) {
      if (widget.animateHalo) {
        _pulseCtrl.repeat();
      } else {
        _pulseCtrl.stop();
        _pulseCtrl.value = 0.35;
      }
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  IconData _motionIcon(MotionMode mode) => switch (mode) {
        MotionMode.driving => Icons.directions_car_rounded,
        MotionMode.cycling => Icons.pedal_bike_rounded,
        MotionMode.walking => Icons.directions_walk_rounded,
        _ => Icons.near_me_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final state = widget.state;
    final accentColor = widget.isPartner
        ? (adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep)
        : LvColors.coral;
    final haloColor = accentColor;
    final lowBattery = state.batteryPct > 0 && state.batteryPct <= 20;

    final semanticOwner = widget.isPartner
        ? (state.nickname.trim().isEmpty ? '另一半' : state.nickname.trim())
        : '我';
    final semanticBattery = state.batteryPct > 0
        ? '，电量${state.batteryPct}%${state.isCharging ? "充电中" : ""}'
        : '';
    final semanticLabel =
        '$semanticOwner，位于${state.placeName}，${state.motionMode.label}$semanticBattery'
        '${state.isMockLocation ? "，疑似模拟定位" : ""}';

    final rawName = state.nickname.trim();
    final ownerLabel = widget.isPartner
        ? (rawName.isEmpty
            ? 'Ta'
            : (rawName.length > 5 ? '${rawName.substring(0, 4)}…' : rawName))
        : '我';
    final hasBattery = state.batteryPct > 0;

    return Semantics(
      button: widget.onTap != null,
      label: semanticLabel,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Speed / motion capsule above pin when moving
            if (state.speedKmh > 0.5)
              LvPillBadge(
                label: '${state.speedKmh.toStringAsFixed(0)} km/h',
                icon: _motionIcon(state.motionMode),
                backgroundColor: LvColors.charcoal,
                foregroundColor: Colors.white,
                borderColor: Colors.white.withValues(alpha: 0.75),
                fontSize: 9.5,
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              )
            else
              const SizedBox(height: 16),
            const SizedBox(height: 2),

            // Subtle breathing radar ring + crisp rounded pointer frame + avatar
            SizedBox(
              width: 74,
              height: 66,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Calm expanding radar ring isolated inside RepaintBoundary
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _pulseCtrl,
                      builder: (context, _) {
                        final t = Curves.easeOut.transform(_pulseCtrl.value);
                        final haloSize = 48.0 + t * 24.0;
                        final haloAlpha = (1.0 - t) * 0.28;
                        return Container(
                          width: haloSize,
                          height: haloSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: haloColor.withValues(alpha: haloAlpha * 0.25),
                            border: Border.all(
                              color: haloColor.withValues(alpha: haloAlpha),
                              width: 1.2,
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  // Crisp rounded pointer frame
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          color: adaptive.card,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: accentColor,
                            width: 2.0,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color:
                                  (adaptive.isDark ? Colors.black : LvColors.charcoal)
                                      .withValues(alpha: adaptive.isDark ? 0.36 : 0.14),
                              blurRadius: 7,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: LvAvatarView(
                          imageBase64: state.avatarImageB64,
                          avatarKey: state.avatarKey,
                          size: 40,
                        ),
                      ),
                      Transform.translate(
                        offset: const Offset(0, -1.0),
                        child: CustomPaint(
                          size: const Size(12, 6),
                          painter: _PinTailPainter(
                            fillColor: accentColor,
                            strokeColor: accentColor.withValues(alpha: 0.2),
                          ),
                        ),
                      ),
                    ],
                  ),

                  // Gentle localized online pill badge
                  if (state.inApp)
                    Positioned(
                      top: -2,
                      right: -10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: LvColors.charcoal,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: adaptive.card,
                            width: 1.2,
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 5,
                              height: 5,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: LvColors.limePrimary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                            SizedBox(width: 3.5),
                            Text(
                              '在线',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 8.5,
                                fontWeight: FontWeight.w700,
                                height: 1.0,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                  // Mock-location alert badge
                  if (state.isMockLocation)
                    const Positioned(
                      top: -2,
                      left: -14,
                      child: LvPillBadge(
                        label: '疑似虚拟',
                        backgroundColor: LvColors.dangerRed,
                        foregroundColor: Colors.white,
                        fontSize: 8.5,
                        padding:
                            EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      ),
                    ),
                ],
              ),
            ),

            // Clean owner + battery capsule below pointer tip
            FittedBox(
              fit: BoxFit.scaleDown,
              child: LvPillBadge(
                label: hasBattery
                    ? '$ownerLabel · ${state.batteryPct}%'
                    : ownerLabel,
                icon: hasBattery
                    ? (state.isCharging
                        ? Icons.bolt_rounded
                        : Icons.battery_std_rounded)
                    : null,
                backgroundColor:
                    lowBattery ? LvColors.dangerRed : adaptive.card,
                foregroundColor:
                    lowBattery ? Colors.white : adaptive.textPrimary,
                borderColor: lowBattery
                    ? Colors.white.withValues(alpha: 0.8)
                    : adaptive.hairline,
                elevated: true,
                fontSize: 9.5,
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Warm merged couple pin shown when both paired partners have real locations
/// within 35 meters of each other ("在一起啦" easter egg), preventing overlapping
/// pins from occluding one another.
class LvTogetherMapPin extends StatefulWidget {
  const LvTogetherMapPin({
    super.key,
    required this.myState,
    required this.partnerState,
    this.animateHalo = true,
    this.onTap,
  });

  final PartnerLiveState myState;
  final PartnerLiveState partnerState;
  final bool animateHalo;
  final VoidCallback? onTap;

  @override
  State<LvTogetherMapPin> createState() => _LvTogetherMapPinState();
}

class _LvTogetherMapPinState extends State<LvTogetherMapPin>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    if (widget.animateHalo) {
      _pulseCtrl.repeat();
    } else {
      _pulseCtrl.value = 0.35;
    }
  }

  @override
  void didUpdateWidget(covariant LvTogetherMapPin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animateHalo != oldWidget.animateHalo) {
      if (widget.animateHalo) {
        _pulseCtrl.repeat();
      } else {
        _pulseCtrl.stop();
        _pulseCtrl.value = 0.35;
      }
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final partnerName = widget.partnerState.nickname.trim().isEmpty
        ? '另一半'
        : widget.partnerState.nickname.trim();

    return Semantics(
      button: widget.onTap != null,
      label: '在一起啦，你和$partnerName就在彼此身边，位于${widget.partnerState.placeName}',
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 112,
              height: 68,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _pulseCtrl,
                      builder: (context, _) {
                        final t = Curves.easeOut.transform(_pulseCtrl.value);
                        final haloW = 84.0 + t * 24.0;
                        final haloH = 52.0 + t * 18.0;
                        final alpha = (1.0 - t) * 0.30;
                        return Container(
                          width: haloW,
                          height: haloH,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: LvColors.coral.withValues(alpha: alpha * 0.3),
                            border: Border.all(
                              color: LvColors.coral.withValues(alpha: alpha),
                              width: 1.4,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: adaptive.card,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: LvColors.coral,
                            width: 2.0,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: (adaptive.isDark
                                      ? Colors.black
                                      : LvColors.charcoal)
                                  .withValues(alpha: adaptive.isDark ? 0.38 : 0.16),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LvAvatarView(
                              imageBase64: widget.myState.avatarImageB64,
                              avatarKey: widget.myState.avatarKey,
                              size: 36,
                              borderColor: LvColors.coral,
                              borderWidth: 1.5,
                            ),
                            Container(
                              width: 18,
                              height: 18,
                              margin: const EdgeInsets.symmetric(horizontal: 1),
                              decoration: BoxDecoration(
                                color: adaptive.coralSoft,
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.favorite_rounded,
                                size: 11,
                                color: LvColors.coral,
                              ),
                            ),
                            LvAvatarView(
                              imageBase64: widget.partnerState.avatarImageB64,
                              avatarKey: widget.partnerState.avatarKey,
                              size: 36,
                              borderColor: adaptive.isDark
                                  ? LvColors.limePrimary
                                  : LvColors.limeDeep,
                              borderWidth: 1.5,
                            ),
                          ],
                        ),
                      ),
                      Transform.translate(
                        offset: const Offset(0, -1.0),
                        child: CustomPaint(
                          size: const Size(12, 6),
                          painter: _PinTailPainter(
                            fillColor: LvColors.coral,
                            strokeColor: LvColors.coral.withValues(alpha: 0.25),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 1),
            LvPillBadge(
              label: '在一起啦',
              icon: Icons.favorite_rounded,
              backgroundColor: adaptive.coralSoft,
              foregroundColor: adaptive.coralText,
              borderColor: LvColors.coral.withValues(alpha: 0.35),
              elevated: true,
              fontSize: 10,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _PinTailPainter extends CustomPainter {
  const _PinTailPainter({
    required this.fillColor,
    required this.strokeColor,
  });

  final Color fillColor;
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.14, 0)
      ..lineTo(w * 0.50, h)
      ..lineTo(w * 0.86, 0)
      ..close();

    canvas.drawPath(path, Paint()..color = fillColor);

    final edgePath = Path()
      ..moveTo(w * 0.14, 0)
      ..lineTo(w * 0.50, h)
      ..lineTo(w * 0.86, 0);
    canvas.drawPath(
      edgePath,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _PinTailPainter oldDelegate) =>
      oldDelegate.fillColor != fillColor ||
      oldDelegate.strokeColor != strokeColor;
}
