import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'lv_illustrations.dart';

/// Signature 「绿了么 (LvLeMe)」 visual design tokens crafted for warm editorial
/// clarity, tactile hairline card borders, playful neon-lime accents, and
/// WCAG AA (>= 4.5:1) legibility across both Warm Paper Light and Warm Charcoal
/// Dark themes.
class LvColors {
  LvColors._();

  // Brand Lime Spectrum
  static const Color limePrimary = Color(0xFFB6F553);
  static const Color limeLight = Color(0xFFD8FB9B);
  static const Color limeBright = Color(0xFF8CE02E);
  static const Color limeDeep = Color(0xFF4CA810);
  static const Color limeTint = Color(0xFFE8FDD0);
  static const Color limeSoft = Color(0xFFEBF9D8);
  static const Color limeBubble = Color(0xFFE5F8C8);

  /// High-contrast botanical green text/icon token for [limeTint] / [limeSoft]
  /// surfaces (WCAG AA >= 5.2:1 on [limeTint]).
  static const Color limeText = Color(0xFF2B6B04);

  // Rich Editorial Ink & Neutrals (Light)
  static const Color charcoal = Color(0xFF171A18);
  static const Color ink = Color(0xFF171A18);
  static const Color charcoalSoft = Color(0xFF343B37);
  static const Color textPrimary = Color(0xFF171A18);
  static const Color textSecondary = Color(0xFF56605A);

  /// Deepened muted copy token (WCAG AA >= 5.0:1 on both white & [surfaceBg]).
  static const Color textMuted = Color(0xFF5D6660);

  // Warm Paper Cream Surfaces & Crisp Hairlines (Light)
  static const Color surfaceBg = Color(0xFFF6F7F2);
  static const Color surfaceWarm = Color(0xFFF6F7F2);
  static const Color surfaceElevated = Color(0xFFFAFBF7);
  static const Color cardWhite = Color(0xFFFFFFFF);
  static const Color cardBorder = Color(0xFFE3E7DE);
  static const Color hairline = Color(0xFFE3E7DE);
  static const Color divider = Color(0xFFEBEEE7);

  // Semantic Accents (Warm Coral, Mint, Alert)
  static const Color coral = Color(0xFFFF7A45);
  static const Color coralSoft = Color(0xFFFFF1EB);

  /// High-contrast burnt-coral text/icon token for [coralSoft] / [surfaceBg]
  /// surfaces (WCAG AA >= 4.5:1 on [coralSoft] and [surfaceBg], >= 5.0:1 on white).
  static const Color coralText = Color(0xFFC24515);

  static const Color stayPeach = Color(0xFFFF7A45);
  static const Color stayPeachSoft = Color(0xFFFFF1EB);
  static const Color moveGreenSoft = Color(0xFFEFF9E2);

  static const Color dangerRed = Color(0xFFE5484D);
  static const Color dangerSoft = Color(0xFFFFF0F0);
  static const Color dangerText = Color(0xFFC1272D);
  static const Color warningAmber = Color(0xFFE59A1A);
  static const Color infoBlue = Color(0xFF3B82F6);

  // Warm Charcoal Dark Palette
  static const Color darkSurfaceBg = Color(0xFF121513);
  static const Color darkCard = Color(0xFF1B201D);
  static const Color darkCardElevated = Color(0xFF232A26);
  static const Color darkHairline = Color(0x24FFFFFF);
  static const Color darkDivider = Color(0x1CFFFFFF);
  static const Color darkTextPrimary = Color(0xFFF0F4F1);
  static const Color darkTextSecondary = Color(0xFFA7B2AA);
  static const Color darkTextMuted = Color(0xFF8C9890);
  static const Color darkLimeTint = Color(0xFF243812);
  static const Color darkLimeText = Color(0xFFC8FA72);
  static const Color darkLimeBubble = Color(0xFF233614);
  static const Color darkCoralSoft = Color(0xFF3A1F16);
  static const Color darkCoralText = Color(0xFFFF986E);
  static const Color darkDangerSoft = Color(0xFF3A1B1E);
  static const Color darkDangerText = Color(0xFFFF8E92);

