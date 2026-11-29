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
  final String amapWebKey;
  final String amapAndroidKey;
  final String amapIosKey;

  static const AppConfig fromEnvironment = AppConfig(
    supabaseUrl: String.fromEnvironment('SUPABASE_URL'),
    supabaseAnonKey: String.fromEnvironment('SUPABASE_ANON_KEY'),
    amapWebKey: String.fromEnvironment('AMAP_WEB_KEY'),
    amapAndroidKey: String.fromEnvironment('AMAP_ANDROID_KEY'),
    amapIosKey: String.fromEnvironment('AMAP_IOS_KEY'),
  );

  bool get hasSupabaseConfig =>
      supabaseUrl.trim().isNotEmpty && supabaseAnonKey.trim().isNotEmpty;

  bool get hasAmapKey =>
      amapWebKey.trim().isNotEmpty ||
      amapAndroidKey.trim().isNotEmpty ||
      amapIosKey.trim().isNotEmpty;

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
