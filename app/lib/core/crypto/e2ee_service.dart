import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Serializable AES-256-GCM ciphertext envelope sent through the zero-trust relay.
class EncryptedEnvelope {
  const EncryptedEnvelope({
    required this.ciphertextB64,
    required this.nonceB64,
    required this.macB64,
    this.schemaVer = 1,
  });

  final String ciphertextB64;
  final String nonceB64;
  final String macB64;
  final int schemaVer;

  Map<String, dynamic> toJson() => {
        'ciphertext_b64': ciphertextB64,
        'nonce_b64': nonceB64,
        'mac_b64': macB64,
        'schema_ver': schemaVer,
      };

  factory EncryptedEnvelope.fromJson(Map<String, dynamic> json) {
    return EncryptedEnvelope(
      ciphertextB64: json['ciphertext_b64'] as String,
      nonceB64: json['nonce_b64'] as String,
      macB64: json['mac_b64'] as String,
      schemaVer: (json['schema_ver'] as num?)?.toInt() ?? 1,
    );
  }
}

/// Serializable X25519 identity keypair persisted only in on-device secure storage.
class IdentityKeyBundle {
  const IdentityKeyBundle({
    required this.privateKeyB64,
    required this.publicKeyB64,
  });

  final String privateKeyB64;
  final String publicKeyB64;

  SimpleKeyPairData toKeyPairData() => SimpleKeyPairData(
        base64Decode(privateKeyB64),
        publicKey: SimplePublicKey(
          base64Decode(publicKeyB64),
          type: KeyPairType.x25519,
        ),
        type: KeyPairType.x25519,
      );

  SimplePublicKey toPublicKey() => SimplePublicKey(
        base64Decode(publicKeyB64),
        type: KeyPairType.x25519,
      );
}

/// End-to-end encryption engine using X25519 ECDH + HKDF-SHA256 + AES-256-GCM.
///
/// Server / Supabase relay never receives plaintext coordinates, addresses,
/// chat text, device telemetry, or future plugin activity.
class E2eeService {
  E2eeService({
    X25519? keyExchange,
    AesGcm? cipher,
  })  : _x25519 = keyExchange ?? X25519(),
        _aesGcm = cipher ?? AesGcm.with256bits();

  final X25519 _x25519;
  final AesGcm _aesGcm;

  static final List<int> _hkdfInfo = utf8.encode('lvleme-couple-e2ee-v1');

  /// Generates a fresh X25519 identity keypair on device.
  Future<IdentityKeyBundle> generateIdentityKeyPair() async {
    final keyPair = await _x25519.newKeyPair();
    final extracted = await keyPair.extract();
    return IdentityKeyBundle(
      privateKeyB64: base64Encode(extracted.bytes),
      publicKeyB64: base64Encode(extracted.publicKey.bytes),
    );
  }

  /// Derives the shared 256-bit symmetric key for a paired couple.
  ///
  /// Both partners compute the exact same [SecretKey] using their local private
  /// key, the partner's X25519 public key, and the shared [coupleId] as salt.
  Future<SecretKey> deriveCoupleKey({
    required IdentityKeyBundle localIdentity,
    required String remotePublicKeyB64,
    required String coupleId,
  }) async {
    final remotePublicKey = SimplePublicKey(
      base64Decode(remotePublicKeyB64),
      type: KeyPairType.x25519,
    );

    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: localIdentity.toKeyPairData(),
      remotePublicKey: remotePublicKey,
    );

    final hkdf = Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    );

    return hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: utf8.encode(coupleId),
      info: _hkdfInfo,
    );
  }

  /// Computes a symmetric 6-digit human-verifiable safety fingerprint (`XXX-XXX`)
  /// from both partners' public keys to detect MITM key substitution.
  Future<String> computeSafetyFingerprint({
    required String publicKeyAB64,
    required String publicKeyBB64,
  }) async {
    final bytesA = base64Decode(publicKeyAB64);
    final bytesB = base64Decode(publicKeyBB64);

    // Lexicographical sort guarantees both partners get the identical code.
    final aFirst = _compareBytes(bytesA, bytesB) <= 0;
    final combined = Uint8List(bytesA.length + bytesB.length);
    if (aFirst) {
      combined.setAll(0, bytesA);
      combined.setAll(bytesA.length, bytesB);
    } else {
      combined.setAll(0, bytesB);
      combined.setAll(bytesB.length, bytesA);
    }

    final digest = await Sha256().hash(combined);
    final b = digest.bytes;
    final numVal =
        ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7FFFFFFF;
    final sixDigits = (numVal % 1000000).toString().padLeft(6, '0');
    return '${sixDigits.substring(0, 3)}-${sixDigits.substring(3)}';
  }

  /// Encrypts a JSON payload map using AES-256-GCM with a fresh random nonce.
  Future<EncryptedEnvelope> encryptJson({
    required Map<String, dynamic> payload,
    required SecretKey secretKey,
    List<int> aad = const [],
  }) async {
    final plaintext = utf8.encode(jsonEncode(payload));
    final secretBox = await _aesGcm.encrypt(
      plaintext,
      secretKey: secretKey,
      aad: aad,
    );
    return EncryptedEnvelope(
      ciphertextB64: base64Encode(secretBox.cipherText),
      nonceB64: base64Encode(secretBox.nonce),
      macB64: base64Encode(secretBox.mac.bytes),
    );
  }

  /// Decrypts and authenticates an [EncryptedEnvelope] back into JSON.
  ///
  /// Throws [SecretBoxAuthenticationError] if the ciphertext, nonce, MAC, or
  /// associated data has been tampered with or decrypted with the wrong key.
  Future<Map<String, dynamic>> decryptJson({
    required EncryptedEnvelope envelope,
    required SecretKey secretKey,
    List<int> aad = const [],
  }) async {
    final secretBox = SecretBox(
      base64Decode(envelope.ciphertextB64),
      nonce: base64Decode(envelope.nonceB64),
      mac: Mac(base64Decode(envelope.macB64)),
    );
    final decryptedBytes = await _aesGcm.decrypt(
      secretBox,
      secretKey: secretKey,
      aad: aad,
    );
    final decoded = jsonDecode(utf8.decode(decryptedBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Decrypted E2EE payload is not a JSON object');
    }
    return decoded;
  }

  int _compareBytes(List<int> a, List<int> b) {
    final minLen = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < minLen; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }
}
