import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../crypto/e2ee_service.dart';
import '../models/lv_models.dart';

/// Decrypted incoming event emitted by [SyncTransport] after GCM verification.
class DecryptedIncomingEvent {
  const DecryptedIncomingEvent({
    required this.id,
    required this.senderId,
    required this.category,
    required this.timestamp,
    required this.payload,
    required this.rawEnvelope,
  });

  final String id;
  final String senderId;
  final String category;
  final DateTime timestamp;
  final Map<String, dynamic> payload;
  final EncryptedEnvelope rawEnvelope;
}

/// Partner's public profile fetched from `profiles` table (non-sensitive metadata).
class PartnerPublicProfile {
  const PartnerPublicProfile({
    required this.userId,
    required this.nickname,
    required this.avatarEmoji,
    this.avatarKey = 'avatar_cat',
    this.deviceModel,
    this.lastHeartbeatAt,
  });

  final String userId;
  final String nickname;
  final String avatarEmoji;
  final String avatarKey;
  final String? deviceModel;
  final DateTime? lastHeartbeatAt;
}

/// Decrypted profile details synced strictly inside E2EE events (including
/// compressed real photo avatars <= 45KB that never touch plaintext columns).
class PartnerProfileSync {
  const PartnerProfileSync({
    this.nickname,
    this.avatarKey,
    this.avatarEmoji,
    this.avatarImageB64,
    this.avatarImageCleared = false,
    this.deviceModel,
    this.moodId,
    this.anniversaryDate,
  });

  final String? nickname;
  final String? avatarKey;
  final String? avatarEmoji;
  final String? avatarImageB64;
  final bool avatarImageCleared;
  final String? deviceModel;
  final String? moodId;
  final DateTime? anniversaryDate;
}

/// Historical data restored from the encrypted relay when launching the app.
class SyncHistoryBundle {
  const SyncHistoryBundle({
    this.partnerProfile,
    this.latestPartnerLocation,
    this.latestPartnerProfileSync,
    this.timeline = const [],
    this.dailyReports = const {},
    this.myDailyReports = const {},
    this.pendingEmergency,
  });

  final PartnerPublicProfile? partnerProfile;
  final PartnerLiveState? latestPartnerLocation;
  final PartnerProfileSync? latestPartnerProfileSync;
  final List<TimelineItem> timeline;

  /// Partner's last 7 days of encrypted daily snapshots (kept as `dailyReports`
  /// for backward compatibility).
  final Map<String, DailyPhoneReport> dailyReports;

  /// My own last 7 days of encrypted daily snapshots.
  final Map<String, DailyPhoneReport> myDailyReports;

  Map<String, DailyPhoneReport> get partnerDailyReports => dailyReports;

  final EmergencyAlert? pendingEmergency;
}

/// Pre-encrypted outbound event ready to upload or store safely in the local
/// zero-trust offline retry queue.
class PreparedEncryptedEvent {
  const PreparedEncryptedEvent({
    required this.wireCategory,
    required this.envelope,
  });

  final String wireCategory;
  final EncryptedEnvelope envelope;
}

/// Abstract zero-trust sync transport so LvLeMe can switch seamlessly between:
/// 1. Supabase free cloud / self-hosted Docker (`SupabaseE2eeSyncTransport`)
/// 2. Zero-config local E2EE demo loopback (`DemoE2eeSyncTransport`)
/// 3. Future Go / WebSocket self-hosted backends.
abstract class SyncTransport {
  bool get isDemoMode;
  bool get isRealtimeConnected;
  String get currentUserId;
  String get currentCoupleId;
  String get partnerUserId;
  String get safetyFingerprint;
  EncryptedEnvelope? get lastSentEnvelope;

  Stream<DecryptedIncomingEvent> get incomingEvents;
  Stream<bool> get partnerTypingStream;
  Stream<CoupleSession> get pairingCompletedStream;
  Stream<void> get liveLocationPingStream;
  Stream<bool> get realtimeConnectionStream;

  Future<void> initialize();

  Future<void> updateMyProfile({
    required String nickname,
    required String avatarEmoji,
    String? avatarKey,
    String? devicePlatform,
    String? deviceModel,
  });

  Future<String> createInviteCode();

  Future<CoupleSession> acceptInviteCode(String inviteCode);

  Future<SyncHistoryBundle> fetchHistoryAndSnapshots();

