import 'package:flutter/material.dart';

/// One semantic status family (Success / Warning / Danger / Info).
///
/// * [fg]     – text / icon colour on [bg] and on the card surface.
/// * [bg]     – restrained tint for chips, banners and tinted cards.
/// * [border] – 1px stroke that pairs with [bg].
/// * [solid]  – saturated fill for dots, progress bars and meters.
@immutable
class StatusTone {
  const StatusTone({
    required this.fg,
    required this.bg,
    required this.border,
    required this.solid,
  });

  final Color fg;
  final Color bg;
  final Color border;
  final Color solid;
}

/// Semantic, theme-aware colour tokens for Light and Dark mode.
///
/// Resolve with `context.sem`. The existing static `AppColors` /
/// `AppDarkColors` classes are intentionally left untouched; migrate screens
/// to this extension one at a time.
@immutable
class AppSemanticColors extends ThemeExtension<AppSemanticColors> {
  const AppSemanticColors({
    required this.surfaceCanvas,
    required this.surfaceCard,
    required this.surfaceSunken,
    required this.surfaceElevated,
    required this.borderSubtle,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.brandPrimary,
    required this.brandPrimaryHover,
    required this.brandPrimaryPressed,
    required this.onBrand,
    required this.brandSoft,
    required this.brandSoftHover,
    required this.brandSoftBorder,
    required this.brandSoftText,
    required this.focusRing,
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.accentStudents,
    required this.accentFees,
    required this.accentVouchers,
    required this.accentAttendance,
    required this.accentExams,
    required this.cardShadow,
  });

  // Surfaces
  final Color surfaceCanvas;
  final Color surfaceCard;
  final Color surfaceSunken;
  final Color surfaceElevated;

  // Borders
  final Color borderSubtle;
  final Color borderStrong;

  // Text (textMuted is for use on cards only: it is < 4.5:1 on the canvas)
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  // Brand / actions
  final Color brandPrimary;
  final Color brandPrimaryHover;
  final Color brandPrimaryPressed;
  final Color onBrand;
  final Color brandSoft;
  final Color brandSoftHover;
  final Color brandSoftBorder;
  final Color brandSoftText;
  final Color focusRing;

  // Status
  final StatusTone success;
  final StatusTone warning;
  final StatusTone danger;
  final StatusTone info;

  // Module accents (used only for small icon chips)
  final Color accentStudents;
  final Color accentFees;
  final Color accentVouchers;
  final Color accentAttendance;
  final Color accentExams;

  // Static (never animated) card shadow.
  final Color cardShadow;

