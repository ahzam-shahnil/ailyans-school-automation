import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/dashboard_metrics_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 2 — generated-voucher save/lookup.
///
/// Guarantees that a voucher generated for `'October 2026'` (stored as
/// `'Oct-2026'` in `VoucharMas.ForMonth`) is found again when the print/share
/// path reloads generated vouchers, and that post-generation refreshes reach
/// every dependent screen without throwing.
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
    await db.delete('VoucharDet');
    await db.delete('VoucharMas');
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  group('Generated voucher lookup', () {
    test(
      'reload matches the normalized ForMonth and ignores the raw label',
      () async {
        await db.rawInsert(
          'INSERT INTO Student_Class '
          '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
          "VALUES (4411, 13, 25, 1, '2026-27', 1, 'N')",
        );

        // What generation writes: the normalized storage label.
        await db.insert('VoucharMas', {
          'VoucherMasID': '2610-4411',
          'VDate': '2026-10-01',
          'Student_Class_StuRegID': 4411,
          'SubTotal': 1500,
          'ForMonth': 'Oct-2026',
          'ClassID': 13,
          'Remarks': '',
          'Discount': 0,
          'DueDate': '2026-10-10',
          'IsPaid': 'N',
          'SessionYr': '2026-27',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 1,
          'VoucharMasID': '2610-4411',
          'feeParameterID': 2,
          'Amount': 1500,
          'Discount': 0,
        });

        // A legacy/raw label with the same prefix must never be matched.
        await db.insert('VoucharMas', {
          'VoucherMasID': '2610-4411-RAW',
          'VDate': '2026-10-01',
          'Student_Class_StuRegID': 4411,
          'SubTotal': 1500,
          'ForMonth': 'October 2026',
          'ClassID': 13,
          'Remarks': '',
          'Discount': 0,
          'DueDate': '2026-10-10',
          'IsPaid': 'N',
          'SessionYr': '2026-27',
        });

        final receipts = await loadGeneratedVouchersForFilters(
          db,
          VoucherGenFilters(
            sessionYr: '2026-27',
            billingMonth: 'October 2026',
            classId: 13,
          ),
        );

        expect(receipts.map((r) => r.voucherMasId), ['2610-4411']);
        expect(receipts.single.forMonth, 'Oct-2026');
        expect(receipts.single.stuRegId, 4411);
      },
    );
  });

  group('Post-generation refresh', () {
    test('invalidates the preview and does not throw', () async {
      var previewBuilds = 0;
      final container = ProviderContainer(
        overrides: [
          voucherGenPreviewProvider.overrideWith((ref) async {
            previewBuilds++;
            return const <VoucherPreviewRow>[];
          }),
        ],
      );
      addTearDown(container.dispose);

      final subscription = container.listen(
        voucherGenPreviewProvider,
        (_, __) {},
      );
      addTearDown(subscription.close);

      await container.read(voucherGenPreviewProvider.future);
      expect(previewBuilds, 1);

      container
          .read(voucherGenExecutionProvider.notifier)
          .debugRefreshGenerationDependents();

      await container.read(voucherGenPreviewProvider.future);
      expect(previewBuilds, 2);
    });
  });

  group('Billing month normalization', () {
    test('maps modern human labels to the stored MMM-yyyy form', () {
      expect(normalizeBillingMonthForStorage('October 2026'), 'Oct-2026');
      expect(normalizeBillingMonthForStorage('October-2026'), 'Oct-2026');
    });

    test('leaves legacy labels untouched', () {
      expect(normalizeBillingMonthForStorage('October 2017'), 'October 2017');
    });
  });

  group('End-to-end single-student voucher save & automatic refresh', () {
    test('generateForSelectedStudents persists VoucharMas/VoucharDet in SQLite '
        'and refreshes preview, dashboard, and student profile automatically', () async {
      await db.rawInsert(
        "INSERT OR REPLACE INTO app_config (config_key, config_value) "
        "VALUES ('default_session_yr', '2026-27')",
      );
      await db.rawInsert(
        'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
        "VALUES (9202, 'Single', 'Voucher', 'Parent', 0, 0, 0)",
      );
      await db.rawInsert(
        'INSERT INTO Student_Class '
        '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
        "VALUES (9202, 13, 25, 1, '2026-27', 1, 'N')",
      );
      await db.delete(
        'Cls_Param_Fee',
        where: 'ClassID = ? AND FeeYr = ?',
        whereArgs: [13, '2026-27'],
      );
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 201,
        'ClassID': 13,
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 1500.0,
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 202,
        'ClassID': 13,
        'FeeParamID': 3,
        'FeeYr': '2026-27',
        'Fee': 300.0,
      });

      final container = ProviderContainer(
        overrides: [
          voucherGenFiltersProvider.overrideWith(
            (ref) =>
                VoucherGenFiltersNotifier(
                    initialSessionYr: '2026-27',
                    sessionResolved: true,
                  )
                  ..setClassId(13)
                  ..setBillingMonth('October 2026')
                  ..setIncludeArrears(false),
          ),
        ],
      );

      // Keep all three dependent providers mounted & read baseline state.
      final previewSub = container.listen(
        voucherGenPreviewProvider,
        (_, __) {},
      );
      final dashboardSub = container.listen(
        dashboardMetricsProvider,
        (_, __) {},
      );
      final profileSub = container.listen(
        studentProfileProvider(9202),
        (_, __) {},
      );

      final initialPreview = await container.read(
        voucherGenPreviewProvider.future,
      );
      expect(
        initialPreview.singleWhere((r) => r.stuRegId == 9202).status,
        VoucherPreviewStatus.ready,
      );

      final initialDash = await container.read(dashboardMetricsProvider.future);
      expect(initialDash.pendingVouchers, 0);
      expect(initialDash.outstandingAmount, 0);

      final initialProfile = await container.read(
        studentProfileProvider(9202).future,
      );
      expect(initialProfile.vouchers, isEmpty);
      expect(initialProfile.totalBilled, 0);

      // Generate via the real single-student batch path (NO manual
      // debugRefreshGenerationDependents() call).
      container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
        2,
        3,
      });
      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({9202});

      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      // All three live providers must automatically reflect the persisted row.
      final updatedPreview = await container.read(
        voucherGenPreviewProvider.future,
      );
      final previewRow = updatedPreview.singleWhere((r) => r.stuRegId == 9202);
      expect(previewRow.status, VoucherPreviewStatus.alreadyGenerated);
      expect(previewRow.voucherId, '2610-9202');

      final updatedDash = await container.read(dashboardMetricsProvider.future);
      expect(updatedDash.pendingVouchers, 1);
      expect(updatedDash.outstandingAmount, 1800);

      final updatedProfile = await container.read(
        studentProfileProvider(9202).future,
      );
      expect(updatedProfile.vouchers.map((v) => v.voucherMasId).toList(), [
        '2610-9202',
      ]);
      expect(updatedProfile.totalBilled, 1800);
      expect(updatedProfile.outstandingArrears, 1800);

      previewSub.close();
      dashboardSub.close();
      profileSub.close();
      container.dispose();

      // Restart simulation: query SQLite directly and read from a brand-new
      // ProviderContainer with zero shared in-memory state.
      final masRows = await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2610-9202'],
      );
      expect(masRows, hasLength(1));
      expect(masRows.single['ForMonth'], 'Oct-2026');
      expect((masRows.single['SubTotal'] as num).toInt(), 1800);
      expect(masRows.single['IsPaid'], 'N');

      final detRows = await db.query(
        'VoucharDet',
        where: 'VoucharMasID = ?',
        whereArgs: ['2610-9202'],
        orderBy: 'feeParameterID ASC',
      );
      expect(detRows, hasLength(2));
      expect(detRows.map((r) => r['feeParameterID']).toList(), [2, 3]);
      expect(detRows.map((r) => (r['Amount'] as num).toInt()).toList(), [
        1500,
        300,
      ]);

      final freshContainer = ProviderContainer();
      addTearDown(freshContainer.dispose);
      final reloadedProfile = await freshContainer.read(
        studentProfileProvider(9202).future,
      );
      expect(reloadedProfile.vouchers.map((v) => v.voucherMasId).toList(), [
        '2610-9202',
      ]);
      expect(reloadedProfile.totalBilled, 1800);
    });
  });
}
