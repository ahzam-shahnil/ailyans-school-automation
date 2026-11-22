import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/build_config.dart';
import '../sync/supabase_client.dart';

/// Immutable model representing dynamic payment rails and operator contact details.
@immutable
class BillingConfig {
  final String id;
  final String? raastId;
  final String? bankName;
  final String? accountTitle;
  final String? accountNumber;
  final String? iban;
  final String? easypaisa;
  final String? jazzcash;
  final String whatsapp;
  final String? instructions;
  final DateTime? updatedAt;

  const BillingConfig({
    this.id = 'default',
    this.raastId,
    this.bankName,
    this.accountTitle,
    this.accountNumber,
    this.iban,
    this.easypaisa,
    this.jazzcash,
    required this.whatsapp,
    this.instructions,
    this.updatedAt,
  });

  /// Sanitizes whatsapp number to digits-only for wa.me/<digits> deep links.
  String get whatsappDigits => whatsapp.replaceAll(RegExp(r'[^0-9]'), '');

  /// Fallback configuration using BuildConfig defaults when offline or unconfigured.
  factory BillingConfig.fallback() {
    return BillingConfig(
      id: 'default',
      whatsapp: BuildConfig.supportWhatsApp,
      raastId: '03350877890 (Ahzam Shahnil)',
      bankName: 'Sadapay',
      accountNumber: '03350877890',
      accountTitle: 'Ahzam Shahnil',
      easypaisa: '0333-4449993',
      jazzcash: '0333-4449993',
      instructions:
          'ByteWave operates on a Pakistan-first manual payment model (no credit card or recurring auto-debit required). Renewals are processed same-day by the operator.',
    );
  }