  /// Encrypts an event payload on-device without touching the network so it
  /// can be uploaded immediately or persisted safely as ciphertext in the
  /// offline outbox when connectivity drops.
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  });

  /// Uploads a previously encrypted event envelope to the relay.
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  });

  /// Encrypts a daily phone/footprint snapshot on-device without network I/O.
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  });

  /// Uploads a previously encrypted daily snapshot envelope to the relay.
  Future<void> uploadEncryptedDailySnapshot({
    required String dayKey,
    required EncryptedEnvelope envelope,
  });

  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  });

  Future<void> publishDailySnapshot({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  });

  /// Ensures the realtime subscription is active after network handoffs or
  /// background/Doze sleep. Returns true if connected.
  Future<bool> ensureRealtimeConnected();

  Future<void> sendTypingStatus(bool isTyping);

  Future<void> requestPartnerLiveLocation();

  Future<void> dissolveAndWipe();

  Future<void> dispose();
}

/// Real end-to-end encrypted local loopback transport used when no Supabase
/// credentials are configured yet.
class DemoE2eeSyncTransport implements SyncTransport {
  DemoE2eeSyncTransport({E2eeService? e2ee}) : _e2ee = e2ee ?? E2eeService();

  final E2eeService _e2ee;
  final Uuid _uuid = const Uuid();
  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController.broadcast();
  final StreamController<bool> _typingCtrl = StreamController.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController.broadcast();
  final StreamController<void> _pingCtrl = StreamController.broadcast();
  final StreamController<bool> _connCtrl = StreamController.broadcast();

  late IdentityKeyBundle _myIdentity;
  late IdentityKeyBundle _partnerIdentity;
  late SecretKey _coupleKey;

  String _fingerprint = '000-000';
  final String _coupleId = 'demo-couple-lvleme-001';
  EncryptedEnvelope? _lastSentEnvelope;

  @override
  bool get isDemoMode => true;

  @override
  bool get isRealtimeConnected => true;

  @override
  String get currentUserId => 'me_local';

  @override
  String get currentCoupleId => _coupleId;

  @override
  String get partnerUserId => 'partner_local';

  @override
  String get safetyFingerprint => _fingerprint;

  @override
  EncryptedEnvelope? get lastSentEnvelope => _lastSentEnvelope;

  @override
  Stream<DecryptedIncomingEvent> get incomingEvents => _eventCtrl.stream;

  @override
  Stream<bool> get partnerTypingStream => _typingCtrl.stream;

  @override
  Stream<CoupleSession> get pairingCompletedStream => _pairingCtrl.stream;

  @override
  Stream<void> get liveLocationPingStream => _pingCtrl.stream;

  @override
  Stream<bool> get realtimeConnectionStream => _connCtrl.stream;