  // Curated Brand Gradients (restrained botanical lime)
  static const LinearGradient limeBannerGradient = LinearGradient(
    colors: [Color(0xFFECFBDA), Color(0xFFE1F7C5)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient darkLimeBannerGradient = LinearGradient(
    colors: [Color(0xFF213314), Color(0xFF1A2812)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient emergencyGradient = LinearGradient(
    colors: [Color(0xFFD4FA88), Color(0xFFB6F553)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  static const LinearGradient warmPaperGradient = LinearGradient(
    colors: [Color(0xFFF5FBE9), Color(0xFFF6F7F2)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  static const LinearGradient darkWarmPaperGradient = LinearGradient(
    colors: [Color(0xFF18201B), Color(0xFF121513)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Computes the WCAG 2.1 contrast ratio between [foreground] and [background].
  static double contrastRatio(Color foreground, Color background) {
    final fg = foreground.a < 1.0
        ? Color.alphaBlend(foreground, background)
        : foreground;
    final l1 = fg.computeLuminance();
    final l2 = background.computeLuminance();
    final lighter = math.max(l1, l2);
    final darker = math.min(l1, l2);
    return (lighter + 0.05) / (darker + 0.05);
  }
}

/// Theme-aware semantic token bundle resolved from [Brightness], enabling every
/// screen to adapt to Warm Paper Light and Warm Charcoal Dark in one line via
/// [LvThemeContextX].
@immutable
class LvAdaptiveColors {
  const LvAdaptiveColors({
    required this.isDark,
    required this.surfaceBg,
    required this.card,
    required this.cardElevated,
    required this.hairline,
    required this.divider,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.limeTint,
    required this.limeBubble,
    required this.limeText,
    required this.coralSoft,
    required this.coralText,
    required this.dangerSoft,
    required this.dangerText,
    required this.limeBannerGradient,
    required this.warmPaperGradient,
  });

  final bool isDark;
  final Color surfaceBg;
  final Color card;
  final Color cardElevated;
  final Color hairline;
  final Color divider;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color limeTint;
  final Color limeBubble;
  final Color limeText;
  final Color coralSoft;
  final Color coralText;
  final Color dangerSoft;
  final Color dangerText;
  final LinearGradient limeBannerGradient;
  final LinearGradient warmPaperGradient;

  static const LvAdaptiveColors light = LvAdaptiveColors(
    isDark: false,
    surfaceBg: LvColors.surfaceBg,
    card: LvColors.cardWhite,
    cardElevated: LvColors.surfaceElevated,
    hairline: LvColors.hairline,
    divider: LvColors.divider,
    textPrimary: LvColors.textPrimary,
    textSecondary: LvColors.textSecondary,
    textMuted: LvColors.textMuted,
    limeTint: LvColors.limeTint,
    limeBubble: LvColors.limeBubble,
    limeText: LvColors.limeText,
    coralSoft: LvColors.coralSoft,
    coralText: LvColors.coralText,
    dangerSoft: LvColors.dangerSoft,
    dangerText: LvColors.dangerText,
    limeBannerGradient: LvColors.limeBannerGradient,
    warmPaperGradient: LvColors.warmPaperGradient,
  );

  static const LvAdaptiveColors dark = LvAdaptiveColors(
    isDark: true,
    surfaceBg: LvColors.darkSurfaceBg,
    card: LvColors.darkCard,
    cardElevated: LvColors.darkCardElevated,
    hairline: LvColors.darkHairline,
    divider: LvColors.darkDivider,
    textPrimary: LvColors.darkTextPrimary,
    textSecondary: LvColors.darkTextSecondary,
    textMuted: LvColors.darkTextMuted,
    limeTint: LvColors.darkLimeTint,
    limeBubble: LvColors.darkLimeBubble,
    limeText: LvColors.darkLimeText,
    coralSoft: LvColors.darkCoralSoft,
    coralText: LvColors.darkCoralText,
    dangerSoft: LvColors.darkDangerSoft,
    dangerText: LvColors.darkDangerText,
    limeBannerGradient: LvColors.darkLimeBannerGradient,
    warmPaperGradient: LvColors.darkWarmPaperGradient,
  );

  static LvAdaptiveColors fromBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static LvAdaptiveColors of(BuildContext context) =>
      fromBrightness(Theme.of(context).brightness);
}

/// Concise one-line theme token accessors on [BuildContext].
extension LvThemeContextX on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  LvAdaptiveColors get lvColors => LvAdaptiveColors.of(this);

  Color get lvSurfaceBg => lvColors.surfaceBg;
  Color get lvCard => lvColors.card;
  Color get lvCardElevated => lvColors.cardElevated;
  Color get lvHairline => lvColors.hairline;
  Color get lvDivider => lvColors.divider;
  Color get lvTextPrimary => lvColors.textPrimary;
  Color get lvTextSecondary => lvColors.textSecondary;
  Color get lvTextMuted => lvColors.textMuted;
  Color get lvLimeTint => lvColors.limeTint;
  Color get lvLimeBubble => lvColors.limeBubble;
  Color get lvLimeText => lvColors.limeText;
  Color get lvCoralSoft => lvColors.coralSoft;
  Color get lvCoralText => lvColors.coralText;
  Color get lvDangerSoft => lvColors.dangerSoft;
  Color get lvDangerText => lvColors.dangerText;
}

class LvTheme {
  LvTheme._();

  static ThemeData get lightTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: LvColors.limePrimary,
      brightness: Brightness.light,
      primary: LvColors.charcoal,
      onPrimary: Colors.white,
      secondary: LvColors.limePrimary,
      onSecondary: LvColors.charcoal,
      tertiary: LvColors.coral,
      onTertiary: LvColors.charcoal,
      surface: LvColors.surfaceBg,
      onSurface: LvColors.textPrimary,
      onSurfaceVariant: LvColors.textSecondary,
      surfaceContainerLowest: LvColors.cardWhite,
      surfaceContainerLow: LvColors.surfaceElevated,
      surfaceContainer: LvColors.surfaceBg,
      outline: LvColors.cardBorder,
      outlineVariant: LvColors.divider,
      error: LvColors.dangerRed,
      onError: Colors.white,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: LvColors.surfaceBg,
      canvasColor: LvColors.cardWhite,
      splashColor: LvColors.limePrimary.withValues(alpha: 0.18),
      highlightColor: LvColors.limePrimary.withValues(alpha: 0.10),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        foregroundColor: LvColors.textPrimary,
        titleTextStyle: TextStyle(
          color: LvColors.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: LvColors.cardWhite,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: LvColors.cardBorder, width: 1),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: LvColors.divider,
        thickness: 1,
        space: 1,
      ),
      listTileTheme: const ListTileThemeData(
        textColor: LvColors.textPrimary,
        iconColor: LvColors.textSecondary,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: LvColors.surfaceBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: LvColors.cardWhite,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: const TextStyle(
          color: LvColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: const TextStyle(
          color: LvColors.textSecondary,
          fontSize: 14,
          height: 1.45,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: LvColors.cardBorder, width: 1),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: LvColors.charcoal,
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: LvColors.charcoal,
          foregroundColor: Colors.white,
          elevation: 0,
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: LvColors.charcoal,
          side: const BorderSide(color: LvColors.cardBorder, width: 1.2),
          backgroundColor: LvColors.cardWhite,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: LvColors.textSecondary,
          minimumSize: const Size(44, 44),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return LvColors.surfaceBg.withValues(alpha: 0.6);
            }
            if (states.contains(WidgetState.selected)) {
              return LvColors.charcoal;
            }
            return LvColors.surfaceBg;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return LvColors.textMuted.withValues(alpha: 0.55);
            }
            if (states.contains(WidgetState.selected)) {
              return Colors.white;
            }
            return LvColors.textSecondary;
          }),
          iconColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return LvColors.limePrimary;
            }
            return LvColors.textSecondary;
          }),
          side: WidgetStateProperty.all(
            const BorderSide(color: LvColors.cardBorder, width: 1.0),
          ),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          minimumSize: WidgetStateProperty.all(const Size(0, 44)),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          ),
          textStyle: WidgetStateProperty.all(
            const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          overlayColor: WidgetStateProperty.all(
            LvColors.limePrimary.withValues(alpha: 0.14),
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return LvColors.textMuted.withValues(alpha: 0.45);
          }
          if (states.contains(WidgetState.selected)) {
            return LvColors.charcoal;
          }
          return LvColors.textMuted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return LvColors.divider;
          }
          if (states.contains(WidgetState.selected)) {
            return LvColors.limePrimary;
          }
          return LvColors.surfaceBg;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return LvColors.limeDeep.withValues(alpha: 0.35);
          }
          return LvColors.cardBorder;
        }),
        trackOutlineWidth: WidgetStateProperty.all(1.2),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: LvColors.cardWhite,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        hintStyle: const TextStyle(
          color: LvColors.textMuted,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        labelStyle: const TextStyle(
          color: LvColors.textSecondary,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        helperStyle: const TextStyle(
          color: LvColors.textMuted,
          fontSize: 12,
        ),
        counterStyle: const TextStyle(
          color: LvColors.textMuted,
          fontSize: 11.5,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.charcoal, width: 1.6),
        ),
      ),
    );
  }

  /// Warm Charcoal Dark Theme matching [lightTheme]'s editorial craft, crisp
  /// translucent hairlines, neon-lime focus accents, and WCAG AA readability.
  static ThemeData get darkTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: LvColors.limePrimary,
      brightness: Brightness.dark,
      primary: LvColors.limePrimary,
      onPrimary: LvColors.charcoal,
      secondary: LvColors.limeBright,
      onSecondary: LvColors.charcoal,
      tertiary: LvColors.coral,
      onTertiary: LvColors.charcoal,
      surface: LvColors.darkSurfaceBg,
      onSurface: LvColors.darkTextPrimary,
      onSurfaceVariant: LvColors.darkTextSecondary,
      surfaceContainerLowest: LvColors.darkSurfaceBg,
      surfaceContainerLow: LvColors.darkCard,
      surfaceContainer: LvColors.darkCard,
      surfaceContainerHigh: LvColors.darkCardElevated,
      surfaceContainerHighest: LvColors.darkCardElevated,
      outline: LvColors.darkHairline,
      outlineVariant: LvColors.darkDivider,
      error: LvColors.darkDangerText,
      onError: LvColors.charcoal,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: LvColors.darkSurfaceBg,
      canvasColor: LvColors.darkCard,
      splashColor: LvColors.limePrimary.withValues(alpha: 0.14),
      highlightColor: LvColors.limePrimary.withValues(alpha: 0.08),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        foregroundColor: LvColors.darkTextPrimary,
        titleTextStyle: TextStyle(
          color: LvColors.darkTextPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: LvColors.darkCard,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: LvColors.darkHairline, width: 1),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: LvColors.darkDivider,
        thickness: 1,
        space: 1,
      ),
      listTileTheme: const ListTileThemeData(
        textColor: LvColors.darkTextPrimary,
        iconColor: LvColors.darkTextSecondary,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: LvColors.darkCard,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: LvColors.darkCard,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: const TextStyle(
          color: LvColors.darkTextPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: const TextStyle(
          color: LvColors.darkTextSecondary,
          fontSize: 14,
          height: 1.45,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: LvColors.darkHairline, width: 1),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: LvColors.darkCardElevated,
        contentTextStyle: const TextStyle(
          color: LvColors.darkTextPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: LvColors.darkHairline, width: 1),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: LvColors.limePrimary,
          foregroundColor: LvColors.charcoal,
          elevation: 0,
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: LvColors.darkTextPrimary,
          side: const BorderSide(color: LvColors.darkHairline, width: 1.2),
          backgroundColor: LvColors.darkCardElevated,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: LvColors.darkTextSecondary,
          minimumSize: const Size(44, 44),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return LvColors.darkCard.withValues(alpha: 0.6);
            }
            if (states.contains(WidgetState.selected)) {
              return LvColors.limePrimary;
            }
            return LvColors.darkCardElevated;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return LvColors.darkTextMuted.withValues(alpha: 0.55);
            }
            if (states.contains(WidgetState.selected)) {
              return LvColors.charcoal;
            }
            return LvColors.darkTextSecondary;
          }),
          iconColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return LvColors.charcoal;
            }
            return LvColors.darkTextSecondary;
          }),
          side: WidgetStateProperty.all(
            const BorderSide(color: LvColors.darkHairline, width: 1.0),
          ),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          minimumSize: WidgetStateProperty.all(const Size(0, 44)),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          ),
          textStyle: WidgetStateProperty.all(
            const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          overlayColor: WidgetStateProperty.all(
            LvColors.limePrimary.withValues(alpha: 0.14),
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return LvColors.darkTextMuted.withValues(alpha: 0.45);
          }
          if (states.contains(WidgetState.selected)) {
            return LvColors.charcoal;
          }
          return LvColors.darkTextMuted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return LvColors.darkCard;
          }
          if (states.contains(WidgetState.selected)) {
            return LvColors.limePrimary;
          }
          return LvColors.darkCardElevated;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.transparent;
          }
          return LvColors.darkHairline;
        }),
        trackOutlineWidth: WidgetStateProperty.all(1.2),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: LvColors.darkCardElevated,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        hintStyle: const TextStyle(
          color: LvColors.darkTextMuted,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        labelStyle: const TextStyle(
          color: LvColors.darkTextSecondary,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        helperStyle: const TextStyle(
          color: LvColors.darkTextMuted,
          fontSize: 12,
        ),
        counterStyle: const TextStyle(
          color: LvColors.darkTextMuted,
          fontSize: 11.5,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.darkHairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.darkHairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: LvColors.limePrimary, width: 1.6),
        ),
      ),
    );
  }
}

