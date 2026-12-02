import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/services/subscription_service.dart';
import 'package:school_automation/core/sync/sync_provider.dart';
import 'package:school_automation/core/sync/sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 7 — offline resilience.
///
/// Offline/network errors must never:
/// - leave `isPushing`/`isPulling` stuck at true (which silently disables all
///   later syncs),
/// - escape a manual/periodic sync trigger into the UI,
/// - roll back or delete a local write that already committed,
/// - initialize Supabase when the subscription has expired.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  tearDown(() {
    SubscriptionService.resetForTesting();
  });

  group('SyncPushNotifier offline handling', () {
    test(
      'a throwing push clears isPushing, records the error, and retries',
      () async {
        var attempts = 0;
        final notifier = SyncPushNotifier(
          pushRunner: () async {
            attempts++;
            if (attempts == 1) throw Exception('offline');
            return const SyncPushResult(
              pushedCount: 2,
              failedCount: 0,
              errors: [],
            );
          },
          pullRunner: () async =>
              const SyncPullResult(pulledCount: 0, failedCount: 0, errors: []),
        );
        addTearDown(notifier.dispose);

        await notifier.triggerPush();
        expect(attempts, 1);
        expect(notifier.state.isPushing, isFalse);
        expect(notifier.state.lastFailedCount, 1);
        expect(notifier.state.lastErrors.single, contains('offline'));
        expect(notifier.state.lastAttemptAt, isNotNull);

        // A stuck isPushing flag would make this a no-op.
        await notifier.triggerPush();
        expect(attempts, 2);
        expect(notifier.state.isPushing, isFalse);
        expect(notifier.state.lastPushedCount, 2);
        expect(notifier.state.lastErrors, isEmpty);
      },
    );

    test('a failed push still runs the pull and never throws', () async {
      var pullCalls = 0;
      final notifier = SyncPushNotifier(
        pushRunner: () async => throw Exception('network down'),
        pullRunner: () async {
          pullCalls++;
          return const SyncPullResult(
            pulledCount: 3,
            failedCount: 0,
            errors: [],
          );
        },
      );
      addTearDown(notifier.dispose);

      await notifier.triggerSync();

      expect(pullCalls, 1);
      expect(notifier.state.isPushing, isFalse);
      expect(notifier.state.isPulling, isFalse);
      expect(notifier.state.lastFailedCount, 1);
      expect(notifier.state.lastPulledCount, 3);
    });

    test('a throwing pull clears isPulling and never throws', () async {
      final notifier = SyncPushNotifier(
        pushRunner: () async =>
            const SyncPushResult(pushedCount: 1, failedCount: 0, errors: []),
        pullRunner: () async => throw Exception('offline pull'),
      );
      addTearDown(notifier.dispose);

      await notifier.triggerManualSync();

      expect(notifier.state.isPushing, isFalse);
      expect(notifier.state.isPulling, isFalse);
      expect(notifier.state.lastPullFailedCount, 1);
      expect(notifier.state.lastPulledAt, isNotNull);
    });

    test('a throwing post-pull refresh cannot corrupt sync state', () async {
      final notifier = SyncPushNotifier(
        pushRunner: () async =>
            const SyncPushResult(pushedCount: 0, failedCount: 0, errors: []),
        pullRunner: () async =>
            const SyncPullResult(pulledCount: 4, failedCount: 0, errors: []),
        onPullComplete: (_) => throw StateError('provider disposed'),
      );
      addTearDown(notifier.dispose);

      await notifier.triggerManualSync();

      expect(notifier.state.isPulling, isFalse);
      expect(notifier.state.lastPullFailedCount, 0);
      expect(notifier.state.lastPulledCount, 4);
    });
  });

  group('offline push preserves local writes', () {
    late Database db;

    setUp(() async {
      SubscriptionService.instance.overrideRecord = const SubscriptionRecord(
        schoolId: 'tenant_offline',
        rawStatus: 'active',
        expiresAt: null,
      );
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
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    test(
      'a failed remote push keeps the local row and its outbox entry',
      () async {
        final adapter = FakeSyncRemoteAdapter()..failTables.add('app_config');
        final service = SyncService(adapter: adapter, openDb: () async => db);

        await db.insert('app_config', {
          'config_key': 'offline_setting',
          'config_value': 'written_offline',
        });

        final result = await service.pushOutbox();

        expect(result.failedCount, 1);
        expect(result.pushedCount, 0);
        expect(result.errors.single, contains('app_config'));

        // The user's local write is intact.
        final local = await db.query(
          'app_config',
          where: 'config_key = ?',
          whereArgs: ['offline_setting'],
        );
        expect(local.single['config_value'], 'written_offline');

        // The durable outbox entry is retained for the next retry.
        final outbox = await db.query(
          '_sync_outbox',
          where: "table_name = 'app_config' AND record_pk = 'offline_setting'",
        );
        expect(outbox, isNotEmpty);
        expect(outbox.single['retry_count'], 1);
        expect(outbox.single['last_error'], isNotNull);
      },
    );
  });

  group('subscription gate before network init', () {
    test('expired subscription skips startup push/pull', () async {
      SubscriptionService.instance.overrideRecord = SubscriptionRecord(
        schoolId: 'tenant_offline',
        rawStatus: 'expired',
        expiresAt: DateTime.utc(2020, 1, 1),
      );

      final push = await SyncService.runStartupPush();
      final pull = await SyncService.runStartupPull();

      expect(push.skipped, isTrue);
      expect(push.pushedCount, 0);
      expect(
        push.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );
      expect(pull.skipped, isTrue);
      expect(pull.pulledCount, 0);
      expect(
        pull.errors,
        contains('Subscription expired — renew to resume cloud sync'),
      );
    });

    test(
      'expired subscription skips force push/pull before service creation',
      () async {
        SubscriptionService.instance.overrideRecord = SubscriptionRecord(
          schoolId: 'tenant_offline',
          rawStatus: 'expired',
          expiresAt: DateTime.utc(2020, 1, 1),
        );
        var factoryCalls = 0;

        final push = await SyncService.runForcePushAll(
          serviceFactory: () {
            factoryCalls++;
            return SyncService();
          },
        );
        final pull = await SyncService.runForcePullAll(
          serviceFactory: () {
            factoryCalls++;
            return SyncService();
          },
        );

        expect(push.skipped, isTrue);
        expect(pull.skipped, isTrue);
        expect(
          factoryCalls,
          0,
          reason: 'The gate must run before the network/service bootstrap',
        );
      },
    );
  });
}