  @override
  Future<void> initialize() async {
    _myIdentity = await _e2ee.generateIdentityKeyPair();
    _partnerIdentity = await _e2ee.generateIdentityKeyPair();
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: _myIdentity,
      remotePublicKeyB64: _partnerIdentity.publicKeyB64,
      coupleId: _coupleId,
    );
    _fingerprint = await _e2ee.computeSafetyFingerprint(
      publicKeyAB64: _myIdentity.publicKeyB64,
      publicKeyBB64: _partnerIdentity.publicKeyB64,
    );
  }

  @override
  Future<void> updateMyProfile({
    required String nickname,
    required String avatarEmoji,
    String? avatarKey,
    String? devicePlatform,
    String? deviceModel,
  }) async {}

  @override
  Future<String> createInviteCode() async {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    return List.generate(6, (_) => chars[rand.nextInt(chars.length)]).join();
  }

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    return CoupleSession(
      coupleId: _coupleId,
      myUserId: currentUserId,
      partnerUserId: partnerUserId,
      myNickname: '我',
      partnerNickname: 'Doris',
      status: PairingStatus.active,
      safetyFingerprint: _fingerprint,
      isDemoMode: true,
    );
  }

  @override
  Future<SyncHistoryBundle> fetchHistoryAndSnapshots() async =>
      const SyncHistoryBundle();

  @override
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final wireCategory =
        category == 'profile_sync' ? 'location_live' : category;
    final wirePayload = category == 'profile_sync'
        ? {...payload, 'profile_only': true}
        : payload;
    final aad = utf8.encode('$_coupleId:$wireCategory');
    final envelope = await _e2ee.encryptJson(
      payload: wirePayload,
      secretKey: _coupleKey,
      aad: aad,
    );
    _lastSentEnvelope = envelope;
    return PreparedEncryptedEvent(
      wireCategory: wireCategory,
      envelope: envelope,
    );
  }

  @override
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) async {
    _lastSentEnvelope = envelope;
  }

  @override
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final aad = utf8.encode('$_coupleId:snapshot:$dayKey');
    final envelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: aad,
    );
    _lastSentEnvelope = envelope;
    return envelope;
  }

  @override
  Future<void> uploadEncryptedDailySnapshot({
    required String dayKey,
    required EncryptedEnvelope envelope,
  }) async {
    _lastSentEnvelope = envelope;
  }

  @override
  Future<bool> ensureRealtimeConnected() async => true;

  @override
  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final aad = utf8.encode('$_coupleId:$category');
    final envelope = await _e2ee.encryptJson(
      payload: payload,
      secretKey: _coupleKey,
      aad: aad,
    );
    _lastSentEnvelope = envelope;

    if (category == 'chat') {
      final stickerId = payload['sticker_id'] as String?;
      final hasImage = (payload['image_b64'] as String?)?.isNotEmpty ?? false;
      final hasAudio = (payload['audio_b64'] as String?)?.isNotEmpty ?? false;
      final replyText = _demoReplyFor(
        stickerId: stickerId,
        hasImage: hasImage,
        hasAudio: hasAudio,
      );

      _typingCtrl.add(true);
      Future<void>.delayed(const Duration(milliseconds: 1100), () async {
        if (_eventCtrl.isClosed) return;
        _typingCtrl.add(false);
        await injectPartnerEncryptedEvent(
          category: 'chat',
          payload: {
            'id': _uuid.v4(),
            'sender_id': partnerUserId,
            'kind': TimelineKind.chat.name,
            'text': replyText,
            'ts': DateTime.now().toIso8601String(),
          },
        );
      });
    }
  }

  String _demoReplyFor({
    String? stickerId,
    required bool hasImage,
    required bool hasAudio,
  }) {
    if (hasAudio) {
      return '听完你的加密语音啦，声音好好听，忙完马上来找你～';
    }
    if (hasImage) {
      return '收到你的加密照片啦，清晰度超棒！';
    }
    return switch (stickerId) {
      'miss_you' => '我也超想你呀，忙完马上来找你！',
      'drink_water' => '好哒，立刻去倒一大杯温水喝～',
      'good_night' => '晚安好梦，记得盖好被子哦',
      'safe_home' => '放心啦，我到家了也会第一时间自动报备的',
      'hug' => '收到一个大大的抱抱，能量满格！',
      _ => '收到啦～刚刚密文同步已验证',
    };
  }

  /// Encrypts an event using Partner B's derived key and decrypts using User A's
  /// key so the full E2EE roundtrip is exercised end-to-end.
  Future<void> injectPartnerEncryptedEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final partnerKey = await _e2ee.deriveCoupleKey(
      localIdentity: _partnerIdentity,
      remotePublicKeyB64: _myIdentity.publicKeyB64,
      coupleId: _coupleId,
    );
    final aad = utf8.encode('$_coupleId:$category');
    final envelope = await _e2ee.encryptJson(
      payload: payload,
      secretKey: partnerKey,
      aad: aad,
    );
    _lastSentEnvelope = envelope;
    final decrypted = await _e2ee.decryptJson(
      envelope: envelope,
      secretKey: _coupleKey,
      aad: aad,
    );
    if (!_eventCtrl.isClosed) {
      _eventCtrl.add(
        DecryptedIncomingEvent(
          id: payload['id'] as String? ?? _uuid.v4(),
          senderId: partnerUserId,
          category: category,
          timestamp: DateTime.now(),
          payload: decrypted,
          rawEnvelope: envelope,
        ),
      );
    }
  }

  @override
  Future<void> publishDailySnapshot({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final aad = utf8.encode('$_coupleId:snapshot:$dayKey');
    _lastSentEnvelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: aad,
    );
  }

  @override
  Future<void> sendTypingStatus(bool isTyping) async {}

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> dissolveAndWipe() async {
    _lastSentEnvelope = null;
  }

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
  }
}

/// Real zero-trust Supabase Cloud / Self-Hosted sync transport.
///
/// Handles:
/// - Anonymous/Auth sign-in & X25519 public key registration
/// - Realtime pairing completion listener (when Partner B redeems Partner A's code)
/// - Full encrypted history & dual-partner 7-day daily snapshot restoration on launch
/// - Realtime Postgres Changes + Broadcast (typing & live location ping)
class SupabaseE2eeSyncTransport implements SyncTransport {
  SupabaseE2eeSyncTransport({
    required this.client,
    required this.localIdentity,
    E2eeService? e2ee,
  }) : _e2ee = e2ee ?? E2eeService();

  final SupabaseClient client;
  final IdentityKeyBundle localIdentity;
  final E2eeService _e2ee;

  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController.broadcast();
  final StreamController<bool> _typingCtrl = StreamController.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController.broadcast();
  final StreamController<void> _pingCtrl = StreamController.broadcast();
  final StreamController<bool> _connCtrl = StreamController.broadcast();

