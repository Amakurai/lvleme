import 'dart:convert';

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

    test('computes iOS 4-item permission totals using activityRecognition', () {
      // Typical fully-granted iOS device: phoneState & usageStats are false,
      // and activityRecognition (NOT batteryOptimizationIgnored) is the 4th item.
      const iosFull = PermissionHealthSnapshot(
        fineLocation: true,
        backgroundLocation: true,
        notifications: true,
        phoneState: false,
        usageStats: false,
        batteryOptimizationIgnored: false,
        activityRecognition: true,
      );

      // Android getters remain backward-compatible (3/6 here because battery opt is false)
      expect(iosFull.totalCount, equals(6));
      expect(iosFull.grantedCount, equals(3));
      expect(iosFull.isAllGranted, isFalse);

      // Android explicit methods match getters
      expect(iosFull.totalCountFor(isIos: false), equals(6));
      expect(iosFull.grantedCountFor(isIos: false), equals(3));
      expect(iosFull.isAllGrantedFor(isIos: false), isFalse);

      // iOS-aware methods count the 4 real iOS permissions including activityRecognition
      expect(iosFull.totalCountFor(isIos: true), equals(4));
      expect(iosFull.grantedCountFor(isIos: true), equals(4));
      expect(iosFull.completionRatioFor(isIos: true), equals(1.0));
      expect(iosFull.isAllGrantedFor(isIos: true), isTrue);

      // batteryOptimizationIgnored=true alone MUST NOT inflate iOS count when activityRecognition=false
      const iosMissingMotion = PermissionHealthSnapshot(
        fineLocation: true,
        backgroundLocation: true,
        notifications: true,
        batteryOptimizationIgnored: true,
        activityRecognition: false,
      );
      expect(iosMissingMotion.activityRecognition, isFalse);
      expect(iosMissingMotion.grantedCountFor(isIos: true), equals(3));
      expect(
        iosMissingMotion.completionRatioFor(isIos: true),
        closeTo(0.75, 1e-6),
      );
      expect(iosMissingMotion.isAllGrantedFor(isIos: true), isFalse);

      // fromMap / toMap / copyWith round-trip activityRecognition cleanly
      final parsed = PermissionHealthSnapshot.fromMap({
        'fineLocation': true,
        'backgroundLocation': true,
        'notifications': true,
        'activityRecognition': true,
      });
      expect(parsed.activityRecognition, isTrue);
      expect(parsed.toMap()['activityRecognition'], isTrue);
      expect(parsed.grantedCountFor(isIos: true), equals(4));
      expect(
        parsed.copyWith(activityRecognition: false).grantedCountFor(isIos: true),
        equals(3),
      );

      // Android-only fields do not inflate iOS count past 4
      const allPermissions = PermissionHealthSnapshot(
        fineLocation: true,
        backgroundLocation: true,
        notifications: true,
        phoneState: true,
        usageStats: true,
        batteryOptimizationIgnored: true,
        activityRecognition: true,
      );
      expect(allPermissions.grantedCountFor(isIos: true), equals(4));
      expect(allPermissions.completionRatioFor(isIos: true), equals(1.0));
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

    test(
        'AppConfig normalizes Supabase URLs, validates http(s), and blocks secret/service_role keys',
        () {
      expect(
        AppConfig.normalizeSupabaseUrl('  https://abc.supabase.co/rest/v1/ \n'),
        equals('https://abc.supabase.co'),
      );
      expect(
        AppConfig.normalizeSupabaseUrl('https://abc.supabase.co/REST/V1///'),
        equals('https://abc.supabase.co'),
      );
      expect(
        AppConfig.normalizeSupabaseUrl('https://abc.supabase.co/auth/v1'),
        equals('https://abc.supabase.co'),
      );
      expect(
        AppConfig.normalizeSupabaseUrl('https://abc.supabase.co/realtime/v1/'),
        equals('https://abc.supabase.co'),
      );
      expect(
        AppConfig.normalizeSupabaseUrl(
          ' https://selfhost.example.com:8443/supabase/rest/v1/ ',
        ),
        equals('https://selfhost.example.com:8443/supabase'),
      );
      expect(
        AppConfig.normalizeSupabaseUrl('https://abc.supabase.co\n/rest/v1'),
        equals('https://abc.supabase.co'),
      );
      expect(AppConfig.normalizeSupabaseUrl('   \n\t  '), isEmpty);

      expect(AppConfig.isValidHttpUrl('https://abc.supabase.co'), isTrue);
      expect(AppConfig.isValidHttpUrl('http://127.0.0.1:8000'), isTrue);
      expect(AppConfig.isValidHttpUrl(''), isFalse);
      expect(AppConfig.isValidHttpUrl('ftp://abc.supabase.co'), isFalse);
      expect(AppConfig.isValidHttpUrl('https://'), isFalse);
      expect(AppConfig.isValidHttpUrl('https:///rest/v1'), isFalse);
      expect(AppConfig.isValidHttpUrl('http:abc.supabase.co'), isFalse);
      expect(AppConfig.isValidHttpUrl('https://bad host.co'), isFalse);

      // Forbidden admin keys: sb_secret_* and service_role JWTs
      expect(AppConfig.isForbiddenSecretKey('sb_secret_123456'), isTrue);
      expect(AppConfig.isForbiddenSecretKey('  SB_SECRET_\n98765  '), isTrue);

      String makeJwt(Map<String, dynamic> payload) {
        final header = base64Url
            .encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'))
            .replaceAll('=', '');
        final body = base64Url
            .encode(utf8.encode(jsonEncode(payload)))
            .replaceAll('=', '');
        return '$header.$body.signature';
      }

      final serviceRoleJwt = makeJwt({
        'iss': 'supabase',
        'ref': 'demo',
        'role': 'service_role',
      });
      final anonJwt = makeJwt({
        'iss': 'supabase',
        'ref': 'demo',
        'role': 'anon',
      });

      expect(AppConfig.isForbiddenSecretKey(serviceRoleJwt), isTrue);
      expect(
        AppConfig.isForbiddenSecretKey('  $serviceRoleJwt\n  '),
        isTrue,
      );
      expect(AppConfig.isForbiddenSecretKey(anonJwt), isFalse);
      expect(AppConfig.isForbiddenSecretKey('sb_publishable_demo_key'), isFalse);
      expect(AppConfig.isForbiddenSecretKey(''), isFalse);
      expect(AppConfig.isForbiddenSecretKey('not.valid.jwt'), isFalse);
    });

    test('CoupleSession.hasPartner turns false when Demo session is unpaired',
        () {
      const demoActive = CoupleSession(
        coupleId: 'demo-1',
        myUserId: 'me',
        partnerUserId: 'partner',
        myNickname: '我',
        partnerNickname: 'Doris',
        status: PairingStatus.active,
        safetyFingerprint: '123-456',
        isDemoMode: true,
      );
      expect(demoActive.hasPartner, isTrue);
      expect(
        demoActive.copyWith(status: PairingStatus.paused).hasPartner,
        isTrue,
      );
      expect(
        demoActive.copyWith(status: PairingStatus.unpaired).hasPartner,
        isFalse,
      );

      const cloudPaired = CoupleSession(
        coupleId: 'cloud-1',
        myUserId: 'me',
        partnerUserId: 'partner',
        myNickname: '我',
        partnerNickname: '另一半',
        status: PairingStatus.active,
        safetyFingerprint: '123-456',
        isDemoMode: false,
      );
      expect(cloudPaired.hasPartner, isTrue);
      expect(
        cloudPaired.copyWith(status: PairingStatus.unpaired).hasPartner,
        isFalse,
      );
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

    test(
        'MediaBridge.compressImageToJpeg handles mock mode, native channel args, and MissingPluginException',
        () async {
      // 1. Mock/test mode (enablePlatformChannels: false)
      final mockBridge = MediaBridge(enablePlatformChannels: false);
      addTearDown(mockBridge.dispose);

      expect(await mockBridge.compressImageToJpeg(Uint8List(0)), isNull);

      final smallBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      final mockSmall = await mockBridge.compressImageToJpeg(
        smallBytes,
        maxBytes: 1024,
      );
      expect(mockSmall, equals(smallBytes));

      final oversizedBytes = Uint8List(512);
      final mockTrimmed = await mockBridge.compressImageToJpeg(
        oversizedBytes,
        maxBytes: 128,
      );
      expect(mockTrimmed, isNotNull);
      expect(mockTrimmed!.length, equals(128));

      // 2. Real platform channel: MissingPluginException returns null safely
      final realBridge = MediaBridge(enablePlatformChannels: true);
      expect(
        await realBridge.compressImageToJpeg(smallBytes),
        isNull,
      );

      // 3. Real platform channel: forwards expected contract arguments
      MethodCall? capturedCall;
      final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
        capturedCall = call;
        if (call.method == 'compressImage') {
          return fakeJpeg;
        }
        return null;
      });

      final compressed = await realBridge.compressImageToJpeg(
        smallBytes,
        maxDimension: 1280,
        initialQuality: 78,
        maxBytes: 155 * 1024,
      );
      expect(compressed, equals(fakeJpeg));
      expect(capturedCall?.method, equals('compressImage'));
      final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
      expect(args['bytes'], equals(smallBytes));
      expect(args['max_dimension'], equals(1280));
      expect(args['quality'], equals(78));
      expect(args['max_bytes'], equals(155 * 1024));

      // 4. PlatformException returns null safely without throwing
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
        throw PlatformException(code: 'DECODE_ERROR', message: 'corrupt');
      });
      expect(await realBridge.compressImageToJpeg(smallBytes), isNull);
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

      // Even when unlockCount > 0, epoch-0 lastUnlockAt MUST display '暂无记录'
      // instead of "~20788天前".
      final nonEmpty = empty.copyWith(screenTimeMinutes: 125, unlockCount: 3);
      expect(nonEmpty.isEmpty, isFalse);
      expect(nonEmpty.formattedScreenTime, equals('2时05分'));
      expect(nonEmpty.formattedLastUnlockAgo, equals('暂无记录'));

      final withRecentUnlock = nonEmpty.copyWith(
        lastUnlockAt: DateTime.now().subtract(const Duration(minutes: 10)),
      );
      expect(withRecentUnlock.formattedLastUnlockAgo, equals('10分钟前'));
    });
  });
}
