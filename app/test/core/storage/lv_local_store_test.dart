import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/geo/stay_clusterer.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

    test(
        'migrates legacy monolithic daily reports to per-day sharded keys and writes single day only',
        () async {
      final legacyPayload = {
        '2026-11-28': DailyPhoneReport.empty('2026-11-28')
            .copyWith(unlockCount: 11, screenTimeMinutes: 140)
            .toJson(),
        '2026-11-29': DailyPhoneReport.empty('2026-11-29')
            .copyWith(unlockCount: 22, screenTimeMinutes: 260)
            .toJson(),
        '2026-11-bad': {'day_key': 12345}, // malformed single day
      };
      SharedPreferences.setMockInitialValues({
        'lv_local_daily_reports_v1': jsonEncode(legacyPayload),
      });

      final store1 = LvLocalStore(inMemoryOnly: false);
      final migrated = await store1.loadDailyReports(maxDays: 7);
      expect(migrated.keys, containsAll(['2026-11-28', '2026-11-29']));
      expect(migrated['2026-11-28']!.unlockCount, equals(11));
      expect(migrated['2026-11-29']!.unlockCount, equals(22));

      final prefs = await SharedPreferences.getInstance();
      // Legacy monolithic key must be removed after migration
      expect(prefs.containsKey('lv_local_daily_reports_v1'), isFalse);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-28'), isTrue);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-29'), isTrue);
      expect(prefs.containsKey('lv_local_daily_report_index_v2_me'), isTrue);

      // Update only 2026-11-29 and verify 2026-11-28 raw shard stays untouched
      final day28Before = prefs.getString('lv_local_daily_report_v2_me_2026-11-28');
      await store1.saveDailyReport(
        migrated['2026-11-29']!.copyWith(unlockCount: 35),
      );
      expect(
        prefs.getString('lv_local_daily_report_v2_me_2026-11-28'),
        equals(day28Before),
      );

      // Partner scope is stored independently from 'me'
      await store1.saveDailyReport(
        DailyPhoneReport.empty('2026-11-29').copyWith(unlockCount: 99),
        isPartner: true,
      );
      expect(
        prefs.containsKey('lv_local_daily_report_v2_partner_2026-11-29'),
        isTrue,
      );

      // Cold restart restores both scopes from sharded keys
      final store2 = LvLocalStore(inMemoryOnly: false);
      expect((await store2.loadDailyReport('2026-11-29'))?.unlockCount, equals(35));
      expect(
        (await store2.loadDailyReport('2026-11-29', isPartner: true))?.unlockCount,
        equals(99),
      );

      // Saving an 8th day prunes the oldest shard key from SharedPreferences
      for (var d = 23; d <= 27; d++) {
        await store2.saveDailyReport(
          DailyPhoneReport.empty('2026-11-$d').copyWith(unlockCount: d),
          maxDays: 7,
        );
      }
      await store2.saveDailyReport(
        DailyPhoneReport.empty('2026-11-30').copyWith(unlockCount: 40),
        maxDays: 7,
      );
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-23'), isFalse);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-30'), isTrue);
    });

    test('isolates corrupted geofence entries without losing valid geofences',
        () async {
      SharedPreferences.setMockInitialValues({
        'lv_local_geofences_v1': jsonEncode([
          const GeofencePlace(
            id: 'home',
            name: '温馨小屋',
            category: 'home',
            center: GeoPoint(30.6215, 104.0598),
          ).toJson(),
          {'id': 'corrupt', 'name': '缺坐标'}, // missing lat/lng
          'not-a-map',
          const GeofencePlace(
            id: 'company',
            name: '公司',
            category: 'company',
            center: GeoPoint(30.6548, 104.0785),
          ).toJson(),
        ]),
      });

      final store = LvLocalStore(inMemoryOnly: false);
      final fences = await store.loadGeofences();
      expect(fences, isNotNull);
      expect(fences!.length, equals(2));
      expect(fences.map((f) => f.id), equals(['home', 'company']));
    });

    test('retries SharedPreferences after backoff instead of permanently disabling',
        () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime(2026, 12, 1, 10, 0, 0);
      var attempts = 0;
      var shouldFail = true;

      final store = LvLocalStore(
        inMemoryOnly: false,
        prefsRetryBackoff: const Duration(seconds: 30),
        clock: () => now,
        prefsProvider: () async {
          attempts++;
          if (shouldFail) {
            throw StateError('Transient cold-start timeout');
          }
          return SharedPreferences.getInstance();
        },
      );

      // 1. First write fails prefs lookup -> falls back to memory & enters 30s backoff
      await store.saveDarkModePreference('dark');
      expect(attempts, equals(1));
      expect(await store.loadDarkModePreference(), equals('dark'));

      // 2. Within backoff window (T+10s) -> does NOT retry prefsProvider yet
      now = now.add(const Duration(seconds: 10));
      await store.saveDarkModePreference('light');
      expect(attempts, equals(1));

      // 3. After 30s backoff expires -> retries, succeeds, and persists to SharedPreferences
      now = now.add(const Duration(seconds: 25));
      shouldFail = false;
      await store.saveDarkModePreference('dark');
      expect(attempts, equals(2));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('lv_local_dark_mode_v1'), equals('dark'));
    });

    test('persists PrivacyPreferences and DarkModePreference cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final store = LvLocalStore(inMemoryOnly: false);

      expect(await store.loadPrivacyPreferences(), isNull);
      expect(await store.loadDarkModePreference(), equals('system'));

      final prefsModel = PrivacyPreferences(
        shareLocation: false,
        sharePhoneReport: true,
        shareAutoReport: false,
        paused: true,
        pausedUntil: DateTime(2026, 12, 1, 22, 0),
        pausedBy: 'user-a',
      );
      await store.savePrivacyPreferences(prefsModel);
      await store.saveDarkModePreference('dark');

      final reloadedStore = LvLocalStore(inMemoryOnly: false);
      final loadedPrivacy = await reloadedStore.loadPrivacyPreferences();
      expect(loadedPrivacy, equals(prefsModel));
      expect(await reloadedStore.loadDarkModePreference(), equals('dark'));

      await reloadedStore.saveDarkModePreference('invalid_mode');
      expect(await reloadedStore.loadDarkModePreference(), equals('system'));

      await reloadedStore.clearPrivacyPreferences();
      expect(await reloadedStore.loadPrivacyPreferences(), isNull);
    });

    test(
        'transient SharedPreferences timeout during saveDailyReport does not poison day index cache or shadow historical shards',
        () async {
      final historicalDays = [
        '2026-11-24',
        '2026-11-25',
        '2026-11-26',
        '2026-11-27',
        '2026-11-28',
        '2026-11-29',
      ];
      final initialValues = <String, Object>{
        'lv_local_daily_report_index_v2_me': jsonEncode(historicalDays),
        for (var i = 0; i < historicalDays.length; i++)
          'lv_local_daily_report_v2_me_${historicalDays[i]}': jsonEncode(
            DailyPhoneReport.empty(historicalDays[i])
                .copyWith(unlockCount: 10 + i)
                .toJson(),
          ),
      };
      SharedPreferences.setMockInitialValues(initialValues);

      var now = DateTime(2026, 11, 30, 9, 0, 0);
      var shouldFailPrefs = true;

      final store = LvLocalStore(
        inMemoryOnly: false,
        prefsRetryBackoff: const Duration(seconds: 30),
        clock: () => now,
        prefsProvider: () async {
          if (shouldFailPrefs) {
            throw StateError('Simulated SharedPreferences startup timeout');
          }
          return SharedPreferences.getInstance();
        },
      );

      // Write today's report and read while SharedPreferences is transiently down
      await store.saveDailyReport(
        DailyPhoneReport.empty('2026-11-30').copyWith(unlockCount: 77),
      );
      final duringOutage = await store.loadDailyReports(maxDays: 7);
      expect(duringOutage.keys, equals(['2026-11-30']));

      // Disk index must remain untouched during outage
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('lv_local_daily_report_index_v2_me')!),
        equals(historicalDays),
      );

      // Once backoff expires and SharedPreferences recovers, all 6 historical
      // shards MUST be visible alongside today's in-memory report.
      now = now.add(const Duration(seconds: 35));
      shouldFailPrefs = false;

      final recovered = await store.loadDailyReports(maxDays: 7);
      expect(
        recovered.keys.toList()..sort(),
        equals([...historicalDays, '2026-11-30']),
      );
      expect(recovered['2026-11-24']!.unlockCount, equals(10));
      expect(recovered['2026-11-29']!.unlockCount, equals(15));
      expect(recovered['2026-11-30']!.unlockCount, equals(77));
    });

    test(
        'deduplicates concurrent legacy daily report migrations so parallel readers see complete data',
        () async {
      final legacyPayload = {
        '2026-11-27': DailyPhoneReport.empty('2026-11-27')
            .copyWith(unlockCount: 17)
            .toJson(),
        '2026-11-28': DailyPhoneReport.empty('2026-11-28')
            .copyWith(unlockCount: 28)
            .toJson(),
        '2026-11-29': DailyPhoneReport.empty('2026-11-29')
            .copyWith(unlockCount: 39)
            .toJson(),
      };
      SharedPreferences.setMockInitialValues({
        'lv_local_daily_reports_v1': jsonEncode(legacyPayload),
      });

      final gate = Completer<SharedPreferences>();
      var providerCalls = 0;

      final store = LvLocalStore(
        inMemoryOnly: false,
        prefsProvider: () {
          providerCalls++;
          return gate.future;
        },
      );

      // Launch 3 concurrent readers before migration completes
      final fAll = store.loadDailyReports(maxDays: 7);
      final f28 = store.loadDailyReport('2026-11-28');
      final f29 = store.loadDailyReport('2026-11-29');

      // Release SharedPreferences so the single shared migration completes
      gate.complete(await SharedPreferences.getInstance());

      final all = await fAll;
      final r28 = await f28;
      final r29 = await f29;

      expect(providerCalls, equals(1));
      expect(
        all.keys.toList()..sort(),
        equals(['2026-11-27', '2026-11-28', '2026-11-29']),
      );
      expect(r28?.unlockCount, equals(28));
      expect(r29?.unlockCount, equals(39));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('lv_local_daily_reports_v1'), isFalse);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-27'), isTrue);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-28'), isTrue);
      expect(prefs.containsKey('lv_local_daily_report_v2_me_2026-11-29'), isTrue);
    });
  });
}
