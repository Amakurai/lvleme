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

  static const int x25519KeyLength = 32;
  static const int aesGcmNonceLength = 12;
  static const int aesGcmMacLength = 16;
  static const int legacySchemaVersion = 1;
  static const int currentSchemaVersion = 2;

  static final List<int> _hkdfInfo = utf8.encode('lvleme-couple-e2ee-v1');
  static final List<int> _extendedSafetyDomain =
      utf8.encode('lvleme-safety-code-v2|');

  /// Generates a fresh X25519 identity keypair on device.
  Future<IdentityKeyBundle> generateIdentityKeyPair() async {
    final keyPair = await _x25519.newKeyPair();
    final extracted = await keyPair.extract();
    return IdentityKeyBundle(
      privateKeyB64: base64Encode(extracted.bytes),
      publicKeyB64: base64Encode(extracted.publicKey.bytes),
    );
  }

  /// Builds canonical associated data (AAD) for an encrypted couple event.
  ///
  /// - v2 (`schemaVer >= 2`): binds `coupleId`, `category`, AND `senderId` to
  ///   block reflection and cross-user ciphertext replay attacks.
  /// - v1 (`schemaVer == 1`): legacy `<coupleId>:<category>` format for reading
  ///   pre-upgrade rows.
  List<int> buildEventAad(
    String coupleId,
    String category,
    String senderId, {
    int schemaVer = currentSchemaVersion,
  }) {
    if (schemaVer <= legacySchemaVersion) {
      return utf8.encode('$coupleId:$category');
    }
    return utf8.encode('v$schemaVer|$coupleId|$category|$senderId');
  }

  /// Builds canonical associated data (AAD) for a daily encrypted snapshot.
  ///
  /// - v2 (`schemaVer >= 2`): binds `coupleId`, `userId`, AND `dayKey` so a
  ///   malicious relay cannot swap one partner's snapshot into the other's row.
  /// - v1 (`schemaVer == 1`): legacy `<coupleId>:snapshot:<dayKey>` format.
  List<int> buildSnapshotAad(
    String coupleId,
    String userId,
    String dayKey, {
    int schemaVer = currentSchemaVersion,
  }) {
    if (schemaVer <= legacySchemaVersion) {
      return utf8.encode('$coupleId:snapshot:$dayKey');
    }
    return utf8.encode('v$schemaVer|$coupleId|snapshot|$userId|$dayKey');
  }

  /// Derives the shared 256-bit symmetric key for a paired couple.
  ///
  /// Enforces 32-byte X25519 key lengths and rejects low-order points that
  /// produce an all-zero shared secret per RFC 7748 Section 6.1.
  Future<SecretKey> deriveCoupleKey({
    required IdentityKeyBundle localIdentity,
    required String remotePublicKeyB64,
    required String coupleId,
  }) async {
    if (coupleId.trim().isEmpty) {
      throw ArgumentError.value(coupleId, 'coupleId', 'must not be empty');
    }

    final localPrivBytes = _decodeAndValidateX25519Key(
      localIdentity.privateKeyB64,
      'localIdentity.privateKeyB64',
    );
    final localPubBytes = _decodeAndValidateX25519Key(
      localIdentity.publicKeyB64,
      'localIdentity.publicKeyB64',
    );
    final remotePubBytes = _decodeAndValidateX25519Key(
      remotePublicKeyB64,
      'remotePublicKeyB64',
    );

    if (_isAllZero(localPrivBytes)) {
      throw ArgumentError.value(
        localIdentity.privateKeyB64,
        'localIdentity.privateKeyB64',
        'X25519 private key must not be all zeros',
      );
    }
    if (_isAllZero(remotePubBytes)) {
      throw ArgumentError.value(
        remotePublicKeyB64,
        'remotePublicKeyB64',
        'X25519 remote public key must not be all zeros (RFC 7748)',
      );
    }

    final keyPairData = SimpleKeyPairData(
      localPrivBytes,
      publicKey: SimplePublicKey(localPubBytes, type: KeyPairType.x25519),
      type: KeyPairType.x25519,
    );
    final remotePublicKey = SimplePublicKey(
      remotePubBytes,
      type: KeyPairType.x25519,
    );

    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: keyPairData,
      remotePublicKey: remotePublicKey,
    );
    final sharedBytes = await sharedSecret.extractBytes();
    if (sharedBytes.length != x25519KeyLength || _isAllZero(sharedBytes)) {
      throw ArgumentError(
        'Rejected all-zero X25519 shared secret from low-order public key (RFC 7748)',
      );
    }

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
  /// from both partners' public keys (retained for backward compatibility).
  Future<String> computeSafetyFingerprint({
    required String publicKeyAB64,
    required String publicKeyBB64,
  }) async {
    final combined = _sortedCombinedPublicKeys(
      publicKeyAB64: publicKeyAB64,
      publicKeyBB64: publicKeyBB64,
      requireExactLength: false,
    );

    final digest = await Sha256().hash(combined);
    final b = digest.bytes;
    final numVal =
        ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7FFFFFFF;
    final sixDigits = (numVal % 1000000).toString().padLeft(6, '0');
    return '${sixDigits.substring(0, 3)}-${sixDigits.substring(3)}';
  }

  /// Computes a symmetric 60-digit extended safety verification code formatted
  /// as 12 groups of 5 decimal digits (`XXXXX XXXXX ... XXXXX`, ~199.3 bits
  /// entropy) from both partners' 32-byte X25519 public keys.
  ///
  /// Both partners always compute the identical 60-digit string regardless of
  /// argument order, defeating birthday / brute-force key substitution attacks.
  Future<String> computeExtendedSafetyCode({
    required String publicKeyAB64,
    required String publicKeyBB64,
    String? coupleId,
  }) async {
    final sortedKeys = _sortedCombinedPublicKeys(
      publicKeyAB64: publicKeyAB64,
      publicKeyBB64: publicKeyBB64,
      requireExactLength: true,
    );
    final coupleSuffix =
        (coupleId != null && coupleId.isNotEmpty) ? utf8.encode('|$coupleId') : const <int>[];

    final material = Uint8List(
      _extendedSafetyDomain.length + sortedKeys.length + coupleSuffix.length,
    );
    var offset = 0;
    material.setAll(offset, _extendedSafetyDomain);
    offset += _extendedSafetyDomain.length;
    material.setAll(offset, sortedKeys);
    offset += sortedKeys.length;
    if (coupleSuffix.isNotEmpty) {
      material.setAll(offset, coupleSuffix);
    }

    // SHA-512 produces 64 bytes (512 bits); 12 x 5-byte (40-bit) unsigned chunks
    // yield 12 uniformly distributed 5-digit groups (60 digits, >199 bits entropy).
    final digest = await Sha512().hash(material);
    final bytes = digest.bytes;
    final groups = List<String>.generate(12, (groupIndex) {
      final base = groupIndex * 5;
      var value = 0;
      for (var i = 0; i < 5; i++) {
        value = (value * 256) + bytes[base + i];
      }
      return (value % 100000).toString().padLeft(5, '0');
    });
    return groups.join(' ');
  }

  /// Encrypts a JSON payload map using AES-256-GCM with a fresh random nonce.
  Future<EncryptedEnvelope> encryptJson({
    required Map<String, dynamic> payload,
    required SecretKey secretKey,
    List<int> aad = const [],
    int schemaVer = legacySchemaVersion,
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
      schemaVer: schemaVer,
    );
  }

  /// Decrypts and authenticates an [EncryptedEnvelope] back into JSON.
  ///
  /// Strictly enforces 12-byte AES-GCM nonce and 16-byte MAC lengths before
  /// authentication. Throws [ArgumentError] on malformed nonce/MAC lengths or
  /// [SecretBoxAuthenticationError] if tampered or decrypted with wrong key/AAD.
  Future<Map<String, dynamic>> decryptJson({
    required EncryptedEnvelope envelope,
    required SecretKey secretKey,
    List<int> aad = const [],
  }) async {
    final cipherBytes = base64Decode(envelope.ciphertextB64);
    final nonceBytes = base64Decode(envelope.nonceB64);
    final macBytes = base64Decode(envelope.macB64);

    if (nonceBytes.length != aesGcmNonceLength) {
      throw ArgumentError(
        'Invalid AES-GCM nonce length: expected $aesGcmNonceLength bytes, got ${nonceBytes.length}',
      );
    }
    if (macBytes.length != aesGcmMacLength) {
      throw ArgumentError(
        'Invalid AES-GCM MAC length: expected $aesGcmMacLength bytes, got ${macBytes.length}',
      );
    }

    final secretBox = SecretBox(
      cipherBytes,
      nonce: nonceBytes,
      mac: Mac(macBytes),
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

  /// Decrypts an event envelope verifying v2 sender-bound AAD first, with
  /// legacy v1 AAD fallback ONLY when [envelope.schemaVer] <= 1 (preventing
  /// v2 downgrade or cross-user reflection attacks).
  Future<Map<String, dynamic>> decryptEventJson({
    required EncryptedEnvelope envelope,
    required SecretKey secretKey,
    required String coupleId,
    required String category,
    required String senderId,
    bool allowLegacyV1Fallback = true,
  }) async {
    final targetSchemaVer = envelope.schemaVer >= currentSchemaVersion
        ? envelope.schemaVer
        : currentSchemaVersion;
    final v2Aad = buildEventAad(
      coupleId,
      category,
      senderId,
      schemaVer: targetSchemaVer,
    );
    try {
      return await decryptJson(
        envelope: envelope,
        secretKey: secretKey,
        aad: v2Aad,
      );
    } on SecretBoxAuthenticationError {
      if (!allowLegacyV1Fallback || envelope.schemaVer > legacySchemaVersion) {
        rethrow;
      }
      final v1Aad = buildEventAad(
        coupleId,
        category,
        senderId,
        schemaVer: legacySchemaVersion,
      );
      return decryptJson(
        envelope: envelope,
        secretKey: secretKey,
        aad: v1Aad,
      );
    }
  }

  /// Decrypts a daily snapshot verifying v2 owner-bound AAD first, with
  /// legacy v1 AAD fallback ONLY when [envelope.schemaVer] <= 1.
  Future<Map<String, dynamic>> decryptSnapshotJson({
    required EncryptedEnvelope envelope,
    required SecretKey secretKey,
    required String coupleId,
    required String userId,
    required String dayKey,
    bool allowLegacyV1Fallback = true,
  }) async {
    final targetSchemaVer = envelope.schemaVer >= currentSchemaVersion
        ? envelope.schemaVer
        : currentSchemaVersion;
    final v2Aad = buildSnapshotAad(
      coupleId,
      userId,
      dayKey,
      schemaVer: targetSchemaVer,
    );
    try {
      return await decryptJson(
        envelope: envelope,
        secretKey: secretKey,
        aad: v2Aad,
      );
    } on SecretBoxAuthenticationError {
      if (!allowLegacyV1Fallback || envelope.schemaVer > legacySchemaVersion) {
        rethrow;
      }
      final v1Aad = buildSnapshotAad(
        coupleId,
        userId,
        dayKey,
        schemaVer: legacySchemaVersion,
      );
      return decryptJson(
        envelope: envelope,
        secretKey: secretKey,
        aad: v1Aad,
      );
    }
  }

  Uint8List _decodeAndValidateX25519Key(String b64, String fieldName) {
    final bytes = base64Decode(b64);
    if (bytes.length != x25519KeyLength) {
      throw ArgumentError(
        'Invalid $fieldName length: expected $x25519KeyLength bytes, got ${bytes.length}',
      );
    }
    return bytes;
  }

  Uint8List _sortedCombinedPublicKeys({
    required String publicKeyAB64,
    required String publicKeyBB64,
    required bool requireExactLength,
  }) {
    final bytesA = requireExactLength
        ? _decodeAndValidateX25519Key(publicKeyAB64, 'publicKeyAB64')
        : base64Decode(publicKeyAB64);
    final bytesB = requireExactLength
        ? _decodeAndValidateX25519Key(publicKeyBB64, 'publicKeyBB64')
        : base64Decode(publicKeyBB64);

    final aFirst = _compareBytes(bytesA, bytesB) <= 0;
    final combined = Uint8List(bytesA.length + bytesB.length);
    if (aFirst) {
      combined.setAll(0, bytesA);
      combined.setAll(bytesA.length, bytesB);
    } else {
      combined.setAll(0, bytesB);
      combined.setAll(bytesB.length, bytesA);
    }
    return combined;
  }

  bool _isAllZero(List<int> bytes) {
    var acc = 0;
    for (final b in bytes) {
      acc |= b;
    }
    return acc == 0;
  }

  int _compareBytes(List<int> a, List<int> b) {
    final minLen = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < minLen; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }
}
