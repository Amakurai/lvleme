import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../crypto/e2ee_service.dart';

/// Thrown when platform Keystore / Keychain encounters an unexpected transient
/// or hardware error so callers NEVER mistake a read failure for a missing
/// X25519 identity keypair and overwrite the user's keys.
class SecureKeyStoreException implements Exception {
  const SecureKeyStoreException(
    this.message, {
    this.key,
    this.cause,
  });

  final String message;
  final String? key;
  final Object? cause;

  @override
  String toString() =>
      'SecureKeyStoreException($message${key != null ? ', key=$key' : ''}${cause != null ? ', cause=$cause' : ''})';
}

/// Persists X25519 private keys, derived couple keys, TOFU partner public key
/// pins, and runtime cloud configuration strictly on-device inside Android
/// Keystore / iOS Keychain (with graceful in-memory fallback for tests).
class SecureKeyStore {
  SecureKeyStore({
    FlutterSecureStorage? storage,
    this.inMemoryOnly = false,
  }) : _storage = storage ?? defaultSecureStorage;

  static const IOSOptions defaultIosOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  static const AndroidOptions defaultAndroidOptions = AndroidOptions(
    resetOnError: false,
  );

  static const FlutterSecureStorage defaultSecureStorage = FlutterSecureStorage(
    iOptions: defaultIosOptions,
    aOptions: defaultAndroidOptions,
  );

  final FlutterSecureStorage _storage;
  final bool inMemoryOnly;
  final Map<String, String> _memoryFallback = {};

  static const _kPrivateKey = 'lv_x25519_priv';
  static const _kPublicKey = 'lv_x25519_pub';
  static const _kCoupleKey = 'lv_couple_aes_key';
  static const _kPinnedPartnerPubPrefix = 'lv_pinned_partner_pub_';
  static const _kPinnedCoupleIndex = 'lv_pinned_couple_ids';
  static const _kSupabaseUrl = 'lv_supabase_url';
  static const _kSupabaseAnonKey = 'lv_supabase_anon_key';
  static const _kAmapWebKey = 'lv_amap_web_key';

  /// Sentinel persisted when the user explicitly clears a runtime config field
  /// so empty overrides remain distinct from "never configured" even on
  /// Keychain/Keystore backends that collapse empty strings to null.
  static const _kClearedSentinel = '__LV_CLEARED__';

  Future<String?> _readCritical(String key) async {
    if (inMemoryOnly) return _memoryFallback[key];
    try {
      return await _storage.read(key: key);
    } on MissingPluginException {
      return _memoryFallback[key];
    } catch (e) {
      throw SecureKeyStoreException(
        'Failed to read key from platform secure storage',
        key: key,
        cause: e,
      );
    }
  }

  Future<void> _writeCritical(String key, String value) async {
    if (inMemoryOnly) {
      _memoryFallback[key] = value;
      return;
    }
    try {
      await _storage.write(key: key, value: value);
      _memoryFallback[key] = value;
    } on MissingPluginException {
      _memoryFallback[key] = value;
    } catch (e) {
      throw SecureKeyStoreException(
        'Failed to write key to platform secure storage',
        key: key,
        cause: e,
      );
    }
  }

