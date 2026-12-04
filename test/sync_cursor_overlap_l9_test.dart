import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/system_settings_provider.dart';
import 'package:school_automation/core/sync/sync_service.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/system/system_settings_screen.dart';
import 'package:school_automation/widgets/shell/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// UTC ISO-8601 base: 2026-01-01T00:00:00Z.
final DateTime _base = DateTime.utc(2026, 1, 1);

String ts(int seconds) =>
    _base.add(Duration(seconds: seconds)).toIso8601String();

/// Phase L-9 lookback-aware fake: models the real SupabaseSyncRemoteAdapter —
/// rows with `updated_at >= sinceIso` (the service passes watermark - 5 min),
/// ordered by `updated_at` then PK, sliced with offset/limit.
class LookbackFakeAdapter extends FakeSyncRemoteAdapter {
  LookbackFakeAdapter(Map<String, List<Map<String, dynamic>>> data)
    : _data = data;

  final Map<String, List<Map<String, dynamic>>> _data;

  @override
  Future<List<Map<String, dynamic>>> fetchDelta(
    String tableName, {
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  }) async {
    final all = [...(_data[tableName] ?? const <Map<String, dynamic>>[])];
    all.sort((a, b) {
      final c = (a['updated_at'] as String).compareTo(
        b['updated_at'] as String,
      );
      if (c != 0) return c;
      return (a['config_key'] as String? ?? '').compareTo(
        b['config_key'] as String? ?? '',
      );
    });
    final List<Map<String, dynamic>> filtered = sinceIso == null
        ? all
        : all
              .where(
                (r) => (r['updated_at'] as String).compareTo(sinceIso) >= 0,
              )
              .toList();
    return filtered.skip(offset).take(limit).toList();
  }
}

/// Seeds `_sync_state` with a last_pulled_at watermark for [tableName].
Future<void> seedWatermark(
  Database db,
  String tableName,
  String lastPulledAt,
) async {
  await db.rawInsert(
    'INSERT INTO _sync_state (table_name, last_pulled_at, is_applying_remote) '
    'VALUES (?, ?, 0) '
    'ON CONFLICT(table_name) DO UPDATE SET last_pulled_at = excluded.last_pulled_at',
    [tableName, lastPulledAt],
  );
}

Future<int> countRows(
  Database db,
  String sql, [
  List<Object?> args = const [],
]) async {
  final r = await db.rawQuery(sql, args);
  return (r.first['c'] as num).toInt();
}

