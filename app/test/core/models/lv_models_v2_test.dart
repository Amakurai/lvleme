import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/config/app_config.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/native_bridge/media_bridge.dart';
import 'package:lvleme/native_bridge/telemetry_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('PermissionHealthSnapshot', () {
    test('computes counts, completionRatio, isCoreReady, and isAllGranted', () {
      const empty = PermissionHealthSnapshot();
      expect(empty.totalCount, equals(6));
      expect(empty.grantedCount, equals(0));
      expect(empty.completionRatio, equals(0.0));
      expect(empty.isCoreReady, isFalse);
      expect(empty.isAllGranted, isFalse);

      final coreOnly = empty.copyWith(
        fineLocation: true,
        notifications: true,
      );
      expect(coreOnly.grantedCount, equals(2));
      expect(coreOnly.completionRatio, closeTo(2 / 6, 1e-6));
      expect(coreOnly.isCoreReady, isTrue);
      expect(coreOnly.isAllGranted, isFalse);

      final full = PermissionHealthSnapshot.fromMap({
        'fineLocation': true,
        'backgroundLocation': true,
        'notifications': true,
        'phoneState': true,
        'usageStats': true,
        'batteryOptimizationIgnored': true,
      });
      expect(full.grantedCount, equals(6));
      expect(full.completionRatio, equals(1.0));
      expect(full.isCoreReady, isTrue);
      expect(full.isAllGranted, isTrue);
      expect(full.checkedAt, isNotNull);

      final roundTripped = PermissionHealthSnapshot.fromMap(full.toMap());
      expect(roundTripped.toMap(), equals(full.toMap()));
    });

    test('computes iOS 4-item permission totals and completion accurately', () {
      // Typical fully-granted iOS device: phoneState & usageStats are always false
      const iosFull = PermissionHealthSnapshot(
        fineLocation: true,
        backgroundLocation: true,
        notifications: true,
        phoneState: false,
        usageStats: false,
        batteryOptimizationIgnored: true,
      );

      // Android getters remain backward-compatible (4/6)
      expect(iosFull.totalCount, equals(6));
      expect(iosFull.grantedCount, equals(4));
      expect(iosFull.isAllGranted, isFalse);

      // Android explicit methods match getters
      expect(iosFull.totalCountFor(isIos: false), equals(6));
      expect(iosFull.grantedCountFor(isIos: false), equals(4));
      expect(iosFull.isAllGrantedFor(isIos: false), isFalse);

      // iOS-aware methods only count the 4 iOS-supported permissions
      expect(iosFull.totalCountFor(isIos: true), equals(4));
      expect(iosFull.grantedCountFor(isIos: true), equals(4));
      expect(iosFull.completionRatioFor(isIos: true), equals(1.0));
      expect(iosFull.isAllGrantedFor(isIos: true), isTrue);

      // Partial iOS permissions (3/4)
      final iosPartial = iosFull.copyWith(backgroundLocation: false);
      expect(iosPartial.grantedCountFor(isIos: true), equals(3));
      expect(iosPartial.completionRatioFor(isIos: true), closeTo(0.75, 1e-6));
      expect(iosPartial.isAllGrantedFor(isIos: true), isFalse);

      // Android-only fields do not inflate iOS count past 4
      const allSix = PermissionHealthSnapshot(
        fineLocation: true,
        backgroundLocation: true,
        notifications: true,
        phoneState: true,
        usageStats: true,
        batteryOptimizationIgnored: true,
      );
      expect(allSix.grantedCountFor(isIos: true), equals(4));
      expect(allSix.completionRatioFor(isIos: true), equals(1.0));
    });
  });

  group('PrivacyPreferences, CoupleSession.pausedUntil, and AppConfig', () {
    test('PrivacyPreferences serializes, restores, clears, and checks timed pause',
        () {
      const defaults = PrivacyPreferences();
      expect(defaults.shareLocation, isTrue);
      expect(defaults.sharePhoneReport, isTrue);
      expect(defaults.shareAutoReport, isTrue);
      expect(defaults.paused, isFalse);
      expect(defaults.pausedUntil, isNull);
      expect(defaults.pausedBy, isNull);

      final until = DateTime(2026, 12, 1, 18, 0);
      final paused = defaults.copyWith(
        shareLocation: false,
        paused: true,
        pausedUntil: until,
        pausedBy: 'user-a',
      );
      expect(paused.isPausedAt(DateTime(2026, 12, 1, 17, 59)), isTrue);
      expect(paused.isPausedAt(DateTime(2026, 12, 1, 18, 0)), isFalse);
      expect(paused.isPausedAt(DateTime(2026, 12, 1, 18, 30)), isFalse);

      final restored = PrivacyPreferences.fromJson(paused.toJson());
      expect(restored, equals(paused));
      expect(restored.hashCode, equals(paused.hashCode));

      final resumed = paused.copyWith(
        paused: false,
        clearPausedUntil: true,
        clearPausedBy: true,
      );
      expect(resumed.paused, isFalse);
      expect(resumed.pausedUntil, isNull);
      expect(resumed.pausedBy, isNull);
    });

    test('CoupleSession supports optional pausedUntil and clearPausedUntil', () {
      final until = DateTime(2026, 12, 1, 20, 0);
      const base = CoupleSession(
        coupleId: 'c1',
        myUserId: 'u1',
        partnerUserId: 'u2',
        myNickname: 'A',
        partnerNickname: 'B',
        status: PairingStatus.active,
        safetyFingerprint: '123-456',
        isDemoMode: false,
      );
      expect(base.pausedUntil, isNull);

      final paused = base.copyWith(
        status: PairingStatus.paused,
        pausedUntil: until,
      );
      expect(paused.pausedUntil, equals(until));

      final cleared = paused.copyWith(
        status: PairingStatus.active,
        clearPausedUntil: true,
      );
      expect(cleared.pausedUntil, isNull);
    });

    test('AppConfig.hasAmapKey reflects only usable amapWebKey', () {
      const legacyOnly = AppConfig(
        amapAndroidKey: 'dead-android-key',
        amapIosKey: 'dead-ios-key',
      );
      expect(legacyOnly.hasAmapWebKey, isFalse);
      expect(legacyOnly.hasAmapKey, isFalse);

      const withWebKey = AppConfig(amapWebKey: 'real-web-key');
      expect(withWebKey.hasAmapWebKey, isTrue);
      expect(withWebKey.hasAmapKey, isTrue);
    });
  });

  group('Native bridge contracts (TelemetryBridge & MediaBridge)', () {
    const telemetryChannel = MethodChannel('top.lvleme/telemetry');
    const mediaChannel = MethodChannel('top.lvleme/media');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(telemetryChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, null);
    });

    test(
        'NativeDeviceTelemetry.fromMap prefers has_background_location_permission and falls back',
        () {
      final withBgFalse = NativeDeviceTelemetry.fromMap({
        'has_location_permission': true,
        'has_background_location_permission': false,
      });
      expect(withBgFalse.hasLocationAlwaysPermission, isFalse);

      final withBgTrue = NativeDeviceTelemetry.fromMap({
        'has_location_permission': false,
        'has_background_location_permission': true,
      });
      expect(withBgTrue.hasLocationAlwaysPermission, isTrue);

      final legacyOnly = NativeDeviceTelemetry.fromMap({
        'has_location_permission': true,
      });
      expect(legacyOnly.hasLocationAlwaysPermission, isTrue);
    });

    test('TelemetryBridge invokes new permission, invite, widget, and FSI methods',
        () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(telemetryChannel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'requestSinglePermission' =>
            (call.arguments as Map)['permission'] == 'notifications',
          'getInitialInviteCode' => ' AB12CD ',
          'clearHomeWidget' => true,
          'canUseFullScreenIntent' => false,
          'openFullScreenIntentSettings' => true,
          _ => null,
        };
      });

      final bridge = TelemetryBridge(enablePlatformChannels: true);
      expect(await bridge.requestSinglePermission('notifications'), isTrue);
      expect(await bridge.requestSinglePermission('phoneState'), isFalse);
      expect(await bridge.getInitialInviteCode(), equals('AB12CD'));
      expect(await bridge.clearHomeWidget(), isTrue);
      expect(await bridge.canUseFullScreenIntent(), isFalse);
      expect(await bridge.openFullScreenIntentSettings(), isTrue);
      expect(
        calls.map((c) => c.method),
        containsAll([
          'requestSinglePermission',
          'getInitialInviteCode',
          'clearHomeWidget',
          'canUseFullScreenIntent',
          'openFullScreenIntentSettings',
        ]),
      );
    });

    test(
        'TelemetryBridge surfaces invite_code on both telemetryEvents and inviteCodeStream',
        () async {
      const eventChannelName = 'top.lvleme/telemetry_events';
      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      messenger.setMockMessageHandler(eventChannelName, (message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen') {
          return codec.encodeSuccessEnvelope(null);
        }
        if (call.method == 'cancel') {
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMessageHandler(eventChannelName, null));

      final bridge = TelemetryBridge(enablePlatformChannels: true);
      final rawEvents = <Map<String, dynamic>>[];
      final codes = <String>[];
      final subRaw = bridge.telemetryEvents.listen(rawEvents.add);
      final subCodes = bridge.inviteCodeStream.listen(codes.add);
      await Future<void>.delayed(Duration.zero);

      await messenger.handlePlatformMessage(
        eventChannelName,
        codec.encodeSuccessEnvelope({'battery_pct': 88}),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        eventChannelName,
        codec.encodeSuccessEnvelope({'invite_code': ' XY98ZW '}),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);

      await subRaw.cancel();
      await subCodes.cancel();

      expect(rawEvents.length, equals(2));
      expect(rawEvents.last['invite_code'], equals(' XY98ZW '));
      expect(codes, equals(['XY98ZW']));
    });

    test(
        'MediaBridge startRecordingWithStatus, mediaEvents, and no fake audio on MissingPluginException',
        () async {
      // 1. Missing native plugin on real device (enablePlatformChannels: true)
      // MUST NOT fabricate 32B fake audio or pretend recording/playback started!
      final unbackedBridge = MediaBridge(enablePlatformChannels: true);
      expect(
        await unbackedBridge.startRecordingWithStatus(),
        equals(VoiceRecordStartStatus.error),
      );
      expect(await unbackedBridge.startRecording(), isFalse);
      expect(await unbackedBridge.stopRecording(cancel: false), isNull);
      expect(await unbackedBridge.playAudioBase64('AAAA'), isFalse);

      // 2. Native plugin returning structured status payloads
      String nextStatus = 'permission_pending';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
        if (call.method == 'startRecordingWithStatus') {
          return {'status': nextStatus};
        }
        return null;
      });
      expect(
        await unbackedBridge.startRecordingWithStatus(),
        equals(VoiceRecordStartStatus.permissionPending),
      );
      nextStatus = 'permission_denied';
      expect(
        await unbackedBridge.startRecordingWithStatus(),
        equals(VoiceRecordStartStatus.permissionDenied),
      );
      nextStatus = 'started';
      expect(
        await unbackedBridge.startRecordingWithStatus(),
        equals(VoiceRecordStartStatus.started),
      );

      // 3. Event parsing and mock stream support (enablePlatformChannels: false)
      expect(
        MediaPlaybackEvent.fromMap({'type': 'playback_completed'}),
        equals(
          const MediaPlaybackEvent(
            type: MediaPlaybackEventType.playbackCompleted,
          ),
        ),
      );
      expect(
        MediaPlaybackEvent.fromMap({
          'type': 'playback_error',
          'message': 'decode failed',
        }),
        equals(
          const MediaPlaybackEvent(
            type: MediaPlaybackEventType.playbackError,
            message: 'decode failed',
          ),
        ),
      );
      expect(
        MediaPlaybackEvent.fromMap({'type': 'recording_max_reached'}),
        equals(
          const MediaPlaybackEvent(
            type: MediaPlaybackEventType.recordingMaxReached,
          ),
        ),
      );

      final mockBridge = MediaBridge(enablePlatformChannels: false);
      addTearDown(mockBridge.dispose);
      expect(
        await mockBridge.startRecordingWithStatus(),
        equals(VoiceRecordStartStatus.started),
      );
      final received = <MediaPlaybackEvent>[];
      final sub = mockBridge.mediaEvents.listen(received.add);
      mockBridge.emitMockEvent(
        const MediaPlaybackEvent(type: MediaPlaybackEventType.playbackCompleted),
      );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(received.length, equals(1));
      expect(
        received.first.type,
        equals(MediaPlaybackEventType.playbackCompleted),
      );
    });
  });

  group('TimelineItem v2.0 (photo, sticker, deep-link)', () {
    test('serializes and deserializes encrypted photo, sticker, and deep-link',
        () {
      final ts = DateTime(2026, 11, 29, 15, 20);
      final photoItem = TimelineItem(
        id: 'item-photo-1',
        senderId: 'user-a',
        isMe: true,
        kind: TimelineKind.chat,
        text: '今天的晚霞好好看',
        timestamp: ts,
        imageB64: '/9j/4AAQSkZJRgABAQ==',
      );
      expect(photoItem.hasImage, isTrue);
      expect(photoItem.hasSticker, isFalse);
      expect(photoItem.hasDeepLink, isFalse);

      final decodedPhoto = TimelineItem.fromJson(
        photoItem.toJson(),
        currentUserId: 'user-b',
      );
      expect(decodedPhoto.isMe, isFalse);
      expect(decodedPhoto.hasImage, isTrue);
      expect(decodedPhoto.imageB64, equals('/9j/4AAQSkZJRgABAQ=='));
      expect(decodedPhoto.text, equals('今天的晚霞好好看'));

      final stickerItem = TimelineItem(
        id: 'item-sticker-1',
        senderId: 'user-a',
        isMe: true,
        kind: TimelineKind.chat,
        text: '提醒你喝口水休息一下！',
        timestamp: ts,
        stickerId: 'drink_water',
      );
      expect(stickerItem.hasSticker, isTrue);
      final decodedSticker = TimelineItem.fromJson(
        stickerItem.toJson(),
        currentUserId: 'user-a',
      );
      expect(decodedSticker.isMe, isTrue);
      expect(decodedSticker.stickerId, equals('drink_water'));

      final reportItem = TimelineItem(
        id: 'item-report-1',
        senderId: 'user-b',
        isMe: false,
        kind: TimelineKind.autoReport,
        reportType: AutoReportType.arrivedPlace,
        text: 'Ta 到达了 家',
        timestamp: ts,
        linkedPlace: '家',
        linkedTabIndex: 2,
      );
      expect(reportItem.hasDeepLink, isTrue);
      final decodedReport = TimelineItem.fromJson(
        reportItem.toJson(),
        currentUserId: 'user-a',
      );
      expect(decodedReport.linkedPlace, equals('家'));
      expect(decodedReport.linkedTabIndex, equals(2));
      expect(decodedReport.reportType, equals(AutoReportType.arrivedPlace));
    });
  });

  group('PartnerLiveState & DailyPhoneReport v2.0', () {
    test('supports avatarKey, E2EE photo avatar, and clearAvatarImage', () {
      final state = PartnerLiveState(
        userId: 'u1',
        nickname: '小熊',
        avatarKey: 'avatar_shiba',
        avatarImageB64: 'AAAA',
        point: const GeoPoint(30.65, 104.06),
        speedKmh: 0,
        motionMode: MotionMode.still,
        batteryPct: 85,
        isCharging: false,
        networkKind: NetworkKind.wifi,
        wifiSsid: 'HomeNet',
        deviceModel: 'Pixel',
        inApp: true,
        isMockLocation: false,
        placeName: '家',
        updatedAt: DateTime(2026, 11, 29, 12, 0),
      );
      expect(state.hasAvatarPhoto, isTrue);

      final json = state.toJson(profileOnly: true, includeAvatarImage: true);
      expect(json['profile_only'], isTrue);
      expect(json['avatar_key'], equals('avatar_shiba'));
      expect(json['avatar_image_b64'], equals('AAAA'));

      final restored = PartnerLiveState.fromJson(json);
      expect(restored.avatarKey, equals('avatar_shiba'));
      expect(restored.avatarImageB64, equals('AAAA'));

      final cleared = state.copyWith(clearAvatarImage: true);
      expect(cleared.hasAvatarPhoto, isFalse);
      expect(cleared.avatarImageB64, isNull);
    });

    test('DailyPhoneReport.empty reports isEmpty and friendly unlock fallback',
        () {
      final empty = DailyPhoneReport.empty('2026-11-29');
      expect(empty.isEmpty, isTrue);
      expect(empty.formattedLastUnlockAgo, equals('暂无记录'));
      expect(empty.formattedScreenTime, equals('0时00分'));

      final nonEmpty = empty.copyWith(screenTimeMinutes: 125, unlockCount: 3);
      expect(nonEmpty.isEmpty, isFalse);
      expect(nonEmpty.formattedScreenTime, equals('2时05分'));
    });
  });
}
