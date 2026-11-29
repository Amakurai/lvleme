import 'dart:math' as math;

import 'coord_converter.dart';

/// Timestamped canonical WGS-84 track sample.
class TrackPoint {
  const TrackPoint({
    required this.point,
    required this.timestamp,
    this.speedKmh = 0,
    this.placeName,
    this.accuracyMeters = 15,
  });

  final GeoPoint point;
  final DateTime timestamp;
  final double speedKmh;
  final String? placeName;
  final double accuracyMeters;

  Map<String, dynamic> toJson() => {
        'lat': point.lat,
        'lng': point.lng,
        'ts': timestamp.toIso8601String(),
        'speed_kmh': speedKmh,
        'place_name': placeName,
        'accuracy_m': accuracyMeters,
      };

  factory TrackPoint.fromJson(Map<String, dynamic> json) => TrackPoint(
        point: GeoPoint(
          (json['lat'] as num).toDouble(),
          (json['lng'] as num).toDouble(),
        ),
        timestamp: DateTime.parse(json['ts'] as String),
        speedKmh: (json['speed_kmh'] as num?)?.toDouble() ?? 0,
        placeName: json['place_name'] as String?,
        accuracyMeters: (json['accuracy_m'] as num?)?.toDouble() ?? 15,
      );
}

enum JourneySegmentType { stay, move }

/// A single stay or movement block displayed on the Footprints timeline.
class JourneySegment {
  const JourneySegment({
    required this.type,
    required this.startTime,
    required this.endTime,
    required this.startPoint,
    required this.endPoint,
    required this.placeLabel,
    this.endPlaceLabel,
    this.distanceMeters = 0,
    this.points = const [],
  });

  final JourneySegmentType type;
  final DateTime startTime;
  final DateTime endTime;
  final GeoPoint startPoint;
  final GeoPoint endPoint;
  final String placeLabel;
  final String? endPlaceLabel;
  final double distanceMeters;
  final List<TrackPoint> points;

  Duration get duration => endTime.difference(startTime);

  String get formattedDuration {
    final mins = duration.inMinutes;
    if (mins < 1) return '不到1分钟';
    if (mins < 60) return '$mins分钟';
    final h = mins ~/ 60;
    final m = mins % 60;
    return m == 0 ? '$h小时' : '$h小时$m分钟';
  }
}

/// Trajectory compression (Douglas-Peucker) and stay/move segmentation.
class StayClusterer {
  const StayClusterer({
    this.stayRadiusMeters = 85.0,
    this.minStayDuration = const Duration(minutes: 5),
  });

  final double stayRadiusMeters;
  final Duration minStayDuration;

  /// Simplifies raw GPS points using Douglas-Peucker with a meter tolerance.
  List<TrackPoint> simplifyTrack(
    List<TrackPoint> points, {
    double toleranceMeters = 12.0,
  }) {
    if (points.length <= 2) return List.of(points);

    double maxDist = 0;
    int index = 0;
    final start = points.first.point;
    final end = points.last.point;

    for (var i = 1; i < points.length - 1; i++) {
      final d = _perpendicularDistanceMeters(points[i].point, start, end);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }

    if (maxDist > toleranceMeters) {
      final left = simplifyTrack(
        points.sublist(0, index + 1),
        toleranceMeters: toleranceMeters,
      );
      final right = simplifyTrack(
        points.sublist(index),
        toleranceMeters: toleranceMeters,
      );
      return [...left.sublist(0, left.length - 1), ...right];
    }
    return [points.first, points.last];
  }

