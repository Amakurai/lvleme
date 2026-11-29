import 'package:material_ui/material_ui.dart';

/// Signature 「绿了么 (LvLeMe)」 visual design tokens crafted for warm editorial
/// clarity, tactile hairline card borders, and playful neon-lime accents.
class LvColors {
  LvColors._();

  // Brand Lime Spectrum
  static const Color limePrimary = Color(0xFFB6F553);
  static const Color limeLight = Color(0xFFD8FB9B);
  static const Color limeBright = Color(0xFF9AF238);
  static const Color limeDeep = Color(0xFF4CA810);
  static const Color limeTint = Color(0xFFE8FDD0);
  static const Color limeSoft = Color(0xFFE8FDD0);

  // Rich Editorial Ink & Neutrals
  static const Color charcoal = Color(0xFF171A18);
  static const Color ink = Color(0xFF171A18);
  static const Color charcoalSoft = Color(0xFF2B302D);
  static const Color textPrimary = Color(0xFF171A18);
  static const Color textSecondary = Color(0xFF5F6862);
  static const Color textMuted = Color(0xFF939C96);

  // Warm Paper Cream Surfaces & Tactile Hairlines
  static const Color surfaceBg = Color(0xFFF6F7F2);
  static const Color surfaceWarm = Color(0xFFF6F7F2);
  static const Color surfaceElevated = Color(0xFFFCFDF9);
  static const Color cardWhite = Color(0xFFFFFFFF);
  static const Color cardBorder = Color(0x12000000);
  static const Color hairline = Color(0x12000000);
  static const Color divider = Color(0xFFE7EAE2);

  // Semantic Accents (Warm Coral, Mint, Alert)
  static const Color coral = Color(0xFFFF7A45);
  static const Color coralSoft = Color(0xFFFFEFE7);
  static const Color stayPeach = Color(0xFFFF7A45);
  static const Color stayPeachSoft = Color(0xFFFFEFE7);
  static const Color moveGreenSoft = Color(0xFFE8FDD0);

  static const Color dangerRed = Color(0xFFE94B4B);
  static const Color dangerSoft = Color(0xFFFFEBEB);
  static const Color warningAmber = Color(0xFFF5A623);
  static const Color infoBlue = Color(0xFF3B82F6);

