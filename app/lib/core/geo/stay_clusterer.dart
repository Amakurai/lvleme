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
    this.maxAccuracyMeters = 80.0,
  });

  final double stayRadiusMeters;
  final Duration minStayDuration;

  /// GPS samples with `accuracyMeters > maxAccuracyMeters` are filtered out
  /// during segmentation whenever at least one more accurate sample exists.
  final double maxAccuracyMeters;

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

    // Filter out low-accuracy GPS drift points whenever accurate samples exist.
    final accurate =
        sorted.where((p) => p.accuracyMeters <= maxAccuracyMeters).toList();
    final filtered = accurate.isNotEmpty ? accurate : sorted;

    if (filtered.length == 1) {
      final p = filtered.first;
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

    // Step 1: Identify candidate stay clusters using a running centroid and
    // 1-point lookahead noise tolerance so a single indoor GPS drift spike
    // never fragments a continuous stay.
    final stays = <_StayWindow>[];
    var i = 0;
    while (i < filtered.length) {
      var sumLat = filtered[i].point.lat;
      var sumLng = filtered[i].point.lng;
      var count = 1;
      var lastInClusterIdx = i;
      final memberIndices = <int>[i];
      var j = i + 1;

      while (j < filtered.length) {
        final centroid = GeoPoint(sumLat / count, sumLng / count);
        final dist =
            CoordConverter.haversineMeters(centroid, filtered[j].point);
        if (dist <= stayRadiusMeters) {
          sumLat += filtered[j].point.lat;
          sumLng += filtered[j].point.lng;
          count++;
          memberIndices.add(j);
          lastInClusterIdx = j;
          j++;
          continue;
        }
        // Lookahead 1 sample to bridge an isolated noise jump without
        // contaminating the cluster centroid or points.
        if (j + 1 < filtered.length) {
          final nextDist =
              CoordConverter.haversineMeters(centroid, filtered[j + 1].point);
          if (nextDist <= stayRadiusMeters) {
            sumLat += filtered[j + 1].point.lat;
            sumLng += filtered[j + 1].point.lng;
            count++;
            memberIndices.add(j + 1);
            lastInClusterIdx = j + 1;
            j += 2;
            continue;
          }
        }
        break;
      }

      final duration = filtered[lastInClusterIdx]
          .timestamp
          .difference(filtered[i].timestamp);
      if (duration >= minStayDuration) {
        stays.add(
          _StayWindow(
            startIndex: i,
            endIndex: lastInClusterIdx,
            memberIndices: memberIndices,
          ),
        );
        i = lastInClusterIdx + 1;
      } else {
        i++;
      }
    }

    if (stays.isEmpty) {
      return [_buildMoveSegment(filtered)];
    }

    // Step 2: Interleave move segments between discovered stays.
    // Avoid emitting bogus 2-point move segments when two stays are directly
    // adjacent (`stay.startIndex == prevStayEnd + 1`) with no intermediate
    // movement samples between them.
    final segments = <JourneySegment>[];
    int? prevStayEnd;

    for (final stay in stays) {
      if (prevStayEnd == null) {
        if (stay.startIndex > 0) {
          final leadingMove = filtered.sublist(0, stay.startIndex + 1);
          if (leadingMove.length >= 2) {
            segments.add(_buildMoveSegment(leadingMove));
          }
        }
      } else if (stay.startIndex > prevStayEnd + 1) {
        final moveSlice = filtered.sublist(prevStayEnd, stay.startIndex + 1);
        if (moveSlice.length >= 3) {
          segments.add(_buildMoveSegment(moveSlice));
        }
      }

      final staySlice = [
        for (final idx in stay.memberIndices) filtered[idx],
      ];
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
      prevStayEnd = stay.endIndex;
    }

    if (prevStayEnd != null && prevStayEnd < filtered.length - 1) {
      final trailingMove = filtered.sublist(prevStayEnd);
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

  /// Shortest distance in meters from [p] to the **finite line segment**
  /// `[lineStart, lineEnd]`. Falls back to point-to-point distance when the
  /// segment is degenerate so round-trip trajectories are never flattened.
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
    final midLat = (lineStart.lat + lineEnd.lat) * 0.5;
    final cosLat = math.cos(midLat * math.pi / 180.0);
    const mPerDeg = 111320.0;
    final apX = _deltaLng(lineStart.lng, p.lng) * mPerDeg * cosLat;
    final apY = (p.lat - lineStart.lat) * mPerDeg;
    final abX = _deltaLng(lineStart.lng, lineEnd.lng) * mPerDeg * cosLat;
    final abY = (lineEnd.lat - lineStart.lat) * mPerDeg;
    final abLenSq = abX * abX + abY * abY;
    if (abLenSq < 1e-12) {
      return CoordConverter.haversineMeters(p, lineStart);
    }
    final t = ((apX * abX + apY * abY) / abLenSq).clamp(0.0, 1.0);
    final dx = apX - abX * t;
    final dy = apY - abY * t;
    return math.sqrt(dx * dx + dy * dy);
  }

  double _deltaLng(double fromLng, double toLng) {
    var d = toLng - fromLng;
    if (d > 180.0) {
      d -= 360.0;
    } else if (d < -180.0) {
      d += 360.0;
    }
    return d;
  }
}

class _StayWindow {
  const _StayWindow({
    required this.startIndex,
    required this.endIndex,
    required this.memberIndices,
  });

  final int startIndex;
  final int endIndex;
  final List<int> memberIndices;
}
