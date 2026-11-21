import 'package:flutter/foundation.dart';

/// G-10 Shot 3: build-time configuration switches for the ByteWave SaaS.
///
/// The seed profile is selected at compile time via `--dart-define`:
///
///   # Ailyans Edition — bundles the 673-student production snapshot
///   flutter build apk --release --dart-define=SEED_PROFILE=ailyans
///
///   # SaaS Edition — clean onboarding database (default)
///   flutter build apk --release --dart-define=SEED_PROFILE=clean
class BuildConfig {
  /// Seed profile selected at build time. Defaults to the clean SaaS
  /// edition so unconfigured builds never ship Ailyans production data.
  static const String seedProfile = String.fromEnvironment(
    'SEED_PROFILE',
    defaultValue: 'clean',
  );

  /// Test-only override for seed profile / edition checks.
  @visibleForTesting
  static bool? isAilyansEditionOverride;

  /// True when this build bundles the Ailyans production seed database.
  static bool get isAilyansEdition =>
      isAilyansEditionOverride ?? (seedProfile == 'ailyans');

  /// True when this build uses the clean SaaS onboarding profile.
  static bool get isSaasEdition => !isAilyansEdition;

  /// Test-only overrides for central backend credentials.
  @visibleForTesting
  static String? centralSupabaseUrlOverride;

  @visibleForTesting
  static String? centralSupabaseAnonKeyOverride;

  /// G-10 Shot 5: Supabase project credentials bundled at build time.
  ///
  ///   flutter build apk --release \
  ///     --dart-define=SUPABASE_URL=https://<project>.supabase.co \
  ///     --dart-define=SUPABASE_ANON_KEY=<anon-key>
  ///
  /// For clean SaaS builds, these central credentials are bound at compile time
  /// and cannot be overridden by client SQLite app_config values.
  static String get centralSupabaseUrl =>
      centralSupabaseUrlOverride ??
      const String.fromEnvironment('SUPABASE_URL', defaultValue: '');

  static String get centralSupabaseAnonKey =>
      centralSupabaseAnonKeyOverride ??
      const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  /// Backward-compatible aliases for existing callers.
  static String get supabaseUrl => centralSupabaseUrl;
  static String get supabaseAnonKey => centralSupabaseAnonKey;

  /// Test-only override for support WhatsApp number.
  @visibleForTesting
  static String? supportWhatsAppOverride;

  /// WhatsApp contact for Pakistan manual payments and license renewal.
  static String get supportWhatsApp =>
      supportWhatsAppOverride ??
      const String.fromEnvironment(
        'SUPPORT_WHATSAPP',
        defaultValue: '+92 333 4449993',
      );

  /// Resets all testing overrides to their default state.
  @visibleForTesting
  static void resetForTesting() {
    isAilyansEditionOverride = null;
    centralSupabaseUrlOverride = null;
    centralSupabaseAnonKeyOverride = null;
    supportWhatsAppOverride = null;
  }
}
