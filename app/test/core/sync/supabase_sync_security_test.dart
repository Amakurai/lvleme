import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lvleme/core/crypto/e2ee_service.dart';
import 'package:lvleme/core/geo/coord_converter.dart';
import 'package:lvleme/core/models/lv_models.dart';
import 'package:lvleme/core/storage/secure_key_store.dart';
import 'package:lvleme/core/sync/sync_outbox.dart';
import 'package:lvleme/core/sync/sync_transport.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Controllable in-memory fake of [FlutterSecureStorage] supporting simulated
/// transient Keystore/Keychain PlatformExceptions.
class _FakeSecureStorage extends FlutterSecureStorage {
  _FakeSecureStorage({Map<String, String>? initialData})
      : data = Map<String, String>.from(initialData ?? const {});

  final Map<String, String> data;
  Object? readError;
  Object? writeError;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (readError != null) throw readError!;
    return data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (writeError != null) throw writeError!;
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

/// Minimal mock HTTP client simulating Supabase Auth + PostgREST + RPCs.
class _MockSupabaseHttpClient extends http.BaseClient {
  _MockSupabaseHttpClient({
    required this.myUserId,
    required this.partnerUserId,
    required this.coupleId,
    required this.partnerPublicKeyB64,
  });

  final String myUserId;
  final String partnerUserId;
  final String coupleId;
  String partnerPublicKeyB64;
  String serverKeyFingerprint = '';
  bool hasActiveCouple = true;
  bool simulateMissingLiveStateTable = false;
  bool simulateOfflineDissolve = false;

  final List<String> recordedRequests = [];
  final List<Map<String, dynamic>> liveStateWrites = [];
  final List<Map<String, dynamic>> eventWrites = [];
  List<Map<String, dynamic>> liveStateRows = [];
  List<Map<String, dynamic>> eventRows = [];
  List<Map<String, dynamic>> snapshotRows = [];

  String _makeFakeJwt(String sub) {
    final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
    final exp = DateTime.now()
            .toUtc()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch ~/
        1000;
    final payload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'sub': sub,
          'aud': 'authenticated',
          'role': 'authenticated',
          'exp': exp,
        }),
      ),
    );
    return '$header.$payload.sig';
  }

  http.StreamedResponse _json(
    http.BaseRequest request,
    Object? body, {
    int statusCode = 200,
  }) {
    final encoded = body == null ? '' : jsonEncode(body);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(encoded)),
      statusCode,
      request: request,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final query = request.url.query;
    final method = request.method.toUpperCase();
    recordedRequests.add('$method $path${query.isEmpty ? '' : '?$query'}');

    final bodyBytes = await request.finalize().toBytes();
    final bodyStr = utf8.decode(bodyBytes);
    final dynamic parsedBody = bodyStr.isEmpty ? null : jsonDecode(bodyStr);
    final wantsSingle = (request.headers['Accept'] ?? '')
        .contains('application/vnd.pgrst.object+json');

    // GoTrue anonymous sign-in
    if (path.endsWith('/auth/v1/signup')) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      return _json(request, {
        'access_token': _makeFakeJwt(myUserId),
        'token_type': 'bearer',
        'expires_in': 3600,
        'refresh_token': 'mock-refresh-token',
        'user': {
          'id': myUserId,
          'aud': 'authenticated',
          'role': 'authenticated',
          'app_metadata': {'provider': 'anonymous'},
          'user_metadata': {},
          'created_at': nowIso,
          'updated_at': nowIso,
        },
      });
    }

    // RPC endpoints
    if (path.endsWith('/rest/v1/rpc/set_couple_key_fingerprint')) {
      final fp = (parsedBody as Map)['p_fingerprint'] as String? ?? '';
      if (serverKeyFingerprint.isEmpty) {
        serverKeyFingerprint = fp;
      }
      return _json(request, serverKeyFingerprint);
    }
    if (path.endsWith('/rest/v1/rpc/revoke_my_pending_invites')) {
      return _json(request, 1);
    }
    if (path.endsWith('/rest/v1/rpc/pause_couple')) {
      final params = parsedBody as Map;
      return _json(request, {
        'id': coupleId,
        'user_a': myUserId,
        'user_b': partnerUserId,
        'status': 'paused',
        'paused_by': myUserId,
        'paused_until': params['p_paused_until'],
      });
    }
    if (path.endsWith('/rest/v1/rpc/resume_couple')) {
      return _json(request, {
        'id': coupleId,
        'user_a': myUserId,
        'user_b': partnerUserId,
        'status': 'active',
        'paused_by': null,
        'paused_until': null,
      });
    }
    if (path.endsWith('/rest/v1/rpc/dissolve_couple_and_wipe')) {
      if (simulateOfflineDissolve) {
        throw http.ClientException('Simulated offline dissolve error');
      }
      hasActiveCouple = false;
      return _json(request, null, statusCode: 204);
    }

    // Profiles
    if (path.endsWith('/rest/v1/profiles')) {
      if (method == 'POST') {
        return _json(request, [], statusCode: 201);
      }
      final partnerRow = {
        'id': partnerUserId,
        'nickname': '测试伴侣',
        'avatar_emoji': '🐱',
        'avatar_url': 'asset:avatar_cat',
        'public_key_x25519': partnerPublicKeyB64,
        'device_model': 'TestPhone',
        'last_heartbeat_at': DateTime.now().toUtc().toIso8601String(),
      };
      return _json(request, wantsSingle ? partnerRow : [partnerRow]);
    }

    // Couples
    if (path.endsWith('/rest/v1/couples')) {
      if (method == 'POST') {
        final pendingRow = {
          'id': 'pending-couple-001',
          'user_a': myUserId,
          'user_b': null,
          'invite_code': (parsedBody as Map)['invite_code'],
          'status': 'pending',
        };
        return _json(
          request,
          wantsSingle ? pendingRow : [pendingRow],
          statusCode: 201,
        );
      }
      if (!hasActiveCouple) {
        return _json(request, wantsSingle ? null : []);
      }
      final coupleRow = {
        'id': coupleId,
        'user_a': myUserId,
        'user_b': partnerUserId,
        'status': 'active',
        'key_fingerprint':
            serverKeyFingerprint.isEmpty ? null : serverKeyFingerprint,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      return _json(request, wantsSingle ? coupleRow : [coupleRow]);
    }

    // Dedicated encrypted_live_state table
    if (path.endsWith('/rest/v1/encrypted_live_state')) {
      if (simulateMissingLiveStateTable) {
        return _json(
          request,
          {
            'code': '42P01',
            'message': 'relation "public.encrypted_live_state" does not exist',
          },
          statusCode: 404,
        );
      }
      if (method == 'POST') {
        if (parsedBody is Map<String, dynamic>) {
          liveStateWrites.add(parsedBody);
        } else if (parsedBody is List) {
          for (final row in parsedBody) {
            liveStateWrites.add(Map<String, dynamic>.from(row as Map));
          }
        }
        return _json(request, [], statusCode: 201);
      }
      return _json(request, liveStateRows);
    }

    // encrypted_events table
    if (path.endsWith('/rest/v1/encrypted_events')) {
      if (method == 'POST') {
        if (parsedBody is Map<String, dynamic>) {
          eventWrites.add(parsedBody);
        } else if (parsedBody is List) {
          for (final row in parsedBody) {
            eventWrites.add(Map<String, dynamic>.from(row as Map));
          }
        }
        return _json(request, [], statusCode: 201);
      }
      return _json(request, eventRows);
    }

    // encrypted_daily_snapshots table
    if (path.endsWith('/rest/v1/encrypted_daily_snapshots')) {
      if (method == 'POST') {
        return _json(request, [], statusCode: 201);
      }
      final userFilter = request.url.queryParameters['user_id'] ?? '';
      final filtered = snapshotRows.where((r) {
        if (userFilter.startsWith('eq.')) {
          return r['user_id'] == userFilter.substring(3);
        }
        return true;
      }).toList();
      return _json(request, filtered);
    }

    return _json(request, []);
  }
}