  Future<void> _deleteBestEffort(String key) async {
    _memoryFallback.remove(key);
    if (inMemoryOnly) return;
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      // Headless unit test environment.
    } catch (e) {
      throw SecureKeyStoreException(
        'Failed to delete key from platform secure storage',
        key: key,
        cause: e,
      );
    }
  }

  Future<String?> _readConfigRaw(String key) async {
    if (inMemoryOnly) return _memoryFallback[key];
    try {
      return await _storage.read(key: key);
    } on MissingPluginException {
      return _memoryFallback[key];
    } catch (_) {
      return _memoryFallback[key];
    }
  }

  Future<bool> _writeConfigRaw(String key, String rawValue) async {
    _memoryFallback[key] = rawValue;
    if (inMemoryOnly) return true;
    try {
      await _storage.write(key: key, value: rawValue);
      return true;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  String _encodeConfigValue(String cleanValue) =>
      cleanValue.isEmpty ? _kClearedSentinel : cleanValue;

  String? _decodeConfigValue(String? rawValue) {
    if (rawValue == null) return null;
    if (rawValue == _kClearedSentinel) return '';
    return rawValue;
  }

  String _pinnedKeyFor(String coupleId) =>
      '$_kPinnedPartnerPubPrefix${coupleId.trim()}';

  /// Loads the persisted X25519 identity keypair.
  ///
  /// Returns `null` ONLY when neither key exists in secure storage. Throws
  /// [SecureKeyStoreException] on transient Keystore/Keychain read failures or
  /// half-corrupted key state so callers never silently regenerate & clobber a
  /// user's existing identity key.
  Future<IdentityKeyBundle?> loadIdentityKey() async {
    final priv = await _readCritical(_kPrivateKey);
    final pub = await _readCritical(_kPublicKey);
    if (priv == null && pub == null) return null;
    if (priv == null || pub == null || priv.isEmpty || pub.isEmpty) {
      throw const SecureKeyStoreException(
        'Incomplete X25519 identity keypair detected in secure storage',
        key: _kPrivateKey,
      );
    }
    return IdentityKeyBundle(privateKeyB64: priv, publicKeyB64: pub);
  }

  Future<void> saveIdentityKey(IdentityKeyBundle bundle) async {
    await _writeCritical(_kPrivateKey, bundle.privateKeyB64);
    await _writeCritical(_kPublicKey, bundle.publicKeyB64);
  }

  /// Generates a fresh X25519 identity keypair, persists it securely, and
  /// wipes any previous couple secret and TOFU pins derived under the old key.
  Future<IdentityKeyBundle> rotateIdentityKeyPair({E2eeService? e2ee}) async {
    final engine = e2ee ?? E2eeService();
    final fresh = await engine.generateIdentityKeyPair();
    await saveIdentityKey(fresh);
    await wipeCoupleSecret();
    return fresh;
  }

  Future<String?> loadCoupleKeyB64() => _readCritical(_kCoupleKey);

  Future<void> saveCoupleKeyB64(String b64) => _writeCritical(_kCoupleKey, b64);

  /// Loads the TOFU-pinned partner X25519 public key for [coupleId], or `null`
  /// if no partner key has been pinned yet.
  Future<String?> loadPinnedPartnerPublicKey(String coupleId) async {
    final cleanId = coupleId.trim();
    if (cleanId.isEmpty) return null;
    return _readCritical(_pinnedKeyFor(cleanId));
  }

  /// Persists the TOFU-pinned partner X25519 public key for [coupleId].
  Future<void> savePinnedPartnerPublicKey(
    String coupleId,
    String publicKeyB64,
  ) async {
    final cleanId = coupleId.trim();
    final cleanPub = publicKeyB64.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError.value(coupleId, 'coupleId', 'must not be empty');
    }
    if (cleanPub.isEmpty) {
      throw ArgumentError.value(
        publicKeyB64,
        'publicKeyB64',
        'must not be empty',
      );
    }
    await _writeCritical(_pinnedKeyFor(cleanId), cleanPub);
    final ids = await _loadPinnedCoupleIds();
    if (ids.add(cleanId)) {
      await _writeCritical(_kPinnedCoupleIndex, jsonEncode(ids.toList()));
    }
  }

  /// Clears the TOFU-pinned partner public key for [coupleId].
  Future<void> clearPinnedPartnerPublicKey(String coupleId) async {
    final cleanId = coupleId.trim();
    if (cleanId.isEmpty) return;
    await _deleteBestEffort(_pinnedKeyFor(cleanId));
    final ids = await _loadPinnedCoupleIds();
    if (ids.remove(cleanId)) {
      if (ids.isEmpty) {
        await _deleteBestEffort(_kPinnedCoupleIndex);
      } else {
        await _writeCritical(_kPinnedCoupleIndex, jsonEncode(ids.toList()));
      }
    }
  }

  Future<Set<String>> _loadPinnedCoupleIds() async {
    final raw = await _readCritical(_kPinnedCoupleIndex);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<String>().toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  /// Permanently wipes the cached couple secret and TOFU partner key pin(s).
  ///
  /// When [coupleId] is omitted, wipes the couple secret and every tracked
  /// TOFU partner key pin on this device.
  Future<void> wipeCoupleSecret({String? coupleId}) async {
    await _deleteBestEffort(_kCoupleKey);

    if (coupleId != null && coupleId.trim().isNotEmpty) {
      await clearPinnedPartnerPublicKey(coupleId);
      return;
    }

    final trackedIds = <String>{};
    try {
      trackedIds.addAll(await _loadPinnedCoupleIds());
    } catch (_) {
      // Continue best-effort memory cleanup if index was unreadable.
    }

    for (final key in List<String>.from(_memoryFallback.keys)) {
      if (key.startsWith(_kPinnedPartnerPubPrefix)) {
        trackedIds.add(key.substring(_kPinnedPartnerPubPrefix.length));
      }
    }

    for (final id in trackedIds) {
      await _deleteBestEffort(_pinnedKeyFor(id));
    }
    await _deleteBestEffort(_kPinnedCoupleIndex);
  }

  Future<AppConfig> loadRuntimeConfig() async {
    var config = AppConfig.fromEnvironment;

    if (inMemoryOnly) {
      final url = _decodeConfigValue(_memoryFallback[_kSupabaseUrl]);
      final anon = _decodeConfigValue(_memoryFallback[_kSupabaseAnonKey]);
      final amap = _decodeConfigValue(_memoryFallback[_kAmapWebKey]);
      return config.copyWith(
        supabaseUrl: url != null ? AppConfig.normalizeSupabaseUrl(url) : null,
        supabaseAnonKey: anon != null ? AppConfig.normalizeKey(anon) : null,
        amapWebKey: amap != null ? AppConfig.normalizeKey(amap) : null,
      );
    }

    var url = _decodeConfigValue(await _readConfigRaw(_kSupabaseUrl));
    var anon = _decodeConfigValue(await _readConfigRaw(_kSupabaseAnonKey));
    var amap = _decodeConfigValue(await _readConfigRaw(_kAmapWebKey));

    // One-time transparent migration from legacy plaintext SharedPreferences
    // into encrypted FlutterSecureStorage.
    if (url == null || anon == null || amap == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (url == null && prefs.containsKey(_kSupabaseUrl)) {
          final legacy = AppConfig.normalizeSupabaseUrl(
            prefs.getString(_kSupabaseUrl) ?? '',
          );
          url = legacy;
          if (await _writeConfigRaw(_kSupabaseUrl, _encodeConfigValue(legacy))) {
            await prefs.remove(_kSupabaseUrl);
          }
        }
        if (anon == null && prefs.containsKey(_kSupabaseAnonKey)) {
          final legacy = AppConfig.normalizeKey(
            prefs.getString(_kSupabaseAnonKey) ?? '',
          );
          anon = legacy;
          if (await _writeConfigRaw(
            _kSupabaseAnonKey,
            _encodeConfigValue(legacy),
          )) {
            await prefs.remove(_kSupabaseAnonKey);
          }
        }
        if (amap == null && prefs.containsKey(_kAmapWebKey)) {
          final legacy = AppConfig.normalizeKey(
            prefs.getString(_kAmapWebKey) ?? '',
          );
          amap = legacy;
          if (await _writeConfigRaw(_kAmapWebKey, _encodeConfigValue(legacy))) {
            await prefs.remove(_kAmapWebKey);
          }
        }
      } catch (_) {
        // Ignore in headless tests without SharedPreferences channel.
      }
    }

    config = config.copyWith(
      supabaseUrl: url != null ? AppConfig.normalizeSupabaseUrl(url) : null,
      supabaseAnonKey: anon != null ? AppConfig.normalizeKey(anon) : null,
      amapWebKey: amap != null ? AppConfig.normalizeKey(amap) : null,
    );
    return config;
  }

  Future<void> saveRuntimeConfig({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required String amapWebKey,
  }) async {
    final cleanUrl = AppConfig.normalizeSupabaseUrl(supabaseUrl);
    final cleanAnon = AppConfig.normalizeKey(supabaseAnonKey);
    final cleanAmap = AppConfig.normalizeKey(amapWebKey);

    final encodedUrl = _encodeConfigValue(cleanUrl);
    final encodedAnon = _encodeConfigValue(cleanAnon);
    final encodedAmap = _encodeConfigValue(cleanAmap);

    if (inMemoryOnly) {
      _memoryFallback[_kSupabaseUrl] = encodedUrl;
      _memoryFallback[_kSupabaseAnonKey] = encodedAnon;
      _memoryFallback[_kAmapWebKey] = encodedAmap;
      return;
    }

    final wroteUrl = await _writeConfigRaw(_kSupabaseUrl, encodedUrl);
    final wroteAnon = await _writeConfigRaw(_kSupabaseAnonKey, encodedAnon);
    final wroteAmap = await _writeConfigRaw(_kAmapWebKey, encodedAmap);

    // Clean up legacy plaintext SharedPreferences copies once persisted to
    // FlutterSecureStorage, or fall back to SharedPreferences if secure storage
    // plugin is unavailable on a headless target.
    try {
      final prefs = await SharedPreferences.getInstance();
      if (wroteUrl) {
        await prefs.remove(_kSupabaseUrl);
      } else {
        await prefs.setString(_kSupabaseUrl, cleanUrl);
      }
      if (wroteAnon) {
        await prefs.remove(_kSupabaseAnonKey);
      } else {
        await prefs.setString(_kSupabaseAnonKey, cleanAnon);
      }
      if (wroteAmap) {
        await prefs.remove(_kAmapWebKey);
      } else {
        await prefs.setString(_kAmapWebKey, cleanAmap);
      }
    } catch (_) {
      // Ignore in headless tests.
    }
  }
}
