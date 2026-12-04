import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../db/database.dart';
import '../db/migrations.dart';
import '../services/subscription_service.dart';
import 'node_id_allocator.dart';
import 'supabase_client.dart';

// ============================================================================
// Remote adapter — injectable for tests (Supabase.instance crashes in tests)
// ============================================================================

abstract class SyncRemoteAdapter {
  Future<void> upsertRow(String tableName, Map<String, dynamic> payload);
  Future<void> deleteRow(String tableName, Map<String, dynamic> pkMatch);
  Future<List<Map<String, dynamic>>> fetchDelta(
    String tableName, {
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  });
  Future<List<Map<String, dynamic>>> fetchTombstones({
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  });
}

class SupabaseSyncRemoteAdapter implements SyncRemoteAdapter {
  const SupabaseSyncRemoteAdapter();

  @override
  Future<void> upsertRow(String tableName, Map<String, dynamic> payload) async {
    await Supabase.instance.client.rpc(
      'upsert_$tableName',
      params: {'p_payload': payload},
    );
  }

  @override
  Future<void> deleteRow(String tableName, Map<String, dynamic> pkMatch) async {
    await Supabase.instance.client
        .from(tableName)
        .delete()
        .match(pkMatch.cast<String, Object>());
    await Supabase.instance.client.from('_sync_tombstones').insert({
      'table_name': tableName,
      'pk_json': pkMatch,
    });
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstones({
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  }) async {
    var query = Supabase.instance.client.from('_sync_tombstones').select();
    if (schoolId != null) {
      query = query.eq('school_id', schoolId);
    }
    if (sinceIso != null) {
      query = query.gt('deleted_at', sinceIso);
    }
    final rows = await query
        .order('deleted_at', ascending: true)
        .range(offset, offset + limit - 1);
    return List<Map<String, dynamic>>.from(rows);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchDelta(
    String tableName, {
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  }) async {
    var query = Supabase.instance.client.from(tableName).select();
    // Phase L-9: the service passes a lookback ISO (watermark - 5 min) and
    // this adapter uses GTE so the boundary row itself is re-read. Strict GT
    // permanently skipped rows committed with `updated_at <= watermark`.
    if (sinceIso != null) {
      query = query.gte('updated_at', sinceIso);
    }
    // G-10 Shot 6b: multi-tenant isolation — only pull rows belonging to the
    // active school. The service resolves the id from app_config and strips
    // it from each row before the local SQLite write.
    if (schoolId != null) {
      query = query.eq('school_id', schoolId);
    }
    // Phase L-9: deterministic ordering — `updated_at` ascending with PK
    // columns as tie-breakers — so offset pagination can never skip or
    // duplicate rows when several rows share one timestamp.
    final pkCols = kPkColumns[tableName] ?? const <String>[];
    PostgrestTransformBuilder<PostgrestList> ordered = query.order(
      'updated_at',
      ascending: true,
    );
    for (final pkCol in pkCols) {
      ordered = ordered.order(pkCol, ascending: true);
    }
    final rows = await ordered.range(offset, offset + limit - 1);
    return List<Map<String, dynamic>>.from(rows);
  }
}

/// Test-only fake. Injected from test/sync_push_test.dart.
@visibleForTesting
class FakeSyncRemoteAdapter implements SyncRemoteAdapter {
  final List<({String table, Map<String, dynamic> payload})> upserts = [];
  final List<({String table, Map<String, dynamic> pk})> deletes = [];
  final Set<String> failTables = {};

  /// Optional fake for fetchDelta. Returns [] if null (push tests unaffected).
  List<Map<String, dynamic>> Function(
    String table,
    String? sinceIso,
    int offset,
    int limit,
  )?
  fakeFetchDelta;

  /// Optional fake for fetchTombstones. Returns [] if null (existing tests unaffected).
  List<Map<String, dynamic>> Function(
    String? sinceIso,
    String? schoolId,
    int offset,
    int limit,
  )?
  fakeFetchTombstones;

  /// G-10 Shot 6b: the school_id passed to the most recent fetchDelta call,
  /// so tests can assert the service resolves and forwards it (the .eq
  /// filter itself lives in [SupabaseSyncRemoteAdapter]).
  String? lastFetchSchoolId;

  @override
  Future<void> upsertRow(String tableName, Map<String, dynamic> payload) async {
    if (failTables.contains(tableName)) {
      throw Exception('Simulated failure for $tableName');
    }
    upserts.add((table: tableName, payload: payload));
  }

  @override
  Future<void> deleteRow(String tableName, Map<String, dynamic> pkMatch) async {
    if (failTables.contains(tableName)) {
      throw Exception('Simulated failure for $tableName');
    }
    deletes.add((table: tableName, pk: pkMatch));
  }

  @override
  Future<List<Map<String, dynamic>>> fetchDelta(
    String tableName, {
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  }) async {
    lastFetchSchoolId = schoolId;
    if (fakeFetchDelta == null) return const [];
    if (failTables.contains(tableName)) {
      throw Exception('Simulated fetchDelta failure for $tableName');
    }
    return fakeFetchDelta!(tableName, sinceIso, offset, limit);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstones({
    String? sinceIso,
    String? schoolId,
    int offset = 0,
    int limit = 500,
  }) async {
    lastFetchSchoolId = schoolId;
    if (fakeFetchTombstones == null) return const [];
    if (failTables.contains('_sync_tombstones')) {
      throw Exception('Simulated fetchTombstones failure');
    }
    return fakeFetchTombstones!(sinceIso, schoolId, offset, limit);
  }
}

// ============================================================================
// PK metadata for all 28 synced tables
// ============================================================================

const Map<String, List<String>> kPkColumns = {
  // G-10 Shot 12a: master/reference tables.
  'Users': ['ID'],
  'Class': ['ClassID'],
  'ClassSec': ['ClassSecID'],
  'Subject': ['SubjID'],
  'Subj_Class': ['SubjID', 'ClassID'],
  'FeeParameters': ['FeeParamID'],
  'Cls_Param_Fee': ['ClassID', 'FeeParamID', 'FeeYr'],
  'BankInfo': ['BankInfoID'],
  'ExamTerm': ['ExTermID'],
  'Stu_Reg': ['Stu_RegID'],
  'Student_Class': ['Stu_RegID', 'ClassID', 'SessionYr'],
  'Sibling_Links': ['LinkID'],
  'VoucharMas': ['VoucherMasID'],
  'VoucharDet': ['VoucharDetID', 'VoucharMasID', 'feeParameterID'],
  'FeeTransaction': ['FeeTransID'],
  'StuAdv': ['StuAdvID'],
  'AttMas': ['ClassID', 'ClassSecID', 'AttDate'],
  'AttDet': ['AttMasID', 'Stu_RegID'],
  'TAtt': ['TeacherID', 'AttDate'],
  'Teachers': ['TeacherID'],
  'TSalMas': ['TeacherID', 'SalMonth'],
  'TSalDet': ['TSalMasID', 'Detail'],
  'ExamInfo': ['ExTermID', 'SessionYR'],
  'ExamMas': ['ExamInfoID', 'Stu_RegID'],
  'ExamDet': ['ExamMasID', 'SubjID'],
  'SchLeaving': ['StuRegID'],
  'Books': ['BookID'],
  'app_config': ['config_key'],
};

/// Single-column INTEGER/BIGINT PK tables (7 tables, including SchLeaving).
const Set<String> kIntegerPkTables = {
  // G-10 Shot 12a: single-int-PK master tables (the 2 composite-PK master
  // tables, Subj_Class and Cls_Param_Fee, are deliberately NOT here).
  'Users',
  'Class',
  'ClassSec',
  'Subject',
  'FeeParameters',
  'BankInfo',
  'ExamTerm',
  'Stu_Reg',
  'Sibling_Links',
  'FeeTransaction',
  'StuAdv',
  'Teachers',
  'SchLeaving',
  'Books',
};

/// Phase L-9: incremental-pull lookback overlap window. Remote commits can
/// land with `updated_at <= last_pulled_at` when Postgres timestamps are
/// taken from concurrent-transaction start times or shared across batch
/// upserts; the pull therefore re-reads this much history every run.
/// Re-pulled rows still pass the pending-delete / dirty-row guards, so the
/// overlap can never resurrect or clobber local state.
const Duration kSyncLookbackOverlap = Duration(minutes: 5);

/// Pull order respects FK dependencies (parents before children).
const List<String> kPullTableOrder = [
  // G-10 Shot 12a: master/reference tables first — every transactional table
  // references them.
  'Users', 'Class', 'ClassSec', 'Subject', 'Subj_Class',
  'FeeParameters', 'Cls_Param_Fee', 'BankInfo', 'ExamTerm',
  'Stu_Reg', 'Teachers', 'Books', 'ExamInfo', 'app_config',
  'Student_Class', 'Sibling_Links', 'VoucharMas', 'TSalMas', 'ExamMas',
  'SchLeaving', 'StuAdv',
  'VoucharDet', 'TSalDet', 'AttMas', 'ExamDet',
  'FeeTransaction', 'AttDet', 'TAtt',
];

/// Device-local app_config keys. These must never cross the sync boundary:
/// each device owns its node block and its own Supabase credentials.
const Set<String> kDeviceLocalConfigKeys = {
  'node_id',
  'supabase_url',
  'supabase_anon_key',
  'supabase_sync_email',
  'supabase_sync_password',
};

/// G-10 Shot 6b: tenant-identity app_config key. Like the device-local keys,
/// it must never be pushed or overwritten by pull — the active school is
/// resolved on this device (license activation / tenant provisioning), never
/// synced from a remote.
const Set<String> kTenantLocalConfigKeys = {'school_id'};

/// All app_config keys protected from sync (device-local + tenant identity).
///
/// G-10 Shot 12a: the one-time master-table backfill marker is added here
/// rather than to [kDeviceLocalConfigKeys], because that set is asserted as
/// an exact literal by an existing (frozen) test. Both pushOutbox and
/// pullDelta filter on this union set, so the marker is still excluded from
/// both directions.
const Set<String> kProtectedConfigKeys = {
  ...kDeviceLocalConfigKeys,
  ...kTenantLocalConfigKeys,
  'master_sync_backfill_v1',
  'school_logo_path', // K-6-h: device-local logo path; file lives on this device only
};

// ============================================================================
// Result types
// ============================================================================

class SyncPushResult {
  final int pushedCount;
  final int failedCount;
  final List<String> errors;
  final bool skipped;

  const SyncPushResult({
    required this.pushedCount,
    required this.failedCount,
    required this.errors,
    this.skipped = false,
  });

  static const skippedResult = SyncPushResult(
    pushedCount: 0,
    failedCount: 0,
    errors: [],
    skipped: true,
  );
}

class SyncPullResult {
  final int pulledCount;
  final int failedCount;
  final List<String> errors;
  final bool skipped;

  const SyncPullResult({
    required this.pulledCount,
    required this.failedCount,
    required this.errors,
    this.skipped = false,
  });

  static const skippedResult = SyncPullResult(
    pulledCount: 0,
    failedCount: 0,
    errors: [],
    skipped: true,
  );
}

// ============================================================================
// SyncService
// ============================================================================

class SyncService {
  final SyncRemoteAdapter _adapter;
  final Future<Database> Function() _openDb;
  static const int _batchSize = 100;

  SyncService({SyncRemoteAdapter? adapter, Future<Database> Function()? openDb})
    : _adapter = adapter ?? const SupabaseSyncRemoteAdapter(),
      _openDb = openDb ?? (() => DatabaseService.instance.database);

  /// G-10 Shot 12a: one-time backfill of existing master-table rows into the
  /// sync outbox. The 9 master tables were registered for sync AFTER their
  /// local data already existed, so their rows never passed through a capture
  /// trigger. This enqueues every existing row as an `UPSERT` outbox entry
  /// (outbox-format-exact: table_name / record_pk / operation='UPSERT' /
  /// created_at), guarded by the `master_sync_backfill_v1` app_config marker
  /// so it runs exactly once per database.
  ///
  /// Per-table skip rule: a master table whose `_sync_state` row already has
  /// a `last_pushed_at` watermark is considered already pushed and skipped
  /// (crash-resume: partially enqueued tables re-enqueue only their unsynced
  /// remainder — outbox pushes are idempotent server-side upserts).
  ///
  /// record_pk values come from the SAME expression builder the capture
  /// triggers use ([SchemaMigrations.buildRecordPkExpr]) — never re-derived.
  ///
  /// The FLUTTER_TEST guard mirrors `TenantNotifier.loadTenant`: widget
  /// tests that tap Refresh-style buttons route through `runStartupPush`
  /// and must never open the host database or mutate their fixtures.
  static Future<void> enqueueInitialMasterTablesIfNeeded(Database db) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;

    final marker = await db.rawQuery(
      "SELECT config_value FROM app_config "
      "WHERE config_key = 'master_sync_backfill_v1'",
    );
    if (marker.isNotEmpty && marker.first['config_value'] == '1') return;

    const masterTables = <String>[
      'Users',
      'Class',
      'ClassSec',
      'Subject',
      'Subj_Class',
      'FeeParameters',
      'Cls_Param_Fee',
      'BankInfo',
      'ExamTerm',
    ];

    final createdAt = DateTime.now().toUtc().toIso8601String();
    int enqueued = 0;

    for (final table in masterTables) {
      final pushed = await db.rawQuery(
        'SELECT last_pushed_at FROM _sync_state WHERE table_name = ?',
        [table],
      );
      if (pushed.isNotEmpty && pushed.first['last_pushed_at'] != null) {
        continue;
      }

      // SELECT-side reuse of the trigger record_pk expression (alias `t`).
      final pkRows = await db.rawQuery(
        'SELECT ${SchemaMigrations.buildRecordPkExpr(table, 't')} AS record_pk '
        'FROM "$table" t',
      );
      for (final row in pkRows) {
        await db.insert('_sync_outbox', <String, Object?>{
          'table_name': table,
          'record_pk': row['record_pk'] as String,
          'operation': 'UPSERT',
          'payload_json': null,
          'created_at': createdAt,
        });
        enqueued++;
      }
    }

    await db.rawInsert(
      "INSERT OR REPLACE INTO app_config (config_key, config_value) "
      "VALUES ('master_sync_backfill_v1', '1')",
    );
    debugPrint(
      '[G-10 12a] Master-table backfill: enqueued $enqueued rows across '
      '${masterTables.length} tables',
    );
  }

  /// True when ISO timestamp [a] is strictly later than [b] (parsed
  /// comparison — remote strings may carry `Z` or `+00:00` suffixes).
  static bool _isAfter(String a, String b) {
    final da = DateTime.tryParse(a);
    final db2 = DateTime.tryParse(b);
    if (da == null || db2 == null) return a.compareTo(b) > 0;
    return da.isAfter(db2);
  }

  /// Phase L-9: advances the pull watermark for [tableName] to [maxIso]
  /// monotonically — never regressing an existing [existingIso]. Writes the
  /// `__global__` guard flag the same way (read-modify-max). Raw SQL keeps
  /// the exact historical upsert shape of `_sync_state`.
  static Future<void> _advancePullWatermark(
    Database db,
    String tableName,
    String maxIso, {
    String? existingIso,
  }) async {
    String? candidate = maxIso;
    if (existingIso != null &&
        existingIso.isNotEmpty &&
        !_isAfter(candidate, existingIso)) {
      candidate = null; // lookback row older than the watermark: no-op
    }
    if (candidate == null) return;

    await db.rawInsert(
      'INSERT INTO _sync_state '
      '(table_name, last_pulled_at, is_applying_remote) '
      'VALUES (?, ?, 0) '
      'ON CONFLICT(table_name) DO UPDATE '
      'SET last_pulled_at = excluded.last_pulled_at',
      [tableName, candidate],
    );

    // __global__: monotonic read-modify-max across tables.
    final globalRows = await db.query(
      '_sync_state',
      columns: ['last_pulled_at'],
      where: "table_name = '__global__'",
    );
    final globalCurrent = globalRows.isEmpty
        ? null
        : globalRows.first['last_pulled_at'] as String?;
    if (globalCurrent == null || _isAfter(candidate, globalCurrent)) {
      await db.rawUpdate(
        "UPDATE _sync_state SET last_pulled_at = ? "
        "WHERE table_name = '__global__'",
        [candidate],
      );
    }
  }

  /// Returns true when cloud sync may run. Fail-open: a subscription lookup
  /// failure (offline first run, uninitialized plugin) must never block local
  /// writes or the app; only an explicit `expired` status pauses sync.
  static Future<bool> _isSyncAllowedOrFailOpen() async {
    try {
      return await SubscriptionService.instance.isSyncAllowed();
    } catch (e) {
      debugPrint('[SubscriptionGate] status check failed, allowing sync: $e');
      return true;
    }
  }

  /// Test-only factory for [runStartupPush] and [runStartupPull] so cold-boot
  /// gate tests can verify the active post-init path without hitting network.
  @visibleForTesting
  static SyncService Function()? startupServiceFactory;

  /// Startup push: awaits idempotent init, resets any stale re-entrancy guard,
  /// then drains the outbox. Skipped if offline/unconfigured. Never throws.
  static Future<SyncPushResult> runStartupPush() async {
    // Gate before touching Supabase so an expired subscription does not even
    // initialize the network client.
    if (!await _isSyncAllowedOrFailOpen()) {
      debugPrint(
        '[SubscriptionGate] Startup push skipped: subscription expired',
      );
      return const SyncPushResult(
        pushedCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    // G-10 Shot 12a: before any push, make sure the pre-existing master-table
    // rows are enqueued for their first cloud push (one-time, marker-guarded).
    // Runs at the very top so EVERY sync entry point that drains the outbox
    // (startup push, manual sync, periodic sync) covers the backfill.
    try {
      final db = await DatabaseService.instance.database;
      await enqueueInitialMasterTablesIfNeeded(db);
    } catch (e) {
      debugPrint('[G-10 12a] Master-table backfill skipped: $e');
    }

    bool ready;
    try {
      ready = await SupabaseClientWrapper.init();
    } catch (e) {
      debugPrint('[F-4a-2] Startup push init failed (offline?): $e');
      return SyncPushResult(
        pushedCount: 0,
        failedCount: 0,
        errors: [e.toString()],
        skipped: true,
      );
    }
    if (!ready) {
      debugPrint('[F-4a-2] Skipping startup push (not ready/offline)');
      return SyncPushResult.skippedResult;
    }
    try {
      // F-4b: defensive reset in case a prior pull crashed before clearing
      // is_applying_remote, which would permanently suppress outbox triggers.
      final db = await DatabaseService.instance.database;
      await db.rawUpdate(
        "UPDATE _sync_state SET is_applying_remote = 0 "
        "WHERE table_name = '__global__'",
      );
      final svc = (startupServiceFactory ?? SyncService.new)();
      return await svc.pushOutbox();
    } catch (e) {
      debugPrint('[F-4a-2] Startup push error: $e');
      return SyncPushResult(
        pushedCount: 0,
        failedCount: 0,
        errors: [e.toString()],
      );
    }
  }

  /// Startup pull: awaits idempotent init, then pulls deltas for all 28 tables.
  /// Skipped if offline/unconfigured. Never throws.
  static Future<SyncPullResult> runStartupPull() async {
    // Gate before touching Supabase so an expired subscription does not even
    // initialize the network client.
    if (!await _isSyncAllowedOrFailOpen()) {
      debugPrint(
        '[SubscriptionGate] Startup pull skipped: subscription expired',
      );
      return const SyncPullResult(
        pulledCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    bool ready;
    try {
      ready = await SupabaseClientWrapper.init();
    } catch (e) {
      debugPrint('[F-4b] Startup pull init failed (offline?): $e');
      return SyncPullResult(
        pulledCount: 0,
        failedCount: 0,
        errors: [e.toString()],
        skipped: true,
      );
    }
    if (!ready) {
      debugPrint('[F-4b] Skipping startup pull (not ready/offline)');
      return SyncPullResult.skippedResult;
    }
    try {
      final svc = (startupServiceFactory ?? SyncService.new)();
      return await svc.pullDelta();
    } catch (e) {
      debugPrint('[F-4b] Startup pull error: $e');
      return SyncPullResult(
        pulledCount: 0,
        failedCount: 0,
        errors: [e.toString()],
      );
    }
  }

  /// Force push: reset retry state on every failed outbox row, then drain the
  /// outbox until it is empty. Does NOT push arbitrary local rows — only the
  /// pending outbox. Skipped when unconfigured unless a [serviceFactory] is
  /// injected (unit tests).
  static Future<SyncPushResult> runForcePushAll({
    SyncService Function()? serviceFactory,
  }) async {
    if (!await _isSyncAllowedOrFailOpen()) {
      debugPrint('[SubscriptionGate] Force push skipped: subscription expired');
      return const SyncPushResult(
        pushedCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    if (serviceFactory == null) {
      bool ready;
      try {
        ready = await SupabaseClientWrapper.init();
      } catch (e) {
        debugPrint('[F-6] Force push init failed (offline?): $e');
        return SyncPushResult(
          pushedCount: 0,
          failedCount: 0,
          errors: [e.toString()],
          skipped: true,
        );
      }
      if (!ready) {
        debugPrint('[F-6] Skipping force push (not ready/offline)');
        return SyncPushResult.skippedResult;
      }
    }

    final db = await DatabaseService.instance.database;

    // G-10 Shot 12a: force-push bypasses runStartupPush, so it carries the
    // same one-time master-table backfill guard (no-op once the marker is
    // set, and a no-op under FLUTTER_TEST).
    await enqueueInitialMasterTablesIfNeeded(db);

    await db.rawUpdate(
      'UPDATE _sync_outbox SET retry_count = 0, last_error = NULL '
      'WHERE retry_count > 0',
    );

    final svc = (serviceFactory ?? () => SyncService())();

    int totalPushed = 0;
    int totalFailed = 0;
    final errors = <String>[];
    int stalls = 0;
    int lastCount = -1;

    while (true) {
      final countRow = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM _sync_outbox',
      );
      final count = (countRow.first['n'] as num?)?.toInt() ?? 0;
      if (count == 0) break;

      if (count == lastCount) {
        stalls++;
      } else {
        stalls = 0;
      }
      lastCount = count;

      if (stalls >= 3) {
        errors.add('forcePushAll stalled at $count rows');
        break;
      }

      final r = await svc.pushOutbox();
      totalPushed += r.pushedCount;
      totalFailed += r.failedCount;
      errors.addAll(r.errors);

      if (r.skipped) break;
      // Nothing progressed and nothing is left to retry in this pass.
      if (r.failedCount > 0 && r.pushedCount == 0) break;
    }

    debugPrint(
      '[F-6] Force push summary: pushed=$totalPushed, failed=$totalFailed',
    );
    return SyncPushResult(
      pushedCount: totalPushed,
      failedCount: totalFailed,
      errors: errors,
    );
  }

  /// Force pull: clear every table watermark, then run a full delta pull.
  /// Reuses pullDelta's per-page transaction and dirty-row guard.
  static Future<SyncPullResult> runForcePullAll({
    SyncService Function()? serviceFactory,
  }) async {
    if (!await _isSyncAllowedOrFailOpen()) {
      debugPrint('[SubscriptionGate] Force pull skipped: subscription expired');
      return const SyncPullResult(
        pulledCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    if (serviceFactory == null) {
      bool ready;
      try {
        ready = await SupabaseClientWrapper.init();
      } catch (e) {
        debugPrint('[F-6] Force pull init failed (offline?): $e');
        return SyncPullResult(
          pulledCount: 0,
          failedCount: 0,
          errors: [e.toString()],
          skipped: true,
        );
      }
      if (!ready) {
        debugPrint('[F-6] Skipping force pull (not ready/offline)');
        return SyncPullResult.skippedResult;
      }
    }

    final db = await DatabaseService.instance.database;
    final tables = [...kPullTableOrder, '__global__'];
    final placeholders = List.filled(tables.length, '?').join(',');
    await db.rawUpdate(
      'UPDATE _sync_state SET last_pulled_at = NULL '
      'WHERE table_name IN ($placeholders)',
      tables,
    );

    final svc = (serviceFactory ?? () => SyncService())();
    return await svc.pullDelta();
  }

  /// G-10 Shot 6b: resolves the active school id for multi-tenant isolation.
  ///
  /// Precedence:
  /// 1. SQLite `app_config` (`config_key = 'school_id'`, seeded on license
  ///    activation),
  /// 2. the SharedPreferences `bytewave_tenant` id (tenant JSON `id` field),
  /// 3. `'ailyans'` — the default school on the Supabase backend.
  Future<String> _resolveSchoolId(Database db) async {
    try {
      final rows = await db.query(
        'app_config',
        columns: ['config_value'],
        where: "config_key = 'school_id'",
        limit: 1,
      );
      final value = rows.isEmpty ? null : rows.first['config_value'] as String?;
      if (value != null && value.trim().isNotEmpty) {
        return value.trim();
      }
    } catch (_) {
      // Fall through to the SharedPreferences tenant id.
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(DatabaseService.tenantKey);
      if (raw != null) {
        final json = jsonDecode(raw);
        final id = json is Map<String, dynamic> ? json['id'] : null;
        if (id is String && id.trim().isNotEmpty) return id.trim();
      }
    } catch (_) {
      // Plugin unavailable (unit/widget tests) or no tenant configured.
    }
    return 'ailyans';
  }

  Future<SyncPushResult> pushOutbox() async {
    // Phase J-5: Manual subscription gate.
    // Expired subscriptions pause cloud sync on both clean and Ailyan's builds.
    final allowed = await SubscriptionService.instance.isSyncAllowed();
    if (!allowed) {
      debugPrint('[SubscriptionGate] Push skipped: subscription expired');
      return const SyncPushResult(
        pushedCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    final db = await _openDb();
    // G-10 Shot 6b: resolve the tenant once per push batch.
    final schoolId = await _resolveSchoolId(db);

    // 1. Fetch up to _batchSize oldest rows.
    final rawRows = await db.query(
      '_sync_outbox',
      orderBy: 'id ASC',
      limit: _batchSize,
    );
    if (rawRows.isEmpty) {
      return const SyncPushResult(pushedCount: 0, failedCount: 0, errors: []);
    }

    // 2. Coalesce by (table_name, record_pk) -> keep MAX(id) row.
    final Map<String, Map<String, dynamic>> latest = {};
    final Map<String, List<int>> groupIds = {};
    for (final row in rawRows) {
      final key = '${row['table_name']}|${row['record_pk']}';
      latest[key] = row;
      (groupIds[key] ??= []).add(row['id'] as int);
    }

    int pushed = 0;
    int failed = 0;
    final List<String> errors = [];
    final Set<String> touchedTables = {};

    // 3. Execute each coalesced group.
    for (final entry in latest.entries) {
      final row = entry.value;
      final ids = groupIds[entry.key]!;
      final tableName = row['table_name'] as String;
      final recordPk = row['record_pk'] as String;
      final operation = row['operation'] as String;
      final rowId = row['id'] as int;

      // Device-local and tenant-identity app_config keys never leave this
      // device. Drop the coalesced outbox rows without contacting the remote.
      if (tableName == 'app_config' &&
          kProtectedConfigKeys.contains(recordPk)) {
        await db.delete('_sync_outbox', where: 'id IN (${ids.join(",")})');
        continue;
      }

      try {
        if (operation == 'DELETE') {
          final pkMap = parseRecordPk(tableName, recordPk);
          await _adapter.deleteRow(tableName, pkMap);
        } else {
          final payload = await reconstructPayload(db, tableName, recordPk);
          if (payload == null) {
            // Vanished row: deleted locally before push. Clean up outbox only.
            await db.delete('_sync_outbox', where: 'id IN (${ids.join(",")})');
            continue;
          }
          // G-10 Shot 6b: tag every outgoing row with the active school id.
          // Local SQLite has no school_id column, so it is injected here
          // rather than stored on the row; the upsert_<table> RPCs conflict
          // on (school_id, <pk>).
          payload['school_id'] = schoolId;
          await _adapter.upsertRow(tableName, payload);
        }
        // Success: delete ALL group IDs covered by this coalesced operation.
        await db.delete('_sync_outbox', where: 'id IN (${ids.join(",")})');
        pushed++;
        touchedTables.add(tableName);
      } catch (e) {
        failed++;
        errors.add('$tableName|$recordPk:$e');
        await db.rawUpdate(
          'UPDATE _sync_outbox SET retry_count = retry_count + 1, '
          'last_error = ? WHERE id = ?',
          [e.toString(), rowId],
        );
      }
    }

    // 4. Update watermarks (INSERT ON CONFLICT per table + __global__) when
    //    at least 1 table succeeded.
    if (touchedTables.isNotEmpty) {
      final nowIso = DateTime.now().toUtc().toIso8601String().replaceAll(
        '+00:00',
        'Z',
      );
      for (final tableName in touchedTables) {
        await db.rawInsert(
          'INSERT INTO _sync_state (table_name, last_pushed_at, is_applying_remote) '
          'VALUES (?, ?, 0) '
          'ON CONFLICT(table_name) DO UPDATE SET last_pushed_at = excluded.last_pushed_at',
          [tableName, nowIso],
        );
      }
      await db.rawUpdate(
        "UPDATE _sync_state SET last_pushed_at = ? WHERE table_name = '__global__'",
        [nowIso],
      );
    }

    debugPrint('[F-4a-2] Push summary: pushed=$pushed, failed=$failed');
    return SyncPushResult(
      pushedCount: pushed,
      failedCount: failed,
      errors: errors,
    );
  }

  /// Pull remote deltas for all synced tables in FK-safe order.
  /// Uses per-page transactions with re-entrancy guard and LedgerReconciler.
  Future<SyncPullResult> pullDelta() async {
    // Phase J-5: Manual subscription gate.
    // Expired subscriptions pause cloud sync on both clean and Ailyan's builds.
    final allowed = await SubscriptionService.instance.isSyncAllowed();
    if (!allowed) {
      debugPrint('[SubscriptionGate] Pull skipped: subscription expired');
      return const SyncPullResult(
        pulledCount: 0,
        failedCount: 0,
        errors: ['Subscription expired — renew to resume cloud sync'],
        skipped: true,
      );
    }

    final db = await _openDb();
    // G-10 Shot 6b: resolve the tenant once per pull run.
    final schoolId = await _resolveSchoolId(db);
    int totalPulled = 0;
    int totalFailed = 0;
    final errors = <String>[];

    // Preload dirty keys ONCE — rows with pending local edits that must not
    // be overwritten by remote data (except append-only tables).
    final dirtyRows = await db.query(
      '_sync_outbox',
      columns: ['table_name', 'record_pk'],
    );
    final dirtyKeys = dirtyRows
        .map((r) => '${r['table_name']}|${r['record_pk']}')
        .toSet();

    // DELETE tombstones are tracked separately from dirty upserts. A remote
    // delta must never re-insert a row the user already deleted locally while
    // that delete is still waiting to push — including append-only tables
    // (FeeTransaction / StuAdv) that intentionally bypass the dirty-row guard.
    final pendingDeleteRows = await db.query(
      '_sync_outbox',
      columns: ['table_name', 'record_pk'],
      where: "operation = 'DELETE'",
    );
    final pendingDeleteKeys = pendingDeleteRows
        .map((r) => '${r['table_name']}|${r['record_pk']}')
        .toSet();

    for (final tableName in kPullTableOrder) {
      // Rule 5 CORRECTION: read watermark ONCE per table (fixed for all pages).
      final stateRows = await db.query(
        '_sync_state',
        columns: ['last_pulled_at'],
        where: 'table_name = ?',
        whereArgs: [tableName],
      );
      final initialSinceIso = stateRows.isEmpty
          ? null
          : stateRows.first['last_pulled_at'] as String?;

      // Phase L-9: lookback overlap — query 5 minutes BEHIND the watermark so
      // rows that commit late with `updated_at <= last_pulled_at` (concurrent
      // Postgres transactions, batch upserts sharing a timestamp) are still
      // fetched. Guards (pending deletes / dirty rows) keep the overlap safe.
      String? effectiveSinceIso = initialSinceIso;
      if (initialSinceIso != null) {
        final parsed = DateTime.tryParse(initialSinceIso);
        if (parsed != null) {
          effectiveSinceIso = parsed
              .toUtc()
              .subtract(kSyncLookbackOverlap)
              .toIso8601String();
        }
      }

      int offset = 0;
      // Phase L-9: monotonic watermark candidate — MAX(updated_at) over all
      // SUCCESSFULLY APPLIED pages. Only advanced after the page loop fully
      // exhausts (a failed fetch never advances past applied data, and rows
      // are re-fetched idempotently next run).
      String? appliedMaxIso;
      while (true) {
        List<Map<String, dynamic>> remoteRows;
        try {
          remoteRows = await _adapter.fetchDelta(
            tableName,
            sinceIso: effectiveSinceIso,
            schoolId: schoolId,
            offset: offset,
            limit: 500,
          );
        } catch (e) {
          totalFailed++;
          errors.add('$tableName|fetch@$offset: $e');
          break;
        }
        if (remoteRows.isEmpty) break;

        try {
          await db.transaction((txn) async {
            // Rule 2: re-entrancy guard suppresses outbox triggers during pull.
            await txn.rawUpdate(
              "UPDATE _sync_state SET is_applying_remote = 1 "
              "WHERE table_name = '__global__'",
            );

            final touchedVouchers = <String>{};

            for (final remoteRow in remoteRows) {
              final row = Map<String, dynamic>.from(remoteRow);

              // Rule 1: strip updated_at before inserting into local SQLite
              // (local schema has no updated_at column).
              row.remove('updated_at');

              // G-10 Shot 6b: strip school_id before writing to local SQLite
              // (local schema has no school_id column). The fetchDelta
              // .eq('school_id', …) filter already scoped this page to the
              // active school; this keeps db.insert from failing with
              // "table has no column named school_id".
              row.remove('school_id');

              // Rule 3: skip dirty rows (pending local edits win), except for
              // append-only tables where both local and remote rows are valid.
              final recordPk = buildRecordPkFromRow(tableName, row);
              if (pendingDeleteKeys.contains('$tableName|$recordPk')) {
                continue;
              }
              if (tableName != 'FeeTransaction' && tableName != 'StuAdv') {
                if (dirtyKeys.contains('$tableName|$recordPk')) {
                  continue;
                }
              }

              // Device-local and tenant-identity app_config keys are never
              // overwritten by remote values; each device keeps its own node
              // block/credentials/school identity.
              if (tableName == 'app_config' &&
                  kProtectedConfigKeys.contains(row['config_key'])) {
                continue;
              }

              await txn.insert(
                tableName,
                row,
                conflictAlgorithm: ConflictAlgorithm.replace,
              );

              // Rule 4 CORRECTION: collect voucher IDs from all three sources.
              if (tableName == 'VoucharMas') {
                final vId = row['VoucherMasID'];
                if (vId is String && vId.isNotEmpty) touchedVouchers.add(vId);
              } else if (tableName == 'FeeTransaction') {
                final vNo = row['VoucharNo'];
                if (vNo is String && vNo.isNotEmpty) touchedVouchers.add(vNo);
              } else if (tableName == 'StuAdv') {
                final vId = row['VoucherMasID'];
                if (vId is String && vId.isNotEmpty) touchedVouchers.add(vId);
              }
            }

            // Rule 2 addendum: reconcile every touched voucher per page.
            for (final vId in touchedVouchers) {
              await LedgerReconciler.reconcileVoucher(txn, vId);
            }

            // Clear re-entrancy guard.
            await txn.rawUpdate(
              "UPDATE _sync_state SET is_applying_remote = 0 "
              "WHERE table_name = '__global__'",
            );
          });

          totalPulled += remoteRows.length;

          // Phase L-9: remember the newest timestamp of APPLIED pages. The
          // watermark itself advances once after the loop (below) — advancing
          // per page under ordered pagination is safe, but once-per-table
          // keeps the semantics obvious and matches force-resync validation.
          final updatedAts = remoteRows
              .map((r) => r['updated_at'] as String?)
              .whereType<String>();
          for (final iso in updatedAts) {
            if (appliedMaxIso == null || _isAfter(iso, appliedMaxIso)) {
              appliedMaxIso = iso;
            }
          }
        } catch (e) {
          totalFailed += remoteRows.length;
          errors.add('$tableName|apply@$offset: $e');
          break;
        }

        if (remoteRows.length < 500) break;
        offset += remoteRows.length;
      }

      // Phase L-9: advance the watermark to MAX(remote.updated_at) of every
      // applied page — ONLY after the page loop exhausted. Monotonic guard:
      // lookback rows older than the existing watermark never regress it.
      if (appliedMaxIso != null) {
        await _advancePullWatermark(
          db,
          tableName,
          appliedMaxIso,
          existingIso: initialSinceIso,
        );
      }
    }

    // Call pullTombstones at END of pullDelta (after table deltas).
    try {
      final tombstonesApplied = await pullTombstones(db, schoolId: schoolId);
      totalPulled += tombstonesApplied;
    } catch (e) {
      debugPrint('[SyncService] pullTombstones failed: $e');
    }

    debugPrint('[F-4b] Pull summary: pulled=$totalPulled, failed=$totalFailed');
    return SyncPullResult(
      pulledCount: totalPulled,
      failedCount: totalFailed,
      errors: errors,
    );
  }

  /// Pull remote deletion tombstones and apply them locally to propagate
  /// hard deletes across devices without trigger echo loops.
  Future<int> pullTombstones(Database db, {String? schoolId}) async {
    final stateRows = await db.query(
      '_sync_state',
      columns: ['last_pulled_at'],
      where: 'table_name = ?',
      whereArgs: ['_sync_tombstones'],
    );
    final initialSinceIso = stateRows.isEmpty
        ? null
        : stateRows.first['last_pulled_at'] as String?;

    int totalApplied = 0;
    int offset = 0;

    while (true) {
      List<Map<String, dynamic>> remoteTombstones;
      try {
        remoteTombstones = await _adapter.fetchTombstones(
          sinceIso: initialSinceIso,
          schoolId: schoolId,
          offset: offset,
          limit: 500,
        );
      } catch (e) {
        debugPrint('[SyncService] fetchTombstones error: $e');
        break;
      }

      if (remoteTombstones.isEmpty) break;

      try {
        await db.transaction((txn) async {
          // Rule 2: suppress local AFTER DELETE triggers during remote tombstone application.
          await txn.rawUpdate(
            "UPDATE _sync_state SET is_applying_remote = 1 "
            "WHERE table_name = '__global__'",
          );

          try {
            for (final remoteRow in remoteTombstones) {
              final tableName = remoteRow['table_name'];
              if (tableName is! String) continue;

              final pkCols = kPkColumns[tableName];
              if (pkCols == null || pkCols.isEmpty) continue;

              final rawPk = remoteRow['pk_json'];
              Map<String, dynamic> pkMap;
              if (rawPk is Map) {
                pkMap = Map<String, dynamic>.from(rawPk);
              } else if (rawPk is String) {
                try {
                  final decoded = jsonDecode(rawPk);
                  if (decoded is! Map) continue;
                  pkMap = Map<String, dynamic>.from(decoded);
                } catch (_) {
                  continue;
                }
              } else {
                continue;
              }

              bool hasAllPk = true;
              for (final col in pkCols) {
                if (!pkMap.containsKey(col) || pkMap[col] == null) {
                  hasAllPk = false;
                  break;
                }
              }
              if (!hasAllPk) continue;

              final where = pkCols.map((c) => '"$c" = ?').join(' AND ');
              final args = pkCols.map((c) => pkMap[c]).toList();

              await txn.rawDelete(
                'DELETE FROM "$tableName" WHERE $where',
                args,
              );
              totalApplied++;
            }

            final deletedAts = remoteTombstones
                .map((r) => r['deleted_at'] as String?)
                .whereType<String>();
            if (deletedAts.isNotEmpty) {
              final pageMax = deletedAts.reduce(
                (a, b) => a.compareTo(b) >= 0 ? a : b,
              );
              await txn.rawInsert(
                'INSERT INTO _sync_state '
                '(table_name, last_pulled_at, is_applying_remote) '
                'VALUES (?, ?, 0) '
                'ON CONFLICT(table_name) DO UPDATE '
                'SET last_pulled_at = excluded.last_pulled_at',
                ['_sync_tombstones', pageMax],
              );
            }
          } finally {
            await txn.rawUpdate(
              "UPDATE _sync_state SET is_applying_remote = 0 "
              "WHERE table_name = '__global__'",
            );
          }
        });
      } catch (e) {
        debugPrint('[SyncService] apply tombstones error: $e');
        break;
      }

      if (remoteTombstones.length < 500) break;
      offset += remoteTombstones.length;
    }

    return totalApplied;
  }

  /// Build the record_pk string for a row (mirrors the trigger expression).
  /// Single-col PK: CAST(value AS TEXT). Composite PK: JSON object.
  String buildRecordPkFromRow(String tableName, Map<String, dynamic> row) {
    final cols = kPkColumns[tableName];
    if (cols == null || cols.isEmpty) return '';
    if (cols.length == 1) {
      return '${row[cols.first]}';
    }
    return jsonEncode({for (final c in cols) c: row[c]});
  }

  /// Reconstruct the current row from SQLite by PK. Null if row is gone.
  Future<Map<String, dynamic>?> reconstructPayload(
    Database db,
    String tableName,
    String recordPk,
  ) async {
    final pkMap = parseRecordPk(tableName, recordPk);
    final cols = kPkColumns[tableName];
    if (cols == null) return null;
    final where = cols.map((c) => '"$c" = ?').join(' AND ');
    final args = cols.map((c) => pkMap[c]).toList();
    final rows = await db.rawQuery(
      'SELECT * FROM "$tableName" WHERE $where LIMIT 1',
      args,
    );
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  /// Parse record_pk. Two shapes:
  /// - JSON object (composite PK from SQLite json_object trigger expression).
  /// - Plain string (single-col PK from CAST(pk AS TEXT)).
  Map<String, dynamic> parseRecordPk(String tableName, String recordPk) {
    final trimmed = recordPk.trimLeft();
    if (trimmed.startsWith('{')) {
      return Map<String, dynamic>.from(
        jsonDecode(recordPk) as Map<String, dynamic>,
      );
    }
    final cols = kPkColumns[tableName];
    if (cols == null || cols.isEmpty) {
      return {'pk': recordPk};
    }
    final col = cols.first;
    if (kIntegerPkTables.contains(tableName)) {
      return {col: int.tryParse(recordPk) ?? recordPk};
    }
    return {col: recordPk};
  }
}