  factory BillingConfig.fromJson(Map<String, dynamic> json) {
    return BillingConfig(
      id: json['id'] as String? ?? 'default',
      raastId: json['raast_id'] as String?,
      bankName: json['bank_name'] as String?,
      accountTitle: json['account_title'] as String?,
      accountNumber: json['account_number'] as String?,
      iban: json['iban'] as String?,
      easypaisa: json['easypaisa'] as String?,
      jazzcash: json['jazzcash'] as String?,
      whatsapp: json['whatsapp'] as String? ?? BuildConfig.supportWhatsApp,
      instructions: json['instructions'] as String?,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'] as String)?.toUtc()
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'raast_id': raastId,
    'bank_name': bankName,
    'account_title': accountTitle,
    'account_number': accountNumber,
    'iban': iban,
    'easypaisa': easypaisa,
    'jazzcash': jazzcash,
    'whatsapp': whatsapp,
    'instructions': instructions,
    'updated_at': updatedAt?.toIso8601String(),
  };

  BillingConfig copyWith({
    String? id,
    String? Function()? raastId,
    String? Function()? bankName,
    String? Function()? accountTitle,
    String? Function()? accountNumber,
    String? Function()? iban,
    String? Function()? easypaisa,
    String? Function()? jazzcash,
    String? whatsapp,
    String? Function()? instructions,
    DateTime? Function()? updatedAt,
  }) {
    return BillingConfig(
      id: id ?? this.id,
      raastId: raastId != null ? raastId() : this.raastId,
      bankName: bankName != null ? bankName() : this.bankName,
      accountTitle: accountTitle != null ? accountTitle() : this.accountTitle,
      accountNumber: accountNumber != null
          ? accountNumber()
          : this.accountNumber,
      iban: iban != null ? iban() : this.iban,
      easypaisa: easypaisa != null ? easypaisa() : this.easypaisa,
      jazzcash: jazzcash != null ? jazzcash() : this.jazzcash,
      whatsapp: whatsapp ?? this.whatsapp,
      instructions: instructions != null ? instructions() : this.instructions,
      updatedAt: updatedAt != null ? updatedAt() : this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BillingConfig &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          raastId == other.raastId &&
          bankName == other.bankName &&
          accountTitle == other.accountTitle &&
          accountNumber == other.accountNumber &&
          iban == other.iban &&
          easypaisa == other.easypaisa &&
          jazzcash == other.jazzcash &&
          whatsapp == other.whatsapp &&
          instructions == other.instructions;

  @override
  int get hashCode => Object.hash(
    id,
    raastId,
    bankName,
    accountTitle,
    accountNumber,
    iban,
    easypaisa,
    jazzcash,
    whatsapp,
    instructions,
  );
}

/// Service managing dynamic billing config fetching from Supabase and global offline caching.
class BillingConfigService {
  BillingConfigService._();
  static final BillingConfigService instance = BillingConfigService._();

  static const String billingConfigPrefKey = 'bytewave_billing_config';

  // Injectable hooks for tests
  @visibleForTesting
  Future<BillingConfig?> Function()? fetchRemoteRunner;

  @visibleForTesting
  BillingConfig? overrideConfig;

  BillingConfig? _cachedConfig;
  final List<void Function(BillingConfig)> _listeners = [];

  BillingConfig get currentConfig =>
      overrideConfig ?? _cachedConfig ?? BillingConfig.fallback();

  void addListener(void Function(BillingConfig) listener) =>
      _listeners.add(listener);

  void removeListener(void Function(BillingConfig) listener) =>
      _listeners.remove(listener);

  void _notifyListeners(BillingConfig config) {
    for (final l in List<void Function(BillingConfig)>.from(_listeners)) {
      l(config);
    }
  }

  /// Resets testing overrides and internal cache.
  @visibleForTesting
  static void resetForTesting() {
    instance.fetchRemoteRunner = null;
    instance.overrideConfig = null;
    instance._cachedConfig = null;
    instance._listeners.clear();
  }

  /// Reads cached config from SharedPreferences.
  Future<BillingConfig?> getCachedConfig() async {
    if (overrideConfig != null) return overrideConfig;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(billingConfigPrefKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final config = BillingConfig.fromJson(decoded);
          _cachedConfig = config;
          return config;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Saves billing config to SharedPreferences cache and updates memory.
  Future<void> saveToCache(BillingConfig config) async {
    _cachedConfig = config;
    _notifyListeners(config);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(billingConfigPrefKey, jsonEncode(config.toJson()));
    } catch (_) {}
  }

  /// Queries the single row id = 'default' from public.billing_config table.
  /// Fails silently to preserve offline usability.
  Future<BillingConfig?> fetchRemote() async {
    if (fetchRemoteRunner != null) {
      final res = await fetchRemoteRunner!();
      if (res != null) {
        await saveToCache(res);
      }
      return res;
    }

    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }

    try {
      if (!await SupabaseClientWrapper.initForLicenseValidation()) {
        return null;
      }
      final client = Supabase.instance.client;
      final response = await client
          .from('billing_config')
          .select()
          .eq('id', 'default')
          .maybeSingle()
          .timeout(const Duration(seconds: 10));

      if (response == null) return null;
      final map = Map<String, dynamic>.from(response);
      final record = BillingConfig.fromJson(map);
      await saveToCache(record);
      return record;
    } catch (e) {
      debugPrint('[BillingConfigService] fetchRemote failed: $e');
      return null;
    }
  }

  /// Resolves the current config: memory -> cache -> fallback.
  Future<BillingConfig> getConfig() async {
    if (overrideConfig != null) return overrideConfig!;
    if (_cachedConfig != null) return _cachedConfig!;
    final cached = await getCachedConfig();
    if (cached != null) {
      _cachedConfig = cached;
      return cached;
    }
    return BillingConfig.fallback();
  }

  /// Refreshes from remote backend with cache and fallback resilience.
  Future<BillingConfig> refreshConfig() async {
    if (overrideConfig != null) return overrideConfig!;
    try {
      final remote = await fetchRemote();
      if (remote != null) {
        return remote;
      }
    } catch (_) {}

    final cached = await getCachedConfig();
    if (cached != null) {
      _cachedConfig = cached;
      return cached;
    }

    final fallback = BillingConfig.fallback();
    _cachedConfig = fallback;
    return fallback;
  }
}
