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

    test('GeoPoint upholds == / hashCode / transitivity contract at 1e-7 scale',
        () {
      // Previously points within 1e-9 could straddle a 1e-6 toStringAsFixed
      // boundary and break a == b => a.hashCode == b.hashCode.
      const samples = [
        GeoPoint(30.0000004999, 104.0000004999),
        GeoPoint(30.0000005001, 104.0000005001),
        GeoPoint(30.0000000499, 104.0000000499),
        GeoPoint(30.0000000501, 104.0000000501),
        GeoPoint(30.65740001, 104.06580001),
        GeoPoint(30.65740002, 104.06580002),
        GeoPoint(-0.0, 0.0),
        GeoPoint(0.0, -0.0),
      ];

      for (final a in samples) {
        expect(a == a, isTrue);
        for (final b in samples) {
          expect(a == b, equals(b == a));
          if (a == b) {
            expect(
              a.hashCode,
              equals(b.hashCode),
              reason: 'Equal GeoPoints $a and $b must share hashCode',
            );
          }
        }
      }

      // Same 1e-7 bucket deduplicates reliably in a Set.
      const p1 = GeoPoint(30.65740001, 104.06580001);
      const p2 = GeoPoint(30.65740002, 104.06580002);
      expect(p1, equals(p2));
      expect({p1, p2}.length, equals(1));
      expect(const GeoPoint(-0.0, 0.0), equals(const GeoPoint(0.0, 0.0)));
      expect(
        const GeoPoint(-0.0, 0.0).hashCode,
        equals(const GeoPoint(0.0, 0.0).hashCode),
      );
    });

    test('haversineMeters clamps h for antipodal points without NaN', () {
      final antipode1 = CoordConverter.haversineMeters(
        const GeoPoint(0.0, 0.0),
        const GeoPoint(0.0, 180.0),
      );
      expect(antipode1.isNaN, isFalse);
      expect(antipode1.isFinite, isTrue);
      expect(antipode1, closeTo(20015114.0, 100.0));

      final antipode2 = CoordConverter.haversineMeters(
        const GeoPoint(30.6574, 104.0658),
        const GeoPoint(-30.6574, -75.9342),
      );
      expect(antipode2.isNaN, isFalse);
      expect(antipode2.isFinite, isTrue);
      expect(antipode2, closeTo(20015114.0, 100.0));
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

    test(
        'simplifyTrack preserves turnaround point on exact and collinear round-trips',
        () {
      final t0 = DateTime(2026, 11, 29, 10, 0);
      // Near-collinear round-trip: start -> 3.3km North -> end 11m North of start.
      // Infinite-line distance would yield 0m and flatten the whole trip!
      final roundTrip = [
        TrackPoint(
          point: const GeoPoint(30.6200, 104.0600),
          timestamp: t0,
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6350, 104.0600),
          timestamp: t0.add(const Duration(minutes: 10)),
        ),
        TrackPoint(
          point: const GeoPoint(30.6500, 104.0600),
          timestamp: t0.add(const Duration(minutes: 20)),
          placeName: '商场',
        ),
        TrackPoint(
          point: const GeoPoint(30.6350, 104.0600),
          timestamp: t0.add(const Duration(minutes: 30)),
        ),
        TrackPoint(
          point: const GeoPoint(30.6201, 104.0600),
          timestamp: t0.add(const Duration(minutes: 40)),
          placeName: '家',
        ),
      ];

      final simplified = clusterer.simplifyTrack(roundTrip, toleranceMeters: 15);
      expect(simplified.length, equals(3));
      expect(simplified[0].point, equals(roundTrip.first.point));
      expect(simplified[1].point, equals(const GeoPoint(30.6500, 104.0600)));
      expect(simplified[2].point, equals(roundTrip.last.point));

      // Exact same start and end point (degenerate segment)
      final exactLoop = [
        roundTrip.first,
        roundTrip[2],
        TrackPoint(
          point: roundTrip.first.point,
          timestamp: t0.add(const Duration(minutes: 45)),
        ),
      ];
      final simplifiedLoop = clusterer.simplifyTrack(exactLoop);
      expect(simplifiedLoop.length, equals(3));
      expect(simplifiedLoop[1].point, equals(roundTrip[2].point));
    });

    test(
        'extractSegments filters low-accuracy drift (>80m) when accurate samples exist',
        () {
      final t0 = DateTime(2026, 11, 29, 9, 0);
      final points = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: t0,
          placeName: '家',
          accuracyMeters: 12,
        ),
        // Huge 2km GPS drift with poor 180m accuracy -> must be ignored
        TrackPoint(
          point: const GeoPoint(30.6400, 104.0750),
          timestamp: t0.add(const Duration(minutes: 10)),
          placeName: '漂移点',
          accuracyMeters: 180,
        ),
        TrackPoint(
          point: const GeoPoint(30.6216, 104.0599),
          timestamp: t0.add(const Duration(minutes: 25)),
          placeName: '家',
          accuracyMeters: 18,
        ),
      ];

      final segments = clusterer.extractSegments(points);
      expect(segments.length, equals(1));
      expect(segments.first.type, equals(JourneySegmentType.stay));
      expect(segments.first.placeLabel, equals('家'));
      expect(segments.first.duration.inMinutes, equals(25));
      expect(segments.first.points.length, equals(2));

      // Fallback: if ALL points exceed 80m accuracy, keep them instead of returning empty
      final allPoor = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: t0,
          placeName: '信号弱区域',
          accuracyMeters: 120,
        ),
        TrackPoint(
          point: const GeoPoint(30.6216, 104.0599),
          timestamp: t0.add(const Duration(minutes: 10)),
          placeName: '信号弱区域',
          accuracyMeters: 110,
        ),
      ];
      final fallbackSegs = clusterer.extractSegments(allPoor);
      expect(fallbackSegs.length, equals(1));
      expect(fallbackSegs.first.type, equals(JourneySegmentType.stay));
    });

    test(
        'extractSegments uses running centroid and bridges a single isolated drift spike',
        () {
      final t0 = DateTime(2026, 11, 29, 10, 0);
      // Points start slightly east (+55m), settle around center, drift west (-45m):
      // distance from first point to west point is ~100m (> 80m radius),
      // yet distance to running centroid stays <= 80m!
      // Plus a single isolated 350m spike in the middle must not split the stay.
      final points = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0604),
          timestamp: t0,
          placeName: '图书馆',
        ),
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0599),
          timestamp: t0.add(const Duration(minutes: 8)),
          placeName: '图书馆',
        ),
        // Isolated indoor GPS jump (~350m away)
        TrackPoint(
          point: const GeoPoint(30.6247, 104.0600),
          timestamp: t0.add(const Duration(minutes: 15)),
          placeName: '漂移噪点',
        ),
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: t0.add(const Duration(minutes: 22)),
          placeName: '图书馆',
        ),
        TrackPoint(
          point: const GeoPoint(30.6215, 104.05935),
          timestamp: t0.add(const Duration(minutes: 35)),
          placeName: '图书馆',
        ),
      ];

      final segments = clusterer.extractSegments(points);
      expect(segments.length, equals(1));
      expect(segments.first.type, equals(JourneySegmentType.stay));
      expect(segments.first.placeLabel, equals('图书馆'));
      expect(segments.first.duration.inMinutes, equals(35));
      // Drift spike excluded from stay points & centroid
      expect(segments.first.points.length, equals(4));
      expect(
        CoordConverter.haversineMeters(
          segments.first.startPoint,
          const GeoPoint(30.6215, 104.0599),
        ),
        lessThan(40),
      );
    });

    test(
        'extractSegments omits invalid 2-point move segment between directly adjacent stays',
        () {
      final t0 = DateTime(2026, 11, 29, 9, 0);
      // Two stays directly adjacent in sample order with ZERO intermediate moving points
      final points = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: t0,
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6216, 104.0599),
          timestamp: t0.add(const Duration(minutes: 20)),
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6230, 104.0612),
          timestamp: t0.add(const Duration(minutes: 22)),
          placeName: '楼下咖啡馆',
        ),
        TrackPoint(
          point: const GeoPoint(30.6231, 104.0613),
          timestamp: t0.add(const Duration(minutes: 50)),
          placeName: '楼下咖啡馆',
        ),
      ];

      final segments = clusterer.extractSegments(points);
      expect(segments.length, equals(2));
      expect(segments[0].type, equals(JourneySegmentType.stay));
      expect(segments[0].placeLabel, equals('家'));
      expect(segments[1].type, equals(JourneySegmentType.stay));
      expect(segments[1].placeLabel, equals('楼下咖啡馆'));
    });
  });
}