  RealtimeChannel? _channel;
  RealtimeChannel? _pendingCoupleChannel;
  Timer? _pendingPairPollTimer;
  SecretKey? _coupleKey;
  String _coupleId = '';
  String _partnerUserId = '';
  String _fingerprint = '';
  bool _realtimeConnected = false;
  bool _resubscribing = false;
  EncryptedEnvelope? _lastSentEnvelope;

  @override
  bool get isDemoMode => false;

  @override
  bool get isRealtimeConnected => _realtimeConnected;

  @override
  String get currentUserId => client.auth.currentUser?.id ?? '';

  @override
  String get currentCoupleId => _coupleId;

  @override
  String get partnerUserId => _partnerUserId;

  @override
  String get safetyFingerprint => _fingerprint;

  @override
  EncryptedEnvelope? get lastSentEnvelope => _lastSentEnvelope;

  @override
  Stream<DecryptedIncomingEvent> get incomingEvents => _eventCtrl.stream;

  @override
  Stream<bool> get partnerTypingStream => _typingCtrl.stream;

  @override
  Stream<CoupleSession> get pairingCompletedStream => _pairingCtrl.stream;

  @override
  Stream<void> get liveLocationPingStream => _pingCtrl.stream;

  @override
  Stream<bool> get realtimeConnectionStream => _connCtrl.stream;

  @override
  Future<void> initialize() async {
    if (client.auth.currentUser == null) {
      await client.auth.signInAnonymously();
    }
    final token = client.auth.currentSession?.accessToken;
    if (token != null) {
      await client.realtime.setAuth(token);
    }
    final uid = currentUserId;
    if (uid.isEmpty) return;

    await client.from('profiles').upsert({
      'id': uid,
      'public_key_x25519': localIdentity.publicKeyB64,
      'last_heartbeat_at': DateTime.now().toUtc().toIso8601String(),
    });

    final couples = await client
        .from('couples')
        .select()
        .or('user_a.eq.$uid,user_b.eq.$uid')
        .inFilter('status', ['active', 'paused'])
        .order('updated_at', ascending: false)
        .limit(1);

    if (couples.isNotEmpty) {
      await _bindActiveCouple(couples.first);
    }
  }

  @override
  Future<void> updateMyProfile({
    required String nickname,
    required String avatarEmoji,
    String? avatarKey,
    String? devicePlatform,
    String? deviceModel,
  }) async {
    final uid = currentUserId;
    if (uid.isEmpty) return;
    final resolvedKey = (avatarKey != null && kDefaultAvatarKeys.contains(avatarKey))
        ? avatarKey
        : inferAvatarKeyFromEmoji(avatarEmoji);
    // Only non-sensitive built-in avatar keys (`asset:avatar_*`) are written to
    // `profiles`; real user photos NEVER leave the E2EE encrypted envelope.
    await client.from('profiles').upsert({
      'id': uid,
      'nickname': nickname,
      'avatar_emoji': avatarEmoji,
      'avatar_url': 'asset:$resolvedKey',
      'public_key_x25519': localIdentity.publicKeyB64,
      'device_platform': ?devicePlatform,
      'device_model': ?deviceModel,
      'last_heartbeat_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> _bindActiveCouple(Map<String, dynamic> coupleRow) async {
    _coupleId = coupleRow['id'] as String;
    final uid = currentUserId;
    final partnerId = coupleRow['user_a'] == uid
        ? coupleRow['user_b'] as String?
        : coupleRow['user_a'] as String?;

    if (partnerId == null) return;
    _partnerUserId = partnerId;

    final partnerProfile = await client
        .from('profiles')
        .select('public_key_x25519')
        .eq('id', partnerId)
        .single();

    final remotePubB64 = partnerProfile['public_key_x25519'] as String;
    _coupleKey = await _e2ee.deriveCoupleKey(
      localIdentity: localIdentity,
      remotePublicKeyB64: remotePubB64,
      coupleId: _coupleId,
    );
    _fingerprint = await _e2ee.computeSafetyFingerprint(
      publicKeyAB64: localIdentity.publicKeyB64,
      publicKeyBB64: remotePubB64,
    );

    // Save fingerprint back to couple record if unset
    if ((coupleRow['key_fingerprint'] as String?)?.isEmpty ?? true) {
      try {
        await client
            .from('couples')
            .update({'key_fingerprint': _fingerprint}).eq('id', _coupleId);
      } catch (_) {}
    }

    _pendingPairPollTimer?.cancel();
    _pendingPairPollTimer = null;
    await _pendingCoupleChannel?.unsubscribe();
    _pendingCoupleChannel = null;
    await _subscribeRealtime();
  }

  Future<void> _subscribeRealtime() async {
    await _channel?.unsubscribe();
    final key = _coupleKey;
    if (_coupleId.isEmpty || key == null) return;

    final token = client.auth.currentSession?.accessToken;
    if (token != null) {
      await client.realtime.setAuth(token);
    }

    final subscribed = Completer<void>();
    _channel = client.channel('couple:$_coupleId')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'encrypted_events',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'couple_id',
          value: _coupleId,
        ),
        callback: (payload) async {
          final row = payload.newRecord;
          if (row['sender_id'] == currentUserId) return;
          try {
            final category = row['category'] as String;
            final envelope = EncryptedEnvelope.fromJson(row);
            final aad = utf8.encode('$_coupleId:$category');
            final decrypted = await _e2ee.decryptJson(
              envelope: envelope,
              secretKey: key,
              aad: aad,
            );
            _eventCtrl.add(
              DecryptedIncomingEvent(
                id: row['id'] as String,
                senderId: row['sender_id'] as String,
                category: category,
                timestamp: DateTime.parse(row['event_ts'] as String),
                payload: decrypted,
                rawEnvelope: envelope,
              ),
            );
          } catch (_) {
            // Tampered or invalid GCM MAC dropped silently.
          }
        },
      )
      ..onBroadcast(
        event: 'typing',
        callback: (payload) {
          if (payload['sender_id'] != currentUserId) {
            _typingCtrl.add(payload['is_typing'] == true);
          }
        },
      )
      ..onBroadcast(
        event: 'ping_live',
        callback: (payload) {
          if (payload['sender_id'] != currentUserId) {
            _pingCtrl.add(null);
          }
        },
      )
      ..subscribe((status, error) {
        if (status == RealtimeSubscribeStatus.subscribed) {
          _setRealtimeConnected(true);
          if (!subscribed.isCompleted) subscribed.complete();
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          _setRealtimeConnected(false);
          if (!subscribed.isCompleted) subscribed.complete();
        }
      });

    await subscribed.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
  }

