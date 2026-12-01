import 'dart:math' as math;

/// Immutable latitude/longitude pair.
class GeoPoint {
  const GeoPoint(this.lat, this.lng);

  final double lat;
  final double lng;

  static const double _quantizeScale = 1e7;

  int get _latE7 => (lat * _quantizeScale).round();
  int get _lngE7 => (lng * _quantizeScale).round();

  @override
  String toString() => 'GeoPoint($lat, $lng)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! GeoPoint) return false;
    if (!lat.isFinite ||
        !lng.isFinite ||
        !other.lat.isFinite ||
        !other.lng.isFinite) {
      return lat == other.lat && lng == other.lng;
    }
    return _latE7 == other._latE7 && _lngE7 == other._lngE7;
  }

  @override
  int get hashCode {
    if (!lat.isFinite || !lng.isFinite) {
      return Object.hash(lat, lng);
    }
    return Object.hash(_latE7, _lngE7);
  }
}

/// Coordinate system conversion & geodesic utilities.
///
/// Canonical storage in LvLeMe is always **WGS-84** (standard GPS).
/// When rendering on AMap (高德地图), points are converted on-the-fly to GCJ-02
/// so switching between AMap and OpenStreetMap/MapLibre never drifts trajectories.
class CoordConverter {
  CoordConverter._();

  static const double _pi = math.pi;
  static const double _a = 6378245.0;
  static const double _ee = 0.00669342162296594323;
  static const double _earthRadiusMeters = 6371008.8;

  /// Rough bounding check for mainland China where GCJ-02 offset applies.
  static bool isOutOfChina(double lat, double lng) {
    return lng < 72.004 || lng > 137.8347 || lat < 0.8293 || lat > 55.8271;
  }

  /// Converts WGS-84 GPS coordinates to GCJ-02 (Mars coordinate system).
  static GeoPoint wgs84ToGcj02(double lat, double lng) {
    if (isOutOfChina(lat, lng)) {
      return GeoPoint(lat, lng);
    }
    final delta = _delta(lat, lng);
    return GeoPoint(lat + delta.lat, lng + delta.lng);
  }

  /// High-precision iterative GCJ-02 -> WGS-84 inverse conversion (< 0.1m error).
  static GeoPoint gcj02ToWgs84(double gcjLat, double gcjLng) {
    if (isOutOfChina(gcjLat, gcjLng)) {
      return GeoPoint(gcjLat, gcjLng);
    }
    double wgsLat = gcjLat;
    double wgsLng = gcjLng;
    for (var i = 0; i < 6; i++) {
      final estimated = wgs84ToGcj02(wgsLat, wgsLng);
      final dLat = estimated.lat - gcjLat;
      final dLng = estimated.lng - gcjLng;
      wgsLat -= dLat;
      wgsLng -= dLng;
      if (dLat.abs() < 1e-8 && dLng.abs() < 1e-8) {
        break;
      }
    }
    return GeoPoint(wgsLat, wgsLng);
  }

  /// Great-circle Haversine distance in meters between two WGS-84 points.
  static double haversineMeters(GeoPoint a, GeoPoint b) {
    final dLat = _degToRad(b.lat - a.lat);
    final dLng = _degToRad(b.lng - a.lng);
    final lat1 = _degToRad(a.lat);
    final lat2 = _degToRad(b.lat);

    final rawH = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final h = rawH.clamp(0.0, 1.0);
    final c = 2 * math.atan2(math.sqrt(h), math.sqrt(1.0 - h));
    return _earthRadiusMeters * c;
  }

  /// Human-friendly distance label for the distance banner (`300 M` / `3.23 KM`).
  static String formatDistance(double meters) {
    if (meters < 1000) {
      return '${meters.round()} M';
    }
    final km = meters / 1000.0;
    if (km < 100) {
      return '${km.toStringAsFixed(2)} KM';
    }
    return '${km.toStringAsFixed(1)} KM';
  }

  static double _degToRad(double deg) => deg * _pi / 180.0;

  static GeoPoint _delta(double lat, double lng) {
    var dLat = _transformLat(lng - 105.0, lat - 35.0);
    var dLng = _transformLng(lng - 105.0, lat - 35.0);
    final radLat = lat / 180.0 * _pi;
    var magic = math.sin(radLat);
    magic = 1 - _ee * magic * magic;
    final sqrtMagic = math.sqrt(magic);
    dLat = (dLat * 180.0) / ((_a * (1 - _ee)) / (magic * sqrtMagic) * _pi);
    dLng = (dLng * 180.0) / (_a / sqrtMagic * math.cos(radLat) * _pi);
    return GeoPoint(dLat, dLng);
  }

  static double _transformLat(double x, double y) {
    var ret = -100.0 +
        2.0 * x +
        3.0 * y +
        0.2 * y * y +
        0.1 * x * y +
        0.2 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * _pi) + 20.0 * math.sin(2.0 * x * _pi)) *
        2.0 /
        3.0;
    ret += (20.0 * math.sin(y * _pi) + 40.0 * math.sin(y / 3.0 * _pi)) *
        2.0 /
        3.0;
    ret += (160.0 * math.sin(y / 12.0 * _pi) +
            320.0 * math.sin(y * _pi / 30.0)) *
        2.0 /
        3.0;
    return ret;
  }

  static double _transformLng(double x, double y) {
    var ret = 300.0 +
        x +
        2.0 * y +
        0.1 * x * x +
        0.1 * x * y +
        0.1 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * _pi) + 20.0 * math.sin(2.0 * x * _pi)) *
        2.0 /
        3.0;
    ret += (20.0 * math.sin(x * _pi) + 40.0 * math.sin(x / 3.0 * _pi)) *
        2.0 /
        3.0;
    ret += (150.0 * math.sin(x / 12.0 * _pi) +
            300.0 * math.sin(x / 30.0 * _pi)) *
        2.0 /
        3.0;
    return ret;
  }
}
