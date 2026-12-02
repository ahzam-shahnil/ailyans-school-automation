import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/dashboard_metrics_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/sync/node_id_allocator.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-2 Commit 3 — atomic StuAdv reservation per VoucherMasID, restore on
/// delete/regenerate, zero FeeTransaction rows, PDF & dashboard parity.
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
    await DatabaseSeeder.seedIfEmpty(db);
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
    await db.delete('FeeTransaction');
    await db.delete('StuAdv');
    await db.delete('VoucharDet');
    await db.delete('VoucharMas');

    await db.rawInsert(
      "INSERT OR REPLACE INTO app_config (config_key, config_value) "
      "VALUES ('default_session_yr', '2026-27')",
    );
    await db.rawInsert(
      'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
      "VALUES (9401, 'Advance', 'Student', 'Parent', 0, 0, 0)",
    );
    await db.rawInsert(
      'INSERT INTO Student_Class '
      '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
      "VALUES (9401, 13, 25, 1, '2026-27', 1, 'N')",
    );

    await db.delete(
      'Cls_Param_Fee',
      where: 'ClassID = ? AND FeeYr = ?',
      whereArgs: [13, '2026-27'],
    );
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 401,
      'ClassID': 13,
      'FeeParamID': 2,
      'FeeYr': '2026-27',
      'Fee': 1500.0,
    });
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 402,
      'ClassID': 13,
      'FeeParamID': 3,
      'FeeYr': '2026-27',
      'Fee': 300.0,
    });

    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  Future<int> advanceBalanceOf(int stuRegId) async {
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(AdvAmount), 0) AS bal FROM StuAdv WHERE StuRegID = ?',
      [stuRegId],
    );
    return (rows.first['bal'] as num).toInt();
  }

  test(
    'Nov + Dec generation reserves StuAdv per VoucherMasID without double-spend, '
    'creates 0 FeeTransaction rows, and dashboard counts settlement once',
    () async {
      // Seed Rs. 2,000 advance credit for 9401.
      await db.insert('StuAdv', {
        'StuAdvID': 100001,
        'StuRegID': 9401,
        'AdvAmount': 2000,
        'MOP': 'Cash',
        'Date': '2026-10-15',
        'DepositedBy': 'Father',
        'Detail': 'Initial advance credit',
      });

      final container = ProviderContainer(
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
          voucherGenFiltersProvider.overrideWith(
            (ref) =>
                VoucherGenFiltersNotifier(
                    initialSessionYr: '2026-27',
                    sessionResolved: true,
                  )
                  ..setClassId(13)
                  ..setBillingMonth('November 2026')
                  ..setIncludeArrears(true),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
        2,
        3,
      });

      // Preview exposes available advance before commit.
      final novPreview = await container.read(voucherGenPreviewProvider.future);
      expect(novPreview.single.advanceDeducted, 1800);
      expect(novPreview.single.payableAfterAdvance, 0);

      // 1. Generate November 2026 (single/selected student path).
      await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({9401});

      final novMas = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2611-9401'],
      )).single;
      expect((novMas['PaidAmt'] as num).toInt(), 1800);
      expect(novMas['IsPaid'], 'Y');
      expect(await advanceBalanceOf(9401), 200);

      // 2. Generate December 2026: only the remaining Rs. 200 may be deducted.
      container
          .read(voucherGenFiltersProvider.notifier)
          .setBillingMonth('December 2026');
      container.read(voucherGenExecutionProvider.notifier).clearSummary();

      final decPreview = await container.read(voucherGenPreviewProvider.future);
      expect(decPreview.single.arrears, 0);
      expect(decPreview.single.advanceDeducted, 200);
      expect(decPreview.single.payableAfterAdvance, 1600);

      await container.read(voucherGenPreviewProvider.future);
      await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();

      final decMas = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2612-9401'],
      )).single;
      expect((decMas['PaidAmt'] as num).toInt(), 200);
      expect(decMas['IsPaid'], 'N');
      expect(await advanceBalanceOf(9401), 0);

      // Zero FeeTransaction cash rows created by advance reservation.
      expect(await db.query('FeeTransaction'), isEmpty);

      // Tied StuAdv rows link cleanly to each VoucherMasID.
      final decAdv = await db.query(
        'StuAdv',
        where: 'VoucherMasID = ?',
        whereArgs: ['2612-9401'],
      );
      expect(decAdv, hasLength(1));
      expect((decAdv.single['AdvAmount'] as num).toInt(), -200);

      // Dashboard collected counts December settlement once (200 from PaidAmt,
      // 0 double-count across Nov 1800 + Dec 200, 0 FeeTransaction rows).
      final dash = await container.read(dashboardMetricsProvider.future);
      expect(dash.monthlyCollected, 200);
      expect(dash.pendingVouchers, 1);

      // Verify November dashboard month also reads PaidAmt=1800 once.
      final novDashContainer = ProviderContainer(
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 11, 1)),
        ],
      );
      addTearDown(novDashContainer.dispose);
      final novDash = await novDashContainer.read(
        dashboardMetricsProvider.future,
      );
      expect(novDash.monthlyCollected, 1800);
      // Let's also verify FeeReceiptView & PDF generation show advanceDeducted
      // and final Net Payable = 1600 for December 2026.
      final receipts = await loadGeneratedVouchersForFilters(
        db,
        container.read(voucherGenFiltersProvider),
      );
      expect(receipts, hasLength(1));
      expect(receipts.single.advanceDeducted, 200);
      expect(receipts.single.netPayable, 1800);
      expect(receipts.single.netPayableAfterAdvance, 1600);

      final pdfBytes = await ThreeCopyVouchersPdf.generate(
        vouchers: receipts,
        branchName: 'Test School',
        branchAddress: 'Main Street',
        bankName: 'Askari Bank',
        bankBranch: 'Main',
        bankAcctNo: '4528',
      );
      expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
      expect(pdfBytes.length, greaterThan(5000));

      // 3. Delete December voucher -> tied Rs. 200 advance is restored cleanly.
      final deleted = await container
          .read(voucherGenExecutionProvider.notifier)
          .deleteVouchersByIds({'2612-9401'});
      expect(deleted, 1);
      expect(await advanceBalanceOf(9401), 200);
      expect(
        await db.query(
          'StuAdv',
          where: 'VoucherMasID = ?',
          whereArgs: ['2612-9401'],
        ),
        isEmpty,
      );
    },
  );

  test('regenerateUnpaidCohortVouchers releases and re-reserves tied StuAdv '
      'without double-spending', () async {
    await db.insert('StuAdv', {
      'StuAdvID': 100001,
      'StuRegID': 9401,
      'AdvAmount': 1000,
      'MOP': 'Cash',
      'Date': '2026-10-15',
      'DepositedBy': 'Father',
      'Detail': 'Partial advance credit',
    });

    final container = ProviderContainer(
      overrides: [
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
        voucherGenFiltersProvider.overrideWith(
          (ref) =>
              VoucherGenFiltersNotifier(
                  initialSessionYr: '2026-27',
                  sessionResolved: true,
                )
                ..setClassId(13)
                ..setBillingMonth('November 2026'),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(voucherGenPreviewProvider.future);
    await container
        .read(voucherGenExecutionProvider.notifier)
        .generateVouchers();
    expect(await advanceBalanceOf(9401), 0);

    // Regenerate unpaid November voucher -> must free 1000 and re-apply 1000
    // (still 0 remaining, PaidAmt still 1000, never -2000).
    final regen = await container
        .read(voucherGenExecutionProvider.notifier)
        .regenerateUnpaidCohortVouchers();
    expect(regen?.generatedCount, 1);
    expect(await advanceBalanceOf(9401), 0);

    final novMas = (await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: ['2611-9401'],
    )).single;
    expect((novMas['PaidAmt'] as num).toInt(), 1000);
    expect(novMas['IsPaid'], 'N');
  });
}
