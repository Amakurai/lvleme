import 'dart:convert';

/// Application-wide runtime configuration.
///
/// Supports zero-key local demo mode out of the box, or real zero-cost
/// Supabase cloud / self-hosted sync via `--dart-define` or runtime settings.
class AppConfig {
  const AppConfig({
    this.supabaseUrl = '',
    this.supabaseAnonKey = '',
    this.amapWebKey = '',
    this.amapAndroidKey = '',
    this.amapIosKey = '',
  });

  final String supabaseUrl;
  final String supabaseAnonKey;

  /// Optional AMap Web REST key used for reverse geocoding.
  final String amapWebKey;

  /// Legacy placeholder retained for backward constructor compatibility only.
  /// Not consumed by the tile-based map renderer and excluded from [hasAmapKey].
  final String amapAndroidKey;

  /// Legacy placeholder retained for backward constructor compatibility only.
  /// Not consumed by the tile-based map renderer and excluded from [hasAmapKey].
  final String amapIosKey;

  static const String _envSupabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _envSupabaseAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String _envAmapWebKey = String.fromEnvironment('AMAP_WEB_KEY');

  static final RegExp _whitespacePattern =
      RegExp(r'[\s\u200B-\u200D\uFEFF]+');
  static final RegExp _supabaseApiSuffixPattern = RegExp(
    r'/(?:rest|auth|realtime)/v1/?$',
    caseSensitive: false,
  );

  /// Strips all leading, trailing, and accidentally pasted whitespace/newlines
  /// (including zero-width spaces / BOM) from API keys and tokens.
  static String normalizeKey(String raw) =>
      raw.replaceAll(_whitespacePattern, '');

  /// Normalizes a user-pasted Supabase Project URL or self-hosted base URL.
  ///
  /// - Removes all leading/trailing and accidentally pasted whitespace/newlines.
  /// - Trims trailing slashes (without corrupting bare scheme prefixes).
  /// - Automatically strips accidentally copied Supabase API subpaths such as
  ///   `/rest/v1`, `/rest/v1/`, `/auth/v1`, or `/realtime/v1` (case-insensitive).
  static String normalizeSupabaseUrl(String raw) {
    var cleaned = raw.replaceAll(_whitespacePattern, '');
    if (cleaned.isEmpty) return '';

    while (cleaned.endsWith('/') && !cleaned.endsWith('://')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }

    while (_supabaseApiSuffixPattern.hasMatch(cleaned)) {
      cleaned = cleaned.replaceFirst(_supabaseApiSuffixPattern, '');
      while (cleaned.endsWith('/') && !cleaned.endsWith('://')) {
        cleaned = cleaned.substring(0, cleaned.length - 1);
      }
    }

    return cleaned;
  }

  /// Returns `true` when [normalized] is a valid `http` or `https` URL with a
  /// non-empty authority/host and no embedded whitespace.
  static bool isValidHttpUrl(String normalized) {
    final trimmed = normalized.trim();
    if (trimmed.isEmpty || _whitespacePattern.hasMatch(trimmed)) {
      return false;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'https' || scheme == 'http') &&
        uri.hasAuthority &&
        uri.host.isNotEmpty;
  }

  /// Returns `true` when [raw] looks like an admin/privileged Supabase secret
  /// key (`sb_secret_*` or a 3-part JWT carrying `"role":"service_role"`),
  /// which MUST NEVER be pasted into a client app.
  static bool isForbiddenSecretKey(String raw) {
    final cleaned = normalizeKey(raw);
    if (cleaned.isEmpty) return false;
    if (cleaned.toLowerCase().startsWith('sb_secret_')) {
      return true;
    }

    final parts = cleaned.split('.');
    if (parts.length != 3 ||
        parts[0].isEmpty ||
        parts[1].isEmpty ||
        parts[2].isEmpty) {
      return false;
    }

    try {
      final normalizedPayload = base64Url.normalize(parts[1]);
      final payloadText = utf8.decode(base64Url.decode(normalizedPayload));
      try {
        final decoded = jsonDecode(payloadText);
        if (decoded is Map) {
          final role = decoded['role'];
          if (role is String &&
              role.trim().toLowerCase() == 'service_role') {
            return true;
          }
          return false;
        }
      } catch (_) {
        // Fall through to raw substring check if payload isn't strict JSON.
      }
      return RegExp(
        r'"role"\s*:\s*"service_role"',
        caseSensitive: false,
      ).hasMatch(payloadText);
    } catch (_) {
      return false;
    }
  }

  static final AppConfig fromEnvironment = AppConfig(
    supabaseUrl: normalizeSupabaseUrl(_envSupabaseUrl),
    supabaseAnonKey: normalizeKey(_envSupabaseAnonKey),
    amapWebKey: normalizeKey(_envAmapWebKey),
  );

  bool get hasSupabaseConfig =>
      supabaseUrl.trim().isNotEmpty && supabaseAnonKey.trim().isNotEmpty;

  /// Whether a usable AMap Web REST key is configured for reverse geocoding.
  bool get hasAmapWebKey => amapWebKey.trim().isNotEmpty;

  /// Backward-compatible alias for [hasAmapWebKey].
  ///
  /// Intentionally ignores unused legacy [amapAndroidKey] / [amapIosKey]
  /// placeholders so callers are not misled when only native keys were set.
  bool get hasAmapKey => hasAmapWebKey;

  AppConfig copyWith({
    String? supabaseUrl,
    String? supabaseAnonKey,
    String? amapWebKey,
    String? amapAndroidKey,
    String? amapIosKey,
  }) {
    return AppConfig(
      supabaseUrl: supabaseUrl ?? this.supabaseUrl,
      supabaseAnonKey: supabaseAnonKey ?? this.supabaseAnonKey,
      amapWebKey: amapWebKey ?? this.amapWebKey,
      amapAndroidKey: amapAndroidKey ?? this.amapAndroidKey,
      amapIosKey: amapIosKey ?? this.amapIosKey,
    );
  }
}