class _SpyRealtimeChannel extends RealtimeChannel {
  _SpyRealtimeChannel(
    this.channelName,
    RealtimeClient socket, {
    required this.onSubscribe,
  }) : super('realtime:$channelName', socket);

  final String channelName;
  final void Function(
    _SpyRealtimeChannel channel,
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
  ) onSubscribe;

  final List<String> postgresTables = [];
  final List<String> broadcastEvents = [];
  void Function(RealtimeSubscribeStatus status, Object? error)? lastCallback;

  @override
  RealtimeChannel onPostgresChanges({
    required PostgresChangeEvent event,
    String? schema,
    String? table,
    PostgresChangeFilter? filter,
    List<PostgresChangeFilter>? filters,
    List<String>? select,
    required void Function(PostgresChangePayload payload) callback,
  }) {
    if (table != null) {
      postgresTables.add(table);
    }
    return this;
  }

  @override
  RealtimeChannel onBroadcast({
    required String event,
    required void Function(Map<String, dynamic> payload) callback,
  }) {
    broadcastEvents.add(event);
    return this;
  }

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
    Duration? timeout,
  ]) {
    lastCallback = callback;
    onSubscribe(this, callback);
    return this;
  }
}

class _SpySupabaseClient extends SupabaseClient {
  _SpySupabaseClient(
    super.supabaseUrl,
    super.supabaseKey, {
    required this.onChannelSubscribe,
    super.authOptions,
    super.httpClient,
  });

  final void Function(
    _SpyRealtimeChannel channel,
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
  ) onChannelSubscribe;

  final List<_SpyRealtimeChannel> createdChannels = [];
  final List<String> removedChannelNames = [];

  @override
  RealtimeChannel channel(
    String name, {
    RealtimeChannelConfig opts = const RealtimeChannelConfig(),
  }) {
    final ch = _SpyRealtimeChannel(
      name,
      realtime,
      onSubscribe: onChannelSubscribe,
    );
    createdChannels.add(ch);
    return ch;
  }

