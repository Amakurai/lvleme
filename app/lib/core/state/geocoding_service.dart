import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../geo/coord_converter.dart';
import '../models/lv_models.dart';

/// Independent non-blocking reverse-geocoding service with:
/// - Instant geofence short-circuit (zero HTTP inside known places)
/// - ~100 m lat/lng grid in-memory LRU cache (default 128 entries)
/// - Rate limiting (>= 1.5 s minimum interval between outbound HTTP calls)
/// - Same-grid in-flight request deduplication
/// - Persistent reusable [http.Client] with clean [dispose]
/// - Safe `Uri.https` encoding for AMap REST keys & compliant OSM User-Agent
class GeocodingService {
  GeocodingService({
    http.Client? client,
    this.maxCacheEntries = 128,
    this.minRequestInterval = const Duration(milliseconds: 1500),
    this.requestTimeout = const Duration(seconds: 5),
    DateTime Function()? clock,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _clock = clock ?? DateTime.now;

  static const String nominatimUserAgent = 'LvLeMe-OpenSource/2.0';

  final http.Client _client;
  final bool _ownsClient;
  final int maxCacheEntries;
  final Duration minRequestInterval;
  final Duration requestTimeout;
  final DateTime Function() _clock;

  final LinkedHashMap<String, String> _lruCache =
      LinkedHashMap<String, String>();
  final Map<String, Future<String?>> _inFlight = {};

  DateTime? _lastNetworkRequestAt;
  bool _disposed = false;

  /// Number of grid cells currently stored in the LRU cache.
  int get cacheSize => _lruCache.length;

  /// Returns the closest matching geofence name if [wgsPoint] lies inside any
  /// configured [geofences], or `null` otherwise (zero network traffic).
  String? matchGeofenceName(
    GeoPoint wgsPoint,
    List<GeofencePlace> geofences,
  ) {
    if (geofences.isEmpty) return null;
    GeofencePlace? best;
    double bestDist = double.infinity;
    for (final fence in geofences) {
      final dist = CoordConverter.haversineMeters(wgsPoint, fence.center);
      if (dist <= fence.radiusMeters && dist < bestDist) {
        best = fence;
        bestDist = dist;
      }
    }
    final name = best?.name.trim();
    return (name != null && name.isNotEmpty) ? name : null;
  }

  /// Computes a ~100 m grid cache key scoped by provider mode (AMap vs OSM).
  String gridKeyFor(
    GeoPoint wgsPoint, {
    required MapEngineType mapEngine,
    required String amapWebKey,
  }) {
    final useAmap =
        mapEngine == MapEngineType.amap && amapWebKey.trim().isNotEmpty;
    final latCell = (wgsPoint.lat * 1000).round();
    final lngCell = (wgsPoint.lng * 1000).round();
    return '${useAmap ? 'amap' : 'osm'}:$latCell:$lngCell';
  }

  /// Synchronous hot-path lookup checking geofences first, then the LRU cache.
  /// Never performs network I/O or suspends the caller.
  String? peekCachedAddress(
    GeoPoint wgsPoint, {
    required MapEngineType mapEngine,
    required String amapWebKey,
    List<GeofencePlace> geofences = const [],
  }) {
    final fenceName = matchGeofenceName(wgsPoint, geofences);
    if (fenceName != null) return fenceName;

    final key = gridKeyFor(
      wgsPoint,
      mapEngine: mapEngine,
      amapWebKey: amapWebKey,
    );
    return _getFromLru(key);
  }

  /// Resolves a canonical WGS-84 coordinate into a human-readable street
  /// address using geofence short-circuit, LRU cache, in-flight deduplication,
  /// and >= 1.5 s rate limiting.
  ///
  /// When [waitForRateLimit] is `false` (default for background GPS updates),
  /// bursts inside the 1.5 s cooldown return `null` immediately without piling
  /// up pending HTTP requests. Interactive lookups (e.g. geofence crosshair)
  /// pass `waitForRateLimit: true` so they wait out the remaining cooldown.
  Future<String?> reverseGeocode(
    GeoPoint wgsPoint, {
    required MapEngineType mapEngine,
    required String amapWebKey,
    List<GeofencePlace> geofences = const [],
    bool waitForRateLimit = false,
  }) async {
    if (_disposed) return null;

    // 1. Zero-HTTP geofence short-circuit
    final fenceName = matchGeofenceName(wgsPoint, geofences);
    if (fenceName != null) return fenceName;

    final key = gridKeyFor(
      wgsPoint,
      mapEngine: mapEngine,
      amapWebKey: amapWebKey,
    );

    // 2. O(1) ~100 m grid LRU cache hit
    final cached = _getFromLru(key);
    if (cached != null) return cached;

    // 3. Same-grid concurrent request deduplication
    final existing = _inFlight[key];
    if (existing != null) return existing;

    // 4. Rate limiting (>= 1.5 s between outbound HTTP calls)
    final lastReq = _lastNetworkRequestAt;
    if (lastReq != null) {
      final elapsed = _clock().difference(lastReq);
      if (!elapsed.isNegative && elapsed < minRequestInterval) {
        if (!waitForRateLimit) {
          return null;
        }
        await Future<void>.delayed(minRequestInterval - elapsed);
        if (_disposed) return null;

        final cachedAfterWait = _getFromLru(key);
        if (cachedAfterWait != null) return cachedAfterWait;

        final inFlightAfterWait = _inFlight[key];
        if (inFlightAfterWait != null) return inFlightAfterWait;
      }
    }

    // Stamp before awaiting HTTP so concurrent misses on other grids observe
    // the cooldown immediately.
    _lastNetworkRequestAt = _clock();

    final future = _fetchAndCache(
      cacheKey: key,
      wgsPoint: wgsPoint,
      mapEngine: mapEngine,
      amapWebKey: amapWebKey.trim(),
    );
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        unawaited(_inFlight.remove(key));
      }
    }
  }

