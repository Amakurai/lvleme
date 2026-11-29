import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/geo/stay_clusterer.dart';

void main() {
  group('CoordConverter', () {
    test('WGS-84 <-> GCJ-02 roundtrip error is under 0.5 meters in China', () {
      const cities = [
        GeoPoint(30.6574, 104.0658), // Chengdu
        GeoPoint(39.9042, 116.4074), // Beijing
        GeoPoint(31.2304, 121.4737), // Shanghai
      ];

      for (final wgs in cities) {
        final gcj = CoordConverter.wgs84ToGcj02(wgs.lat, wgs.lng);
        // Must actually apply Mars offset inside China
        expect(CoordConverter.haversineMeters(wgs, gcj), greaterThan(50));

        final backToWgs = CoordConverter.gcj02ToWgs84(gcj.lat, gcj.lng);
        final errMeters = CoordConverter.haversineMeters(wgs, backToWgs);
        expect(errMeters, lessThan(0.5));
      }
    });

    test('coordinates outside China are unchanged', () {
      const sf = GeoPoint(37.7749, -122.4194);
      final converted = CoordConverter.wgs84ToGcj02(sf.lat, sf.lng);
      expect(converted, equals(sf));
    });

    test('formats distance banner strings cleanly', () {
      expect(CoordConverter.formatDistance(300.4), equals('300 M'));
      expect(CoordConverter.formatDistance(3230), equals('3.23 KM'));
    });
  });

  group('StayClusterer', () {
    const clusterer = StayClusterer(
      stayRadiusMeters: 80,
      minStayDuration: Duration(minutes: 5),
    );

    test('extracts stay -> move -> stay segments accurately', () {
      final t0 = DateTime(2026, 11, 29, 9, 0);
      final points = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: t0,
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6216, 104.0599),
          timestamp: t0.add(const Duration(minutes: 30)),
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6350, 104.0680),
          timestamp: t0.add(const Duration(minutes: 45)),
          placeName: '二环路',
        ),
        TrackPoint(
          point: const GeoPoint(30.6548, 104.0785),
          timestamp: t0.add(const Duration(minutes: 60)),
          placeName: '公司',
        ),
        TrackPoint(
          point: const GeoPoint(30.6549, 104.0786),
          timestamp: t0.add(const Duration(minutes: 100)),
          placeName: '公司',
        ),
      ];

      final segments = clusterer.extractSegments(points);
      expect(segments.length, equals(3));
      expect(segments[0].type, equals(JourneySegmentType.stay));
      expect(segments[0].placeLabel, equals('家'));
      expect(segments[0].duration.inMinutes, equals(30));

      expect(segments[1].type, equals(JourneySegmentType.move));
      expect(segments[1].distanceMeters, greaterThan(3000));

      expect(segments[2].type, equals(JourneySegmentType.stay));
      expect(segments[2].placeLabel, equals('公司'));
      expect(segments[2].duration.inMinutes, equals(40));
    });

    test('simplifyTrack compresses collinear points while keeping endpoints',
        () {
      final t0 = DateTime(2026, 11, 29, 10, 0);
      final straight = List.generate(
        10,
        (i) => TrackPoint(
          point: GeoPoint(30.6200 + i * 0.001, 104.0600),
          timestamp: t0.add(Duration(minutes: i)),
        ),
      );
      final simplified = clusterer.simplifyTrack(straight);
      expect(simplified.length, equals(2));
      expect(simplified.first.point, equals(straight.first.point));
      expect(simplified.last.point, equals(straight.last.point));
    });
  });
}
