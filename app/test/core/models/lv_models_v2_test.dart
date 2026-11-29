import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';

void main() {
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