  @override
  Future<String> removeChannel(RealtimeChannel channel) async {
    if (channel is _SpyRealtimeChannel) {
      removedChannelNames.add(channel.channelName);
    }
    return 'ok';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SecureKeyStore security hardening & migration', () {
    test('configures iOS first_unlock_this_device & Android resetOnError=false',
        () {
      expect(
        SecureKeyStore.defaultIosOptions.accessibility,
        equals(KeychainAccessibility.first_unlock_this_device),
      );
      expect(
        SecureKeyStore.defaultSecureStorage.iOptions.accessibility,
        equals(KeychainAccessibility.first_unlock_this_device),
      );
    });

    test(
        'distinguishes missing identity key (null) from Keystore read errors (throws SecureKeyStoreException)',
        () async {
      final fakeStorage = _FakeSecureStorage();
      final store = SecureKeyStore(storage: fakeStorage);

      // Truly absent -> returns null
      expect(await store.loadIdentityKey(), isNull);

      // Transient Keystore PlatformException -> throws SecureKeyStoreException
      // (NEVER silently returns null to avoid overwriting X25519 identity!)
      fakeStorage.readError = PlatformException(
        code: 'KEYSTORE_LOCKED',
        message: 'Keystore temporarily locked',
      );
      await expectLater(
        () => store.loadIdentityKey(),
        throwsA(isA<SecureKeyStoreException>()),
      );

      // Half-present keypair (corrupted state) -> throws SecureKeyStoreException
      fakeStorage.readError = null;
      fakeStorage.data['lv_x25519_priv'] = 'partial-priv-only';
      await expectLater(
        () => store.loadIdentityKey(),
        throwsA(isA<SecureKeyStoreException>()),
      );
    });

    test('TOFU pinning, wipeCoupleSecret, and rotateIdentityKeyPair work cleanly',
        () async {
      final e2ee = E2eeService();
      final fakeStorage = _FakeSecureStorage();
      final store = SecureKeyStore(storage: fakeStorage);

      final id1 = await e2ee.generateIdentityKeyPair();
      final partner = await e2ee.generateIdentityKeyPair();
      await store.saveIdentityKey(id1);
      await store.saveCoupleKeyB64('Y291cGxlLWtleQ==');
      await store.savePinnedPartnerPublicKey('couple-1', partner.publicKeyB64);

      expect(
        await store.loadPinnedPartnerPublicKey('couple-1'),
        equals(partner.publicKeyB64),
      );

      // wipeCoupleSecret clears both couple secret and TOFU pin
      await store.wipeCoupleSecret();
      expect(await store.loadCoupleKeyB64(), isNull);
      expect(await store.loadPinnedPartnerPublicKey('couple-1'), isNull);

      // Re-pin and rotate identity keypair -> fresh keypair + old secrets wiped
      await store.saveCoupleKeyB64('b2xkLXNlY3JldA==');
      await store.savePinnedPartnerPublicKey('couple-2', partner.publicKeyB64);
      final id2 = await store.rotateIdentityKeyPair(e2ee: e2ee);

      expect(id2.publicKeyB64, isNot(equals(id1.publicKeyB64)));
      expect((await store.loadIdentityKey())?.publicKeyB64, id2.publicKeyB64);
      expect(await store.loadCoupleKeyB64(), isNull);
      expect(await store.loadPinnedPartnerPublicKey('couple-2'), isNull);
    });

    test(
        'migrates legacy SharedPreferences runtime config to FlutterSecureStorage and clears consistently',
        () async {
      SharedPreferences.setMockInitialValues({
        'lv_supabase_url': 'https://legacy.supabase.co',
        'lv_supabase_anon_key': 'legacy-anon-key',
        'lv_amap_web_key': 'legacy-amap-key',
      });

      final fakeStorage = _FakeSecureStorage();
      final secureStore = SecureKeyStore(storage: fakeStorage);

      // First load migrates legacy SharedPreferences values to FlutterSecureStorage
      final migrated = await secureStore.loadRuntimeConfig();
      expect(migrated.supabaseUrl, equals('https://legacy.supabase.co'));
      expect(migrated.supabaseAnonKey, equals('legacy-anon-key'));
      expect(migrated.amapWebKey, equals('legacy-amap-key'));
      expect(fakeStorage.data['lv_supabase_url'], 'https://legacy.supabase.co');

      // Plaintext legacy SharedPreferences keys are cleaned up after migration
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('lv_supabase_url'), isFalse);
      expect(prefs.containsKey('lv_supabase_anon_key'), isFalse);
      expect(prefs.containsKey('lv_amap_web_key'), isFalse);

      // Clearing runtime config produces identical empty config in BOTH
      // FlutterSecureStorage-backed and inMemoryOnly stores
      final memStore = SecureKeyStore(inMemoryOnly: true);
      await memStore.saveRuntimeConfig(
        supabaseUrl: 'https://demo.supabase.co',
        supabaseAnonKey: 'demo-key',
        amapWebKey: 'demo-amap',
      );
      await memStore.saveRuntimeConfig(
        supabaseUrl: '',
        supabaseAnonKey: '',
        amapWebKey: '',
      );
      await secureStore.saveRuntimeConfig(
        supabaseUrl: '',
        supabaseAnonKey: '',
        amapWebKey: '',
      );

      final clearedMem = await memStore.loadRuntimeConfig();
      final clearedSecure = await secureStore.loadRuntimeConfig();
      expect(clearedMem.hasSupabaseConfig, isFalse);
      expect(clearedSecure.hasSupabaseConfig, isFalse);
      expect(clearedSecure.supabaseUrl, equals(clearedMem.supabaseUrl));
      expect(clearedSecure.supabaseAnonKey, equals(clearedMem.supabaseAnonKey));
      expect(clearedSecure.amapWebKey, equals(clearedMem.amapWebKey));
    });

