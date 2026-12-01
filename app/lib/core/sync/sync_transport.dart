import 'dart:async';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../crypto/e2ee_service.dart';
import '../models/lv_models.dart';
import '../storage/secure_key_store.dart';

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

/// Cloud pairing lifecycle status emitted by [SyncTransportSecurityAndLifecycle.coupleStatusStream].
enum CoupleLifecycleStatus { active, paused, dissolved }

/// Real-time or locally triggered couple lifecycle transition event.
class CoupleStatusChange {
  const CoupleStatusChange({
    required this.coupleId,
    required this.status,
    this.pausedBy,
    this.pausedUntil,
    this.updatedAt,
  });

  final String coupleId;
  final CoupleLifecycleStatus status;
  final String? pausedBy;
  final DateTime? pausedUntil;
  final DateTime? updatedAt;
}

/// High-severity E2EE trust warning (e.g. unexpected partner X25519 key change).
class SyncSecurityWarning {
  const SyncSecurityWarning({
    required this.code,
    required this.message,
    required this.coupleId,
    this.previousPublicKeyB64,
    this.observedPublicKeyB64,
    required this.detectedAt,
  });

  final String code;
  final String message;
  final String coupleId;
  final String? previousPublicKeyB64;
  final String? observedPublicKeyB64;
  final DateTime detectedAt;

  @override
  String toString() => message;
}

/// High-level category for Supabase cloud bootstrap / configuration failures.
enum CloudBootstrapErrorKind {
  /// Anonymous sign-in provider is disabled in Supabase Auth settings.
  anonymousSignInDisabled,

  /// Invalid, revoked, malformed, or unauthorized API key (HTTP 401).
  invalidApiKey,

  /// Required LvLeMe tables / RPCs from 0001–0003 SQL migrations are missing.
  schemaNotInitialized,

  /// Network, DNS, TLS, timeout, or invalid/unreachable host error.
  networkUnreachable,

  /// Unclassified bootstrap failure.
  unknown,
}

/// Structured diagnostic describing why cloud sync bootstrap failed.
class CloudBootstrapDiagnostic {
  const CloudBootstrapDiagnostic({
    required this.kind,
    required this.message,
    this.technicalDetail,
  });

  final CloudBootstrapErrorKind kind;

  /// Friendly, actionable Chinese diagnostic copy suitable for UI banners/dialogs.
  final String message;

  /// Optional raw technical error string for debugging / diagnostics.
  final String? technicalDetail;

  @override
  String toString() => message;
}

/// Structured exception carrying a classified [CloudBootstrapDiagnostic].
class CloudBootstrapException implements Exception {
  const CloudBootstrapException(this.diagnostic, {this.cause});

  final CloudBootstrapDiagnostic diagnostic;
  final Object? cause;

  CloudBootstrapErrorKind get kind => diagnostic.kind;
  String get message => diagnostic.message;

  @override
  String toString() => diagnostic.message;
}

