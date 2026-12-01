import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/state/lv_app_controller.dart';
import 'package:lvleme/core/storage/lv_local_store.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';

ProviderContainer _createTestContainer({
  SecureKeyStore? keyStore,
  LvLocalStore? localStore,
}) {
  return ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(
        keyStore ?? SecureKeyStore(inMemoryOnly: true),
      ),
      localStoreProvider.overrideWithValue(
        localStore ?? LvLocalStore(inMemoryOnly: true),
      ),
      telemetryBridgeProvider.overrideWithValue(
        TelemetryBridge(enablePlatformChannels: false),
      ),
      mediaBridgeProvider.overrideWithValue(
        MediaBridge(enablePlatformChannels: false),
      ),
    ],
  );
}

void main() {
  group('TimelineItem encrypted voice & sendVoiceMessage', () {
    test('TimelineItem serializes and deserializes audioB64, audioDurationSec, and hasAudio', () {
      final ts = DateTime(2026, 11, 29, 20, 15);
      const sampleB64 = 'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=';

      final plainItem = TimelineItem(
        id: 'text-only-1',
        senderId: 'user-a',
        isMe: true,
        kind: TimelineKind.chat,
        text: '到家啦',
        timestamp: ts,
      );
      expect(plainItem.hasAudio, isFalse);

      final voiceItem = TimelineItem(
        id: 'voice-1',
        senderId: 'user-a',
        isMe: true,
        kind: TimelineKind.chat,
        text: '[语音消息 8″]',
        timestamp: ts,
        audioB64: sampleB64,
        audioDurationSec: 8,
      );
      expect(voiceItem.hasAudio, isTrue);

      final json = voiceItem.toJson();
      expect(json['audio_b64'], equals(sampleB64));
      expect(json['audio_duration_sec'], equals(8));

      final decodedPartnerView = TimelineItem.fromJson(
        json,
        currentUserId: 'user-b',
      );
      expect(decodedPartnerView.isMe, isFalse);
      expect(decodedPartnerView.hasAudio, isTrue);
      expect(decodedPartnerView.audioB64, equals(sampleB64));
      expect(decodedPartnerView.audioDurationSec, equals(8));

      final copied = voiceItem.copyWith(audioDurationSec: 12);
      expect(copied.hasAudio, isTrue);
      expect(copied.audioB64, equals(sampleB64));
      expect(copied.audioDurationSec, equals(12));
    });

    test('LvAppController.sendVoiceMessage encrypts valid clips and rejects empty or >150KB payloads', () async {
      final container = _createTestContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();

      // Reject empty audio payload
      await expectLater(
        () => ctrl.sendVoiceMessage('   ', 3),
        throwsA(isA<FormatException>()),
      );

      // Reject payload exceeding 150KB raw ceiling
      final oversizedBytes = Uint8List(LvAppController.maxVoiceAudioBytes + 1);
      final oversizedB64 = base64Encode(oversizedBytes);
      await expectLater(
        () => ctrl.sendVoiceMessage(oversizedB64, 15),
        throwsA(isA<FormatException>()),
      );

      // Accept valid payload at exact 150KB boundary and data-URI prefixed payload
      final initialCount = container.read(lvAppProvider).timeline.length;
      const validB64 = 'AAAAGGZ0eXBNNEEgAAAAAE00QSBpc29tAAAACGZyZWU=';
      await ctrl.sendVoiceMessage('data:audio/mp4;base64,$validB64', 0);

      final state = container.read(lvAppProvider);
      expect(state.timeline.length, equals(initialCount + 1));
      final sent = state.timeline.last;
      expect(sent.isMe, isTrue);
      expect(sent.hasAudio, isTrue);
      expect(sent.audioB64, equals(validB64));
      expect(sent.audioDurationSec, equals(1)); // clamped from 0 -> 1
      expect(sent.text, equals('[语音消息 1″]'));
      expect(state.lastCiphertextPreview, isNotNull);

      // Boundary check: exact 150KB succeeds
      final exactCapB64 = base64Encode(
        Uint8List(LvAppController.maxVoiceAudioBytes),
      );
      await ctrl.sendVoiceMessage(exactCapB64, 29);
      expect(container.read(lvAppProvider).timeline.last.audioDurationSec, 29);
    });
  });

  group('Mood, Anniversary, Care Reminders, Geofence update & LvLocalStore roundtrip', () {
    test('updateMyMood, updateAnniversaryDate, updateCareReminders, and updateGeofence update state and persist across restarts', () async {
      final sharedKeyStore = SecureKeyStore(inMemoryOnly: true);
      final sharedLocalStore = LvLocalStore(inMemoryOnly: true);

      final container1 = _createTestContainer(
        keyStore: sharedKeyStore,
        localStore: sharedLocalStore,
      );
      final ctrl1 = container1.read(lvAppProvider.notifier);
      await ctrl1.ensureInitialized();

      // Default demo anniversary is 108 days together
      expect(container1.read(lvAppProvider).daysTogether, equals(108));

      // 1. Update mood -> emits timeline note on change, normalizes invalid IDs
      final timelineBeforeMood = container1.read(lvAppProvider).timeline.length;
      await ctrl1.updateMyMood('eating');
      expect(container1.read(lvAppProvider).myState.moodId, equals('eating'));
      expect(
        container1.read(lvAppProvider).timeline.length,
        equals(timelineBeforeMood + 1),
      );
      expect(
        container1.read(lvAppProvider).timeline.last.text,
        contains('干饭中'),
      );

      // Same mood again should not spam timeline
      await ctrl1.updateMyMood('eating');
      expect(
        container1.read(lvAppProvider).timeline.length,
        equals(timelineBeforeMood + 1),
      );

      // Unknown mood falls back safely to kMoodIds.first ('happy')
      await ctrl1.updateMyMood('unknown_mood_xyz', emitTimelineNote: false);
      expect(
        container1.read(lvAppProvider).myState.moodId,
        equals(kMoodIds.first),
      );

      // Set final mood for persistence verification
      await ctrl1.updateMyMood('missing', emitTimelineNote: false);
      expect(await sharedLocalStore.loadMyMoodId(), equals('missing'));

      // 2. Update anniversary date -> verify inclusive daysTogether accuracy
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);

      await ctrl1.updateAnniversaryDate(today);
      expect(container1.read(lvAppProvider).daysTogether, equals(1));

      await ctrl1.updateAnniversaryDate(today.add(const Duration(days: 5)));
      expect(container1.read(lvAppProvider).daysTogether, equals(1));

      final targetAnniv = today.subtract(const Duration(days: 519));
      await ctrl1.updateAnniversaryDate(targetAnniv);
      expect(container1.read(lvAppProvider).daysTogether, equals(520));
      expect(
        await sharedLocalStore.loadAnniversaryDate(),
        equals(targetAnniv),
      );

      // 3. Update care reminders -> verify formatting, JSON roundtrip, and persistence
      const customCare = CareReminderConfig(
        waterEnabled: true,
        bedtimeEnabled: true,
        bedtimeHour: 22,
        bedtimeMinute: 5,
      );
      expect(customCare.formattedBedtime, equals('22:05'));
      final roundTrippedCare = CareReminderConfig.fromJson(customCare.toJson());
      expect(roundTrippedCare.waterEnabled, isTrue);
      expect(roundTrippedCare.bedtimeEnabled, isTrue);
      expect(roundTrippedCare.formattedBedtime, equals('22:05'));

      await ctrl1.updateCareReminders(customCare);
      expect(
        container1.read(lvAppProvider).careReminders.waterEnabled,
        isTrue,
      );
      expect(
        container1.read(lvAppProvider).careReminders.formattedBedtime,
        equals('22:05'),
      );
      final persistedCare = await sharedLocalStore.loadCareReminders();
      expect(persistedCare.waterEnabled, isTrue);
      expect(persistedCare.bedtimeEnabled, isTrue);
      expect(persistedCare.bedtimeHour, equals(22));
      expect(persistedCare.bedtimeMinute, equals(5));

      // 4. Update existing geofence in-place + insert unknown geofence via updateGeofence
      final existingFirst = container1.read(lvAppProvider).geofences.first;
      final editedFirst = existingFirst.copyWith(
        name: '温馨小窝',
        category: 'home',
        radiusMeters: 280,
      );
      ctrl1.updateGeofence(editedFirst);

      final addedViaUpdate = const GeofencePlace(
        id: 'gf-cafe-test',
        name: '楼下精品咖啡馆',
        category: 'cafe',
        center: GeoPoint(30.6580, 104.0660),
        radiusMeters: 150,
      );
      ctrl1.updateGeofence(addedViaUpdate);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final currentFences = container1.read(lvAppProvider).geofences;
      expect(
        currentFences.any((f) => f.id == existingFirst.id && f.name == '温馨小窝' && f.radiusMeters == 280),
        isTrue,
      );
      expect(
        currentFences.any((f) => f.id == 'gf-cafe-test' && f.category == 'cafe'),
        isTrue,
      );

      // 5. Cold restart with same LvLocalStore verifies full bootstrap restoration
      container1.dispose();

      final container2 = _createTestContainer(
        keyStore: sharedKeyStore,
        localStore: sharedLocalStore,
      );
      addTearDown(container2.dispose);

      await container2.read(lvAppProvider.notifier).ensureInitialized();
      final restored = container2.read(lvAppProvider);
      expect(restored.myState.moodId, equals('missing'));
      expect(restored.anniversaryDate, equals(targetAnniv));
      expect(restored.daysTogether, equals(520));
      expect(restored.careReminders.waterEnabled, isTrue);
      expect(restored.careReminders.bedtimeEnabled, isTrue);
      expect(restored.careReminders.formattedBedtime, equals('22:05'));
      expect(
        restored.geofences.any((f) => f.id == 'gf-cafe-test' && f.name == '楼下精品咖啡馆'),
        isTrue,
      );
      expect(
        restored.geofences.any((f) => f.id == existingFirst.id && f.name == '温馨小窝'),
        isTrue,
      );
    });
  });

  group('7-Day Weekly Insights (weeklyTrendFor, topPlacesFor, sleepRhythmFor)', () {
    test('computes chronological 7-day trend, top 3 stayed places, and sleep rhythm for both partner and self', () async {
      final container = _createTestContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(lvAppProvider.notifier);
      await ctrl.ensureInitialized();
      final state = container.read(lvAppProvider);

      // 1. weeklyTrendFor (partner & self)
      for (final isPartner in [true, false]) {
        final trend = state.weeklyTrendFor(partner: isPartner);
        expect(trend.length, equals(7));
        expect(trend.last.shortLabel, equals('今天'));
        for (int i = 1; i < trend.length; i++) {
          expect(
            trend[i].dayKey.compareTo(trend[i - 1].dayKey),
            greaterThan(0),
          );
        }
        for (final pt in trend) {
          expect(pt.screenTimeMinutes, greaterThan(0));
          expect(pt.unlockCount, greaterThan(0));
          expect(
            pt.screenTimeHours,
            closeTo(pt.screenTimeMinutes / 60.0, 1e-6),
          );
        }
      }

      // 2. topPlacesFor (partner & self)
      for (final isPartner in [true, false]) {
        final topPlaces = state.topPlacesFor(partner: isPartner);
        expect(topPlaces, isNotEmpty);
        expect(topPlaces.length, lessThanOrEqualTo(3));
        for (int i = 0; i < topPlaces.length; i++) {
          expect(topPlaces[i].placeLabel, isNotEmpty);
          expect(topPlaces[i].visitCount, greaterThanOrEqualTo(1));
          expect(topPlaces[i].totalMinutes, greaterThanOrEqualTo(1));
          expect(topPlaces[i].formattedTotalDuration, isNotEmpty);
          if (i > 0) {
            expect(
              topPlaces[i - 1].totalMinutes,
              greaterThanOrEqualTo(topPlaces[i].totalMinutes),
            );
          }
        }
      }

      // 3. sleepRhythmFor (partner & self baseline in demo mode)
      final partnerSleep = state.sleepRhythmFor(partner: true);
      expect(partnerSleep.lastNightActiveLabel, isNotEmpty);
      expect(partnerSleep.morningFirstUnlockLabel, isNotEmpty);
      expect(partnerSleep.sleepQualityNote, isNotEmpty);

      final mySleep = state.sleepRhythmFor(partner: false);
      expect(mySleep.lastNightActiveLabel, isNotEmpty);
      expect(mySleep.morningFirstUnlockLabel, isNotEmpty);
      expect(mySleep.sleepQualityNote, isNotEmpty);

      // 4. Synthetic sleepRhythmFor verification: late-night unlock vs healthy bedtime
      final nowLocal = DateTime.now().toLocal();
      final lateState = state.copyWith(
        timeline: [
          TimelineItem(
            id: 'late-1',
            senderId: state.partnerState.userId,
            isMe: false,
            kind: TimelineKind.highlightCard,
            reportType: AutoReportType.lateNightUnlock,
            text: 'Ta 还没入睡，刚刚解锁了手机',
            timestamp: DateTime(nowLocal.year, nowLocal.month, nowLocal.day, 1, 35),
          ),
        ],
      );
      final lateSummary = lateState.sleepRhythmFor(partner: true);
      expect(lateSummary.isLateNight, isTrue);
      expect(lateSummary.lastNightActiveLabel, equals('01:35'));
      expect(lateSummary.sleepQualityNote, contains('01:35'));

      final healthyYesterdayKey = '2026-11-28';
      final healthyTodayKey = '2026-11-29';
      final healthyState = state.copyWith(
        timeline: const [],
        selectedDayKey: healthyTodayKey,
        partnerDailyReports: {
          healthyYesterdayKey: DailyPhoneReport.empty(healthyYesterdayKey)
              .copyWith(
            lastUnlockAt: DateTime(2026, 11, 28, 22, 40),
            unlockCount: 30,
          ),
          healthyTodayKey: DailyPhoneReport.empty(healthyTodayKey).copyWith(
            lastUnlockAt: DateTime(2026, 11, 29, 7, 25),
            unlockCount: 12,
          ),
        },
      );
      final healthySummary = healthyState.sleepRhythmFor(partner: true);
      expect(healthySummary.isLateNight, isFalse);
      expect(healthySummary.lastNightActiveLabel, equals('22:40'));
      expect(healthySummary.morningFirstUnlockLabel, equals('07:25'));
      expect(healthySummary.sleepQualityNote, contains('作息很规律'));
    });
  });

  group('MediaBridge mock contract (enablePlatformChannels: false)', () {
    test('supports startRecording, stopRecording (send & cancel), playAudioBase64, and stopAudio cleanly', () async {
      final bridge = MediaBridge(enablePlatformChannels: false);

      expect(await bridge.startRecording(), isTrue);
      final result = await bridge.stopRecording(cancel: false);
      expect(result, isNotNull);
      expect(result!.audioB64, isNotEmpty);
      expect(base64Decode(result.audioB64), isNotEmpty);
      expect(result.durationSec, inInclusiveRange(1, MediaBridge.maxDurationSec));

      // Cancel flow returns null
      expect(await bridge.startRecording(), isTrue);
      final cancelled = await bridge.stopRecording(cancel: true);
      expect(cancelled, isNull);

      // Playback rejects blank base64 and accepts valid base64
      expect(await bridge.playAudioBase64('   '), isFalse);
      expect(await bridge.playAudioBase64(result.audioB64), isTrue);
      await expectLater(bridge.stopAudio(), completes);
    });
  });
}
