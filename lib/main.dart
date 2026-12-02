import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/db/database.dart';
import 'core/providers/system_settings_provider.dart';
import 'core/sync/supabase_client.dart';
import 'core/sync/sync_service.dart';

// Phase G-8 Shot 5: Production polish — re-export root app widget with debugShowCheckedModeBanner: false
export 'app.dart' show AilyansApp;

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
    bool syncBootstrapped = false;
    SupabaseClientWrapper.init()
        .then((ready) async {
          if (!ready || syncBootstrapped) return;
          syncBootstrapped = true;
          await SyncService.runStartupPush();
          await SyncService.runStartupPull();
        })
        .catchError((Object error, StackTrace stack) {
          // Offline boot must never crash or block the app. Local SQLite is
          // already open; sync retries on the next connectivity edge.
          debugPrint('[main] Startup sync failed (offline?): $error');
        });
  }

  runApp(
    ProviderScope(
      overrides: [initialDarkModeProvider.overrideWithValue(initialDarkMode)],
      child: const AilyansApp(),
    ),
  );
}
