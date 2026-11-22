import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/core/sync/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;
  late FakeSyncRemoteAdapter adapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'active_tenant_id': 'tenant_sync_gate',
    });
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();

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
    adapter = FakeSyncRemoteAdapter();
  });

  tearDown(() async {
    SubscriptionService.resetForTesting();
    BuildConfig.resetForTesting();
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  group('Subscription Sync Gate', () {
    test('Expired subscription pauses push/pull, preserves _sync_outbox; renewal resumes and drains backlog', () async {
      BuildConfig.isAilyansEditionOverride = false;
      final service = SyncService(adapter: adapter, openDb: () async => db);

      // 1. Enqueue outbox mutations
      await db.insert('app_config', {
        'config_key': 'test_setting',
        'config_value': 'initial',
      });
      // Verify outbox has row
      var outboxCount = await db.query(
        '_sync_outbox',
        where: "table_name = 'app_config' AND record_pk = 'test_setting'",
      );
      expect(outboxCount, isNotEmpty);

      // 2. Set subscription as EXPIRED
      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'tenant_sync_gate',
        plan: 'standard',
        rawStatus: 'expired',
        expiresAt: DateTime.utc(2025, 1, 1),
      );

      // 3. Attempt pushOutbox — MUST BE SKIPPED
      final pushResult = await service.pushOutbox();
      expect(pushResult.skipped, isTrue);
      expect(pushResult.pushedCount, 0);
      expect(
        pushResult.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );
      expect(
        adapter.upserts,
        isEmpty,
        reason: 'Remote adapter must not be called when expired',
      );

      // Verify _sync_outbox row is INTACT
      final outboxAfterPush = await db.query(
        '_sync_outbox',
        where: "table_name = 'app_config' AND record_pk = 'test_setting'",
      );
      expect(
        outboxAfterPush,
        isNotEmpty,
        reason: '_sync_outbox must be preserved while sync is paused',
      );

      // 4. Attempt pullDelta — MUST BE SKIPPED
      final pullResult = await service.pullDelta();
      expect(pullResult.skipped, isTrue);
      expect(pullResult.pulledCount, 0);
      expect(
        pullResult.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );

      // 5. RENEWAL: update subscription to active
      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'tenant_sync_gate',
        plan: 'standard',
        rawStatus: 'active',
        expiresAt: DateTime.utc(2028, 1, 1),
      );

      // 6. Push again — MUST RESUME and DRAIN outbox
      final resumePushResult = await service.pushOutbox();
      expect(resumePushResult.skipped, isFalse);
      expect(resumePushResult.pushedCount, 1);
      expect(adapter.upserts, isNotEmpty);

      // Outbox drained
      final outboxAfterResume = await db.query(
        '_sync_outbox',
        where: "table_name = 'app_config' AND record_pk = 'test_setting'",
      );
      expect(
        outboxAfterResume,
        isEmpty,
        reason: 'Outbox must be drained upon subscription renewal',
      );
    });

    test('Grace period allows sync push and pull normally', () async {
      BuildConfig.isAilyansEditionOverride = false;
      final service = SyncService(adapter: adapter, openDb: () async => db);

      // Subscription expired 5 days ago (in 14-day grace)
      final now = DateTime.utc(2026, 1, 6);
      SubscriptionService.instance.nowProvider = () => now;
      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'tenant_sync_gate',
        plan: 'standard',
        rawStatus: 'active',
        expiresAt: DateTime.utc(2026, 1, 1),
      );

      await db.insert('app_config', {
        'config_key': 'grace_setting',
        'config_value': 'value_grace',
      });

      final pushResult = await service.pushOutbox();
      expect(pushResult.skipped, isFalse);
      expect(pushResult.pushedCount, 1);
      expect(adapter.upserts, isNotEmpty);
    });

    test('Ailyans edition enforces expired status and skips push/pull', () async {
      BuildConfig.isAilyansEditionOverride = true;
      final service = SyncService(adapter: adapter, openDb: () async => db);

      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'ailyans',
        plan: 'standard',
        rawStatus: 'expired',
        expiresAt: DateTime.utc(2020, 1, 1),
      );

      await db.insert('app_config', {
        'config_key': 'ailyans_setting',
        'config_value': 'ailyans_val',
      });

      final pushResult = await service.pushOutbox();
      expect(pushResult.skipped, isTrue);
      expect(pushResult.pushedCount, 0);
      expect(
        pushResult.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );
      expect(adapter.upserts, isEmpty);

      final pullResult = await service.pullDelta();
      expect(pullResult.skipped, isTrue);
      expect(pullResult.pulledCount, 0);
      expect(
        pullResult.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );
    });
  });
}
