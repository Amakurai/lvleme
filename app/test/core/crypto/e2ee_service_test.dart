import 'dart:convert';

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
  });
}
