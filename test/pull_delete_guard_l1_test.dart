import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/sync/sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 6 — DELETE-aware pull-resurrection guard.
///
/// A pending local DELETE tombstone must block a remote delta from re-inserting
/// the same row, including append-only `FeeTransaction` / `StuAdv` rows that
/// intentionally bypass the dirty-upsert guard. The FeeTransaction UPSERT
/// bypass itself must remain intact.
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
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  String ts(int seconds) => DateTime.utc(
    2026,
    1,
    1,
  ).add(Duration(seconds: seconds)).toIso8601String();

  List<Map<String, dynamic>> Function(String, String?, int, int) fakeFor(
    Map<String, List<Map<String, dynamic>>> data,
  ) {
    return (table, sinceIso, offset, limit) {
      final rows = data[table] ?? const [];
      final filtered = sinceIso == null
          ? rows
          : rows
                .where(
                  (r) => (r['updated_at'] as String).compareTo(sinceIso) > 0,
                )
                .toList();
      return filtered.skip(offset).toList();
    };
  }

  Future<bool> hasDeleteTombstone(String table, String pk) async {
    final rows = await db.query(
      '_sync_outbox',
      where: "table_name = ? AND record_pk = ? AND operation = 'DELETE'",
      whereArgs: [table, pk],
    );
    return rows.isNotEmpty;
  }

  test('pending FeeTransaction DELETE blocks remote resurrection', () async {
    await db.insert('VoucharMas', {
      'VoucherMasID': 'VM-DEL',
      'SubTotal': 1000,
      'Discount': 0,
      'IsPaid': 'N',
      'PaidAmt': 0,
    });
    await db.insert('FeeTransaction', {
      'FeeTransID': 7101,
      'VoucharNo': 'VM-DEL',
      'PaidAmount': 500,
    });
    await db.delete(
      'FeeTransaction',
      where: 'FeeTransID = ?',
      whereArgs: [7101],
    );
    expect(await hasDeleteTombstone('FeeTransaction', '7101'), isTrue);

    final adapter = FakeSyncRemoteAdapter()
      ..fakeFetchDelta = fakeFor({
        'FeeTransaction': [
          {
            'FeeTransID': 7101,
            'VoucharNo': 'VM-DEL',
            'PaidAmount': 500,
            'updated_at': ts(10),
          },
        ],
      });
    final svc = SyncService(adapter: adapter, openDb: () async => db);

    await svc.pullDelta();

    final rows = await db.query(
      'FeeTransaction',
      where: 'FeeTransID = ?',
      whereArgs: [7101],
    );
    expect(rows, isEmpty);
  });

  test('pending StuAdv DELETE blocks remote resurrection', () async {
    await db.insert('VoucharMas', {
      'VoucherMasID': 'VM-ADV',
      'SubTotal': 1000,
      'Discount': 0,
      'IsPaid': 'N',
      'PaidAmt': 0,
    });
    await db.insert('StuAdv', {
      'StuAdvID': 7201,
      'StuRegID': 4411,
      'AdvAmount': -300,
      'MOP': 'Advance Deduction',
      'Date': '2026-01-01',
      'VoucherMasID': 'VM-ADV',
    });
    await db.delete('StuAdv', where: 'StuAdvID = ?', whereArgs: [7201]);
    expect(await hasDeleteTombstone('StuAdv', '7201'), isTrue);

    final adapter = FakeSyncRemoteAdapter()
      ..fakeFetchDelta = fakeFor({
        'StuAdv': [
          {
            'StuAdvID': 7201,
            'StuRegID': 4411,
            'AdvAmount': -300,
            'VoucherMasID': 'VM-ADV',
            'updated_at': ts(10),
          },
        ],
      });
    final svc = SyncService(adapter: adapter, openDb: () async => db);

    await svc.pullDelta();

    final rows = await db.query(
      'StuAdv',
      where: 'StuAdvID = ?',
      whereArgs: [7201],
    );
    expect(rows, isEmpty);
  });

  test('FeeTransaction UPSERT-only dirty row is still applied', () async {
    await db.insert('VoucharMas', {
      'VoucherMasID': 'VM-UP',
      'SubTotal': 1000,
      'Discount': 0,
      'IsPaid': 'N',
      'PaidAmt': 0,
    });
    await db.insert('FeeTransaction', {
      'FeeTransID': 7301,
      'VoucharNo': 'VM-UP',
      'PaidAmount': 200,
    });

    final adapter = FakeSyncRemoteAdapter()
      ..fakeFetchDelta = fakeFor({
        'FeeTransaction': [
          {
            'FeeTransID': 7301,
            'VoucharNo': 'VM-UP',
            'PaidAmount': 900,
            'updated_at': ts(10),
          },
        ],
      });
    final svc = SyncService(adapter: adapter, openDb: () async => db);

    await svc.pullDelta();

    final rows = await db.query(
      'FeeTransaction',
      where: 'FeeTransID = ?',
      whereArgs: [7301],
    );
    expect(rows.single['PaidAmount'], 900);
  });
}