/// Tactile editorial surface card with crisp hairline border and subtle depth.
/// Automatically adapts surface fill, border hairline, and shadow depth to the
/// active light/dark theme when [color] / [borderColor] are not overridden.
class LvSurfaceCard extends StatelessWidget {
  const LvSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.color,
    this.gradient,
    this.radius = 22,
    this.borderColor,
    this.borderWidth = 1.0,
    this.elevated = true,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final Color? color;
  final Gradient? gradient;
  final double radius;
  final Color? borderColor;
  final double borderWidth;
  final bool elevated;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final resolvedColor = color ?? adaptive.card;
    final resolvedBorder = borderColor ??
        (gradient != null
            ? (adaptive.isDark
                ? LvColors.limePrimary.withValues(alpha: 0.24)
                : LvColors.limeDeep.withValues(alpha: 0.16))
            : adaptive.hairline);

    final decoration = BoxDecoration(
      color: gradient == null ? resolvedColor : null,
      gradient: gradient,
      borderRadius: BorderRadius.circular(radius),
      border: borderWidth > 0
          ? Border.all(color: resolvedBorder, width: borderWidth)
          : null,
      boxShadow: elevated
          ? [
              BoxShadow(
                color: adaptive.isDark
                    ? Colors.black.withValues(alpha: 0.26)
                    : LvColors.charcoal.withValues(alpha: 0.025),
                blurRadius: adaptive.isDark ? 10 : 6,
                offset: const Offset(0, 2),
              ),
            ]
          : null,
    );