  // Curated Brand Gradients
  static const LinearGradient limeBannerGradient = LinearGradient(
    colors: [Color(0xFFCEFD78), Color(0xFFB6F553), Color(0xFF9EF03B)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient emergencyGradient = LinearGradient(
    colors: [Color(0xFFDDFD8A), Color(0xFFB6F553), Color(0xFF96EE34)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  static const LinearGradient warmPaperGradient = LinearGradient(
    colors: [Color(0xFFEEFDD9), Color(0xFFF6F7F2)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );
}

class LvTheme {
  LvTheme._();

  static ThemeData get lightTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: LvColors.limePrimary,
      brightness: Brightness.light,
      primary: LvColors.charcoal,
      secondary: LvColors.limePrimary,
      tertiary: LvColors.coral,
      surface: LvColors.surfaceBg,
      error: LvColors.dangerRed,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: LvColors.surfaceBg,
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
          fontSize: 18,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: LvColors.cardWhite,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: LvColors.cardBorder, width: 1),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: LvColors.divider,
        thickness: 1,
        space: 1,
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
}

/// Tactile editorial surface card with crisp hairline border and subtle depth.
class LvSurfaceCard extends StatelessWidget {
  const LvSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.color = LvColors.cardWhite,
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
  final Color color;
  final Gradient? gradient;
  final double radius;
  final Color? borderColor;
  final double borderWidth;
  final bool elevated;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final resolvedBorder = borderColor ??
        (gradient != null
            ? LvColors.charcoal.withValues(alpha: 0.08)
            : LvColors.cardBorder);

    final decoration = BoxDecoration(
      color: gradient == null ? color : null,
      gradient: gradient,
      borderRadius: BorderRadius.circular(radius),
      border: borderWidth > 0
          ? Border.all(color: resolvedBorder, width: borderWidth)
          : null,
      boxShadow: elevated
          ? [
              BoxShadow(
                color: LvColors.charcoal.withValues(alpha: 0.035),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
              BoxShadow(
                color: LvColors.charcoal.withValues(alpha: 0.02),
                blurRadius: 2,
                offset: const Offset(0, 1),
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

/// Backward-compatible rounded white card upgraded to crisp hairline borders
/// and warm tactile depth.
class LvCard extends StatelessWidget {
  const LvCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color = LvColors.cardWhite,
    this.gradient,
    this.radius = 22,
    this.borderColor,
    this.showBorder = true,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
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

/// Tactile pill/rounded button with subtle physical press-scale feedback.
class LvTactileButton extends StatefulWidget {
  const LvTactileButton({
    super.key,
    required this.onPressed,
    this.label,
    this.child,
    this.icon,
    this.leading,
    this.backgroundColor = LvColors.charcoal,
    this.foregroundColor = Colors.white,
    this.borderColor,
    this.gradient,
    this.radius = 999,
    this.height,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
    this.expanded = false,
    this.loading = false,
    this.pressScale = 0.965,
  }) : assert(
          label != null || child != null,
          'Provide either label or child to LvTactileButton.',
        );

  final VoidCallback? onPressed;
  final String? label;
  final Widget? child;
  final IconData? icon;
  final Widget? leading;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;
  final Gradient? gradient;
  final double radius;
  final double? height;
  final EdgeInsetsGeometry padding;
  final bool expanded;
  final bool loading;
  final double pressScale;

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
    final effectiveBg = _enabled
        ? widget.backgroundColor
        : widget.backgroundColor.withValues(alpha: 0.45);
    final effectiveFg = _enabled
        ? widget.foregroundColor
        : widget.foregroundColor.withValues(alpha: 0.72);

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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: effectiveFg,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.1,
                    height: 1.15,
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
        height: widget.height,
        width: widget.expanded ? double.infinity : null,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: widget.gradient == null ? effectiveBg : null,
          gradient: _enabled ? widget.gradient : null,
          borderRadius: BorderRadius.circular(widget.radius),
          border: widget.borderColor != null
              ? Border.all(color: widget.borderColor!, width: 1.1)
              : null,
          boxShadow: _enabled && !_pressed
              ? [
                  BoxShadow(
                    color: LvColors.charcoal.withValues(alpha: 0.08),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        alignment: Alignment.center,
        child: inner,
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _enabled ? (_) => _setPressed(true) : null,
      onTapUp: _enabled ? (_) => _setPressed(false) : null,
      onTapCancel: _enabled ? () => _setPressed(false) : null,
      onTap: _enabled ? widget.onPressed : null,
      child: Semantics(
        button: true,
        enabled: _enabled,
        label: widget.label,
        child: buttonBody,
      ),
    );
  }
}

/// Editorial section heading row with optional subtitle, badge, and trailing action.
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
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: LvColors.textPrimary,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 8),
                      LvPillBadge(
                        label: badge!,
                        backgroundColor: LvColors.limeTint,
                        foregroundColor: LvColors.limeDeep,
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
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: LvColors.textSecondary,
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
class LvPillBadge extends StatelessWidget {
  const LvPillBadge({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.backgroundColor = LvColors.charcoal,
    this.foregroundColor = Colors.white,
    this.borderColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    this.fontSize = 11,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;
  final EdgeInsetsGeometry padding;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
        border: borderColor != null
            ? Border.all(color: borderColor!, width: 1)
            : null,
        boxShadow: [
          BoxShadow(
            color: LvColors.charcoal.withValues(alpha: 0.06),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 4),
          ] else if (icon != null) ...[
            Icon(icon, size: fontSize + 2, color: foregroundColor),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: foregroundColor,
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              height: 1.12,
            ),
          ),
        ],
      ),
    );
  }
}
