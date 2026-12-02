import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/db/database.dart';
import 'core/providers/system_settings_provider.dart';
import 'core/sync/sync_service.dart';

// Phase G-8 Shot 5: Production polish — re-export root app widget with debugShowCheckedModeBanner: false
export 'app.dart' show AilyansApp;

/// Fire-and-forget cold-boot cloud sync runner.
///
/// Delegates straight to [SyncService.runStartupPush] and
/// [SyncService.runStartupPull], which check the subscription gate before
/// calling `SupabaseClientWrapper.init()`. Offline failures stay isolated here.
Future<void> runColdBootSync() {
  return SyncService.runStartupPush()
      .then((_) => SyncService.runStartupPull())
      .then<void>((_) {})
      .catchError((Object error, StackTrace stack) {
        // Offline boot must never crash or block the app. Local SQLite is
        // already open; sync retries on the next connectivity edge.
        debugPrint('[main] Startup sync failed (offline?): $error');
      });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Phase F-1: Cloud sync configuration gate moved below database initialization in F-4a-1.

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    await windowManager.ensureInitialized();

    const windowOptions = WindowOptions(
      size: Size(1024, 680),
      minimumSize: Size(1024, 680),
      center: true,
      title: "ByteWave School Automation",
      titleBarStyle: TitleBarStyle.normal,
    );

    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.maximize();
      await windowManager.focus();
    });
  }

  // Block on database initialization and schema migration
  await DatabaseService.instance.database;

  bool initialDarkMode = false;
  try {
    final db = await DatabaseService.instance.database;
    final rows = await db.rawQuery(
      "SELECT config_value FROM app_config WHERE config_key = 'dark_mode' LIMIT 1",
    );
    if (rows.isNotEmpty) {
      initialDarkMode = rows.first['config_value'] == 'true';
    }
  } catch (e) {
    debugPrint('[main] Failed to read initial dark_mode: $e');
  }

  if (const bool.fromEnvironment('CLOUD_SYNC_CONFIGURED', defaultValue: true)) {
    unawaited(runColdBootSync());
  }

  runApp(
    ProviderScope(
      overrides: [initialDarkModeProvider.overrideWithValue(initialDarkMode)],
      child: const AilyansApp(),
    ),
  );
}