  void _setRealtimeConnected(bool connected) {
    if (_realtimeConnected == connected) return;
    _realtimeConnected = connected;
    if (!_connCtrl.isClosed) {
      _connCtrl.add(connected);
    }
  }

  @override
  Future<bool> ensureRealtimeConnected() async {
    if (_coupleId.isEmpty || _coupleKey == null) return false;
    if (_realtimeConnected && _channel != null) return true;
    if (_resubscribing) return _realtimeConnected;
    _resubscribing = true;
    try {
      await _subscribeRealtime();
      return _realtimeConnected;
    } catch (_) {
      _setRealtimeConnected(false);
      return false;
    } finally {
      _resubscribing = false;
    }
  }

  Future<void> _completePendingPairing(Map<String, dynamic> updated) async {
    if (_coupleId.isNotEmpty) return;
    await _bindActiveCouple(updated);
    if (!_pairingCtrl.isClosed) {
      _pairingCtrl.add(
        CoupleSession(
          coupleId: _coupleId,
          myUserId: currentUserId,
          partnerUserId: _partnerUserId,
          myNickname: '我',
          partnerNickname: '另一半',
          status: PairingStatus.active,
          safetyFingerprint: _fingerprint,
          isDemoMode: false,
        ),
      );
    }
  }

  @override
  Future<String> createInviteCode() async {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    final code =
        List.generate(6, (_) => chars[rand.nextInt(chars.length)]).join();

    final inserted = await client
        .from('couples')
        .insert({
          'user_a': currentUserId,
          'invite_code': code,
          'invite_expires_at': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 15))
              .toIso8601String(),
          'status': 'pending',
        })
        .select()
        .single();

    final pendingId = inserted['id'] as String;
    _pendingPairPollTimer?.cancel();
    await _pendingCoupleChannel?.unsubscribe();

    final token = client.auth.currentSession?.accessToken;
    if (token != null) {
      await client.realtime.setAuth(token);
    }

    final subscribed = Completer<void>();
    _pendingCoupleChannel = client.channel('pair_wait:$pendingId')
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'couples',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: pendingId,
        ),
        callback: (payload) async {
          final updated = payload.newRecord;
          if (updated['status'] == 'active' && updated['user_b'] != null) {
            await _completePendingPairing(updated);
          }
        },
      )
      ..subscribe((status, error) {
        if (!subscribed.isCompleted &&
            (status == RealtimeSubscribeStatus.subscribed ||
                status == RealtimeSubscribeStatus.channelError ||
                status == RealtimeSubscribeStatus.timedOut)) {
          subscribed.complete();
        }
      });

    // Resilient fallback poll every 3s for mobile cellular networks
    _pendingPairPollTimer =
        Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (_coupleId.isNotEmpty) {
        timer.cancel();
        return;
      }
      try {
        final row = await client
            .from('couples')
            .select()
            .eq('id', pendingId)
            .single();
        if (row['status'] == 'active' && row['user_b'] != null) {
          timer.cancel();
          await _completePendingPairing(row);
        }
      } catch (_) {}
    });

    await subscribed.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    return code;
  }

  @override
  Future<CoupleSession> acceptInviteCode(String inviteCode) async {
    final row = await client.rpc(
      'accept_couple_invite',
      params: {'p_invite_code': inviteCode.trim().toUpperCase()},
    );
    final coupleMap = Map<String, dynamic>.from(row as Map);
    await _bindActiveCouple(coupleMap);
    return CoupleSession(
      coupleId: _coupleId,
      myUserId: currentUserId,
      partnerUserId: _partnerUserId,
      myNickname: '我',
      partnerNickname: '另一半',
      status: PairingStatus.active,
      safetyFingerprint: _fingerprint,
      isDemoMode: false,
    );
  }

  @override
  Future<SyncHistoryBundle> fetchHistoryAndSnapshots() async {
    final key = _coupleKey;
    if (key == null || _coupleId.isEmpty) {
      return const SyncHistoryBundle();
    }

    // 1. Fetch partner public profile metadata
    PartnerPublicProfile? partnerProfile;
    if (_partnerUserId.isNotEmpty) {
      try {
        final p = await client
            .from('profiles')
            .select(
              'id, nickname, avatar_emoji, avatar_url, device_model, last_heartbeat_at',
            )
            .eq('id', _partnerUserId)
            .single();
        final emoji = p['avatar_emoji'] as String? ?? '🥑';
        final avatarKey = parseAvatarKeyFromUrl(p['avatar_url'] as String?) ??
            inferAvatarKeyFromEmoji(emoji);
        partnerProfile = PartnerPublicProfile(
          userId: p['id'] as String,
          nickname: p['nickname'] as String? ?? '另一半',
          avatarEmoji: emoji,
          avatarKey: avatarKey,
          deviceModel: p['device_model'] as String?,
          lastHeartbeatAt: p['last_heartbeat_at'] != null
              ? DateTime.parse(p['last_heartbeat_at'] as String)
              : null,
        );
      } catch (_) {}
    }

    // 2. Fetch recent encrypted events (last 150 rows, newest first)
    PartnerLiveState? latestLoc;
    String? newestPartnerNickname;
    String? newestPartnerAvatarKey;
    String? newestPartnerEmoji;
    String? newestPartnerAvatarB64;
    String? newestPartnerDeviceModel;
    String? newestPartnerMoodId;
    DateTime? newestAnniversaryDate;
    bool avatarStateResolved = false;
    bool avatarExplicitlyCleared = false;

    final timeline = <TimelineItem>[];
    final seenTimelineIds = <String>{};
    EmergencyAlert? pendingEmergency;
    final ackedEmergencyIds = <String>{};

    final eventRows = await client
        .from('encrypted_events')
        .select()
        .eq('couple_id', _coupleId)
        .order('event_ts', ascending: false)
        .limit(150);

    for (final row in eventRows) {
      final category = row['category'] as String;
      final senderId = row['sender_id'] as String;
      try {
        final env = EncryptedEnvelope.fromJson(row);
        final aad = utf8.encode('$_coupleId:$category');
        final decrypted = await _e2ee.decryptJson(
          envelope: env,
          secretKey: key,
          aad: aad,
        );
        _lastSentEnvelope ??= env;

        if ((category == 'location_live' || category == 'profile_sync') &&
            senderId != currentUserId) {
          final isProfileOnly =
              category == 'profile_sync' || decrypted['profile_only'] == true;

          // Capture the newest encrypted profile/avatar/mood metadata from partner
          newestPartnerNickname ??= decrypted['nickname'] as String?;
          newestPartnerEmoji ??= decrypted['avatar_emoji'] as String?;
          newestPartnerDeviceModel ??= decrypted['device_model'] as String?;
          final rawKey = decrypted['avatar_key'] as String?;
          if (newestPartnerAvatarKey == null &&
              rawKey != null &&
              kDefaultAvatarKeys.contains(rawKey)) {
            newestPartnerAvatarKey = rawKey;
          }
          final rawMood = decrypted['mood_id'] as String?;
          if (newestPartnerMoodId == null &&
              rawMood != null &&
              kMoodIds.contains(rawMood)) {
            newestPartnerMoodId = rawMood;
          }
          final rawAnniv = decrypted['anniversary_date'] as String?;
          if (newestAnniversaryDate == null &&
              rawAnniv != null &&
              rawAnniv.isNotEmpty) {
            final parsedAnniv = DateTime.tryParse(rawAnniv);
            if (parsedAnniv != null) {
              newestAnniversaryDate = DateTime(
                parsedAnniv.year,
                parsedAnniv.month,
                parsedAnniv.day,
              );
            }
          }
          if (!avatarStateResolved) {
            if (decrypted['avatar_image_cleared'] == true) {
              avatarExplicitlyCleared = true;
              avatarStateResolved = true;
            } else {
              final rawImg = decrypted['avatar_image_b64'] as String?;
              if (rawImg != null && rawImg.isNotEmpty) {
                newestPartnerAvatarB64 = rawImg;
                avatarStateResolved = true;
              }
            }
          }

          if (!isProfileOnly && latestLoc == null) {
            latestLoc = PartnerLiveState.fromJson(decrypted);
          }
        } else if (category == 'chat' ||
            category == 'auto_report' ||
            category == 'sensitive' ||
            category == 'plugin_ext') {
          final item =
              TimelineItem.fromJson(decrypted, currentUserId: currentUserId);
          if (seenTimelineIds.add(item.id)) {
            timeline.add(item);
          }
        } else if (category == 'emergency_ack') {
          final id = decrypted['alert_id'] as String?;
          if (id != null) ackedEmergencyIds.add(id);
        } else if (category == 'emergency' &&
            senderId != currentUserId &&
            pendingEmergency == null) {
          final candidate =
              EmergencyAlert.fromJson(decrypted, isIncoming: true);
          if (!ackedEmergencyIds.contains(candidate.id) &&
              DateTime.now().difference(candidate.createdAt) <
                  const Duration(minutes: 10)) {
            pendingEmergency = candidate;
          }
        }
      } catch (_) {
        // Ignore undecryptable legacy/tampered rows.
      }
    }

    // Merge newest encrypted avatar photo / profile / mood fields onto latestLoc
    if (latestLoc != null) {
      latestLoc = latestLoc.copyWith(
        nickname: newestPartnerNickname ?? latestLoc.nickname,
        avatarEmoji: newestPartnerEmoji ?? latestLoc.avatarEmoji,
        avatarKey: newestPartnerAvatarKey ?? latestLoc.avatarKey,
        avatarImageB64: avatarExplicitlyCleared
            ? null
            : (newestPartnerAvatarB64 ?? latestLoc.avatarImageB64),
        clearAvatarImage: avatarExplicitlyCleared,
        moodId: newestPartnerMoodId ?? latestLoc.moodId,
      );
    }

    final hasProfileSync = newestPartnerNickname != null ||
        newestPartnerAvatarKey != null ||
        newestPartnerAvatarB64 != null ||
        newestPartnerMoodId != null ||
        newestAnniversaryDate != null ||
        avatarExplicitlyCleared;
    final profileSync = hasProfileSync
        ? PartnerProfileSync(
            nickname: newestPartnerNickname,
            avatarKey: newestPartnerAvatarKey,
            avatarEmoji: newestPartnerEmoji,
            avatarImageB64:
                avatarExplicitlyCleared ? null : newestPartnerAvatarB64,
            avatarImageCleared: avatarExplicitlyCleared,
            deviceModel: newestPartnerDeviceModel,
            moodId: newestPartnerMoodId,
            anniversaryDate: newestAnniversaryDate,
          )
        : null;

    timeline.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    // 3. Fetch last 7 days of BOTH partner's AND my own daily encrypted snapshots
    final partnerSnapshots = _partnerUserId.isNotEmpty
        ? await _fetchUserDailySnapshots(userId: _partnerUserId, key: key)
        : <String, DailyPhoneReport>{};
    final mySnapshots = currentUserId.isNotEmpty
        ? await _fetchUserDailySnapshots(userId: currentUserId, key: key)
        : <String, DailyPhoneReport>{};

    return SyncHistoryBundle(
      partnerProfile: partnerProfile,
      latestPartnerLocation: latestLoc,
      latestPartnerProfileSync: profileSync,
      timeline: timeline,
      dailyReports: partnerSnapshots,
      myDailyReports: mySnapshots,
      pendingEmergency: pendingEmergency,
    );
  }

  Future<Map<String, DailyPhoneReport>> _fetchUserDailySnapshots({
    required String userId,
    required SecretKey key,
  }) async {
    final snapshots = <String, DailyPhoneReport>{};
    try {
      final snapRows = await client
          .from('encrypted_daily_snapshots')
          .select()
          .eq('couple_id', _coupleId)
          .eq('user_id', userId)
          .order('day_key', ascending: false)
          .limit(7);
      for (final row in snapRows) {
        try {
          final dayKey = row['day_key'] as String;
          final env = EncryptedEnvelope.fromJson(row);
          final aad = utf8.encode('$_coupleId:snapshot:$dayKey');
          final decrypted = await _e2ee.decryptJson(
            envelope: env,
            secretKey: key,
            aad: aad,
          );
          snapshots[dayKey] = DailyPhoneReport.fromJson(decrypted);
        } catch (_) {
          // Skip malformed single-day row without discarding other days.
        }
      }
    } catch (_) {}
    return snapshots;
  }

  @override
  Future<PreparedEncryptedEvent?> encryptEventForOutbox({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final key = _coupleKey;
    if (key == null || _coupleId.isEmpty) return null;

    // Map `profile_sync` into allowed DB category `location_live` with
    // `profile_only: true` inside the encrypted payload so Postgres's category
    // CHECK constraint always accepts it while keeping photos strictly E2EE.
    final wireCategory =
        category == 'profile_sync' ? 'location_live' : category;
    final wirePayload = category == 'profile_sync'
        ? {...payload, 'profile_only': true}
        : payload;

    final aad = utf8.encode('$_coupleId:$wireCategory');
    final envelope = await _e2ee.encryptJson(
      payload: wirePayload,
      secretKey: key,
      aad: aad,
    );
    _lastSentEnvelope = envelope;
    return PreparedEncryptedEvent(
      wireCategory: wireCategory,
      envelope: envelope,
    );
  }

  @override
  Future<void> uploadEncryptedEvent({
    required String wireCategory,
    required EncryptedEnvelope envelope,
  }) async {
    if (_coupleId.isEmpty) return;
    _lastSentEnvelope = envelope;

    await client.from('encrypted_events').insert({
      'couple_id': _coupleId,
      'sender_id': currentUserId,
      'category': wireCategory,
      'ciphertext_b64': envelope.ciphertextB64,
      'nonce_b64': envelope.nonceB64,
      'mac_b64': envelope.macB64,
      'schema_ver': envelope.schemaVer,
    });
  }

  @override
  Future<void> publishEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final prepared = await encryptEventForOutbox(
      category: category,
      payload: payload,
    );
    if (prepared == null) return;
    await uploadEncryptedEvent(
      wireCategory: prepared.wireCategory,
      envelope: prepared.envelope,
    );
  }

  @override
  Future<EncryptedEnvelope?> encryptDailySnapshotForOutbox({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final key = _coupleKey;
    if (key == null || _coupleId.isEmpty) return null;

    final aad = utf8.encode('$_coupleId:snapshot:$dayKey');
    final envelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: key,
      aad: aad,
    );
    _lastSentEnvelope = envelope;
    return envelope;
  }

  @override
  Future<void> uploadEncryptedDailySnapshot({
    required String dayKey,
    required EncryptedEnvelope envelope,
  }) async {
    if (_coupleId.isEmpty) return;
    _lastSentEnvelope = envelope;

    await client.from('encrypted_daily_snapshots').upsert({
      'couple_id': _coupleId,
      'user_id': currentUserId,
      'day_key': dayKey,
      'ciphertext_b64': envelope.ciphertextB64,
      'nonce_b64': envelope.nonceB64,
      'mac_b64': envelope.macB64,
      'schema_ver': envelope.schemaVer,
    });
  }

  @override
  Future<void> publishDailySnapshot({
    required String dayKey,
    required Map<String, dynamic> reportJson,
  }) async {
    final envelope = await encryptDailySnapshotForOutbox(
      dayKey: dayKey,
      reportJson: reportJson,
    );
    if (envelope == null) return;
    await uploadEncryptedDailySnapshot(
      dayKey: dayKey,
      envelope: envelope,
    );
  }

  @override
  Future<void> sendTypingStatus(bool isTyping) async {
    await _channel?.sendBroadcastMessage(
      event: 'typing',
      payload: {'sender_id': currentUserId, 'is_typing': isTyping},
    );
  }

  @override
  Future<void> requestPartnerLiveLocation() async {
    await _channel?.sendBroadcastMessage(
      event: 'ping_live',
      payload: {'sender_id': currentUserId},
    );
  }

  @override
  Future<void> dissolveAndWipe() async {
    if (_coupleId.isNotEmpty) {
      await client.rpc(
        'dissolve_couple_and_wipe',
        params: {'p_couple_id': _coupleId},
      );
    }
    _pendingPairPollTimer?.cancel();
    await _channel?.unsubscribe();
    await _pendingCoupleChannel?.unsubscribe();
    _setRealtimeConnected(false);
    _coupleKey = null;
    _coupleId = '';
    _partnerUserId = '';
  }

  @override
  Future<void> dispose() async {
    _pendingPairPollTimer?.cancel();
    await _channel?.unsubscribe();
    await _pendingCoupleChannel?.unsubscribe();
    _realtimeConnected = false;
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
  }
}
