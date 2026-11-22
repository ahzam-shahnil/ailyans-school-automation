import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/build_config.dart';
import '../services/billing_config_service.dart';
import '../services/subscription_service.dart';
import '../utils/tenant_storage.dart';

/// Riverpod state representing subscription lifecycle and UI display state.
class SubscriptionState {
  final SubscriptionRecord? record;
  final SubscriptionStatus status;
  final bool isLoading;
  final String? errorMessage;
  final int daysRemaining;
  final int graceDaysRemaining;

  const SubscriptionState({
    this.record,
    this.status = SubscriptionStatus.unknown,
    this.isLoading = false,
    this.errorMessage,
    this.daysRemaining = 0,
    this.graceDaysRemaining = 0,
  });

  bool get isSyncAllowed => status != SubscriptionStatus.expired;

  bool get isBannerVisible =>
      !BuildConfig.isAilyansEdition &&
      (status == SubscriptionStatus.grace ||
          status == SubscriptionStatus.expired);

  SubscriptionState copyWith({
    SubscriptionRecord? record,
    SubscriptionStatus? status,
    bool? isLoading,
    String? errorMessage,
    int? daysRemaining,
    int? graceDaysRemaining,
  }) {
    return SubscriptionState(
      record: record ?? this.record,
      status: status ?? this.status,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage,
      daysRemaining: daysRemaining ?? this.daysRemaining,
      graceDaysRemaining: graceDaysRemaining ?? this.graceDaysRemaining,
    );
  }
}

/// StateNotifier managing subscription lifecycle, caching, and refresh logic.
class SubscriptionNotifier extends StateNotifier<SubscriptionState> {
  final SubscriptionService _service;
  final BillingConfigService _billingService;

  SubscriptionNotifier({
    SubscriptionService? service,
    BillingConfigService? billingService,
    SubscriptionState? initialState,
  }) : _service = service ?? SubscriptionService.instance,
       _billingService = billingService ?? BillingConfigService.instance,
       super(initialState ?? const SubscriptionState()) {
    if (initialState == null &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      checkSubscription();
    }
  }

  /// Initial check: loads cache first, then triggers background refresh.
  Future<void> checkSubscription({String? schoolId}) async {
    final id = schoolId ?? TenantStorage.resolveActiveTenantIdSync();
    if (_service.isAilyans) {
      state = state.copyWith(status: SubscriptionStatus.active);
      return;
    }

    // 1. Load cache immediately (instant local resolution)
    await _billingService.getConfig();
    final cached = await _service.getCachedRecord(id);
    _updateState(cached);

    // 2. Refresh remote asynchronously
    await refreshSubscription(schoolId: id);
  }

  /// Refreshes from the central Supabase backend.
  /// Fails silently to preserve offline functionality and local database access.
  Future<void> refreshSubscription({
    String? schoolId,
    bool force = false,
  }) async {
    final id = schoolId ?? TenantStorage.resolveActiveTenantIdSync();
    if (_service.isAilyans) {
      state = state.copyWith(status: SubscriptionStatus.active);
      return;
    }

    state = state.copyWith(isLoading: true, errorMessage: null);

    // Dynamic billing config refresh (completely independent of sync gate / expiry)
    try {
      await _billingService.refreshConfig();
    } catch (_) {}

    try {
      final remote = await _service.fetchRemote(id);
      if (remote != null) {
        _updateState(remote);
      } else {
        // Fallback to cache if remote failed or device is offline
        final cached = await _service.getCachedRecord(id);
        _updateState(cached);
      }
    } catch (e) {
      final cached = await _service.getCachedRecord(id);
      _updateState(cached, error: e.toString());
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }

  void _updateState(SubscriptionRecord? record, {String? error}) {
    final now = _service.now;
    final status = SubscriptionService.computeStatus(
      record: record,
      now: now,
      isAilyansEdition: _service.isAilyans,
    );

    int daysRemaining = 0;
    int graceDaysRemaining = 0;

    if (record?.expiresAt != null) {
      daysRemaining = SubscriptionService.computeDaysRemaining(
        record!.expiresAt!,
        now,
      );
      graceDaysRemaining = SubscriptionService.computeGraceDaysRemaining(
        record.expiresAt!,
        now,
      );
    }

    state = state.copyWith(
      record: record,
      status: status,
      daysRemaining: daysRemaining,
      graceDaysRemaining: graceDaysRemaining,
      errorMessage: error,
    );
  }
}

/// Provider for active subscription state.
final subscriptionProvider =
    StateNotifierProvider<SubscriptionNotifier, SubscriptionState>(
      (ref) => SubscriptionNotifier(),
    );
