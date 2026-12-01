import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/derived_providers.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../map_live/map_provider_adapter.dart';

/// Full-screen visual geofence map editor with live crosshair coordinate
/// tracking, real-time neon-lime radius circle preview (100m – 1000m),
/// 600ms debounced auto reverse-geocoding, frequent-place quick picks,
/// spatial overlap detection, and keyboard-safe warm editorial bottom panel.
class GeofenceEditorScreen extends ConsumerStatefulWidget {
  const GeofenceEditorScreen({
    super.key,
    this.existingPlace,
    this.enableNetworkTiles = true,
  });

  final GeofencePlace? existingPlace;
  final bool enableNetworkTiles;

  @override
  ConsumerState<GeofenceEditorScreen> createState() =>
      _GeofenceEditorScreenState();
}

class _GeofenceEditorScreenState extends ConsumerState<GeofenceEditorScreen> {
  static const List<(String, String)> _categories = [
    ('home', '家'),
    ('company', '公司'),
    ('school', '学校'),
    ('park', '公园'),
    ('cafe', '咖啡馆'),
    ('custom', '自定义'),
  ];

  static const double _minRadiusMeters = 100;
  static const double _maxRadiusMeters = 1000;
  static const Duration _autoGeocodeDebounce = Duration(milliseconds: 600);
  static const int _tileErrorThreshold = 3;
  static const Duration _tileErrorWindow = Duration(seconds: 15);

  final MapController _mapController = MapController();
  late final TextEditingController _nameCtrl;
  late final ValueNotifier<GeoPoint> _centerWgsNotifier;
  late final ValueNotifier<double> _radiusMetersNotifier;
  final ValueNotifier<String?> _resolvedAddressNotifier =
      ValueNotifier<String?>(null);
  final ValueNotifier<bool> _isGeocodingNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _tileDegradedNotifier = ValueNotifier<bool>(false);
  final StreamController<void> _tileResetController =
      StreamController<void>.broadcast();

  late final LatLng _initialDisplayCenter;
  late String _category;

  Timer? _geocodeDebounceTimer;
  DateTime? _lastManualGeocodeAt;
  int _geocodeSeq = 0;
  bool _hasPendingGeocode = false;
  bool _pendingGeocodeSilent = true;
  int _recentTileErrors = 0;
  DateTime? _tileErrorWindowStart;

  bool get _isEditing => widget.existingPlace != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingPlace;
    final app = ref.read(lvAppProvider);

