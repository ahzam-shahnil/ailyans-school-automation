import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/billing_config_service.dart';

/// StateNotifier managing dynamic billing config updates.
class BillingConfigNotifier extends StateNotifier<BillingConfig> {
  final BillingConfigService _service;

  BillingConfigNotifier({
    BillingConfigService? service,
    BillingConfig? initialState,
  }) : _service = service ?? BillingConfigService.instance,
       super(
         initialState ??
             (service ?? BillingConfigService.instance).currentConfig,
       ) {
    _service.addListener(_onServiceConfigChanged);
    if (initialState == null &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      loadInitialConfig();
    }
  }

  void _onServiceConfigChanged(BillingConfig config) {
    if (mounted) {
      state = config;
    }
  }

  Future<void> loadInitialConfig() async {
    final cached = await _service.getConfig();
    if (mounted) state = cached;
    final refreshed = await _service.refreshConfig();
    if (mounted) state = refreshed;
  }

  Future<void> refresh() async {
    final refreshed = await _service.refreshConfig();
    if (mounted) state = refreshed;
  }

  void setConfig(BillingConfig config) {
    state = config;
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceConfigChanged);
    super.dispose();
  }
}

/// Provider for dynamic billing configuration.
final billingConfigProvider =
    StateNotifierProvider<BillingConfigNotifier, BillingConfig>(
      (ref) => BillingConfigNotifier(),
    );