  static const AppSemanticColors light = AppSemanticColors(
    surfaceCanvas: Color(0xFFF2F4F8),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceSunken: Color(0xFFF7F9FC),
    surfaceElevated: Color(0xFFFFFFFF),
    borderSubtle: Color(0xFFE7EBF1),
    borderStrong: Color(0xFFD3DAE5),
    textPrimary: Color(0xFF0B1220),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF64748B),
    brandPrimary: Color(0xFF2748D6),
    brandPrimaryHover: Color(0xFF1F3BB8),
    brandPrimaryPressed: Color(0xFF182F96),
    onBrand: Color(0xFFFFFFFF),
    brandSoft: Color(0xFFEAEEFD),
    brandSoftHover: Color(0xFFDCE3FB),
    brandSoftBorder: Color(0xFFC9D3F8),
    brandSoftText: Color(0xFF1E3A8A),
    focusRing: Color(0xFF2748D6),
    success: StatusTone(
      fg: Color(0xFF047857),
      bg: Color(0xFFE8F6EF),
      border: Color(0xFFB7E3CE),
      solid: Color(0xFF10A56F),
    ),
    warning: StatusTone(
      fg: Color(0xFF9A4A07),
      bg: Color(0xFFFEF5E2),
      border: Color(0xFFF5D9A0),
      solid: Color(0xFFD97706),
    ),
    danger: StatusTone(
      fg: Color(0xFFB91C1C),
      bg: Color(0xFFFDEDED),
      border: Color(0xFFF5C2C2),
      solid: Color(0xFFDC2626),
    ),
    info: StatusTone(
      fg: Color(0xFF1D4ED8),
      bg: Color(0xFFEAF1FE),
      border: Color(0xFFBED3FA),
      solid: Color(0xFF2563EB),
    ),
    accentStudents: Color(0xFF0891B2),
    accentFees: Color(0xFF059669),
    accentVouchers: Color(0xFF2748D6),
    accentAttendance: Color(0xFFD97706),
    accentExams: Color(0xFF7C3AED),
    cardShadow: Color(0x0A101828),
  );

  static const AppSemanticColors dark = AppSemanticColors(
    surfaceCanvas: Color(0xFF0B0F17),
    surfaceCard: Color(0xFF121823),
    surfaceSunken: Color(0xFF0E131D),
    surfaceElevated: Color(0xFF1A2230),
    borderSubtle: Color(0xFF1D2636),
    borderStrong: Color(0xFF2C3649),
    textPrimary: Color(0xFFE8EDF5),
    textSecondary: Color(0xFF9AA7BA),
    textMuted: Color(0xFF7D8AA0),
    brandPrimary: Color(0xFF7C97FF),
    brandPrimaryHover: Color(0xFF94AAFF),
    brandPrimaryPressed: Color(0xFF6580F0),
    onBrand: Color(0xFF0A0E16),
    brandSoft: Color(0xFF1A2442),
    brandSoftHover: Color(0xFF222E55),
    brandSoftBorder: Color(0xFF2C3C70),
    brandSoftText: Color(0xFFA9BBFF),
    focusRing: Color(0xFF8FA6FF),
    success: StatusTone(
      fg: Color(0xFF4ADE9A),
      bg: Color(0xFF0F2A22),
      border: Color(0xFF1B4D3C),
      solid: Color(0xFF34D399),
    ),
    warning: StatusTone(
      fg: Color(0xFFF5B544),
      bg: Color(0xFF2B2010),
      border: Color(0xFF5A4416),
      solid: Color(0xFFFBBF24),
    ),
    danger: StatusTone(
      fg: Color(0xFFFF7A7A),
      bg: Color(0xFF321517),
      border: Color(0xFF6B2A2D),
      solid: Color(0xFFF87171),
    ),
    info: StatusTone(
      fg: Color(0xFF7AA7FF),
      bg: Color(0xFF11203F),
      border: Color(0xFF25427A),
      solid: Color(0xFF60A5FA),
    ),
    accentStudents: Color(0xFF38BDF8),
    accentFees: Color(0xFF34D399),
    accentVouchers: Color(0xFF7C97FF),
    accentAttendance: Color(0xFFFBBF24),
    accentExams: Color(0xFFA78BFA),
    cardShadow: Color(0x33000000),
  );

  /// Resolves the extension from the ambient theme. Falls back to the
  /// brightness-matched constant so widgets still render when a test (or a
  /// sub-tree) pumps a plain `ThemeData` that did not register the extension.
  static AppSemanticColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppSemanticColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  AppSemanticColors copyWith({
    Color? surfaceCanvas,
    Color? surfaceCard,
    Color? surfaceSunken,
    Color? surfaceElevated,
    Color? borderSubtle,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? brandPrimary,
    Color? brandPrimaryHover,
    Color? brandPrimaryPressed,
    Color? onBrand,
    Color? brandSoft,
    Color? brandSoftHover,
    Color? brandSoftBorder,
    Color? brandSoftText,
    Color? focusRing,
    StatusTone? success,
    StatusTone? warning,
    StatusTone? danger,
    StatusTone? info,
    Color? accentStudents,
    Color? accentFees,
    Color? accentVouchers,
    Color? accentAttendance,
    Color? accentExams,
    Color? cardShadow,
  }) {
    return AppSemanticColors(
      surfaceCanvas: surfaceCanvas ?? this.surfaceCanvas,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceSunken: surfaceSunken ?? this.surfaceSunken,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      brandPrimary: brandPrimary ?? this.brandPrimary,
      brandPrimaryHover: brandPrimaryHover ?? this.brandPrimaryHover,
      brandPrimaryPressed: brandPrimaryPressed ?? this.brandPrimaryPressed,
      onBrand: onBrand ?? this.onBrand,
      brandSoft: brandSoft ?? this.brandSoft,
      brandSoftHover: brandSoftHover ?? this.brandSoftHover,
      brandSoftBorder: brandSoftBorder ?? this.brandSoftBorder,
      brandSoftText: brandSoftText ?? this.brandSoftText,
      focusRing: focusRing ?? this.focusRing,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      info: info ?? this.info,
      accentStudents: accentStudents ?? this.accentStudents,
      accentFees: accentFees ?? this.accentFees,
      accentVouchers: accentVouchers ?? this.accentVouchers,
      accentAttendance: accentAttendance ?? this.accentAttendance,
      accentExams: accentExams ?? this.accentExams,
      cardShadow: cardShadow ?? this.cardShadow,
    );
  }

  /// Theme switches snap instead of lerping ~28 colours per frame, which keeps
  /// the switch cheap on low-end Windows 8.1 clients.
  @override
  AppSemanticColors lerp(ThemeExtension<AppSemanticColors>? other, double t) {
    if (other is! AppSemanticColors) return this;
    return t < 0.5 ? this : other;
  }
}

/// `context.sem` shorthand.
extension AppSemanticColorsContext on BuildContext {
  AppSemanticColors get sem => AppSemanticColors.of(this);
}
