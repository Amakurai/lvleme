import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/geo/coord_converter.dart';
import '../../core/models/lv_models.dart';
import '../../core/state/lv_app_controller.dart';
import '../../core/theme/lv_illustrations.dart';
import '../../core/theme/lv_theme.dart';
import '../map_live/map_provider_adapter.dart';

/// Full-screen visual geofence map editor with live crosshair coordinate
/// tracking, real-time neon-lime radius circle preview (100m – 500m),
/// reverse street geocoding, and warm editorial bottom panel.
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
  static const double _maxRadiusMeters = 500;

  final MapController _mapController = MapController();
  late final TextEditingController _nameCtrl;

  late GeoPoint _centerWgs;
  late String _category;
  late double _radiusMeters;

  bool _isGeocoding = false;
  DateTime? _lastGeocodeRequestAt;
  String? _resolvedAddress;

  bool get _isEditing => widget.existingPlace != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingPlace;
    final app = ref.read(lvAppProvider);

    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _centerWgs = existing?.center ?? app.myState.point;
    _category = existing?.category ?? 'home';
    _radiusMeters = (existing?.radiusMeters ?? 160.0)
        .clamp(_minRadiusMeters, _maxRadiusMeters)
        .toDouble();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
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

    final latDiff = (nextWgs.lat - _centerWgs.lat).abs();
    final lngDiff = (nextWgs.lng - _centerWgs.lng).abs();
    if (latDiff < 1e-6 && lngDiff < 1e-6) return;

    setState(() {
      _centerWgs = nextWgs;
      if (hasGesture) {
        _resolvedAddress = null;
      }
    });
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
    setState(() {
      _centerWgs = targetWgs;
      _resolvedAddress = null;
    });
  }

  Future<void> _resolveStreetAddress() async {
    if (_isGeocoding) return;
    final now = DateTime.now();
    if (_lastGeocodeRequestAt != null &&
        now.difference(_lastGeocodeRequestAt!) <
            const Duration(milliseconds: 500)) {
      return;
    }
    _lastGeocodeRequestAt = now;

    setState(() => _isGeocoding = true);
    try {
      final resolved = await ref
          .read(lvAppProvider.notifier)
          .reverseGeocodeCoordinate(_centerWgs);
      if (!mounted) return;

      final trimmed = resolved?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        setState(() => _resolvedAddress = trimmed);
        if (_nameCtrl.text.trim().isEmpty) {
          final suggestion = shortenPlaceLabel(trimmed);
          _nameCtrl.text = suggestion.isNotEmpty ? suggestion : trimmed;
          _nameCtrl.selection = TextSelection.fromPosition(
            TextPosition(offset: _nameCtrl.text.length),
          );
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('暂未解析到街道地址，可直接输入地点名称'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isGeocoding = false);
      }
    }
  }

  void _applyResolvedAddressAsName() {
    final address = _resolvedAddress;
    if (address == null || address.isEmpty) return;
    final clean = shortenPlaceLabel(address);
    _nameCtrl.text = clean.isNotEmpty ? clean : address;
    _nameCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _nameCtrl.text.length),
    );
  }

  void _saveGeofence() {
    var name = _nameCtrl.text.trim();
    if (name.isEmpty &&
        _resolvedAddress != null &&
        _resolvedAddress!.trim().isNotEmpty) {
      name = shortenPlaceLabel(_resolvedAddress!);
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
    final GeofencePlace place;
    if (_isEditing) {
      place = widget.existingPlace!.copyWith(
        name: name,
        category: _category,
        center: _centerWgs,
        radiusMeters: _radiusMeters.roundToDouble(),
      );
      notifier.updateGeofence(place);
    } else {
      place = GeofencePlace(
        id: const Uuid().v4(),
        name: name,
        category: _category,
        center: _centerWgs,
        radiusMeters: _radiusMeters.roundToDouble(),
      );
      notifier.addGeofence(place);
    }

    Navigator.of(context).pop(place);
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(lvAppProvider);
    final adapter = MapProviderAdapter.forEngine(app.session.mapEngine);
    final displayCenter = adapter.toDisplayLatLng(_centerWgs);
    final topPadding = MediaQuery.of(context).padding.top;

    final otherGeofences = app.geofences
        .where((f) => f.id != widget.existingPlace?.id)
        .toList(growable: false);

    return Scaffold(
      backgroundColor: LvColors.surfaceBg,
      resizeToAvoidBottomInset: true,
      body: Column(
        children: [
          // Full-bleed interactive map with centered crosshair & live radius circle
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: displayCenter,
                      initialZoom: 16.0,
                      minZoom: 4,
                      maxZoom: 18,
                      backgroundColor: const Color(0xFFEDF3EA),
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
                                  color: LvColors.charcoal.withValues(
                                    alpha: 0.05,
                                  ),
                                  borderColor: LvColors.charcoal.withValues(
                                    alpha: 0.20,
                                  ),
                                  borderStrokeWidth: 1.0,
                                ),
                              )
                              .toList(growable: false),
                        ),
                      // Live editing fence expanding/shrinking in real time
                      CircleLayer(
                        circles: [
                          CircleMarker(
                            point: displayCenter,
                            radius: _radiusMeters,
                            useRadiusInMeter: true,
                            color: LvColors.limeDeep.withValues(alpha: 0.14),
                            borderColor: LvColors.limeDeep,
                            borderStrokeWidth: 2.0,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                // Centered crisp target crosshair pin aligned pixel-perfect with circle center
                Center(
                  child: IgnorePointer(
                    child: _GeofenceCrosshairPin(
                      category: _category,
                      radiusMeters: _radiusMeters,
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
                              color: Colors.white.withValues(alpha: 0.95),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: LvColors.cardBorder,
                                width: 1,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: LvColors.charcoal.withValues(
                                    alpha: 0.10,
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
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    color: LvColors.charcoal,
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

                // Bottom-of-map coordinate readout & reverse-geocode action pill
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: 12,
                  child: Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: _resolvedAddress != null
                              ? _applyResolvedAddressAsName
                              : null,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.94),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: _resolvedAddress != null
                                    ? LvColors.limeDeep.withValues(alpha: 0.35)
                                    : LvColors.cardBorder,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: LvColors.charcoal.withValues(
                                    alpha: 0.08,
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
                                  _resolvedAddress != null
                                      ? Icons.place_rounded
                                      : Icons.gps_fixed_rounded,
                                  size: 14,
                                  color: _resolvedAddress != null
                                      ? LvColors.limeDeep
                                      : LvColors.textSecondary,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    _resolvedAddress ??
                                        '拖动地图选点 · ${_centerWgs.lat.toStringAsFixed(4)}, ${_centerWgs.lng.toStringAsFixed(4)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: LvColors.charcoal,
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
                        height: 38,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 0,
                        ),
                        icon: Icons.travel_explore_rounded,
                        label: '解析街道地址',
                        loading: _isGeocoding,
                        backgroundColor: LvColors.charcoal,
                        foregroundColor: LvColors.limePrimary,
                        onPressed: _resolveStreetAddress,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Warm-paper bottom editor panel (capped so small/keyboard viewports never overflow)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.56,
            ),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: LvColors.surfaceElevated,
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
                    color: LvColors.charcoal.withValues(alpha: 0.06),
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
                            color: LvColors.charcoal.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),

                      // Place name input
                      TextField(
                        controller: _nameCtrl,
                        maxLength: 24,
                        textInputAction: TextInputAction.done,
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
                      height: 40,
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
                                    ? LvColors.limeTint
                                    : LvColors.cardWhite,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: active
                                      ? LvColors.charcoal
                                      : LvColors.cardBorder,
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
                                      color: LvColors.charcoal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 12),

                    // Live radius slider (100m - 500m)
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                      decoration: BoxDecoration(
                        color: LvColors.cardWhite,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: LvColors.cardBorder),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.radar_rounded,
                                size: 17,
                                color: LvColors.limeDeep,
                              ),
                              const SizedBox(width: 6),
                              const Text(
                                '围栏触发半径',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: LvColors.charcoal,
                                ),
                              ),
                              const Spacer(),
                              LvPillBadge(
                                label: '${_radiusMeters.round()} 米',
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
                              activeTrackColor: LvColors.limeDeep,
                              inactiveTrackColor: LvColors.divider,
                              thumbColor: LvColors.charcoal,
                              overlayColor: LvColors.limePrimary.withValues(
                                alpha: 0.28,
                              ),
                              trackHeight: 4.5,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 9,
                              ),
                            ),
                            child: Slider(
                              min: _minRadiusMeters,
                              max: _maxRadiusMeters,
                              divisions: 40,
                              value: _radiusMeters,
                              label: '${_radiusMeters.round()}m',
                              onChanged: (value) =>
                                  setState(() => _radiusMeters = value),
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '100m 精确',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: LvColors.textMuted,
                                  ),
                                ),
                                Text(
                                  '300m 舒适',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: LvColors.textMuted,
                                  ),
                                ),
                                Text(
                                  '500m 宽松',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: LvColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 14),

                    // Tactile save CTA
                    LvTactileButton(
                      expanded: true,
                      height: 48,
                      icon: Icons.check_circle_outline_rounded,
                      label: '保存电子围栏',
                      backgroundColor: LvColors.charcoal,
                      foregroundColor: LvColors.limePrimary,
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
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.95),
            shape: BoxShape.circle,
            border: Border.all(color: LvColors.cardBorder, width: 1),
            boxShadow: [
              BoxShadow(
                color: LvColors.charcoal.withValues(alpha: 0.12),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Icon(icon, size: 20, color: LvColors.charcoal),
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
            child: CustomPaint(painter: _CrosshairReticlePainter()),
          ),
          // Crisp anchor dot resting on exact map center
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: LvColors.limeDeep,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2.2),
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
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: LvColors.charcoal, width: 2.2),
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
                    color: LvColors.charcoal,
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
  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final paint = Paint()
      ..color = LvColors.charcoal.withValues(alpha: 0.65)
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
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
