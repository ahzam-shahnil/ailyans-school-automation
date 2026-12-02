import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 5 — month detection.
///
/// Existing vouchers must be detected by the stable
/// `(Student_Class_StuRegID, SUBSTR(VoucherMasID, 1, 4), SessionYr)` tuple, not
/// by the human `ForMonth` label. A date-picker label (`October 2026`) and the
/// stored label (`Oct-2026`) must still resolve to the same already-generated
/// voucher.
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
    await DatabaseSeeder.seedIfEmpty(db);
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
    // Isolate cohort tests from the seeded October vouchers.
    await db.delete('FeeTransaction', where: "VoucharNo LIKE '1710-%'");
    await db.delete('VoucharDet', where: "VoucharMasID LIKE '1710-%'");
    await db.delete('VoucharMas', where: "ForMonth = 'October 2017'");
    await db.rawUpdate("UPDATE VoucharMas SET IsPaid = 'Y'");
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  Future<void> insertVoucher({
    required String id,
    required int stuRegId,
    required String forMonth,
    required String sessionYr,
    String vDate = '2026-10-01',
    int subTotal = 1800,
  }) {
    return db.insert('VoucharMas', {
      'VoucherMasID': id,
      'VDate': vDate,
      'Student_Class_StuRegID': stuRegId,
      'SubTotal': subTotal,
      'ForMonth': forMonth,
      'ClassID': 13,
      'Remarks': null,
      'Discount': 0,
      'DueDate': '2026-10-10',
      'IsPaid': 'N',
      'SessionYr': sessionYr,
    });
  }

  group('findExistingVoucherForMonth', () {
    test('matches the yyMM prefix even when ForMonth labels differ', () async {
      await insertVoucher(
        id: '2610-4411',
        stuRegId: 4411,
        forMonth: 'Oct-2026',
        sessionYr: '2026-27',
      );

      final found = await findExistingVoucherForMonth(
        db,
        stuRegId: 4411,
        billingMonth: 'October 2026',
        sessionYr: '2026-27',
      );

      expect(found, isNotNull);
      expect(found!['VoucherMasID'], '2610-4411');
    });

    test('ignores a voucher from another session or month', () async {
      await insertVoucher(
        id: '2610-4411',
        stuRegId: 4411,
        forMonth: 'Oct-2026',
        sessionYr: '2026-27',
      );
      await insertVoucher(
        id: '2611-4411',
        stuRegId: 4411,
        forMonth: 'Nov-2026',
        sessionYr: '2026-27',
        vDate: '2026-11-01',
      );

      expect(
        await findExistingVoucherForMonth(
          db,
          stuRegId: 4411,
          billingMonth: 'October 2026',
          sessionYr: '2025-26',
        ),
        isNull,
      );
      final november = await findExistingVoucherForMonth(
        db,
        stuRegId: 4411,
        billingMonth: 'November 2026',
        sessionYr: '2026-27',
      );
      expect(november!['VoucherMasID'], '2611-4411');
    });
  });

  group('Single-student workspace detection', () {
    test('marks hasVoucherThisMonth for a stored Oct-2026 label', () async {
      await db.rawInsert(
        'INSERT INTO Student_Class '
        '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
        "VALUES (4411, 13, 25, 1, '2026-27', 1, 'N')",
      );
      await insertVoucher(
        id: '2610-4411',
        stuRegId: 4411,
        forMonth: 'Oct-2026',
        sessionYr: '2026-27',
      );

      final rows = await searchStudentsForSingleVoucher(
        sessionYr: '2026-27',
        billingMonth: 'October 2026',
      );

      final student = rows.firstWhere((r) => r.stuRegId == 4411);
      expect(student.hasVoucherThisMonth, isTrue);
      expect(student.voucherMasId, '2610-4411');
    });
  });

  group('Preview duplicate detection', () {
    test('detects an existing voucher by tuple, not exact id', () async {
      await db.delete(
        'VoucharMas',
        where: 'Student_Class_StuRegID = ?',
        whereArgs: [4411],
      );
      // Legacy id with the same yyMM prefix, student, and session.
      await insertVoucher(
        id: '1710-4411-LEGACY',
        stuRegId: 4411,
        forMonth: 'October 2017',
        sessionYr: '2017-2018',
        vDate: '2017-10-01',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(voucherGenFiltersProvider.notifier).setClassId(13);

      final preview = await container.read(voucherGenPreviewProvider.future);
      final student4411 = preview.firstWhere((r) => r.stuRegId == 4411);

      expect(student4411.status, VoucherPreviewStatus.alreadyGenerated);
      expect(student4411.skipReason, 'Already generated');
      expect(student4411.voucherId, '1710-4411-LEGACY');
    });

    test(
      'batch generation skips the detected voucher instead of duplicating',
      () async {
        await db.delete(
          'VoucharMas',
          where: 'Student_Class_StuRegID = ?',
          whereArgs: [4411],
        );
        await insertVoucher(
          id: '1710-4411-LEGACY',
          stuRegId: 4411,
          forMonth: 'October 2017',
          sessionYr: '2017-2018',
          vDate: '2017-10-01',
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(voucherGenFiltersProvider.notifier).setClassId(13);
        await container.read(voucherGenPreviewProvider.future);

        final summary = await container
            .read(voucherGenExecutionProvider.notifier)
            .generateVouchers();

        expect(summary, isNotNull);
        expect(summary!.skippedCount, 1);
        expect(summary.generatedCount, 9);
        final rows = await db.rawQuery(
          "SELECT VoucherMasID FROM VoucharMas "
          "WHERE Student_Class_StuRegID = 4411 AND SUBSTR(VoucherMasID, 1, 4) = '1710'",
        );
        expect(rows.map((r) => r['VoucherMasID']), ['1710-4411-LEGACY']);
      },
    );
  });

  group('Delete by month', () {
    test('deletes by prefix even when the label format changes', () async {
      await db.delete(
        'VoucharMas',
        where: 'Student_Class_StuRegID = ?',
        whereArgs: [4411],
      );
      await insertVoucher(
        id: '1710-4411',
        stuRegId: 4411,
        forMonth: 'October 2017',
        sessionYr: '2017-2018',
        vDate: '2017-10-01',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final deleted = await container
          .read(voucherGenExecutionProvider.notifier)
          .deleteVouchersByStudentIds(
            stuRegIds: {4411},
            forMonth: 'Oct-2017',
            sessionYr: '2017-2018',
          );

      expect(deleted, 1);
      final rows = await db.rawQuery(
        'SELECT 1 FROM VoucharMas WHERE Student_Class_StuRegID = 4411',
      );
      expect(rows, isEmpty);
    });
  });
}
