import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/build_config.dart';
import '../db/database.dart';
import 'supabase_client.dart';

/// Phase F-5: wraps connectivity_plus as an injectable service for tests.
class ConnectivityService {
  final Connectivity _connectivity;

  ConnectivityService({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  /// Collapse connectivity_plus 6.x's List into a single "best" result.
  static ConnectivityResult _normalize(List<ConnectivityResult> results) {
    if (results.isEmpty) return ConnectivityResult.none;
    if (results.every((r) => r == ConnectivityResult.none)) {
      return ConnectivityResult.none;
    }
    return results.firstWhere((r) => r != ConnectivityResult.none);
  }

  /// Supabase URL resolution order: live client, app_config, dart-define.
  static Future<String?> _supabaseUrl() async {
    // 1. Clean / SaaS builds strictly use central backend.
    if (!BuildConfig.isAilyansEdition) {
      final central = BuildConfig.centralSupabaseUrl.trim();
      return central.isNotEmpty ? central : null;
    }

    // 2. Active runtime URL from SupabaseClientWrapper (set before auth attempt)
    final current = SupabaseClientWrapper.supabaseUrl?.trim();
    if (current != null && current.isNotEmpty) return current;

    // 3. Persisted runtime override in SQLite app_config (Ailyans only)
    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.query(
        'app_config',
        columns: ['config_value'],
        where: "config_key = 'supabase_url'",
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final val = (rows.first['config_value'] as String?)?.trim();
        if (val != null && val.isNotEmpty) return val;
      }
    } catch (_) {}

    // 4. Compile-time dart-define fallback
    final envUrl = BuildConfig.centralSupabaseUrl.trim();
    if (envUrl.isNotEmpty) return envUrl;

    return null;
  }

  /// Probes actual reachability because macOS can report an interface as up
  /// while there is no internet route.
  Future<bool> _isReachable() async {
    final url = await _supabaseUrl();
    if (url == null) {
      // No URL configured (unit tests). Treat as reachable.
      return true;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final uri = Uri.parse(url);
      final request = await client
          .headUrl(uri)
          .timeout(const Duration(seconds: 3));
      final response = await request.close().timeout(
        const Duration(seconds: 3),
      );
      // 200-499 means the endpoint answered (401 on the bare URL is still up).
      return response.statusCode < 500;
    } catch (_) {
      // Timeout, DNS failure, connection refused -> offline.
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Broadcast stream of connectivity results. Emits on any change.
  Stream<ConnectivityResult> get onConnectivityChanged {
    return _connectivity.onConnectivityChanged.asyncMap((results) async {
      final pluginResult = _normalize(results);
      if (pluginResult == ConnectivityResult.none) return pluginResult;
      final reachable = await _isReachable();
      return reachable ? pluginResult : ConnectivityResult.none;
    });
  }

  Future<ConnectivityResult> checkCurrent() async {
    final results = await _connectivity.checkConnectivity();
    final pluginResult = _normalize(results);
    if (pluginResult == ConnectivityResult.none) return pluginResult;
    final reachable = await _isReachable();
    return reachable ? pluginResult : ConnectivityResult.none;
  }
}

final connectivityServiceProvider = Provider<ConnectivityService>(
  (ref) => ConnectivityService(),
);