    final initialWgs = existing?.center ?? app.myState.point;
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);
    _initialDisplayCenter = adapter.toDisplayLatLng(initialWgs);

    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _centerWgsNotifier = ValueNotifier<GeoPoint>(initialWgs);
    _category = existing?.category ?? 'home';
    _radiusMetersNotifier = ValueNotifier<double>(
      (existing?.radiusMeters ?? 160.0)
          .clamp(_minRadiusMeters, _maxRadiusMeters)
          .toDouble(),
    );
  }

  @override
  void dispose() {
    _geocodeDebounceTimer?.cancel();
    _nameCtrl.dispose();
    _centerWgsNotifier.dispose();
    _radiusMetersNotifier.dispose();
    _resolvedAddressNotifier.dispose();
    _isGeocodingNotifier.dispose();
    _tileDegradedNotifier.dispose();
    _tileResetController.close();
    super.dispose();
  }

  GeoPoint _displayLatLngToWgs84(LatLng displayPoint, MapEngineType engine) {
    if (engine == MapEngineType.amap) {
      return CoordConverter.gcj02ToWgs84(
        displayPoint.latitude,
        displayPoint.longitude,
      );
    }
    return GeoPoint(displayPoint.latitude, displayPoint.longitude);
  }

  void _onMapPositionChanged(MapCamera camera, bool hasGesture) {
    if (!mounted) return;
    final engine = ref.read(lvAppProvider).session.mapEngine;
    final nextWgs = _displayLatLngToWgs84(camera.center, engine);

    final prev = _centerWgsNotifier.value;
    final latDiff = (nextWgs.lat - prev.lat).abs();
    final lngDiff = (nextWgs.lng - prev.lng).abs();
    if (latDiff < 1e-6 && lngDiff < 1e-6) return;

    // Update via ValueNotifier so dragging the map causes ZERO rebuild of
    // FlutterMap, TileLayer, or the bottom editor form!
    _centerWgsNotifier.value = nextWgs;
    if (hasGesture) {
      _geocodeSeq += 1;
      _hasPendingGeocode = false;
      _pendingGeocodeSilent = true;
      if (_resolvedAddressNotifier.value != null) {
        _resolvedAddressNotifier.value = null;
      }
      _scheduleAutoReverseGeocode();
    }
  }

  void _scheduleAutoReverseGeocode() {
    _geocodeDebounceTimer?.cancel();
    _geocodeDebounceTimer = Timer(_autoGeocodeDebounce, () {
      if (!mounted) return;
      _resolveStreetAddress(silent: true);
    });
  }

  void _handleTileError(
    TileImage tile,
    Object error,
    StackTrace? stackTrace,
  ) {
    if (!mounted) return;
    final now = DateTime.now();
    if (_tileErrorWindowStart == null ||
        now.difference(_tileErrorWindowStart!) > _tileErrorWindow) {
      _tileErrorWindowStart = now;
      _recentTileErrors = 1;
    } else {
      _recentTileErrors += 1;
    }
    if (_recentTileErrors >= _tileErrorThreshold &&
        !_tileDegradedNotifier.value) {
      _tileDegradedNotifier.value = true;
    }
  }

  void _retryTiles() {
    _recentTileErrors = 0;
    _tileErrorWindowStart = null;
    _tileDegradedNotifier.value = false;
    if (!_tileResetController.isClosed) {
      _tileResetController.add(null);
    }
  }

  Future<void> _recenterToMyLocation() async {
    var app = ref.read(lvAppProvider);
    if (!app.hasMyRealLocation && !app.session.isDemoMode) {
      await ref.read(lvAppProvider.notifier).refreshMyTelemetryNow();
      if (!mounted) return;
      app = ref.read(lvAppProvider);
    }
    final targetWgs = app.myState.point;
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);
    final displayLatLng = adapter.toDisplayLatLng(targetWgs);
    try {
      _mapController.move(displayLatLng, 16.0);
    } catch (_) {}
    _geocodeSeq += 1;
    _hasPendingGeocode = false;
    _pendingGeocodeSilent = true;
    _centerWgsNotifier.value = targetWgs;
    _resolvedAddressNotifier.value = null;
    _scheduleAutoReverseGeocode();
  }

  Future<void> _resolveStreetAddress({
    bool silent = false,
    bool fromPending = false,
  }) async {
    if (!silent && !fromPending) {
      final now = DateTime.now();
      if (_lastManualGeocodeAt != null &&
          now.difference(_lastManualGeocodeAt!) <
              const Duration(milliseconds: 500)) {
        return;
      }
      _lastManualGeocodeAt = now;
    }

    if (_isGeocodingNotifier.value) {
      _hasPendingGeocode = true;
      if (!silent) {
        _pendingGeocodeSilent = false;
      }
      return;
    }

    final seq = ++_geocodeSeq;
    _hasPendingGeocode = false;
    _pendingGeocodeSilent = true;
    final targetWgs = _centerWgsNotifier.value;
    _isGeocodingNotifier.value = true;
    try {
      final resolved = await ref.read(lvAppProvider.notifier).reverseGeocode(
            targetWgs,
            waitForRateLimit: true,
          );
      if (!mounted) return;

      // Discard stale responses if a newer pan/pick superseded this request
      // or the crosshair moved away while geocoding was in flight.
      final movedAway = CoordConverter.haversineMeters(
            targetWgs,
            _centerWgsNotifier.value,
          ) >
          35;
      if (seq != _geocodeSeq || movedAway) {
        if (!_hasPendingGeocode &&
            !(_geocodeDebounceTimer?.isActive ?? false) &&
            _resolvedAddressNotifier.value == null) {
          _hasPendingGeocode = true;
          _pendingGeocodeSilent = _pendingGeocodeSilent && silent;
        }
        return;
      }

      final trimmed = resolved?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        _resolvedAddressNotifier.value = trimmed;
        if (!silent && _nameCtrl.text.trim().isEmpty) {
          final suggestion = shortenPlaceLabel(trimmed);
          _nameCtrl.text = suggestion.isNotEmpty ? suggestion : trimmed;
          _nameCtrl.selection = TextSelection.fromPosition(
            TextPosition(offset: _nameCtrl.text.length),
          );
        }
      } else if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('暂未解析到街道地址，可直接输入地点名称'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) {
        _isGeocodingNotifier.value = false;
        if (_hasPendingGeocode && !(_geocodeDebounceTimer?.isActive ?? false)) {
          final nextSilent = _pendingGeocodeSilent;
          _hasPendingGeocode = false;
          _pendingGeocodeSilent = true;
          unawaited(
            _resolveStreetAddress(
              silent: nextSilent,
              fromPending: true,
            ),
          );
        }
      }
    }
  }

  void _applyResolvedAddressAsName() {
    final address = _resolvedAddressNotifier.value;
    if (address == null || address.isEmpty) return;
    final clean = shortenPlaceLabel(address);
    _nameCtrl.text = clean.isNotEmpty ? clean : address;
    _nameCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _nameCtrl.text.length),
    );
  }

  void _pickFrequentPlace(_FrequentPlacePick pick, MapEngineType engine) {
    _geocodeDebounceTimer?.cancel();
    _geocodeSeq += 1;
    _hasPendingGeocode = false;
    _pendingGeocodeSilent = true;
    final adapter = MapProviderAdapter.forEngine(engine);
    try {
      _mapController.move(adapter.toDisplayLatLng(pick.pointWgs), 16.0);
    } catch (_) {}

    _centerWgsNotifier.value = pick.pointWgs;
    _resolvedAddressNotifier.value = pick.label;
    if (_category != pick.category) {
      setState(() => _category = pick.category);
    }
    _nameCtrl.text = pick.label;
    _nameCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _nameCtrl.text.length),
    );
  }

  List<_FrequentPlacePick> _resolveFrequentPlacePicks(
    List<FrequentPlaceStat> stats,
    List<GeofencePlace> geofences,
  ) {
    if (stats.isEmpty) return const [];
    final app = ref.read(lvAppProvider);
    final allReports = [
      ...app.myDailyReports.values,
      ...app.partnerDailyReports.values,
    ];
    final seenLabels = <String>{};
    final picks = <_FrequentPlacePick>[];

    for (final stat in stats) {
      final label = stat.placeLabel.trim();
      if (label.isEmpty || !seenLabels.add(label)) continue;

      GeoPoint? point;
      for (final gf in geofences) {
        if (gf.name == label) {
          point = gf.center;
          break;
        }
      }
      if (point == null) {
        for (final report in allReports) {
          for (final tp in report.trackPoints) {
            final tpName = tp.placeName?.trim();
            if (tpName != null &&
                (tpName == label ||
                    tpName.contains(label) ||
                    label.contains(tpName))) {
              point = tp.point;
              break;
            }
          }
          if (point != null) break;
        }
      }
      if (point != null) {
        picks.add(
          _FrequentPlacePick(
            label: label,
            category: stat.category,
            pointWgs: point,
          ),
        );
      }
      if (picks.length >= 4) break;
    }
    return picks;
  }

  GeofencePlace? _findOverlappingGeofence(
    GeoPoint center,
    double radiusMeters,
    List<GeofencePlace> otherGeofences,
  ) {
    for (final other in otherGeofences) {
      final dist = CoordConverter.haversineMeters(center, other.center);
      if (dist < radiusMeters + other.radiusMeters) {
        return other;
      }
    }
    return null;
  }

  void _saveGeofence() {
    var name = _nameCtrl.text.trim();
    final resolved = _resolvedAddressNotifier.value;
    if (name.isEmpty && resolved != null && resolved.trim().isNotEmpty) {
      name = shortenPlaceLabel(resolved);
    }
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请先输入地点名称，例如：家 / 公司 / 咖啡馆'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final notifier = ref.read(lvAppProvider.notifier);
    final centerWgs = _centerWgsNotifier.value;
    final radius = _radiusMetersNotifier.value.roundToDouble();
    final GeofencePlace place;
    if (_isEditing) {
      place = widget.existingPlace!.copyWith(
        name: name,
        category: _category,
        center: centerWgs,
        radiusMeters: radius,
      );
      notifier.updateGeofence(place);
    } else {
      place = GeofencePlace(
        id: const Uuid().v4(),
        name: name,
        category: _category,
        center: centerWgs,
        radiusMeters: radius,
      );
      notifier.addGeofence(place);
    }

    Navigator.of(context).pop(place);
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

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final isDark = adaptive.isDark;

    final mapEngine = ref.watch(lvAppProvider.select((s) => s.session.mapEngine));
    final isSolo = ref.watch(lvAppProvider.select((s) => s.session.isSoloMode));
    final geofences = ref.watch(lvAppProvider.select((s) => s.geofences));
    final myTopPlaces = ref.watch(topPlacesProvider(false));
    final partnerTopPlaces =
        isSolo ? const <FrequentPlaceStat>[] : ref.watch(topPlacesProvider(true));

    final adapter = MapProviderAdapter.forEngine(mapEngine);
    final topPadding = MediaQuery.paddingOf(context).top;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

    // Dynamically constrain bottom panel against the true remaining viewport
    // after subtracting soft keyboard height so the map, top bar, crosshair,
    // and address readout NEVER get crushed into a 52px collision zone.
    final availableHeight = math.max(220.0, screenHeight - keyboardInset);
    final minMapHeight = keyboardInset > 0
        ? math.min(180.0, availableHeight * 0.44)
        : math.max(220.0, availableHeight * 0.40);
    final panelMaxHeight = math.max(
      128.0,
      math.min(availableHeight - minMapHeight, availableHeight * 0.56),
    );

    final otherGeofences = geofences
        .where((f) => f.id != widget.existingPlace?.id)
        .toList(growable: false);

    final frequentPicks = _resolveFrequentPlacePicks(
      [...myTopPlaces, ...partnerTopPlaces],
      geofences,
    );

    final liveCircleColor = isDark
        ? LvColors.limePrimary.withValues(alpha: 0.16)
        : LvColors.limeDeep.withValues(alpha: 0.14);
    final liveCircleBorder =
        isDark ? LvColors.limePrimary : LvColors.limeDeep;

    return Scaffold(
      backgroundColor: adaptive.surfaceBg,
      resizeToAvoidBottomInset: true,
      body: Column(
        children: [
          // Full-bleed interactive map with centered crosshair & live radius circle
          Expanded(
            child: LayoutBuilder(
              builder: (context, mapConstraints) {
                final showCrosshair = mapConstraints.maxHeight >= 136;
                final showBottomAddressBar = mapConstraints.maxHeight >= 156;

                return Stack(
                  children: [
                    Positioned.fill(
                      child: FlutterMap(
                        mapController: _mapController,
                        options: MapOptions(
                          initialCenter: _initialDisplayCenter,
                          initialZoom: 16.0,
                          minZoom: 4,
                          maxZoom: 18,
                          backgroundColor: isDark
                              ? const Color(0xFF1A201C)
                              : const Color(0xFFEDF3EA),
                          onPositionChanged: _onMapPositionChanged,
                        ),
                        children: [
                          if (widget.enableNetworkTiles)
                            TileLayer(
                              urlTemplate: adapter.tileUrlTemplate,
                              subdomains: adapter.subdomains,
                              userAgentPackageName: 'top.lvleme.lvleme',
                              maxNativeZoom: 18,
                              retinaMode: RetinaMode.isHighDensity(context),
                              reset: _tileResetController.stream,
                              evictErrorTileStrategy:
                                  EvictErrorTileStrategy.dispose,
                              errorTileCallback: _handleTileError,
                              tileBuilder:
                                  isDark ? _darkSoftenedTileBuilder : null,
                              tileDisplay: const TileDisplay.fadeIn(
                                duration: Duration(milliseconds: 120),
                              ),
                            ),
                          if (otherGeofences.isNotEmpty)
                            CircleLayer(
                              circles: otherGeofences
                                  .map(
                                    (f) => CircleMarker(
                                      point: adapter.toDisplayLatLng(f.center),
                                      radius: f.radiusMeters,
                                      useRadiusInMeter: true,
                                      color: (isDark
                                              ? Colors.white
                                              : LvColors.charcoal)
                                          .withValues(alpha: 0.06),
                                      borderColor: (isDark
                                              ? Colors.white
                                              : LvColors.charcoal)
                                          .withValues(alpha: 0.24),
                                      borderStrokeWidth: 1.0,
                                    ),
                                  )
                                  .toList(growable: false),
                            ),
                          if (otherGeofences.isNotEmpty)
                            MarkerLayer(
                              markers: [
                                for (final f in otherGeofences)
                                  Marker(
                                    point: adapter.toDisplayLatLng(f.center),
                                    width: 148,
                                    height: 40,
                                    alignment: Alignment.center,
                                    child: _OtherGeofenceLabelTag(place: f),
                                  ),
                              ],
                            ),
                          // Live editing fence updating via ValueNotifier with
                          // ZERO outer FlutterMap or TileLayer rebuilds!
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              _centerWgsNotifier,
                              _radiusMetersNotifier,
                            ]),
                            builder: (context, _) {
                              final liveDisplay = adapter
                                  .toDisplayLatLng(_centerWgsNotifier.value);
                              return CircleLayer(
                                circles: [
                                  CircleMarker(
                                    point: liveDisplay,
                                    radius: _radiusMetersNotifier.value,
                                    useRadiusInMeter: true,
                                    color: liveCircleColor,
                                    borderColor: liveCircleBorder,
                                    borderStrokeWidth: 2.0,
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),

                    // Centered crisp target crosshair pin aligned with circle center
                    if (showCrosshair)
                      Center(
                        child: IgnorePointer(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _radiusMetersNotifier,
                            builder: (context, radiusMeters, _) =>
                                _GeofenceCrosshairPin(
                              category: _category,
                              radiusMeters: radiusMeters,
                            ),
                          ),
                        ),
                      ),

                    // Top floating navigation & recenter bar
                    Positioned(
                      top: topPadding + 10,
                      left: 16,
                      right: 16,
                      child: Row(
                        children: [
                          _EditorCircleAction(
                            icon: Icons.arrow_back_rounded,
                            tooltip: '返回',
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: adaptive.card.withValues(alpha: 0.95),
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
                                          .withValues(
                                        alpha: isDark ? 0.34 : 0.10,
                                      ),
                                      blurRadius: 12,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 8,
                                      height: 8,
                                      decoration: const BoxDecoration(
                                        color: LvColors.limeBright,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      _isEditing ? '编辑电子围栏' : '新建电子围栏',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: adaptive.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          _EditorCircleAction(
                            icon: Icons.my_location_rounded,
                            tooltip: '回到我的位置',
                            onTap: _recenterToMyLocation,
                          ),
                        ],
                      ),
                    ),

                    // Offline/slow tile notice banner
                    if (widget.enableNetworkTiles)
                      Positioned(
                        top: topPadding + 62,
                        left: 16,
                        right: 16,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _tileDegradedNotifier,
                          builder: (context, degraded, _) {
                            if (!degraded) return const SizedBox.shrink();
                            return Align(
                              alignment: Alignment.topCenter,
                              child: LvMapTileDegradedBanner(
                                onRetry: _retryTiles,
                              ),
                            );
                          },
                        ),
                      ),

                    // Restrained source attribution badge
                    if (showBottomAddressBar)
                      Positioned(
                        left: 14,
                        bottom: 58,
                        child: LvMapAttributionBadge(
                          attribution: adapter.attribution,
                        ),
                      ),

                    // Bottom-of-map coordinate readout & reverse-geocode action pill
                    if (showBottomAddressBar)
                      Positioned(
                        left: 14,
                        right: 14,
                        bottom: 10,
                        child: ListenableBuilder(
                          listenable: Listenable.merge([
                            _centerWgsNotifier,
                            _resolvedAddressNotifier,
                            _isGeocodingNotifier,
                          ]),
                          builder: (context, _) {
                            final centerWgs = _centerWgsNotifier.value;
                            final resolvedAddress =
                                _resolvedAddressNotifier.value;
                            final isGeocoding = _isGeocodingNotifier.value;

                            return Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    onTap: resolvedAddress != null
                                        ? _applyResolvedAddressAsName
                                        : null,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: adaptive.card
                                            .withValues(alpha: 0.94),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: resolvedAddress != null
                                              ? adaptive.limeText
                                                  .withValues(alpha: 0.42)
                                              : adaptive.hairline,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: (isDark
                                                    ? Colors.black
                                                    : LvColors.charcoal)
                                                .withValues(
                                              alpha: isDark ? 0.30 : 0.08,
                                            ),
                                            blurRadius: 10,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            resolvedAddress != null
                                                ? Icons.place_rounded
                                                : Icons.gps_fixed_rounded,
                                            size: 14,
                                            color: resolvedAddress != null
                                                ? adaptive.limeText
                                                : adaptive.textSecondary,
                                          ),
                                          const SizedBox(width: 5),
                                          Expanded(
                                            child: Text(
                                              resolvedAddress ??
                                                  '拖动地图选点 · ${centerWgs.lat.toStringAsFixed(4)}, ${centerWgs.lng.toStringAsFixed(4)}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: adaptive.textPrimary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                LvTactileButton(
                                  height: 44,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 0,
                                  ),
                                  icon: Icons.travel_explore_rounded,
                                  label: '解析街道地址',
                                  loading: isGeocoding,
                                  backgroundColor: isDark
                                      ? LvColors.limePrimary
                                      : LvColors.charcoal,
                                  foregroundColor: isDark
                                      ? LvColors.charcoal
                                      : LvColors.limePrimary,
                                  onPressed: () =>
                                      _resolveStreetAddress(silent: false),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
          ),

          // Warm editorial bottom editor panel dynamically capped by keyboard-safe height
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: panelMaxHeight),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: adaptive.cardElevated,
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
                    color: (isDark ? Colors.black : LvColors.charcoal)
                        .withValues(alpha: isDark ? 0.34 : 0.06),
                    blurRadius: 12,
                    offset: const Offset(0, -3),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: adaptive.textMuted.withValues(alpha: 0.32),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),

                      // Place name input
                      TextField(
                        controller: _nameCtrl,
                        maxLength: 24,
                        textInputAction: TextInputAction.done,
                        style: TextStyle(
                          color: adaptive.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          labelText: '地点名称',
                          hintText: '家 / 公司 / 学校 / 咖啡馆...',
                          counterText: '',
                          prefixIcon: SizedBox(
                            width: 46,
                            height: 46,
                            child: Center(
                              child: LvPlaceCategoryIcon(
                                category: _category,
                                size: 28,
                              ),
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 12),

                      // Horizontal category chips using LvPlaceCategoryIcon
                      SizedBox(
                        height: 42,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _categories.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final entry = _categories[idx];
                            final active = _category == entry.$1;
                            return GestureDetector(
                              onTap: () => setState(() => _category = entry.$1),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: active
                                      ? adaptive.limeTint
                                      : adaptive.card,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: active
                                        ? (isDark
                                            ? LvColors.limePrimary
                                            : LvColors.charcoal)
                                        : adaptive.hairline,
                                    width: active ? 1.6 : 1.0,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    LvPlaceCategoryIcon(
                                      category: entry.$1,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      entry.$2,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: active
                                            ? FontWeight.w800
                                            : FontWeight.w600,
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
                      ),

                      // Quick-pick chips from topPlacesProvider
                      if (frequentPicks.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 13.5,
                              color: adaptive.limeText,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '从常去地点一键选点',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: adaptive.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 36,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: frequentPicks.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 7),
                            itemBuilder: (context, idx) {
                              final pick = frequentPicks[idx];
                              return Semantics(
                                button: true,
                                label: '快速选中常去地点${pick.label}',
                                child: GestureDetector(
                                  onTap: () =>
                                      _pickFrequentPlace(pick, mapEngine),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: adaptive.card,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: adaptive.hairline,
                                        width: 1,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        LvPlaceCategoryIcon(
                                          category: pick.category,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 5),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 140,
                                          ),
                                          child: Text(
                                            pick.label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: adaptive.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],

                      // Reactive spatial overlap reminder
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          _centerWgsNotifier,
                          _radiusMetersNotifier,
                        ]),
                        builder: (context, _) {
                          final overlap = _findOverlappingGeofence(
                            _centerWgsNotifier.value,
                            _radiusMetersNotifier.value,
                            otherGeofences,
                          );
                          if (overlap == null) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Container(
                              key: const ValueKey('geofence-overlap-warning'),
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: adaptive.coralSoft,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color:
                                      adaptive.coralText.withValues(alpha: 0.22),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 1.5),
                                    child: Icon(
                                      Icons.layers_outlined,
                                      size: 15,
                                      color: adaptive.coralText,
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      '与「${overlap.name}」范围有重叠，进出时可能优先命中前者',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        height: 1.38,
                                        fontWeight: FontWeight.w600,
                                        color: adaptive.coralText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),

                      const SizedBox(height: 12),

                      // Live radius slider (100m - 1000m) backed by ValueNotifier
                      ValueListenableBuilder<double>(
                        valueListenable: _radiusMetersNotifier,
                        builder: (context, radiusMeters, _) {
                          return Container(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                            decoration: BoxDecoration(
                              color: adaptive.card,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: adaptive.hairline),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.radar_rounded,
                                      size: 17,
                                      color: adaptive.limeText,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '围栏触发半径',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                        color: adaptive.textPrimary,
                                      ),
                                    ),
                                    const Spacer(),
                                    LvPillBadge(
                                      label: '${radiusMeters.round()} 米',
                                      backgroundColor: LvColors.limePrimary,
                                      foregroundColor: LvColors.charcoal,
                                      fontSize: 11.5,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 3.5,
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: isDark
                                        ? LvColors.limePrimary
                                        : LvColors.limeDeep,
                                    inactiveTrackColor: adaptive.divider,
                                    thumbColor: isDark
                                        ? LvColors.limePrimary
                                        : LvColors.charcoal,
                                    overlayColor: LvColors.limePrimary
                                        .withValues(alpha: 0.28),
                                    trackHeight: 4.5,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 9,
                                    ),
                                  ),
                                  child: Slider(
                                    min: _minRadiusMeters,
                                    max: _maxRadiusMeters,
                                    divisions: 90,
                                    value: radiusMeters,
                                    label: '${radiusMeters.round()}m',
                                    onChanged: (value) =>
                                        _radiusMetersNotifier.value = value,
                                  ),
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 4),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        '100m 精确',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: adaptive.textMuted,
                                        ),
                                      ),
                                      Text(
                                        '500m 舒适',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: adaptive.textMuted,
                                        ),
                                      ),
                                      Text(
                                        '1000m 覆盖',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: adaptive.textMuted,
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

                      const SizedBox(height: 14),

                      // Tactile save CTA
                      LvTactileButton(
                        expanded: true,
                        height: 48,
                        icon: Icons.check_circle_outline_rounded,
                        label: '保存电子围栏',
                        backgroundColor: isDark
                            ? LvColors.limePrimary
                            : LvColors.charcoal,
                        foregroundColor: isDark
                            ? LvColors.charcoal
                            : LvColors.limePrimary,
                        onPressed: _saveGeofence,
                      ),
                    ],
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

class _FrequentPlacePick {
  const _FrequentPlacePick({
    required this.label,
    required this.category,
    required this.pointWgs,
  });

  final String label;
  final String category;
  final GeoPoint pointWgs;
}

class _OtherGeofenceLabelTag extends StatelessWidget {
  const _OtherGeofenceLabelTag({required this.place});

  final GeofencePlace place;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return IgnorePointer(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 126),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
          decoration: BoxDecoration(
            color: adaptive.card.withValues(alpha: 0.90),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: adaptive.hairline, width: 0.9),
            boxShadow: [
              BoxShadow(
                color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                    .withValues(alpha: adaptive.isDark ? 0.30 : 0.08),
                blurRadius: 5,
                offset: const Offset(0, 1.5),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              LvPlaceCategoryIcon(category: place.category, size: 15),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  place.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: adaptive.textPrimary,
                    height: 1.1,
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

class _EditorCircleAction extends StatelessWidget {
  const _EditorCircleAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: adaptive.card.withValues(alpha: 0.95),
              shape: BoxShape.circle,
              border: Border.all(color: adaptive.hairline, width: 1),
              boxShadow: [
                BoxShadow(
                  color: (adaptive.isDark ? Colors.black : LvColors.charcoal)
                      .withValues(alpha: adaptive.isDark ? 0.32 : 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Icon(icon, size: 20, color: adaptive.textPrimary),
          ),
        ),
      ),
    );
  }
}

/// Crisp centered target crosshair with floating [LvPlaceCategoryIcon] pin
/// anchored directly on the map's center coordinate.
class _GeofenceCrosshairPin extends StatelessWidget {
  const _GeofenceCrosshairPin({
    required this.category,
    required this.radiusMeters,
  });

  final String category;
  final double radiusMeters;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final stemColor =
        adaptive.isDark ? LvColors.limePrimary : LvColors.charcoal;

    return SizedBox(
      width: 112,
      height: 112,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          // Subtle crosshair reticle centered exactly at (56, 56)
          SizedBox(
            width: 34,
            height: 34,
            child: CustomPaint(
              painter: _CrosshairReticlePainter(
                color: stemColor.withValues(alpha: 0.65),
              ),
            ),
          ),
          // Crisp anchor dot resting on exact map center
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: adaptive.isDark ? LvColors.limePrimary : LvColors.limeDeep,
              shape: BoxShape.circle,
              border: Border.all(
                color: adaptive.isDark ? LvColors.darkCard : Colors.white,
                width: 2.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: LvColors.charcoal.withValues(alpha: 0.28),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          // Floating pin head & radius pill directly above center anchor
          Positioned(
            bottom: 62,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LvPillBadge(
                  label: '${radiusMeters.round()}m',
                  backgroundColor: LvColors.charcoal,
                  foregroundColor: LvColors.limePrimary,
                  borderColor: Colors.white.withValues(alpha: 0.8),
                  fontSize: 9.5,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                ),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: adaptive.card,
                    shape: BoxShape.circle,
                    border: Border.all(color: stemColor, width: 2.2),
                    boxShadow: [
                      BoxShadow(
                        color: LvColors.charcoal.withValues(alpha: 0.22),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: LvPlaceCategoryIcon(category: category, size: 34),
                ),
                Container(
                  width: 3,
                  height: 8,
                  decoration: BoxDecoration(
                    color: stemColor,
                    borderRadius: BorderRadius.circular(99),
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

class _CrosshairReticlePainter extends CustomPainter {
  const _CrosshairReticlePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(Offset(cx, cy), 10, paint);
    // Cardinal tick marks
    canvas.drawLine(Offset(cx, 0), Offset(cx, 5), paint);
    canvas.drawLine(Offset(cx, size.height - 5), Offset(cx, size.height), paint);
    canvas.drawLine(Offset(0, cy), Offset(5, cy), paint);
    canvas.drawLine(Offset(size.width - 5, cy), Offset(size.width, cy), paint);
  }

  @override
  bool shouldRepaint(covariant _CrosshairReticlePainter oldDelegate) =>
      oldDelegate.color != color;
}
