import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 3 — fee-head dedupe.
///
/// Legacy/imported `Cls_Param_Fee` data can carry more than one row for the
/// same `FeeParamID`. Every generation and UI path must collapse those rows
/// before summing tariffs or inserting `VoucharDet`, otherwise the head is
/// billed twice and the voucher carries duplicate detail lines.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  group('dedupeTariffsByFeeParamId', () {
    test('keeps only the first row per FeeParamID', () {
      final rows = <Map<String, dynamic>>[
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 3, 'Fee': 300.0},
        {'FeeParamID': 3, 'Fee': 300.0},
        {'FeeParamID': 7, 'Fee': 120.0},
      ];

      final deduped = dedupeTariffsByFeeParamId(rows);

      expect(deduped.map((r) => r['FeeParamID']), [2, 3, 7]);
      final subtotal = deduped.fold<int>(
        0,
        (sum, r) => sum + (r['Fee'] as num).toInt(),
      );
      expect(subtotal, 1920);
    });

    test('first row wins when duplicate fees differ', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 2, 'Fee': 999.0},
      ]);

      expect(deduped, hasLength(1));
      expect(deduped.single['Fee'], 1500.0);
    });

    test('skips rows without a FeeParamID', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'Fee': 1500.0},
        {'FeeParamID': null, 'Fee': 300.0},
        {'FeeParamID': 7, 'Fee': 120.0},
      ]);

      expect(deduped.map((r) => r['FeeParamID']), [7]);
    });

    test('preserves order and an already-unique list', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'FeeParamID': 7, 'Fee': 120.0},
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 3, 'Fee': 300.0},
      ]);

      expect(deduped.map((r) => r['FeeParamID']), [7, 2, 3]);
    });
  });

  group('End-to-end SQLite voucher dedupe', () {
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
      await DatabaseSeeder.seedIfEmpty(db);
      await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
      await db.delete('VoucharDet');
      await db.delete('VoucharMas');

      // Legacy/imported Cls_Param_Fee tables can lack the composite PK,
      // allowing duplicate (ClassID, FeeParamID, FeeYr) rows. Recreate the
      // table in this test DB without the PK so we can seed real duplicates.
      await db.execute('ALTER TABLE Cls_Param_Fee RENAME TO Cls_Param_Fee_old');
      await db.execute('''
        CREATE TABLE Cls_Param_Fee (
          Cls_Param_Fee_ID INTEGER,
          ClassID INTEGER,
          FeeParamID INTEGER,
          FeeYr TEXT NOT NULL,
          Fee REAL
        )
      ''');
      await db.execute('DROP TABLE Cls_Param_Fee_old');
      DatabaseService.instance.setDatabase(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    test('generateForSelectedStudents writes one VoucharDet row per FeeParamID '
        'and computes deduplicated VoucharMas.SubTotal', () async {
      await db.rawInsert(
        'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
        "VALUES (9201, 'Dedupe', 'Student', 'Parent', 0, 0, 0)",
      );
      await db.rawInsert(
        'INSERT INTO Student_Class '
        '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
        "VALUES (9201, 13, 25, 1, '2026-27', 1, 'N')",
      );

      // Seed duplicate FeeParamID rows for the same class + session.
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 101,
        'ClassID': 13,
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 1500.0,
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 102,
        'ClassID': 13,
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 999.0,
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 103,
        'ClassID': 13,
        'FeeParamID': 3,
        'FeeYr': '2026-27',
        'Fee': 300.0,
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 104,
        'ClassID': 13,
        'FeeParamID': 3,
        'FeeYr': '2026-27',
        'Fee': 555.0,
      });

      final container = ProviderContainer(
        overrides: [
          voucherGenFiltersProvider.overrideWith(
            (ref) =>
                VoucherGenFiltersNotifier(
                    initialSessionYr: '2026-27',
                    sessionResolved: true,
                  )
                  ..setBillingMonth('October 2026')
                  ..setIncludeArrears(false),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Class tariff provider also deduplicates duplicate FeeParamID rows.
      final classTariffs = await container.read(
        voucherClassTariffsProvider(13).future,
      );
      expect(classTariffs.map((h) => h.feeParamId).toList(), [2, 3]);

      container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
        2,
        3,
      });

      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({9201});

      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      final masRows = await db.query(
        'VoucharMas',
        where: 'Student_Class_StuRegID = ?',
        whereArgs: [9201],
      );
      expect(masRows, hasLength(1));
      expect(masRows.single['VoucherMasID'], '2610-9201');
      // Deduplicated total: 1500 + 300 = 1800 (NOT 1500 + 999 + 300 + 555).
      expect((masRows.single['SubTotal'] as num).toInt(), 1800);

      final detRows = await db.query(
        'VoucharDet',
        where: 'VoucharMasID = ?',
        whereArgs: ['2610-9201'],
        orderBy: 'feeParameterID ASC',
      );
      expect(detRows, hasLength(2));
      expect(detRows.map((r) => r['feeParameterID']).toList(), [2, 3]);
      expect(detRows.map((r) => (r['Amount'] as num).toInt()).toList(), [
        1500,
        300,
      ]);
    });
  });
}
