import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/geo/stay_clusterer.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/sync/sync_transport.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Optional live cloud E2EE + RLS integration test.
///
/// Skipped automatically unless both `--dart-define=SUPABASE_URL=...` and
/// `--dart-define=SUPABASE_ANON_KEY=...` are provided.
void main() {
  const url = String.fromEnvironment('SUPABASE_URL');
  const key = String.fromEnvironment('SUPABASE_ANON_KEY');
  final canRunLive = url.isNotEmpty && key.isNotEmpty;

  test(
    'Live Supabase E2EE two-user pairing, encrypted sync, RLS isolation, and wipe',
    () async {
      final e2ee = E2eeService();
      final clientA = SupabaseClient(url, key);
      final clientB = SupabaseClient(url, key);
      final clientEve = SupabaseClient(url, key);

      final idA = await e2ee.generateIdentityKeyPair();
      final idB = await e2ee.generateIdentityKeyPair();

      final transportA = SupabaseE2eeSyncTransport(
        client: clientA,
        localIdentity: idA,
        e2ee: e2ee,
      );
      final transportB = SupabaseE2eeSyncTransport(
        client: clientB,
        localIdentity: idB,
        e2ee: e2ee,
      );

      try {
        // 1. Anonymous auth + X25519 public key registration on live cloud
        await transportA.initialize();
        await transportB.initialize();
        await clientEve.auth.signInAnonymously();

        expect(transportA.currentUserId, isNotEmpty);
        expect(transportB.currentUserId, isNotEmpty);
        expect(transportA.currentUserId, isNot(equals(transportB.currentUserId)));

        await transportA.updateMyProfile(
          nickname: '小熊A',
          avatarEmoji: '🐻',
          devicePlatform: 'android',
          deviceModel: 'LiveTest-A',
        );
        await transportB.updateMyProfile(
          nickname: '牛油果B',
          avatarEmoji: '🥑',
          devicePlatform: 'android',
          deviceModel: 'LiveTest-B',
        );

        // 2. User A creates invite code & listens for Realtime completion
        final pairingCompletedFuture = transportA.pairingCompletedStream.first
            .timeout(const Duration(seconds: 20));
        final inviteCode = await transportA.createInviteCode();
        expect(inviteCode.length, equals(6));

        // 3. User B redeems invite code via atomic RPC `accept_couple_invite`
        final sessionB = await transportB.acceptInviteCode(inviteCode);
        expect(sessionB.coupleId, isNotEmpty);
        expect(sessionB.status, equals(PairingStatus.active));

        // 4. User A automatically receives Realtime pairing event & derives matching fingerprint
        final sessionA = await pairingCompletedFuture;
        expect(sessionA.coupleId, equals(sessionB.coupleId));
        expect(sessionA.safetyFingerprint, equals(sessionB.safetyFingerprint));

        // 5. User A sends E2EE location, chat, and daily snapshot
        const secretPlace = '绝密测试地点_武侯祠大街88号';
        const secretChat = '端到端加密联机测试通过💚';

        final realtimeIncoming = transportB.incomingEvents
            .firstWhere((e) => e.category == 'chat')
            .timeout(const Duration(seconds: 15));

        await transportA.publishEvent(
          category: 'location_live',
          payload: PartnerLiveState(
            userId: transportA.currentUserId,
            nickname: '小熊A',
            avatarEmoji: '🐻',
            point: const GeoPoint(30.6462, 104.0485),
            speedKmh: 4.2,
            motionMode: MotionMode.walking,
            batteryPct: 88,
            isCharging: false,
            networkKind: NetworkKind.wifi,
            wifiSsid: 'SecretWifi_999',
            deviceModel: 'LiveTest-A',
            inApp: true,
            isMockLocation: false,
            placeName: secretPlace,
            updatedAt: DateTime.now(),
          ).toJson(),
        );

        await transportA.publishEvent(
          category: 'chat',
          payload: TimelineItem(
            id: 'live-chat-1',
            senderId: transportA.currentUserId,
            isMe: true,
            kind: TimelineKind.chat,
            text: secretChat,
            timestamp: DateTime.now(),
          ).toJson(),
        );

        await transportA.publishDailySnapshot(
          dayKey: '2026-11-29',
          reportJson: DailyPhoneReport(
            dayKey: '2026-11-29',
            screenTimeMinutes: 195,
            unlockCount: 12,
            lastUnlockAt: DateTime.now(),
            appOpenCount: 15,
            sensitiveCount: 0,
            sensitiveEvents: const [],
            networkIntervals: const [],
            appUsages: const [],
            trackPoints: [
              TrackPoint(
                point: const GeoPoint(30.6462, 104.0485),
                timestamp: DateTime.now(),
                placeName: secretPlace,
              ),
            ],
          ).toJson(),
        );

        // 6. Verify Realtime decrypted delivery to User B
        final receivedChat = await realtimeIncoming;
        expect(receivedChat.payload['text'], equals(secretChat));

        // 7. Verify raw database rows contain ZERO plaintext
        final rawRows = await clientA
            .from('encrypted_events')
            .select('ciphertext_b64, nonce_b64, mac_b64')
            .eq('couple_id', sessionA.coupleId);
        expect(rawRows.length, greaterThanOrEqualTo(2));
        for (final row in rawRows) {
          final ct = row['ciphertext_b64'] as String;
          expect(ct.contains(secretPlace), isFalse);
          expect(ct.contains(secretChat), isFalse);
          expect(ct.contains('SecretWifi_999'), isFalse);
        }

        // 8. Verify RLS Security: third-party Eve sees ZERO rows
        final eveEvents = await clientEve
            .from('encrypted_events')
            .select()
            .eq('couple_id', sessionA.coupleId);
        final eveCouples = await clientEve
            .from('couples')
            .select()
            .eq('id', sessionA.coupleId);
        final eveSnaps = await clientEve
            .from('encrypted_daily_snapshots')
            .select()
            .eq('couple_id', sessionA.coupleId);
        expect(eveEvents, isEmpty);
        expect(eveCouples, isEmpty);
        expect(eveSnaps, isEmpty);

        // 9. Verify full history & daily snapshot restoration for User B
        final restored = await transportB.fetchHistoryAndSnapshots();
        expect(restored.partnerProfile?.nickname, equals('小熊A'));
        expect(restored.latestPartnerLocation?.placeName, equals(secretPlace));
        expect(
          restored.timeline.any((t) => t.text == secretChat),
          isTrue,
        );
        expect(
          restored.dailyReports['2026-11-29']?.screenTimeMinutes,
          equals(195),
        );

        // 10. Dissolve & wipe test data so production DB stays spotless
        await transportA.dissolveAndWipe();
        final remaining = await clientA
            .from('encrypted_events')
            .select()
            .eq('couple_id', sessionA.coupleId);
        expect(remaining, isEmpty);
      } finally {
        await transportA.dispose();
        await transportB.dispose();
        await clientA.dispose();
        await clientB.dispose();
        await clientEve.dispose();
      }
    },
    skip: !canRunLive
        ? 'Skipped without --dart-define=SUPABASE_URL & SUPABASE_ANON_KEY'
        : false,
  );
}
