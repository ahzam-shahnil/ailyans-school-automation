import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/sync/supabase_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SupabaseClientWrapper.resetForTesting();

    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    BuildConfig.resetForTesting();
    SupabaseClientWrapper.resetForTesting();
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  group('SupabaseClientWrapper', () {
    test('1. init returns false when both url and anonKey are empty and app_config empty', () async {
      final success = await SupabaseClientWrapper.init();
      expect(success, isFalse);
    });

    test('2. init returns false when only SUPABASE_URL is configured in app_config (anonKey missing)', () async {
      await db.insert('app_config', {
        'config_key': 'supabase_url',
        'config_value': 'https://example.supabase.co',
      });

      final success = await SupabaseClientWrapper.init();
      expect(success, isFalse);
    });

    test(
      '3. init is idempotent: calling twice with no creds returns false twice',
      () async {
        final r1 = await SupabaseClientWrapper.init();
        final r2 = await SupabaseClientWrapper.init();
        expect(r1, isFalse);
        expect(r2, isFalse);
      },
    );

    test('4. resetForTesting clears _initialized and _authReady', () async {
      final r1 = await SupabaseClientWrapper.init();
      expect(r1, isFalse);

      SupabaseClientWrapper.resetForTesting();

      final r2 = await SupabaseClientWrapper.init();
      expect(r2, isFalse);
    });

    test('5. Clean edition (!isAilyansEdition) ignores app_config supabase_url / anonKey', () async {
      BuildConfig.isAilyansEditionOverride = false;
      BuildConfig.centralSupabaseUrlOverride = '';
      BuildConfig.centralSupabaseAnonKeyOverride = '';

      // Inject rogue credentials into app_config
      await db.insert('app_config', {
        'config_key': 'supabase_url',
        'config_value': 'https://rogue.supabase.co',
      });
      await db.insert('app_config', {
        'config_key': 'supabase_anon_key',
        'config_value': 'rogue-key',
      });

      // In clean edition, init must not pick up rogue credentials
      final success = await SupabaseClientWrapper.init();
      expect(success, isFalse);
      expect(SupabaseClientWrapper.supabaseUrl, isNull);
    });

    test('6. Ailyans edition (isAilyansEdition) uses app_config supabase_url over empty central', () async {
      BuildConfig.isAilyansEditionOverride = true;
      BuildConfig.centralSupabaseUrlOverride = '';
      BuildConfig.centralSupabaseAnonKeyOverride = '';

      await db.insert('app_config', {
        'config_key': 'supabase_url',
        'config_value': 'https://custom-ailyans.supabase.co',
      });
      await db.insert('app_config', {
        'config_key': 'supabase_anon_key',
        'config_value': 'custom-key',
      });
      await db.insert('app_config', {
        'config_key': 'supabase_sync_email',
        'config_value': 'sync@ailyans.local',
      });
      await db.insert('app_config', {
        'config_key': 'supabase_sync_password',
        'config_value': 'sync-pass',
      });

      // Even though network/auth fails, _currentUrl is set from app_config for Ailyans edition.
      await SupabaseClientWrapper.init();
      expect(
        SupabaseClientWrapper.supabaseUrl,
        'https://custom-ailyans.supabase.co',
      );
    });
  });
}