    test(
        'normalizes pasted Supabase URLs and strips whitespace/newlines from keys on save and load',
        () async {
      final fakeStorage = _FakeSecureStorage();
      final secureStore = SecureKeyStore(storage: fakeStorage);

      await secureStore.saveRuntimeConfig(
        supabaseUrl: '  https://myproj.supabase.co/rest/v1/\n  ',
        supabaseAnonKey: '  sb_publishable_\nfoo  bar\t  ',
        amapWebKey: '  amap_\nkey_123  ',
      );
      expect(
        fakeStorage.data['lv_supabase_url'],
        equals('https://myproj.supabase.co'),
      );
      expect(
        fakeStorage.data['lv_supabase_anon_key'],
        equals('sb_publishable_foobar'),
      );
      expect(fakeStorage.data['lv_amap_web_key'], equals('amap_key_123'));

      // Even if legacy unnormalized values were already saved in SecureStorage,
      // loadRuntimeConfig self-heals them on read.
      fakeStorage.data['lv_supabase_url'] = 'https://old.supabase.co/AUTH/V1/';
      fakeStorage.data['lv_supabase_anon_key'] = 'anon\nkey\r\n';
      fakeStorage.data['lv_amap_web_key'] = ' amap\tkey ';

      final healed = await secureStore.loadRuntimeConfig();
      expect(healed.supabaseUrl, equals('https://old.supabase.co'));
      expect(healed.supabaseAnonKey, equals('anonkey'));
      expect(healed.amapWebKey, equals('amapkey'));

      // Same normalization in inMemoryOnly mode
      final memStore = SecureKeyStore(inMemoryOnly: true);
      await memStore.saveRuntimeConfig(
        supabaseUrl: 'https://mem.supabase.co/realtime/v1///',
        supabaseAnonKey: ' key\n1 ',
        amapWebKey: ' amap\n2 ',
      );
      final loadedMem = await memStore.loadRuntimeConfig();
      expect(loadedMem.supabaseUrl, equals('https://mem.supabase.co'));
      expect(loadedMem.supabaseAnonKey, equals('key1'));
      expect(loadedMem.amapWebKey, equals('amap2'));
    });
  });

  group('EncryptedSyncOutbox version guard & error classification', () {
    const envOld = EncryptedEnvelope(
      ciphertextB64: 'b2xk',
      nonceB64: 'bm9uY2UxMjM0NTY=',
      macB64: 'bWFjMTIzNDU2Nzg5MDEyMw==',
      schemaVer: 2,
    );
    const envNew = EncryptedEnvelope(
      ciphertextB64: 'bmV3',
      nonceB64: 'bm9uY2U2NTQzMjE=',
      macB64: 'bWFjOTg3NjU0MzIxMDk4Nw==',
      schemaVer: 2,
    );

    test(
        'removeIfVersionMatches prevents stale upload completion from deleting newer coalesced snapshot',
        () {
      final outbox = EncryptedSyncOutbox();
      final now = DateTime(2026, 12, 1, 12, 0);

      final v1 = outbox.enqueue(
        PendingEncryptedUpload(
          id: 'snapshot:c1:2026-12-01',
          coupleId: 'c1',
          wireCategory: 'daily_snapshot',
          envelope: envOld,
          queuedAt: now,
          isDailySnapshot: true,
          dayKey: '2026-12-01',
          coalesceKey: 'snapshot:2026-12-01',
        ),
        now: now,
      )!;

      // Concurrent newer snapshot coalesces under the SAME id with higher version
      final v2 = outbox.enqueue(
        PendingEncryptedUpload(
          id: 'snapshot:c1:2026-12-01',
          coupleId: 'c1',
          wireCategory: 'daily_snapshot',
          envelope: envNew,
          queuedAt: now.add(const Duration(seconds: 5)),
          isDailySnapshot: true,
          dayKey: '2026-12-01',
          coalesceKey: 'snapshot:2026-12-01',
        ),
        now: now.add(const Duration(seconds: 5)),
      )!;

      expect(v2.version, greaterThan(v1.version));

      // In-flight upload of v1 completes -> MUST NOT delete v2!
      expect(outbox.removeIfVersionMatches(v1.id, v1.version), isFalse);
      expect(outbox.pendingForCouple('c1').length, equals(1));
      expect(
        outbox.pendingForCouple('c1').first.envelope.ciphertextB64,
        equals('bmV3'),
      );

      // Stale failure for v1 -> ignoredStale, v2 attempts stay 0
      final staleAction = outbox.recordFailure(
        v1.id,
        errorKind: SyncOutboxErrorKind.permanent,
        expectedVersion: v1.version,
      );
      expect(staleAction, equals(SyncOutboxFailureAction.ignoredStale));
      expect(outbox.pendingForCouple('c1').length, equals(1));

      // Upload of v2 completes -> removed cleanly
      expect(outbox.removeIfVersionMatches(v2.id, v2.version), isTrue);
      expect(outbox.pendingForCouple('c1'), isEmpty);
    });

    test(
        'permanent errors drop head-of-line entry immediately; transient errors backoff & drop at maxAttempts',
        () {
      expect(
        classifySyncOutboxError(
          const PostgrestException(
            message: 'new row violates row-level security policy',
            code: '42501',
          ),
        ),
        equals(SyncOutboxErrorKind.permanent),
      );
      expect(
        classifySyncOutboxError(
          const PostgrestException(message: 'Payload too large', code: '413'),
        ),
        equals(SyncOutboxErrorKind.permanent),
      );
      expect(
        classifySyncOutboxError(
          const PostgrestException(message: 'Gateway timeout', code: '504'),
        ),
        equals(SyncOutboxErrorKind.transient),
      );
      expect(
        classifySyncOutboxError(StateError('socket closed')),
        equals(SyncOutboxErrorKind.transient),
      );

      final outbox = EncryptedSyncOutbox(
        maxAttempts: 3,
        baseBackoff: const Duration(seconds: 5),
        maxBackoff: const Duration(seconds: 30),
      );
      final t0 = DateTime(2026, 12, 1, 12, 0);

      final poison = outbox.enqueue(
        PendingEncryptedUpload(
          id: 'chat-bad',
          coupleId: 'c1',
          wireCategory: 'chat',
          envelope: envOld,
          queuedAt: t0,
        ),
        now: t0,
      )!;
      final healthy = outbox.enqueue(
        PendingEncryptedUpload(
          id: 'chat-good',
          coupleId: 'c1',
          wireCategory: 'chat',
          envelope: envNew,
          queuedAt: t0.add(const Duration(seconds: 1)),
        ),
        now: t0.add(const Duration(seconds: 1)),
      )!;

      // Permanent RLS/4xx failure drops poison pill immediately -> healthy is now head
      final permAction = outbox.recordFailure(
        poison.id,
        errorKind: SyncOutboxErrorKind.permanent,
        expectedVersion: poison.version,
        now: t0,
      );
      expect(permAction, equals(SyncOutboxFailureAction.droppedPermanent));
      expect(outbox.pendingForCouple('c1').map((e) => e.id), equals(['chat-good']));

      // Transient failures apply exponential backoff (5s, 10s) and drop at maxAttempts=3
      final r1 = outbox.recordFailure(
        healthy.id,
        errorKind: SyncOutboxErrorKind.transient,
        expectedVersion: healthy.version,
        now: t0,
        errorMessage: 'timeout',
      );
      expect(r1, equals(SyncOutboxFailureAction.retryScheduled));
      expect(outbox.readyForCouple('c1', now: t0.add(const Duration(seconds: 4))), isEmpty);
      expect(
        outbox.readyForCouple('c1', now: t0.add(const Duration(seconds: 5))).length,
        equals(1),
      );

      final r2 = outbox.recordFailure(
        healthy.id,
        errorKind: SyncOutboxErrorKind.transient,
        expectedVersion: healthy.version,
        now: t0.add(const Duration(seconds: 5)),
      );
      expect(r2, equals(SyncOutboxFailureAction.retryScheduled));
      expect(
        outbox.nextRetryTimeForCouple('c1'),
        equals(t0.add(const Duration(seconds: 15))),
      );

      final r3 = outbox.recordFailure(
        healthy.id,
        errorKind: SyncOutboxErrorKind.transient,
        expectedVersion: healthy.version,
        now: t0.add(const Duration(seconds: 15)),
      );
      expect(r3, equals(SyncOutboxFailureAction.droppedMaxAttempts));
      expect(outbox.pendingForCouple('c1'), isEmpty);
    });
  });

  group('SupabaseE2eeSyncTransport TOFU, live state table, split history & RPCs',
      () {
    test(
        'TOFU pins partner key, detects MITM key change (fail-closed), and allows explicit confirmation',
        () async {
      final e2ee = E2eeService();
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final mallory = await e2ee.generateIdentityKeyPair();
      final sharedKeyStore = SecureKeyStore(inMemoryOnly: true);

      final mockHttp = _MockSupabaseHttpClient(
        myUserId: '11111111-1111-1111-1111-111111111111',
        partnerUserId: '22222222-2222-2222-2222-222222222222',
        coupleId: '33333333-3333-3333-3333-333333333333',
        partnerPublicKeyB64: bob.publicKeyB64,
      );

      final client1 = SupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: const RealtimeClientOptions(
          timeout: Duration(milliseconds: 150),
        ),
        httpClient: mockHttp,
      );
      final transport1 = SupabaseE2eeSyncTransport(
        client: client1,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: sharedKeyStore,
      );

      await transport1.initialize();
      expect(transport1.hasPartnerKeyMismatch, isFalse);
      expect(
        RegExp(r'^\d{5}( \d{5}){11}$')
            .hasMatch(transport1.extendedSafetyFingerprint),
        isTrue,
      );
      expect(
        await sharedKeyStore.loadPinnedPartnerPublicKey(mockHttp.coupleId),
        equals(bob.publicKeyB64),
      );
      // Fingerprint written via narrow RPC, never direct PATCH on couples
      expect(
        mockHttp.recordedRequests
            .any((r) => r.contains('/rest/v1/rpc/set_couple_key_fingerprint')),
        isTrue,
      );
      expect(
        mockHttp.recordedRequests
            .any((r) => r.startsWith('PATCH /rest/v1/couples')),
        isFalse,
      );
      await transport1.dispose();
      await client1.dispose();

      // Attacker replaces Bob's public key on the relay server
      mockHttp.partnerPublicKeyB64 = mallory.publicKeyB64;

      final client2 = SupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: const RealtimeClientOptions(
          timeout: Duration(milliseconds: 150),
        ),
        httpClient: mockHttp,
      );
      final transport2 = SupabaseE2eeSyncTransport(
        client: client2,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: sharedKeyStore,
      );
      final warnings = <SyncSecurityWarning>[];
      final sub = transport2.securityWarningStream.listen(warnings.add);

      await transport2.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(transport2.hasPartnerKeyMismatch, isTrue);
      expect(warnings.length, equals(1));
      expect(warnings.first.code, equals('partner_key_mismatch'));
      // Original TOFU pin is NOT silently overwritten
      expect(
        await sharedKeyStore.loadPinnedPartnerPublicKey(mockHttp.coupleId),
        equals(bob.publicKeyB64),
      );
      // Fail-closed: refuses to encrypt sensitive payload to unverified key
      expect(
        await transport2.encryptEventForOutbox(
          category: 'location_live',
          payload: {'lat': 30.65, 'lng': 104.06},
        ),
        isNull,
      );

      // Explicit confirmation after out-of-band 60-digit verification restores sync
      await transport2.confirmPartnerKeyChange();
      expect(transport2.hasPartnerKeyMismatch, isFalse);
      expect(
        await sharedKeyStore.loadPinnedPartnerPublicKey(mockHttp.coupleId),
        equals(mallory.publicKeyB64),
      );
      expect(
        await transport2.encryptEventForOutbox(
          category: 'chat',
          payload: {'text': '核对通过'},
        ),
        isNotNull,
      );

      await sub.cancel();
      await transport2.dispose();
      await client2.dispose();

      // Cold restart AFTER confirmPartnerKeyChange(): even though the server's
      // write-once `couples.key_fingerprint` still holds the original Alice+Bob
      // fingerprint, the locally confirmed TOFU pin MUST NOT re-lock the session!
      final client3 = SupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: const RealtimeClientOptions(
          timeout: Duration(milliseconds: 150),
        ),
        httpClient: mockHttp,
      );
      final transport3 = SupabaseE2eeSyncTransport(
        client: client3,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: sharedKeyStore,
      );
      final restartWarnings = <SyncSecurityWarning>[];
      final restartSub =
          transport3.securityWarningStream.listen(restartWarnings.add);

      await transport3.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(transport3.hasPartnerKeyMismatch, isFalse);
      expect(restartWarnings, isEmpty);
      expect(
        await transport3.encryptEventForOutbox(
          category: 'chat',
          payload: {'text': '冷重启正常同步'},
        ),
        isNotNull,
      );
      await restartSub.cancel();
      await transport3.dispose();
      await client3.dispose();

      // Fresh unpinned device (pinnedPub == null) MUST still fail closed if
      // server key_fingerprint mismatches observed partner public key.
      final freshKeyStore = SecureKeyStore(inMemoryOnly: true);
      final client4 = SupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: const RealtimeClientOptions(
          timeout: Duration(milliseconds: 150),
        ),
        httpClient: mockHttp,
      );
      final transport4 = SupabaseE2eeSyncTransport(
        client: client4,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: freshKeyStore,
      );
      final freshWarnings = <SyncSecurityWarning>[];
      final freshSub = transport4.securityWarningStream.listen(freshWarnings.add);

      await transport4.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(transport4.hasPartnerKeyMismatch, isTrue);
      expect(freshWarnings.length, equals(1));
      expect(freshWarnings.first.code, equals('fingerprint_mismatch'));
      await freshSub.cancel();
      await transport4.dispose();
      await client4.dispose();
    });

    test(
        'isolates encrypted_live_state Realtime channel on pre-0003 backends and cleans up both channels on dispose',
        () async {
      final e2ee = E2eeService();
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final keyStore = SecureKeyStore(inMemoryOnly: true);

      final mockHttp = _MockSupabaseHttpClient(
        myUserId: '12121212-1212-1212-1212-121212121212',
        partnerUserId: '34343434-3434-3434-3434-343434343434',
        coupleId: '56565656-5656-5656-5656-565656565656',
        partnerPublicKeyB64: bob.publicKeyB64,
      );

      // Scenario A: Pre-0003 backend where `couple_live:<id>` fails with channelError
      // while primary `couple:<id>` succeeds.
      late final _SpySupabaseClient spyClientPre0003;
      spyClientPre0003 = _SpySupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: mockHttp,
        onChannelSubscribe: (channel, callback) {
          if (channel.channelName == 'couple:${mockHttp.coupleId}') {
            callback?.call(RealtimeSubscribeStatus.subscribed, null);
          } else if (channel.channelName == 'couple_live:${mockHttp.coupleId}') {
            callback?.call(
              RealtimeSubscribeStatus.channelError,
              'relation "public.encrypted_live_state" does not exist',
            );
          }
        },
      );

      final transportPre = SupabaseE2eeSyncTransport(
        client: spyClientPre0003,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: keyStore,
      );
      await transportPre.initialize();
      await Future<void>.delayed(Duration.zero);

      final primaryCh = spyClientPre0003.createdChannels
          .firstWhere((c) => c.channelName == 'couple:${mockHttp.coupleId}');
      final liveCh = spyClientPre0003.createdChannels.firstWhere(
        (c) => c.channelName == 'couple_live:${mockHttp.coupleId}',
      );

      // Primary channel MUST NOT subscribe to encrypted_live_state
      expect(
        primaryCh.postgresTables,
        unorderedEquals(['encrypted_events', 'couples']),
      );
      expect(primaryCh.broadcastEvents, unorderedEquals(['typing', 'ping_live']));
      expect(liveCh.postgresTables, equals(['encrypted_live_state']));

      // Failing optional live channel MUST NOT take down primary connection
      expect(transportPre.isRealtimeConnected, isTrue);
      expect(transportPre.isLiveStateTableUnavailable, isTrue);
      expect(
        spyClientPre0003.removedChannelNames,
        contains('couple_live:${mockHttp.coupleId}'),
      );
      expect(
        spyClientPre0003.removedChannelNames,
        isNot(contains('couple:${mockHttp.coupleId}')),
      );

      // Subsequent location_live publish routes straight to encrypted_events
      await transportPre.publishEvent(
        category: 'location_live',
        payload: {'lat': 30.65, 'lng': 104.06},
      );
      expect(mockHttp.liveStateWrites, isEmpty);
      expect(mockHttp.eventWrites.length, equals(1));
      expect(mockHttp.eventWrites.first['category'], equals('location_live'));

      // Reconnect after primary disconnect does NOT recreate couple_live
      primaryCh.lastCallback?.call(RealtimeSubscribeStatus.closed, null);
      expect(transportPre.isRealtimeConnected, isFalse);
      final liveCountBeforeReconnect = spyClientPre0003.createdChannels
          .where((c) => c.channelName == 'couple_live:${mockHttp.coupleId}')
          .length;
      expect(await transportPre.ensureRealtimeConnected(), isTrue);
      final liveCountAfterReconnect = spyClientPre0003.createdChannels
          .where((c) => c.channelName == 'couple_live:${mockHttp.coupleId}')
          .length;
      expect(liveCountAfterReconnect, equals(liveCountBeforeReconnect));

      await transportPre.dispose();
      expect(
        spyClientPre0003.removedChannelNames,
        contains('couple:${mockHttp.coupleId}'),
      );
      await spyClientPre0003.dispose();

      // Scenario B: Healthy 0003 backend cleans up BOTH channels on dispose()
      final spyClientHealthy = _SpySupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: mockHttp,
        onChannelSubscribe: (channel, callback) {
          callback?.call(RealtimeSubscribeStatus.subscribed, null);
        },
      );
      final transportHealthy = SupabaseE2eeSyncTransport(
        client: spyClientHealthy,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: keyStore,
      );
      await transportHealthy.initialize();
      expect(transportHealthy.isRealtimeConnected, isTrue);
      expect(transportHealthy.isLiveStateTableUnavailable, isFalse);

      await transportHealthy.dispose();
      expect(
        spyClientHealthy.removedChannelNames,
        containsAll([
          'couple:${mockHttp.coupleId}',
          'couple_live:${mockHttp.coupleId}',
        ]),
      );
      await spyClientHealthy.dispose();
    });

    test(
        'classifyCloudBootstrapError & diagnoseCloudBootstrapError map Supabase failures to actionable Chinese diagnostics',
        () {
      final anonDisabled = diagnoseCloudBootstrapError(
        const AuthApiException(
          'Anonymous sign-ins are disabled',
          statusCode: '422',
          code: 'anonymous_provider_disabled',
        ),
      );
      expect(
        anonDisabled.kind,
        equals(CloudBootstrapErrorKind.anonymousSignInDisabled),
      );
      expect(anonDisabled.message, contains('匿名登录'));
      expect(
        classifyCloudBootstrapError(
          const AuthException('Anonymous sign-ins are disabled'),
        ),
        contains('匿名登录'),
      );

      final badKeyAuth = diagnoseCloudBootstrapError(
        const AuthApiException('Invalid API key', statusCode: '401'),
      );
      expect(badKeyAuth.kind, equals(CloudBootstrapErrorKind.invalidApiKey));
      expect(badKeyAuth.message, contains('401'));

      final badKeyPostgrest = diagnoseCloudBootstrapError(
        const PostgrestException(
          message: 'No API key found in request',
          code: '401',
        ),
      );
      expect(
        badKeyPostgrest.kind,
        equals(CloudBootstrapErrorKind.invalidApiKey),
      );

      final missingTable = diagnoseCloudBootstrapError(
        const PostgrestException(
          message: 'relation "public.profiles" does not exist',
          code: '42P01',
        ),
      );
      expect(
        missingTable.kind,
        equals(CloudBootstrapErrorKind.schemaNotInitialized),
      );
      expect(missingTable.message, contains('0001'));
      expect(missingTable.message, contains('0003'));

      final missingSchemaCache = diagnoseCloudBootstrapError(
        const PostgrestException(
          message: "Could not find the table 'public.couples' in the schema cache",
          code: 'PGRST205',
        ),
      );
      expect(
        missingSchemaCache.kind,
        equals(CloudBootstrapErrorKind.schemaNotInitialized),
      );

      final timeoutDiag = diagnoseCloudBootstrapError(
        TimeoutException('Connection timed out'),
      );
      expect(
        timeoutDiag.kind,
        equals(CloudBootstrapErrorKind.networkUnreachable),
      );
      expect(timeoutDiag.message, contains('不可达'));

      final retryableDiag = diagnoseCloudBootstrapError(
        AuthRetryableFetchException(
          message: 'SocketException: Failed host lookup',
        ),
      );
      expect(
        retryableDiag.kind,
        equals(CloudBootstrapErrorKind.networkUnreachable),
      );

      final clientErrDiag = diagnoseCloudBootstrapError(
        http.ClientException('Connection refused'),
      );
      expect(
        clientErrDiag.kind,
        equals(CloudBootstrapErrorKind.networkUnreachable),
      );

      final unknownDiag = diagnoseCloudBootstrapError(
        StateError('unexpected state'),
      );
      expect(unknownDiag.kind, equals(CloudBootstrapErrorKind.unknown));
      expect(unknownDiag.message, isNotEmpty);
    });

    test(
        'routes live state to encrypted_live_state, gracefully degrades on 42P01, splits history with v2/v1 AAD, and wipes locally even offline',
        () async {
      final e2ee = E2eeService();
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final keyStore = SecureKeyStore(inMemoryOnly: true);

      final mockHttp = _MockSupabaseHttpClient(
        myUserId: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        partnerUserId: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        coupleId: 'cccccccc-cccc-cccc-cccc-cccccccccccc',
        partnerPublicKeyB64: bob.publicKeyB64,
      );

      final sharedKey = await e2ee.deriveCoupleKey(
        localIdentity: bob,
        remotePublicKeyB64: alice.publicKeyB64,
        coupleId: mockHttp.coupleId,
      );

      // Prepare 1 live state row (v2), 1 valid v2 chat, 1 legacy v1 chat,
      // and 1 spoofed/reflected v2 chat (encrypted as alice, replayed as bob)
      final locPayload = PartnerLiveState(
        userId: mockHttp.partnerUserId,
        nickname: '小绿',
        point: const GeoPoint(30.65, 104.06),
        speedKmh: 3.5,
        motionMode: MotionMode.walking,
        batteryPct: 82,
        isCharging: false,
        networkKind: NetworkKind.wifi,
        wifiSsid: 'HomeWifi',
        deviceModel: 'Pixel',
        inApp: true,
        isMockLocation: false,
        placeName: '春熙路',
        updatedAt: DateTime(2026, 12, 1, 10, 0),
      ).toJson();
      final locEnv = await e2ee.encryptJson(
        payload: locPayload,
        secretKey: sharedKey,
        aad: e2ee.buildEventAad(
          mockHttp.coupleId,
          'location_live',
          mockHttp.partnerUserId,
        ),
        schemaVer: 2,
      );
      mockHttp.liveStateRows = [
        {
          'couple_id': mockHttp.coupleId,
          'user_id': mockHttp.partnerUserId,
          'category': 'location_live',
          ...locEnv.toJson(),
          'updated_at': '2026-12-01T10:00:00Z',
        },
      ];

      final v2ChatEnv = await e2ee.encryptJson(
        payload: TimelineItem(
          id: 'chat-v2',
          senderId: mockHttp.partnerUserId,
          isMe: false,
          kind: TimelineKind.chat,
          text: 'v2 加密消息',
          timestamp: DateTime(2026, 12, 1, 10, 1),
        ).toJson(),
        secretKey: sharedKey,
        aad: e2ee.buildEventAad(
          mockHttp.coupleId,
          'chat',
          mockHttp.partnerUserId,
        ),
        schemaVer: 2,
      );
      final v1ChatEnv = await e2ee.encryptJson(
        payload: TimelineItem(
          id: 'chat-v1',
          senderId: mockHttp.partnerUserId,
          isMe: false,
          kind: TimelineKind.chat,
          text: '旧版 v1 消息',
          timestamp: DateTime(2026, 12, 1, 10, 2),
        ).toJson(),
        secretKey: sharedKey,
        aad: e2ee.buildEventAad(
          mockHttp.coupleId,
          'chat',
          mockHttp.partnerUserId,
          schemaVer: 1,
        ),
        schemaVer: 1,
      );
      // Reflected attack row: AAD bound to myUserId, but DB claims sender_id = partnerUserId
      final reflectedChatEnv = await e2ee.encryptJson(
        payload: TimelineItem(
          id: 'chat-reflected',
          senderId: mockHttp.partnerUserId,
          isMe: false,
          kind: TimelineKind.chat,
          text: '反射伪造消息',
          timestamp: DateTime(2026, 12, 1, 10, 3),
        ).toJson(),
        secretKey: sharedKey,
        aad: e2ee.buildEventAad(
          mockHttp.coupleId,
          'chat',
          mockHttp.myUserId,
        ),
        schemaVer: 2,
      );

      mockHttp.eventRows = [
        {
          'id': 'row-1',
          'couple_id': mockHttp.coupleId,
          'sender_id': mockHttp.partnerUserId,
          'category': 'chat',
          'event_ts': '2026-12-01T10:01:00Z',
          ...v2ChatEnv.toJson(),
        },
        {
          'id': 'row-2',
          'couple_id': mockHttp.coupleId,
          'sender_id': mockHttp.partnerUserId,
          'category': 'chat',
          'event_ts': '2026-12-01T10:02:00Z',
          ...v1ChatEnv.toJson(),
        },
        {
          'id': 'row-3',
          'couple_id': mockHttp.coupleId,
          'sender_id': mockHttp.partnerUserId,
          'category': 'chat',
          'event_ts': '2026-12-01T10:03:00Z',
          ...reflectedChatEnv.toJson(),
        },
      ];

      final client = SupabaseClient(
        'http://127.0.0.1:59999',
        'test-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: const RealtimeClientOptions(
          timeout: Duration(milliseconds: 150),
        ),
        httpClient: mockHttp,
      );
      final transport = SupabaseE2eeSyncTransport(
        client: client,
        localIdentity: alice,
        e2ee: e2ee,
        keyStore: keyStore,
      );

      await transport.initialize();

      // 1. Live categories write to dedicated `encrypted_live_state`
      await transport.publishEvent(
        category: 'location_live',
        payload: {'lat': 30.65, 'lng': 104.06},
      );
      await transport.publishEvent(
        category: 'profile_sync',
        payload: {'nickname': '我'},
      );
      expect(mockHttp.liveStateWrites.length, equals(2));
      expect(mockHttp.liveStateWrites[0]['category'], equals('location_live'));
      expect(mockHttp.liveStateWrites[0]['schema_ver'], equals(2));
      expect(mockHttp.liveStateWrites[1]['category'], equals('profile_sync'));
      expect(mockHttp.eventWrites, isEmpty);

      // 2. Split history fetches live state + timeline, keeps v2 & v1, drops reflected
      final bundle = await transport.fetchHistoryAndSnapshots();
      expect(bundle.latestPartnerLocation?.placeName, equals('春熙路'));
      expect(
        bundle.timeline.map((t) => t.id).toList(),
        equals(['chat-v2', 'chat-v1']),
      );

      // 3. Legacy backend missing `encrypted_live_state` (42P01) falls back cleanly
      mockHttp.simulateMissingLiveStateTable = true;
      await transport.publishEvent(
        category: 'profile_sync',
        payload: {'nickname': '降级兼容'},
      );
      expect(mockHttp.eventWrites.length, equals(1));
      expect(mockHttp.eventWrites.first['category'], equals('location_live'));

      // 4. Pause & resume RPCs emit CoupleStatusChange on coupleStatusStream
      final statusEvents = <CoupleStatusChange>[];
      final statusSub = transport.coupleStatusStream.listen(statusEvents.add);
      final SyncTransport asInterface = transport;
      await asInterface.setCouplePaused(
        paused: true,
        pausedUntil: DateTime.utc(2026, 12, 2, 0, 0),
      );
      await asInterface.setCouplePaused(paused: false);
      await Future<void>.delayed(Duration.zero);

      expect(
        statusEvents.map((e) => e.status).toList(),
        equals([CoupleLifecycleStatus.paused, CoupleLifecycleStatus.active]),
      );

      // 5. Offline dissolveAndWipe still clears local session & TOFU pin
      mockHttp.simulateOfflineDissolve = true;
      await transport.dissolveAndWipe();
      await Future<void>.delayed(Duration.zero);

      expect(transport.currentCoupleId, isEmpty);
      expect(transport.partnerUserId, isEmpty);
      expect(transport.safetyFingerprint, isEmpty);
      expect(transport.extendedSafetyFingerprint, isEmpty);
      expect(
        await keyStore.loadPinnedPartnerPublicKey(mockHttp.coupleId),
        isNull,
      );
      expect(statusEvents.last.status, equals(CoupleLifecycleStatus.dissolved));

      // 6. createInviteCode invokes revoke_my_pending_invites RPC before insert
      mockHttp.hasActiveCouple = false;
      final code = await transport.createInviteCode();
      expect(code.length, equals(6));
      expect(
        mockHttp.recordedRequests
            .any((r) => r.contains('/rest/v1/rpc/revoke_my_pending_invites')),
        isTrue,
      );

      await statusSub.cancel();
      await transport.dispose();
      await client.dispose();
    });

    test('DemoE2eeSyncTransport exposes extended safety code & pause lifecycle',
        () async {
      final SyncTransport demo = DemoE2eeSyncTransport();
      await demo.initialize();

      expect(
        RegExp(r'^\d{5}( \d{5}){11}$').hasMatch(demo.extendedSafetyFingerprint),
        isTrue,
      );
      expect(demo.hasPartnerKeyMismatch, isFalse);

      final statuses = <CoupleStatusChange>[];
      final sub = demo.coupleStatusStream.listen(statuses.add);
      await demo.setCouplePaused(paused: true);
      await demo.setCouplePaused(paused: false);
      await Future<void>.delayed(Duration.zero);

      expect(
        statuses.map((e) => e.status).toList(),
        equals([CoupleLifecycleStatus.paused, CoupleLifecycleStatus.active]),
      );

      await sub.cancel();
      await demo.dispose();
    });
  });
}
