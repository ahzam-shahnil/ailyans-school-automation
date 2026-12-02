import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/fee_parameter_provider.dart';
import 'package:school_automation/core/sync/node_id_allocator.dart';
import 'package:school_automation/core/utils/fee_head_display.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-2 Commit 1 — canonical FeeParameters & Rs. 1,200 Annual Charges default.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    await NodeIdAllocator(openDb: () async => db).configureNodeBlock('windows');
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  test('Clean SaaS provisioning seeds all 16 canonical parameters and exposes '
      'Arrears (4), Paid Amount (5), and Adjustment (12)', () async {
    await DatabaseSeeder.ensureCanonicalFeeParameters(db);
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);

    final container = ProviderContainer();
    addTearDown(container.dispose);

    await container.read(feeParameterProvider.notifier).loadInitial();
    final available = container.read(feeParameterProvider).availableFeeParams;
    final byId = <int, String>{
      for (final row in available)
        (row['FeeParamID'] as num).toInt(): FeeHeadDisplay.of(
          row['ParamDesciption'] as String?,
        ),
    };

    expect(byId.keys, containsAll(List<int>.generate(16, (i) => i + 1)));
    expect(byId[1], 'Admission Fee');
    expect(byId[2], 'Tuition Fee');
    expect(byId[3], 'Exam Fee');
    expect(byId[4], 'Arrears');
    expect(byId[5], 'Paid Amount');
    expect(byId[8], 'Late Fee');
    expect(byId[12], 'Adjustment');
    expect(byId[14], 'SLC.Fee/');
    expect(byId[16], 'Annually Charges');
  });

  test(
    'already-seeded DB performs 0 writes and emits 0 _sync_outbox rows',
    () async {
      await DatabaseSeeder.ensureCanonicalFeeParameters(db);
      await db.insert('Class', {'ClassID': 1, 'CName': 'Play Group'});
      await DatabaseSeeder.seedAnnualChargesDefaultsIfMissing(
        db,
        feeYr: '2026-27',
      );
      await db.delete('_sync_outbox');

      await DatabaseSeeder.ensureCanonicalFeeParameters(db);
      await DatabaseSeeder.seedAnnualChargesDefaultsIfMissing(
        db,
        feeYr: '2026-27',
      );

      final outbox = await db.query('_sync_outbox');
      expect(outbox, isEmpty);
    },
  );

  test('Annual Charges defaults to Rs. 1,200 only where missing and never '
      'overwrites custom class tariffs', () async {
    await DatabaseSeeder.ensureCanonicalFeeParameters(db);
    await db.insert('Class', {'ClassID': 1, 'CName': 'Play Group'});
    await db.insert('Class', {'ClassID': 2, 'CName': 'Nursery'});

    // Pre-existing custom Annual Charges tariff for Class 1.
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 1,
      'ClassID': 1,
      'FeeParamID': 16,
      'FeeYr': '2026-27',
      'Fee': 900.0,
    });

    await DatabaseSeeder.seedAnnualChargesDefaultsIfMissing(
      db,
      feeYr: '2026-27',
    );

    final rows = await db.query(
      'Cls_Param_Fee',
      where: 'FeeParamID = 16 AND FeeYr = ?',
      whereArgs: ['2026-27'],
      orderBy: 'ClassID ASC',
    );
    expect(rows, hasLength(2));
    expect((rows[0]['Fee'] as num).toDouble(), 900.0);
    expect((rows[1]['Fee'] as num).toDouble(), 1200.0);
  });

  test('non-canonical extra fee parameters match case/trim-insensitively first '
      'and allocate via NodeIdAllocator when missing', () async {
    await DatabaseSeeder.ensureCanonicalFeeParameters(
      db,
      extraDescriptions: ['Lab Maintenance'],
    );
    final inserted = await db.query(
      'FeeParameters',
      where: "LOWER(TRIM(ParamDesciption)) = 'lab maintenance'",
    );
    expect(inserted, hasLength(1));
    final allocatedId = (inserted.single['FeeParamID'] as num).toInt();
    expect(allocatedId, greaterThanOrEqualTo(100000));
    expect(allocatedId, lessThanOrEqualTo(199999));

    // Re-seeding with whitespace/case difference must not create a duplicate.
    await db.delete('_sync_outbox');
    await DatabaseSeeder.ensureCanonicalFeeParameters(
      db,
      extraDescriptions: ['  lab maintenance  ', 'TUITION FEE'],
    );
    final after = await db.query(
      'FeeParameters',
      where: "LOWER(TRIM(ParamDesciption)) = 'lab maintenance'",
    );
    expect(after, hasLength(1));
    expect(await db.query('_sync_outbox'), isEmpty);
  });
}
