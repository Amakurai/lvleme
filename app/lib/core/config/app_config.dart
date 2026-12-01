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

  static const AppConfig fromEnvironment = AppConfig(
    supabaseUrl: String.fromEnvironment('SUPABASE_URL'),
    supabaseAnonKey: String.fromEnvironment('SUPABASE_ANON_KEY'),
    amapWebKey: String.fromEnvironment('AMAP_WEB_KEY'),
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