    if (onTap != null) {
      return Padding(
        padding: margin ?? EdgeInsets.zero,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
          child: Ink(
            decoration: decoration,
            child: InkWell(
              borderRadius: BorderRadius.circular(radius),
              onTap: onTap,
              child: Padding(
                padding: padding,
                child: child,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: margin,
      decoration: decoration,
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

/// Backward-compatible rounded surface card upgraded to crisp hairline borders,
/// automatic dark-theme adaptation, and warm tactile depth.
class LvCard extends StatelessWidget {
  const LvCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
    this.gradient,
    this.radius = 22,
    this.borderColor,
    this.showBorder = true,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final Gradient? gradient;
  final double radius;
  final Color? borderColor;
  final bool showBorder;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return LvSurfaceCard(
      padding: padding,
      color: color,
      gradient: gradient,
      radius: radius,
      borderColor: borderColor,
      borderWidth: showBorder ? 1.0 : 0.0,
      onTap: onTap,
      child: child,
    );
  }
}

/// Tactile pill/rounded button with subtle physical press-scale feedback,
/// accessible Semantics, and comfortable >= 44dp touch targets that expand
/// gracefully under large system font scales without vertical clipping.
class LvTactileButton extends StatefulWidget {
  const LvTactileButton({
    super.key,
    required this.onPressed,
    this.label,
    this.child,
    this.icon,
    this.leading,
    this.backgroundColor,
    this.foregroundColor,
    this.borderColor,
    this.gradient,
    this.radius = 999,
    this.height,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
    this.expanded = false,
    this.loading = false,
    this.pressScale = 0.965,
    this.semanticLabel,
    this.semanticHint,
  }) : assert(
          label != null || child != null,
          'Provide either label or child to LvTactileButton.',
        );

  final VoidCallback? onPressed;
  final String? label;
  final Widget? child;
  final IconData? icon;
  final Widget? leading;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? borderColor;
  final Gradient? gradient;
  final double radius;
  final double? height;
  final EdgeInsetsGeometry padding;
  final bool expanded;
  final bool loading;
  final double pressScale;
  final String? semanticLabel;
  final String? semanticHint;

  @override
  State<LvTactileButton> createState() => _LvTactileButtonState();
}

class _LvTactileButtonState extends State<LvTactileButton> {
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null && !widget.loading;

  void _setPressed(bool value) {
    if (!_enabled || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final resolvedBg = widget.backgroundColor ??
        (isDark ? LvColors.limePrimary : LvColors.charcoal);
    final resolvedFg = widget.foregroundColor ??
        (widget.backgroundColor == null && isDark
            ? LvColors.charcoal
            : Colors.white);

    final effectiveBg =
        _enabled ? resolvedBg : resolvedBg.withValues(alpha: 0.45);
    final effectiveFg =
        _enabled ? resolvedFg : resolvedFg.withValues(alpha: 0.72);
    final minHeight = math.max(44.0, widget.height ?? 46.0);

    final inner = widget.child ??
        Row(
          mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (widget.loading) ...[
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: effectiveFg,
                ),
              ),
              const SizedBox(width: 8),
            ] else if (widget.leading != null) ...[
              widget.leading!,
              const SizedBox(width: 8),
            ] else if (widget.icon != null) ...[
              Icon(widget.icon, size: 18, color: effectiveFg),
              const SizedBox(width: 7),
            ],
            if (widget.label != null)
              Flexible(
                child: Text(
                  widget.label!,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: effectiveFg,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
              ),
          ],
        );

    final buttonBody = AnimatedScale(
      scale: _pressed ? widget.pressScale : 1.0,
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOutCubic,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        constraints: BoxConstraints(
          minHeight: minHeight,
          minWidth: 44.0,
        ),
        width: widget.expanded ? double.infinity : null,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: widget.gradient == null ? effectiveBg : null,
          gradient: _enabled ? widget.gradient : null,
          borderRadius: BorderRadius.circular(widget.radius),
          border: widget.borderColor != null
              ? Border.all(color: widget.borderColor!, width: 1.0)
              : null,
        ),
        alignment: Alignment.center,
        child: inner,
      ),
    );

    final useExplicitSemantics =
        widget.semanticLabel != null || widget.child == null;

    return Semantics(
      container: true,
      button: true,
      enabled: _enabled,
      label: useExplicitSemantics ? (widget.semanticLabel ?? widget.label) : null,
      hint: widget.semanticHint,
      onTap: useExplicitSemantics && _enabled ? widget.onPressed : null,
      excludeSemantics: useExplicitSemantics,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _enabled ? (_) => _setPressed(true) : null,
        onTapUp: _enabled ? (_) => _setPressed(false) : null,
        onTapCancel: _enabled ? () => _setPressed(false) : null,
        onTap: _enabled ? widget.onPressed : null,
        child: buttonBody,
      ),
    );
  }
}

/// Editorial section heading row with optional subtitle, badge, and trailing
/// action. Automatically adapts typography and badge tokens to light/dark mode.
class LvSectionHeader extends StatelessWidget {
  const LvSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.badge,
    this.leading,
    this.trailing,
    this.padding = const EdgeInsets.only(bottom: 10),
  });

  final String title;
  final String? subtitle;
  final String? badge;
  final Widget? leading;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: adaptive.textPrimary,
                        ),
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 8),
                      LvPillBadge(
                        label: badge!,
                        backgroundColor: adaptive.limeTint,
                        foregroundColor: adaptive.limeText,
                        fontSize: 10.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                      ),
                    ],
                  ],
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: adaptive.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Compact pill badge used on map pins, status bars, and reports.
/// Automatically adapts its default appearance to light/dark theme when
/// [backgroundColor] / [foregroundColor] are omitted.
class LvPillBadge extends StatelessWidget {
  const LvPillBadge({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.backgroundColor,
    this.foregroundColor,
    this.borderColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    this.fontSize = 11,
    this.elevated = false,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? borderColor;
  final EdgeInsetsGeometry padding;
  final double fontSize;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final resolvedBg = backgroundColor ??
        (adaptive.isDark ? LvColors.darkCardElevated : LvColors.charcoal);
    final resolvedFg = foregroundColor ??
        (backgroundColor == null && adaptive.isDark
            ? LvColors.darkTextPrimary
            : Colors.white);
    final resolvedBorder = borderColor ??
        (backgroundColor == null && adaptive.isDark ? adaptive.hairline : null);

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: resolvedBg,
        borderRadius: BorderRadius.circular(999),
        border: resolvedBorder != null
            ? Border.all(color: resolvedBorder, width: 1)
            : null,
        boxShadow: elevated
            ? [
                BoxShadow(
                  color: adaptive.isDark
                      ? Colors.black.withValues(alpha: 0.30)
                      : LvColors.charcoal.withValues(alpha: 0.08),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 4),
          ] else if (icon != null) ...[
            Icon(icon, size: fontSize + 2, color: resolvedFg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: resolvedFg,
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Unified consumer-grade confirmation dialog for triggering an emergency ring
/// alert to a partner, shared across Live Map and Chat screens.
///
/// Returns `true` when [onConfirm] succeeds and the dialog closes, or `false`
/// when the user cancels or dismisses the dialog.
Future<bool> showLvEmergencyConfirmDialog(
  BuildContext context, {
  required String partnerName,
  String initialMessage = '联系不上你啦，看到马上回我一下！',
  required Future<void> Function(String message) onConfirm,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => _LvEmergencyConfirmDialog(
      partnerName: partnerName,
      initialMessage: initialMessage,
      onConfirm: onConfirm,
    ),
  );
  return result ?? false;
}

class _LvEmergencyConfirmDialog extends StatefulWidget {
  const _LvEmergencyConfirmDialog({
    required this.partnerName,
    required this.initialMessage,
    required this.onConfirm,
  });

  final String partnerName;
  final String initialMessage;
  final Future<void> Function(String message) onConfirm;

  @override
  State<_LvEmergencyConfirmDialog> createState() =>
      _LvEmergencyConfirmDialogState();
}

class _LvEmergencyConfirmDialogState extends State<_LvEmergencyConfirmDialog> {
  static const List<String> _quickPresets = [
    '联系不上你啦，看到马上回我一下！',
    '有急事找你，请立刻回复我！',
    '有点担心你，快给我报个平安～',
  ];

  late final TextEditingController _controller;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialMessage);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _applyPreset(String preset) {
    if (_submitting) return;
    _controller
      ..text = preset
      ..selection = TextSelection.collapsed(offset: preset.length);
    setState(() {
      _errorText = null;
    });
  }

  Future<void> _handleConfirm() async {
    if (_submitting) return;
    final trimmed = _controller.text.trim();
    final fallback = widget.initialMessage.trim().isNotEmpty
        ? widget.initialMessage.trim()
        : '联系不上你啦，看到马上回我一下！';
    final message = trimmed.isNotEmpty ? trimmed : fallback;

    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await widget.onConfirm(message);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = '发送紧急提醒失败，请稍后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    final displayName = widget.partnerName.trim().isEmpty
        ? '另一半'
        : widget.partnerName.trim();
    final currentText = _controller.text.trim();

    return PopScope(
      canPop: !_submitting,
      child: Dialog(
        backgroundColor: adaptive.card,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
          side: BorderSide(color: adaptive.hairline, width: 1),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: adaptive.coralSoft,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: adaptive.coralText.withValues(alpha: 0.18),
                          width: 1,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: const LvRingingBellIllustration(size: 36),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LvPillBadge(
                            label: '紧急响铃提醒',
                            icon: Icons.notifications_active_rounded,
                            backgroundColor: adaptive.coralSoft,
                            foregroundColor: adaptive.coralText,
                            fontSize: 10.5,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '立即呼叫 $displayName',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: adaptive.textPrimary,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: adaptive.coralSoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: adaptive.coralText.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1.5),
                        child: Icon(
                          Icons.volume_up_rounded,
                          size: 16,
                          color: adaptive.coralText,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '即使 $displayName 的手机处于静音状态，也会收到全屏强响铃与震动提醒，确认现在呼叫吗？',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.45,
                            fontWeight: FontWeight.w500,
                            color: adaptive.coralText,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '快捷紧急留言',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: adaptive.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final preset in _quickPresets)
                      _EmergencyPresetChip(
                        label: preset,
                        selected: currentText == preset,
                        enabled: !_submitting,
                        onTap: () => _applyPreset(preset),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('lv-emergency-dialog-input'),
                  controller: _controller,
                  enabled: !_submitting,
                  maxLength: 60,
                  minLines: 1,
                  maxLines: 2,
                  style: TextStyle(
                    fontSize: 14,
                    color: adaptive.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                  onChanged: (_) => setState(() => _errorText = null),
                  decoration: InputDecoration(
                    hintText: '写一句简短的紧急留言...',
                    filled: true,
                    fillColor: adaptive.cardElevated,
                  ),
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: adaptive.dangerSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: adaptive.dangerText,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _errorText!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: adaptive.dangerText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: LvTactileButton(
                        key: const ValueKey('lv-emergency-dialog-cancel'),
                        expanded: true,
                        label: '先不发',
                        backgroundColor: adaptive.cardElevated,
                        foregroundColor: adaptive.textPrimary,
                        borderColor: adaptive.hairline,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        onPressed: _submitting
                            ? null
                            : () => Navigator.of(context).pop(false),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 3,
                      child: LvTactileButton(
                        key: const ValueKey('lv-emergency-dialog-confirm'),
                        expanded: true,
                        loading: _submitting,
                        icon: Icons.notifications_active_rounded,
                        label: _submitting ? '正在呼叫...' : '立即响铃呼叫',
                        backgroundColor: LvColors.limePrimary,
                        foregroundColor: LvColors.charcoal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        onPressed: _submitting ? null : _handleConfirm,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmergencyPresetChip extends StatelessWidget {
  const _EmergencyPresetChip({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final adaptive = context.lvColors;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? adaptive.limeTint : adaptive.cardElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? adaptive.limeText.withValues(alpha: 0.40)
                  : adaptive.hairline,
              width: 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? adaptive.limeText : adaptive.textSecondary,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}