  Future<String?> _fetchAndCache({
    required String cacheKey,
    required GeoPoint wgsPoint,
    required MapEngineType mapEngine,
    required String amapWebKey,
  }) async {
    if (_disposed) return null;
    try {
      String? resolved;
      if (mapEngine == MapEngineType.amap && amapWebKey.isNotEmpty) {
        final gcj = CoordConverter.wgs84ToGcj02(wgsPoint.lat, wgsPoint.lng);
        final uri = Uri.https(
          'restapi.amap.com',
          '/v3/geocode/regeo',
          {
            'key': amapWebKey,
            'location':
                '${gcj.lng.toStringAsFixed(6)},${gcj.lat.toStringAsFixed(6)}',
            'extensions': 'base',
          },
        );
        final res = await _client.get(uri).timeout(requestTimeout);
        if (res.statusCode == 200) {
          final decoded = jsonDecode(utf8.decode(res.bodyBytes));
          if (decoded is Map) {
            final regeo = decoded['regeocode'];
            if (regeo is Map) {
              final rawAddr = regeo['formatted_address'];
              if (rawAddr is String && rawAddr.trim().isNotEmpty) {
                resolved = rawAddr.trim();
              }
            }
          }
        }
      } else {
        final uri = Uri.https(
          'nominatim.openstreetmap.org',
          '/reverse',
          {
            'format': 'jsonv2',
            'lat': wgsPoint.lat.toStringAsFixed(6),
            'lon': wgsPoint.lng.toStringAsFixed(6),
            'accept-language': 'zh-CN',
          },
        );
        final res = await _client.get(
          uri,
          headers: const {'User-Agent': nominatimUserAgent},
        ).timeout(requestTimeout);
        if (res.statusCode == 200) {
          final decoded = jsonDecode(utf8.decode(res.bodyBytes));
          if (decoded is Map) {
            final rawAddr = decoded['display_name'];
            if (rawAddr is String && rawAddr.trim().isNotEmpty) {
              resolved = rawAddr.trim();
            }
          }
        }
      }

      if (resolved != null && resolved.isNotEmpty && !_disposed) {
        _putLru(cacheKey, resolved);
      }
      return resolved;
    } catch (_) {
      return null;
    }
  }

  String? _getFromLru(String key) {
    final value = _lruCache.remove(key);
    if (value == null) return null;
    _lruCache[key] = value;
    return value;
  }

  void _putLru(String key, String value) {
    _lruCache.remove(key);
    _lruCache[key] = value;
    while (_lruCache.length > maxCacheEntries) {
      _lruCache.remove(_lruCache.keys.first);
    }
  }

  void clearCache() {
    _lruCache.clear();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _inFlight.clear();
    _lruCache.clear();
    if (_ownsClient) {
      _client.close();
    }
  }
}

/// Shared Riverpod provider managing the persistent [GeocodingService].
final geocodingServiceProvider = Provider<GeocodingService>((ref) {
  final service = GeocodingService();
  ref.onDispose(service.dispose);
  return service;
});
