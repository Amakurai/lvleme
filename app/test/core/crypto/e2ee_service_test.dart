import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lvleme/core/crypto/e2ee_service.dart';

void main() {
  group('E2eeService (X25519 + HKDF-SHA256 + AES-256-GCM)', () {
    final e2ee = E2eeService();

    test('Alice and Bob derive identical shared key and symmetric fingerprint',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      const coupleId = 'couple-uuid-test-1234';

      final aliceShared = await e2ee.deriveCoupleKey(
        localIdentity: alice,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: coupleId,
      );
      final bobShared = await e2ee.deriveCoupleKey(
        localIdentity: bob,
        remotePublicKeyB64: alice.publicKeyB64,
        coupleId: coupleId,
      );

      expect(
        await aliceShared.extractBytes(),
        equals(await bobShared.extractBytes()),
      );

      final fpA = await e2ee.computeSafetyFingerprint(
        publicKeyAB64: alice.publicKeyB64,
        publicKeyBB64: bob.publicKeyB64,
      );
      final fpB = await e2ee.computeSafetyFingerprint(
        publicKeyAB64: bob.publicKeyB64,
        publicKeyBB64: alice.publicKeyB64,
      );

      expect(fpA, equals(fpB));
      expect(RegExp(r'^\d{3}-\d{3}$').hasMatch(fpA), isTrue);
    });

    test('encryptJson / decryptJson roundtrip uses fresh nonces and hides plaintext',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final key = await e2ee.deriveCoupleKey(
        localIdentity: alice,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: 'c1',
      );

      final payload = {
        'lat': 30.6574,
        'lng': 104.0658,
        'place_name': '武侯区广和二街南站公园',
        'wifi_ssid': 'home999',
      };
      final aad = utf8.encode('c1:location_live');

      final env1 = await e2ee.encryptJson(
        payload: payload,
        secretKey: key,
        aad: aad,
      );
      final env2 = await e2ee.encryptJson(
        payload: payload,
        secretKey: key,
        aad: aad,
      );

      expect(env1.nonceB64, isNot(equals(env2.nonceB64)));
      expect(env1.ciphertextB64, isNot(equals(env2.ciphertextB64)));
      expect(env1.ciphertextB64.contains('home999'), isFalse);

      final decrypted = await e2ee.decryptJson(
        envelope: env1,
        secretKey: key,
        aad: aad,
      );
      expect(decrypted['place_name'], equals('武侯区广和二街南站公园'));
      expect(decrypted['lat'], equals(30.6574));
    });

    test('rejects tampered ciphertext, wrong AAD, or third-party Eve key',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final eve = await e2ee.generateIdentityKeyPair();

      final coupleKey = await e2ee.deriveCoupleKey(
        localIdentity: alice,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: 'c2',
      );
      final eveKey = await e2ee.deriveCoupleKey(
        localIdentity: eve,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: 'c2',
      );

      final env = await e2ee.encryptJson(
        payload: {'msg': '绝密坐标'},
        secretKey: coupleKey,
        aad: utf8.encode('c2:chat'),
      );

      // Tamper one byte in ciphertext
      final tamperedBytes = base64Decode(env.ciphertextB64);
      tamperedBytes[0] ^= 0xFF;
      final tamperedEnv = EncryptedEnvelope(
        ciphertextB64: base64Encode(tamperedBytes),
        nonceB64: env.nonceB64,
        macB64: env.macB64,
      );

      await expectLater(
        () => e2ee.decryptJson(
          envelope: tamperedEnv,
          secretKey: coupleKey,
          aad: utf8.encode('c2:chat'),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );

      // Wrong AAD
      await expectLater(
        () => e2ee.decryptJson(
          envelope: env,
          secretKey: coupleKey,
          aad: utf8.encode('c2:emergency'),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );

      // Wrong key (Eve)
      await expectLater(
        () => e2ee.decryptJson(
          envelope: env,
          secretKey: eveKey,
          aad: utf8.encode('c2:chat'),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    });

    test('deriveCoupleKey rejects invalid key lengths and RFC 7748 low-order points',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();

      // Short remote public key (16 bytes instead of 32)
      await expectLater(
        () => e2ee.deriveCoupleKey(
          localIdentity: alice,
          remotePublicKeyB64: base64Encode(Uint8List(16)),
          coupleId: 'c-bad-len',
        ),
        throwsA(isA<ArgumentError>()),
      );

      // Short local private key (31 bytes instead of 32)
      final shortPrivIdentity = IdentityKeyBundle(
        privateKeyB64: base64Encode(Uint8List(31)..fillRange(0, 31, 7)),
        publicKeyB64: alice.publicKeyB64,
      );
      await expectLater(
        () => e2ee.deriveCoupleKey(
          localIdentity: shortPrivIdentity,
          remotePublicKeyB64: alice.publicKeyB64,
          coupleId: 'c-bad-priv',
        ),
        throwsA(isA<ArgumentError>()),
      );

      // All-zero remote public key
      await expectLater(
        () => e2ee.deriveCoupleKey(
          localIdentity: alice,
          remotePublicKeyB64: base64Encode(Uint8List(32)),
          coupleId: 'c-zero-pub',
        ),
        throwsA(isA<ArgumentError>()),
      );

      // Non-zero RFC 7748 low-order point (order 4 / order 8 -> all-zero shared secret)
      final lowOrderOne = Uint8List(32)..[0] = 1;
      await expectLater(
        () => e2ee.deriveCoupleKey(
          localIdentity: alice,
          remotePublicKeyB64: base64Encode(lowOrderOne),
          coupleId: 'c-low-order-1',
        ),
        throwsA(isA<ArgumentError>()),
      );

      final lowOrderEight = Uint8List.fromList(const [
        0xe0, 0xeb, 0x7a, 0x7c, 0x3b, 0x41, 0xb8, 0xae,
        0x16, 0x56, 0xe3, 0xfa, 0xf1, 0x9f, 0xc4, 0x6a,
        0xda, 0x09, 0x8d, 0xeb, 0x9c, 0x32, 0xb1, 0xfd,
        0x86, 0x62, 0x05, 0x16, 0x5f, 0x49, 0xb8, 0x00,
      ]);
      await expectLater(
        () => e2ee.deriveCoupleKey(
          localIdentity: alice,
          remotePublicKeyB64: base64Encode(lowOrderEight),
          coupleId: 'c-low-order-8',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('decryptJson enforces exact 12-byte nonce and 16-byte MAC lengths',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final key = await e2ee.deriveCoupleKey(
        localIdentity: alice,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: 'c-len-check',
      );
      final validEnv = await e2ee.encryptJson(
        payload: {'hello': 'world'},
        secretKey: key,
      );

      // Truncated 8-byte nonce rejected before GCM decryption
      final badNonce = EncryptedEnvelope(
        ciphertextB64: validEnv.ciphertextB64,
        nonceB64: base64Encode(Uint8List(8)),
        macB64: validEnv.macB64,
      );
      await expectLater(
        () => e2ee.decryptJson(envelope: badNonce, secretKey: key),
        throwsA(isA<ArgumentError>()),
      );

      // Truncated 8-byte MAC rejected before GCM decryption
      final badMac = EncryptedEnvelope(
        ciphertextB64: validEnv.ciphertextB64,
        nonceB64: validEnv.nonceB64,
        macB64: base64Encode(Uint8List(8)),
      );
      await expectLater(
        () => e2ee.decryptJson(envelope: badMac, secretKey: key),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('v2 AAD blocks cross-user reflection & downgrade while preserving v1 compat',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      const coupleId = 'couple-aad-v2';
      final key = await e2ee.deriveCoupleKey(
        localIdentity: alice,
        remotePublicKeyB64: bob.publicKeyB64,
        coupleId: coupleId,
      );

      // 1. v2 Event binds senderId
      final v2EventAad = e2ee.buildEventAad(coupleId, 'chat', 'user-alice');
      final v2Env = await e2ee.encryptJson(
        payload: {'text': '今晚一起吃饭'},
        secretKey: key,
        aad: v2EventAad,
        schemaVer: E2eeService.currentSchemaVersion,
      );
      expect(v2Env.schemaVer, equals(2));

      final decryptedOwn = await e2ee.decryptEventJson(
        envelope: v2Env,
        secretKey: key,
        coupleId: coupleId,
        category: 'chat',
        senderId: 'user-alice',
      );
      expect(decryptedOwn['text'], equals('今晚一起吃饭'));

      // Reflection / sender-spoofing attack: same ciphertext replayed as Bob
      await expectLater(
        () => e2ee.decryptEventJson(
          envelope: v2Env,
          secretKey: key,
          coupleId: coupleId,
          category: 'chat',
          senderId: 'user-bob',
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );

      // Downgrade attack: malicious relay flips schemaVer=1 and swaps senderId
      final downgradedEnv = EncryptedEnvelope(
        ciphertextB64: v2Env.ciphertextB64,
        nonceB64: v2Env.nonceB64,
        macB64: v2Env.macB64,
        schemaVer: 1,
      );
      await expectLater(
        () => e2ee.decryptEventJson(
          envelope: downgradedEnv,
          secretKey: key,
          coupleId: coupleId,
          category: 'chat',
          senderId: 'user-bob',
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );

      // 2. Legacy v1 event row still decrypts cleanly via fallback
      final v1EventAad =
          e2ee.buildEventAad(coupleId, 'chat', 'user-alice', schemaVer: 1);
      final v1Env = await e2ee.encryptJson(
        payload: {'text': '旧版 v1 消息'},
        secretKey: key,
        aad: v1EventAad,
        schemaVer: 1,
      );
      final decryptedV1 = await e2ee.decryptEventJson(
        envelope: v1Env,
        secretKey: key,
        coupleId: coupleId,
        category: 'chat',
        senderId: 'user-alice',
      );
      expect(decryptedV1['text'], equals('旧版 v1 消息'));

      // 3. v2 Daily Snapshot binds owner userId + dayKey, with v1 compat
      final v2SnapAad =
          e2ee.buildSnapshotAad(coupleId, 'user-alice', '2026-12-01');
      final v2SnapEnv = await e2ee.encryptJson(
        payload: {'day_key': '2026-12-01', 'screen_time_minutes': 120},
        secretKey: key,
        aad: v2SnapAad,
        schemaVer: 2,
      );
      final snapOk = await e2ee.decryptSnapshotJson(
        envelope: v2SnapEnv,
        secretKey: key,
        coupleId: coupleId,
        userId: 'user-alice',
        dayKey: '2026-12-01',
      );
      expect(snapOk['screen_time_minutes'], equals(120));

      // Cross-user snapshot swap rejected
      await expectLater(
        () => e2ee.decryptSnapshotJson(
          envelope: v2SnapEnv,
          secretKey: key,
          coupleId: coupleId,
          userId: 'user-bob',
          dayKey: '2026-12-01',
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );

      // Legacy v1 snapshot decrypts cleanly
      final v1SnapAad = e2ee.buildSnapshotAad(
        coupleId,
        'user-alice',
        '2026-11-30',
        schemaVer: 1,
      );
      final v1SnapEnv = await e2ee.encryptJson(
        payload: {'day_key': '2026-11-30', 'screen_time_minutes': 90},
        secretKey: key,
        aad: v1SnapAad,
        schemaVer: 1,
      );
      final snapV1Ok = await e2ee.decryptSnapshotJson(
        envelope: v1SnapEnv,
        secretKey: key,
        coupleId: coupleId,
        userId: 'user-alice',
        dayKey: '2026-11-30',
      );
      expect(snapV1Ok['screen_time_minutes'], equals(90));
    });

    test('computeExtendedSafetyCode produces symmetric 60-digit (12x5) code',
        () async {
      final alice = await e2ee.generateIdentityKeyPair();
      final bob = await e2ee.generateIdentityKeyPair();
      final eve = await e2ee.generateIdentityKeyPair();

      final codeAB = await e2ee.computeExtendedSafetyCode(
        publicKeyAB64: alice.publicKeyB64,
        publicKeyBB64: bob.publicKeyB64,
        coupleId: 'couple-ext-1',
      );
      final codeBA = await e2ee.computeExtendedSafetyCode(
        publicKeyAB64: bob.publicKeyB64,
        publicKeyBB64: alice.publicKeyB64,
        coupleId: 'couple-ext-1',
      );
      final codeEve = await e2ee.computeExtendedSafetyCode(
        publicKeyAB64: alice.publicKeyB64,
        publicKeyBB64: eve.publicKeyB64,
        coupleId: 'couple-ext-1',
      );

      expect(codeAB, equals(codeBA));
      expect(RegExp(r'^\d{5}( \d{5}){11}$').hasMatch(codeAB), isTrue);
      expect(codeAB.replaceAll(' ', '').length, equals(60));
      expect(codeAB, isNot(equals(codeEve)));
    });
  });
}