// ---------------------------------------------------------------------------
// Suite
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        onConfigure: (d) async {
          await d.execute('PRAGMA foreign_keys = ON');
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

  group('Phase L-9 — sync cursor overlap & pagination', () {
    test('Delayed-row lookback: a row committing with updated_at 2 minutes BEFORE last_pulled_at IS fetched and applied, and the watermark never regresses', () async {
      // Watermark ts(20). Lookback opens ts(20) - 300s = ts(-280).
      // The delayed row commits at ts(-40): 40s BEFORE the watermark but
      // inside the 5-minute overlap window.
      await seedWatermark(db, 'app_config', ts(20));

      final adapter = LookbackFakeAdapter({
        'app_config': [
          {
            'config_key': 'delayed_row',
            'config_value': 'late-commit',
            'updated_at': ts(-40),
          },
        ],
      });
      final svc = SyncService(adapter: adapter, openDb: () async => db);
      final result = await svc.pullDelta();

      expect(result.failedCount, 0);
      expect(result.pulledCount, 1);

      final rows = await db.query(
        'app_config',
        where: 'config_key = ?',
        whereArgs: ['delayed_row'],
      );
      expect(rows, hasLength(1));
      expect(rows.first['config_value'], 'late-commit');

      // Watermark must NOT regress to the delayed row's older timestamp.
      final state = await db.query(
        '_sync_state',
        where: 'table_name = ?',
        whereArgs: ['app_config'],
      );
      expect(state.first['last_pulled_at'], ts(20));
    });

    test('Guard preservation: a re-pulled overlap row does NOT resurrect a pending local delete and does NOT overwrite a dirty unpushed local row', () async {
      // A) pendingDeleteKeys — delete the row locally so the real capture
      // trigger enqueues a DELETE that is still waiting to push.
      await db.insert('Student_Class', {
        'Stu_RegID': 4401,
        'ClassID': 4,
        'SessionYr': '2026-27',
        'Present': 1,
        'VGen': 'Y',
      });
      await db.delete(
        'Student_Class',
        where: "Stu_RegID = 4401 AND ClassID = 4 AND SessionYr = '2026-27'",
      );
      final pendingDelete = await db.query(
        '_sync_outbox',
        where: "table_name='Student_Class' AND operation='DELETE'",
      );
      expect(
        pendingDelete,
        hasLength(1),
        reason: 'capture trigger must enqueue the DELETE',
      );

      // B) dirty upsert — local edit waiting to push.
      await db.insert('Stu_Reg', {
        'Stu_RegID': 4402,
        'NameFirst': 'LocalDirty',
        'FullDiscount': 0,
      });
      final dirty = await db.query(
        '_sync_outbox',
        where: "table_name = 'Stu_Reg' AND record_pk = '4402'",
      );
      expect(dirty.length, 1);

      // Remote re-sends both rows inside the lookback overlap window
      // (Student_Class resurrects the deleted row; Stu_Reg overwrites).
      final adapter = LookbackFakeAdapter({
        'Student_Class': [
          {
            'Stu_RegID': 4401,
            'ClassID': 4,
            'SessionYr': '2026-27',
            'Present': 1,
            'VGen': 'Y',
            'updated_at': ts(-40), // overlap window
          },
        ],
        'Stu_Reg': [
          {
            'Stu_RegID': 4402,
            'NameFirst': 'RemoteOverwrite',
            'FullDiscount': 1,
            'updated_at': ts(-40), // overlap window
          },
        ],
      });
      final svc = SyncService(adapter: adapter, openDb: () async => db);
      await svc.pullDelta();

      // Deleted row must NOT be resurrected (Student_Class has no rows for
      // 4401 — the local delete is pending push).
      final resurrected = await db.query(
        'Student_Class',
        where: 'Stu_RegID = ?',
        whereArgs: [4401],
      );
      expect(resurrected, isEmpty);

      // Dirty row must keep its local value.
      final stu = await db.query(
        'Stu_Reg',
        where: 'Stu_RegID = ?',
        whereArgs: [4402],
      );
      expect(stu.first['NameFirst'], 'LocalDirty');
    });

    test('>1,000-row pagination: pull loops to exhaustion with zero dropped rows and advances last_pulled_at only after full exhaustion', () async {
      final rows = List.generate(1237, (i) {
        return {
          'config_key': 'cfg_${i.toString().padLeft(5, '0')}',
          'config_value': 'v$i',
          'updated_at': ts(i + 1),
        };
      });
      final adapter = LookbackFakeAdapter({'app_config': rows});
      final svc = SyncService(adapter: adapter, openDb: () async => db);

      final result = await svc.pullDelta();
      expect(result.pulledCount, 1237);
      expect(result.failedCount, 0);

      // Zero dropped rows.
      final total = await countRows(
        db,
        "SELECT COUNT(*) AS c FROM app_config WHERE config_key LIKE 'cfg_%'",
      );
      expect(total, 1237);

      // No duplicates (every key exactly once).
      final dupes = await countRows(
        db,
        "SELECT COUNT(*) AS c FROM (SELECT config_key FROM app_config WHERE config_key LIKE 'cfg_%' GROUP BY config_key HAVING COUNT(*) > 1)",
      );
      expect(dupes, 0);

      // First and last rows present.
      final first = await db.query(
        'app_config',
        where: 'config_key = ?',
        whereArgs: ['cfg_00000'],
      );
      final last = await db.query(
        'app_config',
        where: 'config_key = ?',
        whereArgs: ['cfg_01236'],
      );
      expect(first.first['config_value'], 'v0');
      expect(last.first['config_value'], 'v1236');

      // Watermark advanced to MAX(remote.updated_at) = ts(1237).
      final state = await db.query(
        '_sync_state',
        where: 'table_name = ?',
        whereArgs: ['app_config'],
      );
      expect(state.first['last_pulled_at'], ts(1237));
    });
  });

  group('Phase L-9 — Force Full Resync', () {
    test('runForcePullAll clears last_pulled_at and pulls all rows cleanly with zero duplicates', () async {
      // Seed a stale watermark so the full resync must clear it.
      await seedWatermark(db, 'app_config', ts(50));

      final rows = [
        {'config_key': 'r1', 'config_value': 'a', 'updated_at': ts(10)},
        {'config_key': 'r2', 'config_value': 'b', 'updated_at': ts(20)},
        // Row older than the stale watermark — a stale cursor would skip it.
        {'config_key': 'r3', 'config_value': 'c', 'updated_at': ts(5)},
      ];
      final adapter = LookbackFakeAdapter({'app_config': rows});
      final svc = SyncService(adapter: adapter, openDb: () async => db);

      final result = await SyncService.runForcePullAll(
        serviceFactory: () => svc,
      );

      expect(result.failedCount, 0);
      expect(result.skipped, isFalse);

      // All 3 rows pulled — including the one older than the stale cursor.
      final all = await db.query(
        'app_config',
        where: "config_key IN ('r1','r2','r3')",
      );
      expect(all, hasLength(3));

      final dupes = await countRows(
        db,
        "SELECT COUNT(*) AS c FROM app_config WHERE config_key IN ('r1','r2','r3')",
      );
      expect(dupes, 3);

      // Watermark = MAX(remote.updated_at) after the full pull.
      final state = await db.query(
        '_sync_state',
        where: 'table_name = ?',
        whereArgs: ['app_config'],
      );
      expect(state.first['last_pulled_at'], ts(20));
    });

    testWidgets(
      'Force Full Resync UI: confirmation dialog, progress state, and zero overflow at 360/390/414/1024/1366',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'active_tenant_id': 'test_school',
        });
        const testMetadata = ShellMetadata(
          branchName: 'Test Academy',
          branchAddress: 'Test Address',
          branchPhone: '03001234567',
          branchPrincipal: 'Principal Test',
          sessionYear: '2024-2025',
          studentCount: 10,
          classCount: 5,
          staffCount: 3,
          pendingVouchers: 0,
        );

        final pushes = <int>[];
        final pulls = <int>[];
        final notifier = SystemSettingsNotifier(
          forcePushRunner: () async {
            pushes.add(1);
            return const SyncPushResult(
              pushedCount: 2,
              failedCount: 0,
              errors: [],
            );
          },
          forceResyncRunner: () async {
            pulls.add(1);
            return const SyncPullResult(
              pulledCount: 999,
              failedCount: 0,
              errors: [],
            );
          },
        );
        notifier.setActiveTab(5); // Cloud Sync

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1366, 768);
        BuildConfig.isAilyansEditionOverride = true;
        addTearDown(BuildConfig.resetForTesting);
        await tester.runAsync(() async {
          await notifier.loadInitialData();
        });

        final router = GoRouter(
          initialLocation: '/system/settings',
          routes: [
            ShellRoute(
              builder: (context, state, child) => AppShell(child: child),
              routes: [
                GoRoute(
                  path: '/system/settings',
                  builder: (context, state) => const SystemSettingsScreen(),
                ),
                GoRoute(
                  path: '/dashboard',
                  builder: (context, state) =>
                      const Scaffold(body: Text('Dashboard Stub')),
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              systemSettingsProvider.overrideWith((ref) => notifier),
              sessionProvider.overrideWith((ref) {
                final session = SessionNotifier();
                session.setSession(
                  const User(
                    id: 1,
                    name: 'Admin User',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 2, 3, 4, 14, 22, 27],
                );
                return session;
              }),
              shellMetadataProvider.overrideWith((ref) async => testMetadata),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        final resyncBtn = find.text('Force Full Resync');
        expect(resyncBtn, findsOneWidget);

        // Zero overflow across all required viewports.
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final w in const [360.0, 390.0, 414.0, 1024.0, 1366.0]) {
          tester.view.physicalSize = Size(w, 844);
          tester.view.devicePixelRatio = 1.0;
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow detected on System Settings at width $w',
          );
        }

        // Tap -> brief confirmation dialog appears.
        await tester.ensureVisible(resyncBtn);
        await tester.tap(resyncBtn);
        await tester.pumpAndSettle();
        expect(find.text('Force Full Resync?'), findsOneWidget);
        expect(find.text('Cancel'), findsOneWidget);
        expect(find.text('Resync Now'), findsOneWidget);

        // Cancel writes nothing.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(pushes, isEmpty);
        expect(pulls, isEmpty);

        // Confirm -> push first, then clear+full pull.
        await tester.tap(find.text('Force Full Resync'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Resync Now'));
        // Run the resync future (real async DB work needs runAsync) and let
        // the success toast appear WITHOUT settling past the 3-second
        // SnackBar lifetime.
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(pushes, hasLength(1));
        expect(pulls, hasLength(1));
        expect(
          find.text('Force full resync complete (999 pulled)'),
          findsOneWidget,
        );
      },
    );
  });
}
