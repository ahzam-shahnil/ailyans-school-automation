import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/core/sync/supabase_client.dart';
import 'package:school_automation/core/sync/sync_service.dart';
import 'package:school_automation/main.dart' show runColdBootSync;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Polish — cold-boot subscription gate.
///
/// Cold startup in `main.dart` delegates directly to `SyncService.runStartupPush`
/// and `SyncService.runStartupPull`, which check
/// `SubscriptionService.instance.isSyncAllowed()` before calling
/// `SupabaseClientWrapper.init()`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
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
    SupabaseClientWrapper.resetForTesting();
    SyncService.startupServiceFactory = null;
    SubscriptionService.resetForTesting();
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  group('runColdBootSync gate', () {
    test('expired subscription never calls Supabase init or signIn during cold boot', () async {
      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'tenant_cold_boot',
        rawStatus: 'expired',
        expiresAt: DateTime.utc(2020, 1, 1),
      );
      var initCalls = 0;
      SupabaseClientWrapper.initOverride = () async {
        initCalls++;
        return true;
      };

      await runColdBootSync();

      expect(initCalls, 0);
    });

    test(
      'active subscription proceeds to Supabase init and startup push/pull',
      () async {
        SubscriptionService.instance.overrideRecord = const SubscriptionRecord(
          schoolId: 'tenant_cold_boot',
          rawStatus: 'active',
          expiresAt: null,
        );
        var initCalls = 0;
        SupabaseClientWrapper.initOverride = () async {
          initCalls++;
          return true;
        };
        final adapter = FakeSyncRemoteAdapter();
        var serviceCreations = 0;
        SyncService.startupServiceFactory = () {
          serviceCreations++;
          return SyncService(adapter: adapter, openDb: () async => db);
        };

        await runColdBootSync();

        // Both runStartupPush and runStartupPull check init() and run sync.
        expect(initCalls, 2);
        expect(serviceCreations, 2);
      },
    );

    test('offline init failure completes cold boot without throwing a user-facing error', () async {
      SubscriptionService.instance.overrideRecord = const SubscriptionRecord(
        schoolId: 'tenant_cold_boot',
        rawStatus: 'active',
        expiresAt: null,
      );
      var initCalls = 0;
      SupabaseClientWrapper.initOverride = () async {
        initCalls++;
        throw Exception('SocketException: network unreachable');
      };

      await expectLater(runColdBootSync(), completes);
      expect(initCalls, 2);
    });
  });
}