  /// Splits chronologically ordered [rawPoints] into alternating stay and move
  /// segments formatted as `"停留40分钟"` / `"移动50分钟"` on the timeline.
  List<JourneySegment> extractSegments(List<TrackPoint> rawPoints) {
    if (rawPoints.isEmpty) return const [];
    final sorted = List<TrackPoint>.of(rawPoints)
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    if (sorted.length == 1) {
      final p = sorted.first;
      return [
        JourneySegment(
          type: JourneySegmentType.stay,
          startTime: p.timestamp,
          endTime: p.timestamp,
          startPoint: p.point,
          endPoint: p.point,
          placeLabel: p.placeName ?? '未知地点',
          points: [p],
        ),
      ];
    }

    // Step 1: Identify candidate stay clusters.
    final stays = <_StayWindow>[];
    var i = 0;
    while (i < sorted.length) {
      var j = i + 1;
      while (j < sorted.length) {
        final dist =
            CoordConverter.haversineMeters(sorted[i].point, sorted[j].point);
        if (dist > stayRadiusMeters) {
          break;
        }
        j++;
      }
      final endIdx = j - 1;
      final duration =
          sorted[endIdx].timestamp.difference(sorted[i].timestamp);
      if (duration >= minStayDuration) {
        stays.add(_StayWindow(startIndex: i, endIndex: endIdx));
        i = j;
      } else {
        i++;
      }
    }

    if (stays.isEmpty) {
      return [_buildMoveSegment(sorted)];
    }

    // Step 2: Interleave move segments between discovered stays.
    final segments = <JourneySegment>[];
    var cursor = 0;

    for (final stay in stays) {
      if (stay.startIndex > cursor) {
        final moveSlice = sorted.sublist(cursor, stay.startIndex + 1);
        if (moveSlice.length >= 2) {
          segments.add(_buildMoveSegment(moveSlice));
        }
      }

      final staySlice = sorted.sublist(stay.startIndex, stay.endIndex + 1);
      final centroid = _centroid(staySlice);
      final label = staySlice
              .map((e) => e.placeName)
              .whereType<String>()
              .firstWhere((e) => e.isNotEmpty, orElse: () => '停留点');

      segments.add(
        JourneySegment(
          type: JourneySegmentType.stay,
          startTime: staySlice.first.timestamp,
          endTime: staySlice.last.timestamp,
          startPoint: centroid,
          endPoint: centroid,
          placeLabel: label,
          points: staySlice,
        ),
      );
      cursor = stay.endIndex;
    }

    if (cursor < sorted.length - 1) {
      final trailingMove = sorted.sublist(cursor);
      if (trailingMove.length >= 2) {
        segments.add(_buildMoveSegment(trailingMove));
      }
    }

    return segments;
  }

  JourneySegment _buildMoveSegment(List<TrackPoint> slice) {
    double dist = 0;
    for (var i = 1; i < slice.length; i++) {
      dist += CoordConverter.haversineMeters(
        slice[i - 1].point,
        slice[i].point,
      );
    }
    return JourneySegment(
      type: JourneySegmentType.move,
      startTime: slice.first.timestamp,
      endTime: slice.last.timestamp,
      startPoint: slice.first.point,
      endPoint: slice.last.point,
      placeLabel: slice.first.placeName ?? '出发地',
      endPlaceLabel: slice.last.placeName ?? '目的地',
      distanceMeters: dist,
      points: slice,
    );
  }

  GeoPoint _centroid(List<TrackPoint> slice) {
    double lat = 0;
    double lng = 0;
    for (final p in slice) {
      lat += p.point.lat;
      lng += p.point.lng;
    }
    return GeoPoint(lat / slice.length, lng / slice.length);
  }

  double _perpendicularDistanceMeters(
    GeoPoint p,
    GeoPoint lineStart,
    GeoPoint lineEnd,
  ) {
    final segLen = CoordConverter.haversineMeters(lineStart, lineEnd);
    if (segLen < 1e-6) {
      return CoordConverter.haversineMeters(p, lineStart);
    }
    // Local equirectangular projection is accurate to centimeters over city spans.
    final cosLat = math.cos(lineStart.lat * math.pi / 180.0);
    const mPerDeg = 111320.0;
    final x0 = (p.lng - lineStart.lng) * mPerDeg * cosLat;
    final y0 = (p.lat - lineStart.lat) * mPerDeg;
    final x1 = (lineEnd.lng - lineStart.lng) * mPerDeg * cosLat;
    final y1 = (lineEnd.lat - lineStart.lat) * mPerDeg;
    final area2 = (x1 * y0 - y1 * x0).abs();
    return area2 / math.sqrt(x1 * x1 + y1 * y1);
  }
}

class _StayWindow {
  const _StayWindow({required this.startIndex, required this.endIndex});
  final int startIndex;
  final int endIndex;
}
