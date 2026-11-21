import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/build_config.dart';
import '../sync/supabase_client.dart';
import '../utils/tenant_storage.dart';

/// States of a school's subscription lifecycle.
enum SubscriptionStatus { active, grace, expired, unknown }

/// In-memory and cached subscription record.
class SubscriptionRecord {
  final String schoolId;
  final String plan;
  final String rawStatus;
  final DateTime? expiresAt;
  final DateTime? fetchedAt;
  final String? notes;

  const SubscriptionRecord({
    required this.schoolId,
    this.plan = 'standard',
    this.rawStatus = 'active',
    this.expiresAt,
    this.fetchedAt,
    this.notes,
  });

  Map<String, dynamic> toJson() => {
    'school_id': schoolId,
    'plan': plan,
    'status': rawStatus,
    'expires_at': expiresAt?.toUtc().toIso8601String(),
    'fetched_at': fetchedAt?.toUtc().toIso8601String(),
    'notes': notes,
  };

  factory SubscriptionRecord.fromJson(Map<String, dynamic> json) {
    return SubscriptionRecord(
      schoolId: json['school_id'] as String? ?? '',
      plan: json['plan'] as String? ?? 'standard',
      rawStatus: json['status'] as String? ?? 'active',
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'] as String)?.toUtc()
          : null,
      fetchedAt: json['fetched_at'] != null
          ? DateTime.tryParse(json['fetched_at'] as String)?.toUtc()
          : null,
      notes: json['notes'] as String?,
    );
  }
}

/// Service managing manual subscription verification, offline caching, and 14-day grace.
class SubscriptionService {
  SubscriptionService._();
  static final SubscriptionService instance = SubscriptionService._();

  static const String _prefPrefix = 'bytewave_subscription_';

  // Injectable hooks for deterministic unit and widget testing
  @visibleForTesting
  DateTime Function()? nowProvider;

  @visibleForTesting
  Future<SubscriptionRecord?> Function(String schoolId)? fetchRemoteRunner;

  @visibleForTesting
  SubscriptionRecord? overrideRecord;

  @visibleForTesting
  bool? isAilyansEditionOverride;

  SubscriptionRecord? _cachedRecord;

  DateTime get now =>
      nowProvider != null ? nowProvider!().toUtc() : DateTime.now().toUtc();

  bool get isAilyans =>
      isAilyansEditionOverride ?? BuildConfig.isAilyansEdition;

  SubscriptionRecord? get currentRecord => overrideRecord ?? _cachedRecord;

  SubscriptionStatus get currentStatus => computeStatus(
    record: currentRecord,
    now: now,
    isAilyansEdition: isAilyans,
  );

  /// Resets testing overrides and internal cache.
  @visibleForTesting
  static void resetForTesting() {
    instance.nowProvider = null;
    instance.fetchRemoteRunner = null;
    instance.overrideRecord = null;
    instance.isAilyansEditionOverride = null;
    instance._cachedRecord = null;
  }

  /// Pure status computation function.
  ///
  /// Rules:
  /// 1. isAilyansEdition -> active (operator bypass)
  /// 2. record == null -> unknown (fails open for onboarding / offline first run)
  /// 3. rawStatus == 'expired' -> expired
  /// 4. now <= expiresAt -> active
  /// 5. expiresAt < now <= expiresAt + 14d -> grace (sync allowed + warning banner)
  /// 6. now > expiresAt + 14d -> expired (sync paused + renew banner)
  static SubscriptionStatus computeStatus({
    required SubscriptionRecord? record,
    required DateTime now,
    bool? isAilyansEdition,
  }) {
    final ailyans = isAilyansEdition ?? BuildConfig.isAilyansEdition;
    if (ailyans) return SubscriptionStatus.active;

    if (record == null) {
      return SubscriptionStatus.unknown;
    }

    if (record.rawStatus.toLowerCase() == 'expired') {
      return SubscriptionStatus.expired;
    }

    if (record.expiresAt == null) {
      return SubscriptionStatus.unknown;
    }

    final expiresAt = record.expiresAt!.toUtc();
    final nowUtc = now.toUtc();

    // 1. Active: now <= expires_at
    if (nowUtc.isBefore(expiresAt) || nowUtc.isAtSameMomentAs(expiresAt)) {
      return SubscriptionStatus.active;
    }

    // 2. Grace: expires_at < now <= expires_at + 14 days
    final graceEnd = expiresAt.add(const Duration(days: 14));
    if (nowUtc.isBefore(graceEnd) || nowUtc.isAtSameMomentAs(graceEnd)) {
      return SubscriptionStatus.grace;
    }

    // 3. Expired: now > expires_at + 14 days
    return SubscriptionStatus.expired;
  }

