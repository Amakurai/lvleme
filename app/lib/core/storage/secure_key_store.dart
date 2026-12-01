import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import '../crypto/e2ee_service.dart';

/// Persists X25519 private keys & derived couple keys strictly on-device inside
/// Android Keystore / iOS Keychain (with graceful in-memory fallback for tests).
class SecureKeyStore {
  SecureKeyStore({
    FlutterSecureStorage? storage,
    this.inMemoryOnly = false,
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final bool inMemoryOnly;
  final Map<String, String> _memoryFallback = {};

  static const _kPrivateKey = 'lv_x25519_priv';
  static const _kPublicKey = 'lv_x25519_pub';
  static const _kCoupleKey = 'lv_couple_aes_key';
  static const _kSupabaseUrl = 'lv_supabase_url';
  static const _kSupabaseAnonKey = 'lv_supabase_anon_key';
  static const _kAmapWebKey = 'lv_amap_web_key';

  Future<String?> _read(String key) async {
    if (inMemoryOnly) return _memoryFallback[key];
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return _memoryFallback[key];
    }
  }

  Future<void> _write(String key, String value) async {
    _memoryFallback[key] = value;
    if (inMemoryOnly) return;
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {
      // Fallback kept in memory when platform secure storage is unavailable.
    }
  }

  Future<void> _delete(String key) async {
    _memoryFallback.remove(key);
    if (inMemoryOnly) return;
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // Ignore when platform secure storage is unavailable.
    }
  }

  Future<IdentityKeyBundle?> loadIdentityKey() async {
    final priv = await _read(_kPrivateKey);
    final pub = await _read(_kPublicKey);
    if (priv == null || pub == null) return null;
    return IdentityKeyBundle(privateKeyB64: priv, publicKeyB64: pub);
  }

  Future<void> saveIdentityKey(IdentityKeyBundle bundle) async {
    await _write(_kPrivateKey, bundle.privateKeyB64);
    await _write(_kPublicKey, bundle.publicKeyB64);
  }

  Future<String?> loadCoupleKeyB64() => _read(_kCoupleKey);

  Future<void> saveCoupleKeyB64(String b64) => _write(_kCoupleKey, b64);

  Future<void> wipeCoupleSecret() async {
    await _delete(_kCoupleKey);
  }

  Future<AppConfig> loadRuntimeConfig() async {
    var config = AppConfig.fromEnvironment;
    if (inMemoryOnly) {
      final url = _memoryFallback[_kSupabaseUrl];
      final anon = _memoryFallback[_kSupabaseAnonKey];
      final amap = _memoryFallback[_kAmapWebKey];
      return config.copyWith(
        supabaseUrl: url,
        supabaseAnonKey: anon,
        amapWebKey: amap,
      );
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final url = prefs.getString(_kSupabaseUrl);
      final anon = prefs.getString(_kSupabaseAnonKey);
      final amap = prefs.getString(_kAmapWebKey);
      config = config.copyWith(
        supabaseUrl: (url != null && url.isNotEmpty) ? url : null,
        supabaseAnonKey: (anon != null && anon.isNotEmpty) ? anon : null,
        amapWebKey: (amap != null && amap.isNotEmpty) ? amap : null,
      );
    } catch (_) {
      // Ignore in headless tests.
    }
    return config;
  }

  Future<void> saveRuntimeConfig({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required String amapWebKey,
  }) async {
    final cleanUrl = supabaseUrl.trim();
    final cleanAnon = supabaseAnonKey.trim();
    final cleanAmap = amapWebKey.trim();
    _memoryFallback[_kSupabaseUrl] = cleanUrl;
    _memoryFallback[_kSupabaseAnonKey] = cleanAnon;
    _memoryFallback[_kAmapWebKey] = cleanAmap;
    if (inMemoryOnly) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSupabaseUrl, cleanUrl);
      await prefs.setString(_kSupabaseAnonKey, cleanAnon);
      await prefs.setString(_kAmapWebKey, cleanAmap);
    } catch (_) {
      // Ignore in headless tests.
    }
  }
}
