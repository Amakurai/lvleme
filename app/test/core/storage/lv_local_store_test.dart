import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/geo/stay_clusterer.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';

void main() {
  group('LvLocalStore persistence', () {
    test('persists and restores LocalUserProfile with avatarKey and photo',
        () async {
      final store = LvLocalStore(inMemoryOnly: true);
      expect(await store.loadUserProfile(), isNull);

      const profile = LocalUserProfile(
        nickname: '小熊',
        avatarKey: 'avatar_fox',
        avatarEmoji: '🦊',
        avatarImageB64: 'AQIDBA==',
      );
      await store.saveUserProfile(profile);

      final loaded = await store.loadUserProfile();
      expect(loaded, isNotNull);
      expect(loaded!.nickname, equals('小熊'));
      expect(loaded.avatarKey, equals('avatar_fox'));
      expect(loaded.avatarEmoji, equals('🦊'));
      expect(loaded.avatarImageB64, equals('AQIDBA=='));
      expect(loaded.hasAvatarPhoto, isTrue);
    });

    test('persists and restores geofences, wizard flag, and map engine',
        () async {
      final store = LvLocalStore(inMemoryOnly: true);

      const fences = [
        GeofencePlace(
          id: 'home',
          name: '温馨小屋',
          category: 'home',
          center: GeoPoint(30.6215, 104.0598),
          radiusMeters: 180,
        ),
        GeofencePlace(
          id: 'cafe',
          name: '楼下咖啡馆',
          category: 'cafe',
          center: GeoPoint(30.6300, 104.0650),
          radiusMeters: 120,
        ),
      ];
      await store.saveGeofences(fences);
      final restoredFences = await store.loadGeofences();
      expect(restoredFences, isNotNull);
      expect(restoredFences!.length, equals(2));
      expect(restoredFences[0].name, equals('温馨小屋'));
      expect(restoredFences[1].category, equals('cafe'));

      expect(await store.isPermissionWizardDismissed(), isFalse);
      await store.setPermissionWizardDismissed(true);
      expect(await store.isPermissionWizardDismissed(), isTrue);

      expect(await store.loadMapEngine(), isNull);
      await store.saveMapEngine(MapEngineType.osm);
      expect(await store.loadMapEngine(), equals(MapEngineType.osm));
    });

    test('persists daily reports, unlock counts, network intervals, and clears',
        () async {
      final store = LvLocalStore(inMemoryOnly: true);
      final now = DateTime(2026, 11, 29, 14, 30);

      await store.saveTodayUnlockCount('2026-11-29', 18, lastUnlockAt: now);
      expect(await store.loadTodayUnlockCount('2026-11-29'), equals(18));

      final intervals = [
        NetworkInterval(
          label: 'HomeWiFi',
          startTime: DateTime(2026, 11, 29, 8, 0),
          endTime: DateTime(2026, 11, 29, 12, 0),
          isWifi: true,
        ),
        NetworkInterval(
          label: '5G 流量',
          startTime: DateTime(2026, 11, 29, 12, 0),
          endTime: DateTime(2026, 11, 29, 14, 30),
          isWifi: false,
        ),
      ];
      await store.saveTodayNetworkIntervals('2026-11-29', intervals);
      final loadedIntervals =
          await store.loadTodayNetworkIntervals('2026-11-29');
      expect(loadedIntervals.length, equals(2));
      expect(loadedIntervals.first.label, equals('HomeWiFi'));
      expect(loadedIntervals.last.isWifi, isFalse);

      final trackPoints = [
        TrackPoint(
          point: const GeoPoint(30.6215, 104.0598),
          timestamp: DateTime(2026, 11, 29, 9, 0),
          placeName: '家',
        ),
        TrackPoint(
          point: const GeoPoint(30.6548, 104.0785),
          timestamp: DateTime(2026, 11, 29, 10, 0),
          placeName: '公司',
        ),
      ];
      await store.saveTodayTrackPoints('2026-11-29', trackPoints);
      final loadedPoints = await store.loadTodayTrackPoints('2026-11-29');
      expect(loadedPoints.length, equals(2));
      expect(loadedPoints.last.placeName, equals('公司'));

      // Verify unlock count was preserved alongside track points
      final report = await store.loadDailyReport('2026-11-29');
      expect(report, isNotNull);
      expect(report!.unlockCount, equals(18));
      expect(report.networkIntervals.length, equals(2));
      expect(report.trackPoints.length, equals(2));

      await store.clearDailyData();
      expect(await store.loadDailyReports(), isEmpty);
    });

    test('compacts oversized daily track points/intervals and prunes > 7 days',
        () async {
      final store = LvLocalStore(inMemoryOnly: true);
      final base = DateTime(2026, 11, 20, 8, 0);

      // Generate 500 zigzag track points and 150 network intervals
      final densePoints = List.generate(
        500,
        (i) => TrackPoint(
          point: GeoPoint(
            30.60 + i * 0.0005,
            104.05 + (i.isEven ? 0.0004 : -0.0004),
          ),
          timestamp: base.add(Duration(seconds: i * 30)),
          placeName: '路段$i',
        ),
      );
      final manyIntervals = List.generate(
        150,
        (i) => NetworkInterval(
          label: 'Net-$i',
          startTime: base.add(Duration(minutes: i)),
          endTime: base.add(Duration(minutes: i + 1)),
          isWifi: i.isEven,
        ),
      );

      final reports = <String, DailyPhoneReport>{};
      for (var d = 1; d <= 9; d++) {
        final dayKey = '2026-11-${(20 + d).toString().padLeft(2, '0')}';
        reports[dayKey] = DailyPhoneReport.empty(dayKey).copyWith(
          unlockCount: d,
          trackPoints: d == 9 ? densePoints : const [],
          networkIntervals: d == 9 ? manyIntervals : const [],
        );
      }

      await store.saveAllDailyReports(reports, maxDays: 7);
      final restored = await store.loadDailyReports(maxDays: 7);

      expect(restored.length, equals(7));
      expect(restored.containsKey('2026-11-21'), isFalse);
      expect(restored.containsKey('2026-11-22'), isFalse);
      expect(restored.containsKey('2026-11-29'), isTrue);

      final newest = restored['2026-11-29']!;
      expect(newest.trackPoints.length, lessThanOrEqualTo(360));
      expect(newest.networkIntervals.length, equals(120));
      expect(newest.networkIntervals.last.label, equals('Net-149'));
    });
  });
}