  /// Calculates remaining whole days in grace period (clamped 0..14).
  static int computeGraceDaysRemaining(DateTime expiresAt, DateTime now) {
    final graceEnd = expiresAt.toUtc().add(const Duration(days: 14));
    final nowUtc = now.toUtc();
    final diffSeconds = graceEnd.difference(nowUtc).inSeconds;
    if (diffSeconds <= 0) return 0;
    final days = (diffSeconds / 86400).ceil();
    return days.clamp(0, 14);
  }

  /// Calculates remaining active days before initial expiry.
  static int computeDaysRemaining(DateTime expiresAt, DateTime now) {
    final diffSeconds = expiresAt.toUtc().difference(now.toUtc()).inSeconds;
    if (diffSeconds <= 0) return 0;
    return (diffSeconds / 86400).ceil();
  }

  /// Reads cached subscription from SharedPreferences.
  Future<SubscriptionRecord?> getCachedRecord(String schoolId) async {
    if (overrideRecord != null) return overrideRecord;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefPrefix$schoolId');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return SubscriptionRecord.fromJson(decoded);
        }
      }
    } catch (_) {
      // Plugin channel unavailable in unit tests or uninitialized.
    }
    return null;
  }

  /// Saves subscription record to SharedPreferences cache.
  Future<void> saveToCache(SubscriptionRecord record) async {
    _cachedRecord = record;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_prefPrefix${record.schoolId}',
        jsonEncode(record.toJson()),
      );
    } catch (_) {
      // Plugin channel unavailable in unit tests or uninitialized.
    }
  }

  /// Queries the remote public.subscriptions table using anon client.
  Future<SubscriptionRecord?> fetchRemote(String schoolId) async {
    if (fetchRemoteRunner != null) {
      final res = await fetchRemoteRunner!(schoolId);
      if (res != null) {
        await saveToCache(res);
      }
      return res;
    }

    // In widget tests, avoid initializing real GoTrue client background timers.
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }

    try {
      if (!await SupabaseClientWrapper.initForLicenseValidation()) {
        return null;
      }
      final client = Supabase.instance.client;
      final response = await client
          .from('subscriptions')
          .select()
          .eq('school_id', schoolId)
          .maybeSingle()
          .timeout(const Duration(seconds: 10));

      if (response == null) return null;
      final map = Map<String, dynamic>.from(response);
      map['fetched_at'] = DateTime.now().toUtc().toIso8601String();
      final record = SubscriptionRecord.fromJson(map);
      await saveToCache(record);
      return record;
    } catch (e) {
      debugPrint('[SubscriptionService] fetchRemote failed for $schoolId: $e');
      return null;
    }
  }

  /// Resolves the current status, checking cache and falling back gracefully.
  Future<SubscriptionStatus> getStatus({String? schoolId}) async {
    if (isAilyans) return SubscriptionStatus.active;

    if (overrideRecord != null) {
      return computeStatus(
        record: overrideRecord,
        now: now,
        isAilyansEdition: isAilyans,
      );
    }

    final id = schoolId ?? TenantStorage.resolveActiveTenantIdSync();
    _cachedRecord ??= await getCachedRecord(id);

    return computeStatus(
      record: _cachedRecord,
      now: now,
      isAilyansEdition: isAilyans,
    );
  }

  /// Returns true if cloud sync is permitted.
  ///
  /// Offline-first & fail-open:
  /// - isAilyansEdition: true
  /// - active: true
  /// - grace: true
  /// - unknown (first run / unconfigured offline): true
  /// - expired: false
  Future<bool> isSyncAllowed({String? schoolId}) async {
    final status = await getStatus(schoolId: schoolId);
    return status != SubscriptionStatus.expired;
  }
}