/// Classifies a Supabase cloud connection / bootstrap error into a structured
/// [CloudBootstrapDiagnostic] with actionable Chinese guidance.
CloudBootstrapDiagnostic diagnoseCloudBootstrapError(Object error) {
  if (error is CloudBootstrapException) {
    return error.diagnostic;
  }

  final rawText = error.toString();
  final lower = rawText.toLowerCase();

  // 1. GoTrue / Supabase Auth errors (anonymous login disabled, 401, retryable network)
  if (error is AuthException) {
    final code = (error.code ?? '').trim().toLowerCase();
    final msg = error.message.toLowerCase();
    final status = (error.statusCode ?? '').trim();

    if (code == 'anonymous_provider_disabled' ||
        msg.contains('anonymous sign-ins are disabled') ||
        msg.contains('anonymous_provider_disabled') ||
        (msg.contains('anonymous') && msg.contains('disabled'))) {
      return CloudBootstrapDiagnostic(
        kind: CloudBootstrapErrorKind.anonymousSignInDisabled,
        message:
            '匿名登录未开启：请前往 Supabase 后台 Authentication → Providers 开启 Anonymous Sign-Ins 后重试。',
        technicalDetail: rawText,
      );
    }

    if (status == '401' ||
        code == 'invalid_credentials' ||
        msg.contains('invalid api key') ||
        msg.contains('no api key found') ||
        msg.contains('invalid jwt') ||
        msg.contains('apikey')) {
      return CloudBootstrapDiagnostic(
        kind: CloudBootstrapErrorKind.invalidApiKey,
        message:
            'API Key 无效（401）：请核对填写的是项目 Publishable / Anon Public Key（切勿填写 Secret Key），且未漏字或多粘字符。',
        technicalDetail: rawText,
      );
    }

    if (error is AuthRetryableFetchException ||
        status == '502' ||
        status == '503' ||
        status == '504') {
      return CloudBootstrapDiagnostic(
        kind: CloudBootstrapErrorKind.networkUnreachable,
        message:
            '网络或云端地址不可达：请检查 Project URL 是否正确、网络连接是否通畅，或自托管服务是否已启动。',
        technicalDetail: rawText,
      );
    }
  }

  // 2. PostgREST / PostgreSQL errors (missing 0001–0003 schema or 401 JWT/key)
  if (error is PostgrestException) {
    final code = (error.code ?? '').trim().toUpperCase();
    final msg = error.message.toLowerCase();

    if (code == '42P01' ||
        code == 'PGRST205' ||
        code == 'PGRST202' ||
        code == '42883' ||
        code == '42703' ||
        code == 'PGRST204' ||
        msg.contains('does not exist') ||
        msg.contains('could not find the table') ||
        msg.contains('could not find the function') ||
        msg.contains('schema cache')) {
      return CloudBootstrapDiagnostic(
        kind: CloudBootstrapErrorKind.schemaNotInitialized,
        message:
            '云端数据库尚未执行建表迁移：请在 Supabase SQL Editor 按顺序执行 0001 → 0002 → 0003 SQL 脚本后重试。',
        technicalDetail: rawText,
      );
    }

    if (code == '401' ||
        code == 'PGRST301' ||
        code == 'PGRST302' ||
        msg.contains('invalid api key') ||
        msg.contains('no api key found') ||
        msg.contains('jwt') ||
        msg.contains('unauthorized')) {
      return CloudBootstrapDiagnostic(
        kind: CloudBootstrapErrorKind.invalidApiKey,
        message:
            'API Key 无效（401）：请核对填写的是项目 Publishable / Anon Public Key（切勿填写 Secret Key），且未漏字或多粘字符。',
        technicalDetail: rawText,
      );
    }
  }

  // 3. Fallback heuristics for wrapped / platform / HTTP client exceptions
  if (lower.contains('anonymous_provider_disabled') ||
      lower.contains('anonymous sign-ins are disabled') ||
      (lower.contains('anonymous') && lower.contains('disabled'))) {
    return CloudBootstrapDiagnostic(
      kind: CloudBootstrapErrorKind.anonymousSignInDisabled,
      message:
          '匿名登录未开启：请前往 Supabase 后台 Authentication → Providers 开启 Anonymous Sign-Ins 后重试。',
      technicalDetail: rawText,
    );
  }

  if (lower.contains('42p01') ||
      lower.contains('pgrst205') ||
      lower.contains('pgrst202') ||
      lower.contains('could not find the table') ||
      (lower.contains('relation') && lower.contains('does not exist')) ||
      (lower.contains('schema cache') &&
          (lower.contains('profiles') ||
              lower.contains('couples') ||
              lower.contains('encrypted_')))) {
    return CloudBootstrapDiagnostic(
      kind: CloudBootstrapErrorKind.schemaNotInitialized,
      message:
          '云端数据库尚未执行建表迁移：请在 Supabase SQL Editor 按顺序执行 0001 → 0002 → 0003 SQL 脚本后重试。',
      technicalDetail: rawText,
    );
  }

  if (lower.contains('invalid api key') ||
      lower.contains('no api key found') ||
      lower.contains('pgrst301') ||
      lower.contains('jwt malformed') ||
      lower.contains('invalid jwt') ||
      lower.contains('statuscode: 401') ||
      lower.contains('status code 401') ||
      lower.contains('http 401') ||
      lower.contains('401 unauthorized')) {
    return CloudBootstrapDiagnostic(
      kind: CloudBootstrapErrorKind.invalidApiKey,
      message:
          'API Key 无效（401）：请核对填写的是项目 Publishable / Anon Public Key（切勿填写 Secret Key），且未漏字或多粘字符。',
      technicalDetail: rawText,
    );
  }

  if (error is TimeoutException ||
      lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('connection timed out') ||
      lower.contains('network is unreachable') ||
      lower.contains('no route to host') ||
      lower.contains('clientexception') ||
      lower.contains('handshakeexception') ||
      lower.contains('tlsexception') ||
      lower.contains('certificate_verify_failed') ||
      lower.contains('timed out') ||
      lower.contains('no host specified') ||
      lower.contains('unsupported scheme')) {
    return CloudBootstrapDiagnostic(
      kind: CloudBootstrapErrorKind.networkUnreachable,
      message:
          '网络或云端地址不可达：请检查 Project URL 是否正确、网络连接是否通畅，或自托管服务是否已启动。',
      technicalDetail: rawText,
    );
  }

  return CloudBootstrapDiagnostic(
    kind: CloudBootstrapErrorKind.unknown,
    message: '云端连接失败：请检查 Project URL、API Key 及 Supabase 后台配置后重试。',
    technicalDetail: rawText,
  );
}

/// Returns a concise, user-friendly Chinese diagnostic message for a Supabase
/// cloud bootstrap / configuration failure.
String classifyCloudBootstrapError(Object error) =>
    diagnoseCloudBootstrapError(error).message;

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

/// Extended lifecycle & TOFU security contract implemented by
/// [DemoE2eeSyncTransport] and [SupabaseE2eeSyncTransport].
abstract class SyncTransportSecurityAndLifecycle implements SyncTransport {
  /// 60-digit (12 x 5) high-entropy safety verification code (~199.3 bits).
  String get extendedSafetyFingerprint;

  /// True when the remote partner's X25519 public key or fingerprint conflicts
  /// with the locally pinned TOFU record.
  bool get hasPartnerKeyMismatch;

  /// Emits cloud couple lifecycle transitions (`active` / `paused` / `dissolved`).
  Stream<CoupleStatusChange> get coupleStatusStream;

  /// Emits high-severity E2EE trust warnings (e.g. partner key substitution).
  Stream<SyncSecurityWarning> get securityWarningStream;

  /// Transitions the active pairing between `paused` and `active`.
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  });
}

/// Default interface surface exposing v2 lifecycle & security members on every
/// [SyncTransport] while keeping legacy `implements SyncTransport` mocks
/// 100% source-compatible.
extension SyncTransportSecurityAndLifecycleX on SyncTransport {
  String get extendedSafetyFingerprint {
    final self = this;
    if (self is SyncTransportSecurityAndLifecycle) {
      final SyncTransportSecurityAndLifecycle target = self;
      return target.extendedSafetyFingerprint;
    }
    return '';
  }

  bool get hasPartnerKeyMismatch {
    final self = this;
    if (self is SyncTransportSecurityAndLifecycle) {
      final SyncTransportSecurityAndLifecycle target = self;
      return target.hasPartnerKeyMismatch;
    }
    return false;
  }

  Stream<CoupleStatusChange> get coupleStatusStream {
    final self = this;
    if (self is SyncTransportSecurityAndLifecycle) {
      final SyncTransportSecurityAndLifecycle target = self;
      return target.coupleStatusStream;
    }
    return const Stream<CoupleStatusChange>.empty();
  }

  Stream<SyncSecurityWarning> get securityWarningStream {
    final self = this;
    if (self is SyncTransportSecurityAndLifecycle) {
      final SyncTransportSecurityAndLifecycle target = self;
      return target.securityWarningStream;
    }
    return const Stream<SyncSecurityWarning>.empty();
  }

  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {
    final self = this;
    if (self is SyncTransportSecurityAndLifecycle) {
      final SyncTransportSecurityAndLifecycle target = self;
      await target.setCouplePaused(paused: paused, pausedUntil: pausedUntil);
    }
  }
}

/// Real end-to-end encrypted local loopback transport used when no Supabase
/// credentials are configured yet.
class DemoE2eeSyncTransport
    implements SyncTransport, SyncTransportSecurityAndLifecycle {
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
  final StreamController<CoupleStatusChange> _coupleStatusCtrl =
      StreamController.broadcast();
  final StreamController<SyncSecurityWarning> _securityWarningCtrl =
      StreamController.broadcast();

  late IdentityKeyBundle _myIdentity;
  late IdentityKeyBundle _partnerIdentity;
  late SecretKey _coupleKey;

  String _fingerprint = '000-000';
  String _extendedFingerprint = '';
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
  String get extendedSafetyFingerprint => _extendedFingerprint;

  @override
  bool get hasPartnerKeyMismatch => false;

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
  Stream<CoupleStatusChange> get coupleStatusStream => _coupleStatusCtrl.stream;

  @override
  Stream<SyncSecurityWarning> get securityWarningStream =>
      _securityWarningCtrl.stream;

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
    _extendedFingerprint = await _e2ee.computeExtendedSafetyCode(
      publicKeyAB64: _myIdentity.publicKeyB64,
      publicKeyBB64: _partnerIdentity.publicKeyB64,
      coupleId: _coupleId,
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
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {
    if (_coupleStatusCtrl.isClosed) return;
    _coupleStatusCtrl.add(
      CoupleStatusChange(
        coupleId: _coupleId,
        status: paused
            ? CoupleLifecycleStatus.paused
            : CoupleLifecycleStatus.active,
        pausedBy: paused ? currentUserId : null,
        pausedUntil: paused ? pausedUntil : null,
        updatedAt: DateTime.now(),
      ),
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
    final wirePayload = category == 'profile_sync'
        ? {...payload, 'profile_only': true}
        : payload;
    final aad = _e2ee.buildEventAad(
      _coupleId,
      category,
      currentUserId,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: wirePayload,
      secretKey: _coupleKey,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    _lastSentEnvelope = envelope;
    return PreparedEncryptedEvent(
      wireCategory: category,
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
    final aad = _e2ee.buildSnapshotAad(
      _coupleId,
      currentUserId,
      dayKey,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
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
    final aad = _e2ee.buildEventAad(
      _coupleId,
      category,
      currentUserId,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: payload,
      secretKey: _coupleKey,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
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

      if (!_typingCtrl.isClosed) {
        _typingCtrl.add(true);
      }
      Future<void>.delayed(const Duration(milliseconds: 1100), () async {
        if (_eventCtrl.isClosed) return;
        if (!_typingCtrl.isClosed) {
          _typingCtrl.add(false);
        }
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
  /// key so the full E2EE v2 roundtrip is exercised end-to-end.
  Future<void> injectPartnerEncryptedEvent({
    required String category,
    required Map<String, dynamic> payload,
  }) async {
    final partnerKey = await _e2ee.deriveCoupleKey(
      localIdentity: _partnerIdentity,
      remotePublicKeyB64: _myIdentity.publicKeyB64,
      coupleId: _coupleId,
    );
    final aad = _e2ee.buildEventAad(
      _coupleId,
      category,
      partnerUserId,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: payload,
      secretKey: partnerKey,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    _lastSentEnvelope = envelope;
    final decrypted = await _e2ee.decryptEventJson(
      envelope: envelope,
      secretKey: _coupleKey,
      coupleId: _coupleId,
      category: category,
      senderId: partnerUserId,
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
    final aad = _e2ee.buildSnapshotAad(
      _coupleId,
      currentUserId,
      dayKey,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    _lastSentEnvelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: _coupleKey,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
    );
  }

  @override
  Future<void> sendTypingStatus(bool isTyping) async {}

  @override
  Future<void> requestPartnerLiveLocation() async {}

  @override
  Future<void> dissolveAndWipe() async {
    _lastSentEnvelope = null;
    if (!_coupleStatusCtrl.isClosed) {
      _coupleStatusCtrl.add(
        CoupleStatusChange(
          coupleId: _coupleId,
          status: CoupleLifecycleStatus.dissolved,
          updatedAt: DateTime.now(),
        ),
      );
    }
  }

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
    await _coupleStatusCtrl.close();
    await _securityWarningCtrl.close();
  }
}

/// Real zero-trust Supabase Cloud / Self-Hosted sync transport.
///
/// Handles:
/// - Anonymous/Auth sign-in, JWT refresh -> Realtime auth sync, and X25519 key registration
/// - TOFU partner public-key pinning & 60-digit safety verification code
/// - Dedicated `encrypted_live_state` table (with graceful fallback to `encrypted_events`)
/// - Split history & dual-partner 7-day daily snapshot restoration (v2 AAD + v1 fallback)
/// - Realtime Postgres Changes (`encrypted_live_state`, `encrypted_events`, `couples`) + Broadcast
class SupabaseE2eeSyncTransport
    implements SyncTransport, SyncTransportSecurityAndLifecycle {
  SupabaseE2eeSyncTransport({
    required this.client,
    required this.localIdentity,
    E2eeService? e2ee,
    SecureKeyStore? keyStore,
    this.pendingInviteTimeout = const Duration(minutes: 15),
  })  : _e2ee = e2ee ?? E2eeService(),
        _keyStore = keyStore ?? SecureKeyStore(inMemoryOnly: true);

  static const List<String> _timelineEventCategories = [
    'chat',
    'auto_report',
    'emergency',
    'emergency_ack',
    'sensitive',
    'plugin_ext',
  ];

  final SupabaseClient client;
  final IdentityKeyBundle localIdentity;
  final E2eeService _e2ee;
  final SecureKeyStore _keyStore;
  final Duration pendingInviteTimeout;

  final StreamController<DecryptedIncomingEvent> _eventCtrl =
      StreamController.broadcast();
  final StreamController<bool> _typingCtrl = StreamController.broadcast();
  final StreamController<CoupleSession> _pairingCtrl =
      StreamController.broadcast();
  final StreamController<void> _pingCtrl = StreamController.broadcast();
  final StreamController<bool> _connCtrl = StreamController.broadcast();
  final StreamController<CoupleStatusChange> _coupleStatusCtrl =
      StreamController.broadcast();
  final StreamController<SyncSecurityWarning> _securityWarningCtrl =
      StreamController.broadcast();

  StreamSubscription<AuthState>? _authSub;
  RealtimeChannel? _channel;
  RealtimeChannel? _liveStateChannel;
  RealtimeChannel? _pendingCoupleChannel;
  Timer? _pendingPairPollTimer;

  SecretKey? _coupleKey;
  SecretKey? _pendingCandidateKey;
  String? _pendingObservedPartnerPub;
  String _coupleId = '';
  String _partnerUserId = '';
  String _fingerprint = '';
  String _extendedFingerprint = '';
  bool _hasPartnerKeyMismatch = false;
  bool _liveStateTableUnavailable = false;
  bool _realtimeConnected = false;
  bool _resubscribing = false;
  bool _bindingPendingCouple = false;
  bool _disposed = false;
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
  String get extendedSafetyFingerprint => _extendedFingerprint;

  @override
  bool get hasPartnerKeyMismatch => _hasPartnerKeyMismatch;

  /// True when the remote backend has been detected as missing the 0003
  /// `encrypted_live_state` table (or its Realtime publication entry).
  bool get isLiveStateTableUnavailable => _liveStateTableUnavailable;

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
  Stream<CoupleStatusChange> get coupleStatusStream => _coupleStatusCtrl.stream;

  @override
  Stream<SyncSecurityWarning> get securityWarningStream =>
      _securityWarningCtrl.stream;

  @override
  Future<void> initialize() async {
    if (client.auth.currentUser == null) {
      await client.auth.signInAnonymously();
    }

    await _authSub?.cancel();
    _authSub = client.auth.onAuthStateChange.listen((authState) {
      if (_disposed) return;
      final token = authState.session?.accessToken;
      if (token != null &&
          token.isNotEmpty &&
          (authState.event == AuthChangeEvent.tokenRefreshed ||
              authState.event == AuthChangeEvent.signedIn)) {
        unawaited(_refreshRealtimeAuth(token));
      }
    });

    final token = client.auth.currentSession?.accessToken;
    if (token != null && token.isNotEmpty) {
      await _refreshRealtimeAuth(token);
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

  Future<void> _refreshRealtimeAuth(String token) async {
    try {
      await client.realtime.setAuth(token);
    } catch (_) {
      // Realtime socket may not be opened yet; setAuth is retried on subscribe.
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
    final resolvedKey =
        (avatarKey != null && kDefaultAvatarKeys.contains(avatarKey))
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
    final candidateCoupleId = (coupleRow['id'] as String? ?? '').trim();
    if (candidateCoupleId.isEmpty) return;

    final uid = currentUserId;
    final candidatePartnerId = coupleRow['user_a'] == uid
        ? coupleRow['user_b'] as String?
        : coupleRow['user_a'] as String?;

    if (candidatePartnerId == null || candidatePartnerId.isEmpty) return;

    // Fetch partner X25519 public key and derive candidate key into local
    // variables first so any transient network/crypto failure NEVER leaves
    // `_coupleId` half-bound with a null `_coupleKey`.
    final partnerProfile = await client
        .from('profiles')
        .select('public_key_x25519')
        .eq('id', candidatePartnerId)
        .single();

    final remotePubB64 =
        (partnerProfile['public_key_x25519'] as String? ?? '').trim();
    final candidateKey = await _e2ee.deriveCoupleKey(
      localIdentity: localIdentity,
      remotePublicKeyB64: remotePubB64,
      coupleId: candidateCoupleId,
    );
    final candidateFingerprint = await _e2ee.computeSafetyFingerprint(
      publicKeyAB64: localIdentity.publicKeyB64,
      publicKeyBB64: remotePubB64,
    );
    final candidateExtendedFingerprint = await _e2ee.computeExtendedSafetyCode(
      publicKeyAB64: localIdentity.publicKeyB64,
      publicKeyBB64: remotePubB64,
      coupleId: candidateCoupleId,
    );

    // Strict TOFU verification against local pinned partner public key and
    // server write-once fingerprint anchor.
    final pinnedPub =
        await _keyStore.loadPinnedPartnerPublicKey(candidateCoupleId);
    final serverFingerprint =
        (coupleRow['key_fingerprint'] as String? ?? '').trim();

    final hasPinConflict = pinnedPub != null && pinnedPub != remotePubB64;
    final hasServerFpConflict = pinnedPub == null &&
        serverFingerprint.isNotEmpty &&
        serverFingerprint != candidateFingerprint;

    if (hasPinConflict || hasServerFpConflict) {
      _coupleId = candidateCoupleId;
      _partnerUserId = candidatePartnerId;
      _fingerprint = candidateFingerprint;
      _extendedFingerprint = candidateExtendedFingerprint;
      // Fail closed: withhold active session key until user verifies the
      // 60-digit safety code out-of-band and calls confirmPartnerKeyChange().
      _coupleKey = null;
      _pendingCandidateKey = candidateKey;
      _pendingObservedPartnerPub = remotePubB64;
      _hasPartnerKeyMismatch = true;

      _emitSecurityWarning(
        SyncSecurityWarning(
          code: hasPinConflict ? 'partner_key_mismatch' : 'fingerprint_mismatch',
          message: '检测到伴侣的端到端加密身份公钥发生非预期变更，已暂停自动加密同步。请先面对面或语音核对 60 位安全核对码后再确认信任。',
          coupleId: candidateCoupleId,
          previousPublicKeyB64: pinnedPub,
          observedPublicKeyB64: remotePubB64,
          detectedAt: DateTime.now(),
        ),
      );
      await _cleanupPendingPairingWatchers();
      return;
    }

    if (pinnedPub == null) {
      await _keyStore.savePinnedPartnerPublicKey(
        candidateCoupleId,
        remotePubB64,
      );
    }

    // Commit full couple binding atomically once every check succeeds.
    _coupleId = candidateCoupleId;
    _partnerUserId = candidatePartnerId;
    _coupleKey = candidateKey;
    _pendingCandidateKey = null;
    _pendingObservedPartnerPub = null;
    _fingerprint = candidateFingerprint;
    _extendedFingerprint = candidateExtendedFingerprint;
    _hasPartnerKeyMismatch = false;

    // Write-once couple fingerprint via narrow SECURITY DEFINER RPC
    if (serverFingerprint.isEmpty) {
      try {
        await client.rpc(
          'set_couple_key_fingerprint',
          params: {
            'p_couple_id': candidateCoupleId,
            'p_fingerprint': candidateFingerprint,
          },
        );
      } catch (_) {}
    }

    await _cleanupPendingPairingWatchers();
    await _subscribeRealtime();
  }

  /// Explicitly accepts an observed partner X25519 public key change after the
  /// user verifies [extendedSafetyFingerprint] with their partner out-of-band.
  Future<void> confirmPartnerKeyChange() async {
    final observedPub = _pendingObservedPartnerPub;
    final candidateKey = _pendingCandidateKey;
    if (!_hasPartnerKeyMismatch ||
        _coupleId.isEmpty ||
        observedPub == null ||
        candidateKey == null) {
      return;
    }
    await _keyStore.savePinnedPartnerPublicKey(_coupleId, observedPub);
    _coupleKey = candidateKey;
    _pendingCandidateKey = null;
    _pendingObservedPartnerPub = null;
    _hasPartnerKeyMismatch = false;
    await _subscribeRealtime();
  }

  void _emitSecurityWarning(SyncSecurityWarning warning) {
    if (!_disposed && !_securityWarningCtrl.isClosed) {
      _securityWarningCtrl.add(warning);
    }
  }

  void _emitCoupleStatus(CoupleStatusChange change) {
    if (!_disposed && !_coupleStatusCtrl.isClosed) {
      _coupleStatusCtrl.add(change);
    }
  }

  Future<void> _removeChannelSafely(RealtimeChannel? channel) async {
    if (channel == null) return;
    try {
      await client.removeChannel(channel);
    } catch (_) {}
  }

  Future<void> _cleanupPendingPairingWatchers() async {
    _pendingPairPollTimer?.cancel();
    _pendingPairPollTimer = null;
    final pendingCh = _pendingCoupleChannel;
    _pendingCoupleChannel = null;
    await _removeChannelSafely(pendingCh);
  }

  void _markLiveStateTableUnavailable() {
    _liveStateTableUnavailable = true;
    final liveCh = _liveStateChannel;
    _liveStateChannel = null;
    if (liveCh != null) {
      unawaited(_removeChannelSafely(liveCh));
    }
  }

  Future<void> _subscribeRealtime() async {
    final existingChannel = _channel;
    _channel = null;
    await _removeChannelSafely(existingChannel);

    final existingLiveChannel = _liveStateChannel;
    _liveStateChannel = null;
    await _removeChannelSafely(existingLiveChannel);

    final key = _coupleKey;
    final coupleId = _coupleId;
    if (_disposed || coupleId.isEmpty || key == null) return;

    final token = client.auth.currentSession?.accessToken;
    if (token != null && token.isNotEmpty) {
      await _refreshRealtimeAuth(token);
    }

    final subscribed = Completer<void>();
    final nextChannel = client.channel('couple:$coupleId')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'encrypted_events',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'couple_id',
          value: coupleId,
        ),
        callback: (payload) async {
          final row = payload.newRecord;
          final senderId = row['sender_id'] as String?;
          if (senderId == null || senderId == currentUserId) return;
          await _handleRealtimeEncryptedEventRow(
            row: row,
            coupleId: coupleId,
            senderId: senderId,
            key: key,
            fromLiveStateTable: false,
          );
        },
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'couples',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: coupleId,
        ),
        callback: (payload) async {
          await _handleRealtimeCoupleRowUpdate(payload.newRecord);
        },
      )
      ..onBroadcast(
        event: 'typing',
        callback: (payload) {
          if (!_disposed &&
              !_typingCtrl.isClosed &&
              payload['sender_id'] != currentUserId) {
            _typingCtrl.add(payload['is_typing'] == true);
          }
        },
      )
      ..onBroadcast(
        event: 'ping_live',
        callback: (payload) {
          if (!_disposed &&
              !_pingCtrl.isClosed &&
              payload['sender_id'] != currentUserId) {
            _pingCtrl.add(null);
          }
        },
      )
      ..subscribe((status, error) {
        if (_disposed) {
          if (!subscribed.isCompleted) subscribed.complete();
          return;
        }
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

    _channel = nextChannel;

    // Subscribe to optional 0003 `encrypted_live_state` table on an isolated
    // channel so pre-0003 backends NEVER drag down the primary couple channel.
    _subscribeOptionalLiveStateChannel(coupleId: coupleId, key: key);

    await subscribed.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
  }

  void _subscribeOptionalLiveStateChannel({
    required String coupleId,
    required SecretKey key,
  }) {
    if (_disposed ||
        _liveStateTableUnavailable ||
        _coupleId != coupleId ||
        coupleId.isEmpty) {
      return;
    }

    try {
      late final RealtimeChannel liveChannel;
      liveChannel = client.channel('couple_live:$coupleId')
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'encrypted_live_state',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'couple_id',
            value: coupleId,
          ),
          callback: (payload) async {
            if (payload.eventType == PostgresChangeEvent.delete) return;
            final row = payload.newRecord;
            final senderId = row['user_id'] as String?;
            if (senderId == null || senderId == currentUserId) return;
            await _handleRealtimeEncryptedEventRow(
              row: row,
              coupleId: coupleId,
              senderId: senderId,
              key: key,
              fromLiveStateTable: true,
            );
          },
        );

      _liveStateChannel = liveChannel;
      liveChannel.subscribe((status, error) {
        if (_disposed || !identical(_liveStateChannel, liveChannel)) {
          return;
        }
        if (status == RealtimeSubscribeStatus.channelError) {
          _markLiveStateTableUnavailable();
        }
      });
    } catch (_) {
      _markLiveStateTableUnavailable();
    }
  }

  Future<void> _handleRealtimeEncryptedEventRow({
    required Map<String, dynamic> row,
    required String coupleId,
    required String senderId,
    required SecretKey key,
    required bool fromLiveStateTable,
  }) async {
    try {
      final category = row['category'] as String?;
      if (category == null || category.isEmpty) return;
      final envelope = EncryptedEnvelope.fromJson(row);
      final decrypted = await _decryptEventRow(
        envelope: envelope,
        secretKey: key,
        coupleId: coupleId,
        category: category,
        senderId: senderId,
        fromLiveStateTable: fromLiveStateTable,
      );
      if (_disposed || _eventCtrl.isClosed || _coupleId != coupleId) return;

      final tsRaw =
          (fromLiveStateTable ? row['updated_at'] : row['event_ts']) as String?;
      final timestamp = tsRaw != null ? DateTime.tryParse(tsRaw) : null;
      final eventId = fromLiveStateTable
          ? 'live:$coupleId:$senderId:$category:${tsRaw ?? DateTime.now().toIso8601String()}'
          : (row['id'] as String? ??
              'evt:$coupleId:$senderId:${tsRaw ?? DateTime.now().toIso8601String()}');

      _eventCtrl.add(
        DecryptedIncomingEvent(
          id: eventId,
          senderId: senderId,
          category: category,
          timestamp: timestamp ?? DateTime.now(),
          payload: decrypted,
          rawEnvelope: envelope,
        ),
      );
    } catch (_) {
      // Tampered, cross-user reflected, or invalid GCM MAC dropped silently.
    }
  }

  Future<void> _handleRealtimeCoupleRowUpdate(
    Map<String, dynamic> row,
  ) async {
    if (_disposed) return;
    final coupleId = row['id'] as String? ?? _coupleId;
    final rawStatus = (row['status'] as String? ?? '').trim();
    final pausedBy = row['paused_by'] as String?;
    final pausedUntilRaw = row['paused_until'] as String?;
    final updatedAtRaw = row['updated_at'] as String?;

    final pausedUntil =
        pausedUntilRaw != null ? DateTime.tryParse(pausedUntilRaw) : null;
    final updatedAt =
        updatedAtRaw != null ? DateTime.tryParse(updatedAtRaw) : DateTime.now();

    switch (rawStatus) {
      case 'paused':
        _emitCoupleStatus(
          CoupleStatusChange(
            coupleId: coupleId,
            status: CoupleLifecycleStatus.paused,
            pausedBy: pausedBy,
            pausedUntil: pausedUntil,
            updatedAt: updatedAt,
          ),
        );
      case 'active':
        _emitCoupleStatus(
          CoupleStatusChange(
            coupleId: coupleId,
            status: CoupleLifecycleStatus.active,
            updatedAt: updatedAt,
          ),
        );
      case 'dissolved':
        await _clearLocalCoupleSession(
          coupleIdToClear: coupleId,
          emitDissolved: true,
        );
    }
  }

  Future<Map<String, dynamic>> _decryptEventRow({
    required EncryptedEnvelope envelope,
    required SecretKey secretKey,
    required String coupleId,
    required String category,
    required String senderId,
    required bool fromLiveStateTable,
  }) async {
    try {
      return await _e2ee.decryptEventJson(
        envelope: envelope,
        secretKey: secretKey,
        coupleId: coupleId,
        category: category,
        senderId: senderId,
      );
    } on SecretBoxAuthenticationError {
      // Graceful interop when a v2 client fell back to writing a `profile_sync`
      // envelope into `encrypted_events` under category `location_live` on a
      // pre-0003 backend.
      if (!fromLiveStateTable && category == 'location_live') {
        return _e2ee.decryptEventJson(
          envelope: envelope,
          secretKey: secretKey,
          coupleId: coupleId,
          category: 'profile_sync',
          senderId: senderId,
        );
      }
      rethrow;
    }
  }

  bool _isMissingLiveStateTableError(Object error) {
    if (error is! PostgrestException) return false;
    final code = (error.code ?? '').trim().toUpperCase();
    final msg = error.message.toLowerCase();
    if (code == '42P01' || code == 'PGRST205' || code == '404') {
      return true;
    }
    if (msg.contains('encrypted_live_state') &&
        (msg.contains('does not exist') ||
            msg.contains('not found') ||
            msg.contains('could not find') ||
            msg.contains('schema cache'))) {
      return true;
    }
    return false;
  }

  void _setRealtimeConnected(bool connected) {
    if (_realtimeConnected == connected) return;
    _realtimeConnected = connected;
    if (!_disposed && !_connCtrl.isClosed) {
      _connCtrl.add(connected);
    }
  }

  @override
  Future<bool> ensureRealtimeConnected() async {
    if (_disposed || _coupleId.isEmpty || _coupleKey == null) return false;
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
    if (_disposed || _coupleId.isNotEmpty || _bindingPendingCouple) return;
    _bindingPendingCouple = true;
    try {
      await _bindActiveCouple(updated);
      if (!_disposed && !_pairingCtrl.isClosed && _coupleId.isNotEmpty) {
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
    } finally {
      _bindingPendingCouple = false;
    }
  }

  @override
  Future<String> createInviteCode() async {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    final code =
        List.generate(6, (_) => chars[rand.nextInt(chars.length)]).join();

    // Clean up any stale pending invite rows created earlier by this user
    try {
      await client.rpc('revoke_my_pending_invites');
    } catch (_) {
      // Graceful no-op on pre-0003 backends.
    }

    final expiresAt = DateTime.now().toUtc().add(pendingInviteTimeout);
    final inserted = await client
        .from('couples')
        .insert({
          'user_a': currentUserId,
          'invite_code': code,
          'invite_expires_at': expiresAt.toIso8601String(),
          'status': 'pending',
        })
        .select()
        .single();

    final pendingId = inserted['id'] as String;
    await _cleanupPendingPairingWatchers();

    final token = client.auth.currentSession?.accessToken;
    if (token != null && token.isNotEmpty) {
      await _refreshRealtimeAuth(token);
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
                status == RealtimeSubscribeStatus.timedOut ||
                status == RealtimeSubscribeStatus.closed)) {
          subscribed.complete();
        }
      });

    // Resilient fallback poll every 3s with strict 15-minute automatic expiry
    // stop-loss so abandoned invite codes never poll indefinitely.
    final pollDeadline = DateTime.now().add(pendingInviteTimeout);
    _pendingPairPollTimer =
        Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (_disposed ||
          _coupleId.isNotEmpty ||
          DateTime.now().isAfter(pollDeadline)) {
        timer.cancel();
        if (identical(_pendingPairPollTimer, timer)) {
          _pendingPairPollTimer = null;
        }
        if (_coupleId.isEmpty) {
          unawaited(_cleanupPendingPairingWatchers());
        }
        return;
      }
      try {
        final row = await client
            .from('couples')
            .select()
            .eq('id', pendingId)
            .maybeSingle();
        if (row == null || row['status'] == 'dissolved') {
          timer.cancel();
          unawaited(_cleanupPendingPairingWatchers());
          return;
        }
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
  Future<void> setCouplePaused({
    required bool paused,
    DateTime? pausedUntil,
  }) async {
    if (_coupleId.isEmpty) return;
    if (paused) {
      final raw = await client.rpc(
        'pause_couple',
        params: {
          'p_couple_id': _coupleId,
          'p_paused_until': pausedUntil?.toUtc().toIso8601String(),
        },
      );
      final map = raw is Map ? Map<String, dynamic>.from(raw) : const {};
      final resolvedUntil = map['paused_until'] is String
          ? DateTime.tryParse(map['paused_until'] as String)
          : pausedUntil;
      _emitCoupleStatus(
        CoupleStatusChange(
          coupleId: _coupleId,
          status: CoupleLifecycleStatus.paused,
          pausedBy: (map['paused_by'] as String?) ?? currentUserId,
          pausedUntil: resolvedUntil,
          updatedAt: DateTime.now(),
        ),
      );
    } else {
      await client.rpc(
        'resume_couple',
        params: {'p_couple_id': _coupleId},
      );
      _emitCoupleStatus(
        CoupleStatusChange(
          coupleId: _coupleId,
          status: CoupleLifecycleStatus.active,
          updatedAt: DateTime.now(),
        ),
      );
    }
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

    // 2A. Fetch partner's latest encrypted live state (`location_live` &
    // `profile_sync`) from dedicated `encrypted_live_state` table, falling back
    // cleanly to `encrypted_events` on pre-0003 backends or legacy v1 partners.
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

    void absorbPartnerLivePayload({
      required String category,
      required Map<String, dynamic> decrypted,
    }) {
      final isProfileOnly =
          category == 'profile_sync' || decrypted['profile_only'] == true;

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
    }

    var loadedLiveFromDedicatedTable = false;
    if (!_liveStateTableUnavailable && _partnerUserId.isNotEmpty) {
      try {
        final liveRows = await client
            .from('encrypted_live_state')
            .select()
            .eq('couple_id', _coupleId)
            .eq('user_id', _partnerUserId)
            .order('updated_at', ascending: false);

        for (final row in liveRows) {
          final category = row['category'] as String;
          final senderId = row['user_id'] as String;
          try {
            final env = EncryptedEnvelope.fromJson(row);
            final decrypted = await _decryptEventRow(
              envelope: env,
              secretKey: key,
              coupleId: _coupleId,
              category: category,
              senderId: senderId,
              fromLiveStateTable: true,
            );
            _lastSentEnvelope ??= env;
            absorbPartnerLivePayload(category: category, decrypted: decrypted);
            loadedLiveFromDedicatedTable = true;
          } catch (_) {
            // Ignore tampered or undecryptable live row.
          }
        }
      } catch (e) {
        if (_isMissingLiveStateTableError(e)) {
          _markLiveStateTableUnavailable();
        }
      }
    }

    // Legacy fallback: read partner's latest `location_live` rows from
    // `encrypted_events` when `encrypted_live_state` is absent or empty.
    if (!loadedLiveFromDedicatedTable && _partnerUserId.isNotEmpty) {
      try {
        final legacyLiveRows = await client
            .from('encrypted_events')
            .select()
            .eq('couple_id', _coupleId)
            .eq('sender_id', _partnerUserId)
            .eq('category', 'location_live')
            .order('event_ts', ascending: false)
            .limit(10);

        for (final row in legacyLiveRows) {
          final category = row['category'] as String;
          final senderId = row['sender_id'] as String;
          try {
            final env = EncryptedEnvelope.fromJson(row);
            final decrypted = await _decryptEventRow(
              envelope: env,
              secretKey: key,
              coupleId: _coupleId,
              category: category,
              senderId: senderId,
              fromLiveStateTable: false,
            );
            _lastSentEnvelope ??= env;
            absorbPartnerLivePayload(category: category, decrypted: decrypted);
          } catch (_) {}
        }
      } catch (_) {}
    }

    // 2B. Fetch chat / auto_report / emergency / sensitive / plugin_ext rows
    // separately so high-frequency GPS updates NEVER evict timeline history.
    final timeline = <TimelineItem>[];
    final seenTimelineIds = <String>{};
    EmergencyAlert? pendingEmergency;
    final ackedEmergencyIds = <String>{};

    final eventRows = await client
        .from('encrypted_events')
        .select()
        .eq('couple_id', _coupleId)
        .inFilter('category', _timelineEventCategories)
        .order('event_ts', ascending: false)
        .limit(150);

    for (final row in eventRows) {
      final category = row['category'] as String;
      final senderId = row['sender_id'] as String;
      try {
        final env = EncryptedEnvelope.fromJson(row);
        final decrypted = await _decryptEventRow(
          envelope: env,
          secretKey: key,
          coupleId: _coupleId,
          category: category,
          senderId: senderId,
          fromLiveStateTable: false,
        );
        _lastSentEnvelope ??= env;

        if (category == 'chat' ||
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
      latestLoc = latestLoc!.copyWith(
        nickname: newestPartnerNickname ?? latestLoc!.nickname,
        avatarEmoji: newestPartnerEmoji ?? latestLoc!.avatarEmoji,
        avatarKey: newestPartnerAvatarKey ?? latestLoc!.avatarKey,
        avatarImageB64: avatarExplicitlyCleared
            ? null
            : (newestPartnerAvatarB64 ?? latestLoc!.avatarImageB64),
        clearAvatarImage: avatarExplicitlyCleared,
        moodId: newestPartnerMoodId ?? latestLoc!.moodId,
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
          final decrypted = await _e2ee.decryptSnapshotJson(
            envelope: env,
            secretKey: key,
            coupleId: _coupleId,
            userId: userId,
            dayKey: dayKey,
          );
          snapshots[dayKey] = DailyPhoneReport.fromJson(decrypted);
        } catch (_) {
          // Skip malformed or tampered single-day row without discarding other days.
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
    final uid = currentUserId;
    if (key == null || _coupleId.isEmpty || uid.isEmpty) return null;

    final wirePayload = category == 'profile_sync'
        ? {...payload, 'profile_only': true}
        : payload;

    final aad = _e2ee.buildEventAad(
      _coupleId,
      category,
      uid,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: wirePayload,
      secretKey: key,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    _lastSentEnvelope = envelope;
    return PreparedEncryptedEvent(
      wireCategory: category,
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

    final isLiveCategory =
        wireCategory == 'location_live' || wireCategory == 'profile_sync';

    if (isLiveCategory && !_liveStateTableUnavailable) {
      try {
        await client.from('encrypted_live_state').upsert({
          'couple_id': _coupleId,
          'user_id': currentUserId,
          'category': wireCategory,
          'ciphertext_b64': envelope.ciphertextB64,
          'nonce_b64': envelope.nonceB64,
          'mac_b64': envelope.macB64,
          'schema_ver': envelope.schemaVer,
        });
        return;
      } catch (e) {
        if (!_isMissingLiveStateTableError(e)) {
          rethrow;
        }
        _markLiveStateTableUnavailable();
      }
    }

    // Legacy `encrypted_events` CHECK constraint maps `profile_sync` -> `location_live`.
    final fallbackCategory =
        wireCategory == 'profile_sync' ? 'location_live' : wireCategory;
    await client.from('encrypted_events').insert({
      'couple_id': _coupleId,
      'sender_id': currentUserId,
      'category': fallbackCategory,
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
    final uid = currentUserId;
    if (key == null || _coupleId.isEmpty || uid.isEmpty) return null;

    final aad = _e2ee.buildSnapshotAad(
      _coupleId,
      uid,
      dayKey,
      schemaVer: E2eeService.currentSchemaVersion,
    );
    final envelope = await _e2ee.encryptJson(
      payload: reportJson,
      secretKey: key,
      aad: aad,
      schemaVer: E2eeService.currentSchemaVersion,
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

  Future<void> _clearLocalCoupleSession({
    required String coupleIdToClear,
    required bool emitDissolved,
  }) async {
    await _cleanupPendingPairingWatchers();
    final activeCh = _channel;
    _channel = null;
    await _removeChannelSafely(activeCh);
    final activeLiveCh = _liveStateChannel;
    _liveStateChannel = null;
    await _removeChannelSafely(activeLiveCh);
    _setRealtimeConnected(false);

    _coupleKey = null;
    _pendingCandidateKey = null;
    _pendingObservedPartnerPub = null;
    _coupleId = '';
    _partnerUserId = '';
    _fingerprint = '';
    _extendedFingerprint = '';
    _hasPartnerKeyMismatch = false;
    _lastSentEnvelope = null;

    if (coupleIdToClear.isNotEmpty) {
      try {
        await _keyStore.clearPinnedPartnerPublicKey(coupleIdToClear);
      } catch (_) {}
      if (emitDissolved) {
        _emitCoupleStatus(
          CoupleStatusChange(
            coupleId: coupleIdToClear,
            status: CoupleLifecycleStatus.dissolved,
            updatedAt: DateTime.now(),
          ),
        );
      }
    }
  }

  @override
  Future<void> dissolveAndWipe() async {
    final targetCoupleId = _coupleId;
    try {
      if (targetCoupleId.isNotEmpty) {
        await client.rpc(
          'dissolve_couple_and_wipe',
          params: {'p_couple_id': targetCoupleId},
        );
      }
    } catch (_) {
      // Even when offline or remote RPC fails, always wipe local session state.
    } finally {
      await _clearLocalCoupleSession(
        coupleIdToClear: targetCoupleId,
        emitDissolved: targetCoupleId.isNotEmpty,
      );
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _authSub?.cancel();
    _authSub = null;
    await _cleanupPendingPairingWatchers();
    final activeCh = _channel;
    _channel = null;
    await _removeChannelSafely(activeCh);
    final activeLiveCh = _liveStateChannel;
    _liveStateChannel = null;
    await _removeChannelSafely(activeLiveCh);
    _realtimeConnected = false;
    await _eventCtrl.close();
    await _typingCtrl.close();
    await _pairingCtrl.close();
    await _pingCtrl.close();
    await _connCtrl.close();
    await _coupleStatusCtrl.close();
    await _securityWarningCtrl.close();
  }
}
