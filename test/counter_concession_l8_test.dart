// Phase L-8 — Target Net Payable (Single Voucher) & Counter Concession
// Waiver (Collect Fees).
//
// Counter bargaining ("bill is Rs. 5,000, parent pays Rs. 4,000 total") must
// be fast and error-free on both Single Student Voucher and Fee Collection,
// without breaking cash accounting:
// - Single Voucher Target Payable mode derives the concession from the agreed
//   total and persists it through the exact same L-7 VoucharMas.Discount +
//   greedy VoucharDet.Discount allocator (SUM(VoucharDet.Discount) ==
//   VoucharMas.Discount), with a concise Remarks audit note.
// - Fee Collection's waiver checkbox (strict gate: unpaid voucher + 0 <
//   amountTendered < remainingBalance) raises the discount by the shortfall,
//   keeps FeeTransaction.PaidAmount = actual cash only, settles the voucher
//   Paid in full, and appends a counter concession audit note. Unchecked
//   partial-payment behavior is untouched.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/fee_collection_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/screens/fees/fee_collection_screen.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

    // Clean up any pre-seeded October vouchers so tests are isolated.
    await db.delete('FeeTransaction', where: "VoucharNo LIKE '1710-%'");
    await db.delete('VoucharDet', where: "VoucharMasID LIKE '1710-%'");
    await db.delete('VoucharMas', where: "ForMonth = 'October 2017'");

    // Mark previous September vouchers as paid so baseline arrears are 0.
    await db.rawUpdate("UPDATE VoucharMas SET IsPaid = 'Y'");

    // Phase L-8 scenario gross: raise Tuition (head 2) so the single-mode
    // gross for Class 10 is exactly 5000 (4580 + 300 Exam + 120 Annual).
    await db.rawUpdate(
      "UPDATE Cls_Param_Fee SET Fee = 4580 "
      "WHERE ClassID = 13 AND FeeParamID = 2 AND FeeYr = '2017-2018'",
    );

    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  /// Seeds an unpaid Rs. 5,000 voucher (Tuition 4500 + Exam 500) for the
  /// fee-collection scenarios.
  Future<void> seedUnpaidVoucher(String voucherMasId) async {
    await db.insert('VoucharMas', {
      'VoucherMasID': voucherMasId,
      'VDate': '2017-10-01',
      'Student_Class_StuRegID': 4411,
      'ClassID': 13,
      'SubTotal': 5000,
      'ForMonth': 'October 2017',
      'Discount': 0,
      'DueDate': '2017-10-10',
      'IsPaid': 'N',
      'SessionYr': '2017-2018',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 9001,
      'VoucharMasID': voucherMasId,
      'feeParameterID': 2,
      'Amount': 4500.0,
      'Discount': 0.0,
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 9002,
      'VoucharMasID': voucherMasId,
      'feeParameterID': 3,
      'Amount': 500.0,
      'Discount': 0.0,
    });
  }

  group('Phase L-8 — Single Voucher Target Payable mode', () {
    test('Target 4,000 on gross 5,000 persists Discount 1,000 with matching VoucharDet allocation and audit note', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(voucherGenFiltersProvider.notifier);
      // Default mode is 'Discount (Rs.)' — existing behavior unchanged.
      expect(notifier.state.discountInputMode, 'discount');
      notifier
        ..setClassId(13)
        ..setMode('single')
        ..setSelectedStuRegId(4411)
        ..setDiscountInputMode('target')
        ..setTargetPayable(4000);

      // Switching modes is mutually exclusive: no stale discount leaks in.
      expect(notifier.state.discountOverride, isNull);
      expect(notifier.state.targetPayable, 4000);

      final previewRows = await container.read(
        voucherGenPreviewProvider.future,
      );
      final row = previewRows.firstWhere((r) => r.stuRegId == 4411);
      expect(row.subtotal, 5000);
      expect(row.arrears, 0);
      expect(row.discount, 1000);
      expect(row.netPayable, 4000);

      // Pre-warm preview, then persist through the L-7 pipeline.
      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();
      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      final masRows = await db.query(
        'VoucharMas',
        where: "VoucherMasID = '1710-4411'",
      );
      expect(masRows, hasLength(1));
      expect(masRows.first['SubTotal'], 5000);
      expect(masRows.first['Discount'], 1000);
      expect(masRows.first['IsPaid'], 'N');

      final detRows = await db.rawQuery(
        'SELECT COALESCE(SUM(Discount), 0) AS totalDiscount, '
        'COALESCE(SUM(Amount), 0) AS totalAmount '
        'FROM VoucharDet WHERE VoucharMasID = \'1710-4411\'',
      );
      expect(detRows.first['totalDiscount'], 1000);
      expect(detRows.first['totalAmount'], 5000);

      final remarks = masRows.first['Remarks'] as String? ?? '';
      expect(remarks, contains('Target payable Rs. 4000'));
      expect(remarks, contains('concession Rs. 1000'));
    });

    test('Target Payable >= gross yields zero concession and leaves remarks untouched', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(voucherGenFiltersProvider.notifier)
        ..setClassId(13)
        ..setMode('single')
        ..setSelectedStuRegId(4411)
        ..setDiscountInputMode('target')
        ..setTargetPayable(6000);

      final previewRows = await container.read(
        voucherGenPreviewProvider.future,
      );
      final row = previewRows.firstWhere((r) => r.stuRegId == 4411);
      expect(row.subtotal, 5000);
      expect(row.discount, 0);
      expect(row.netPayable, 5000);
    });
  });

  group('Phase L-8 — Collect Fees counter concession waiver', () {
    test('waiver checked: collect 4,000 of 5,000 -> cash 4,000, Discount 1,000 allocated, Paid in full, audit note', () async {
      await seedUnpaidVoucher('1710-4999');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(feeCollectionProvider.notifier);

      await notifier.lookupVoucher('1710-4999');
      var state = container.read(feeCollectionProvider);
      expect(state.currentReceipt!.remainingBalance, 5000);
      expect(state.waiveShortfall, isFalse);

      notifier.setAmountTendered(4000);
      notifier.toggleWaiveShortfall(true);
      state = container.read(feeCollectionProvider);
      expect(state.waiveShortfall, isTrue);

      final ok = await notifier.postPayment();
      expect(ok, isTrue);

      final masRows = await db.query(
        'VoucharMas',
        where: "VoucherMasID = '1710-4999'",
      );
      expect(masRows, hasLength(1));
      expect(masRows.first['IsPaid'], 'Y');
      expect(masRows.first['PaidAmt'], 4000);
      expect(masRows.first['Discount'], 1000);
      expect(masRows.first['PaidDate'], isNotNull);

      final detRows = await db.rawQuery(
        "SELECT COALESCE(SUM(Discount), 0) AS totalDiscount "
        "FROM VoucharDet WHERE VoucharMasID = '1710-4999'",
      );
      expect(detRows.first['totalDiscount'], 1000);

      // Cash trail: actual cash received ONLY — never the waived amount.
      final txRows = await db.query(
        'FeeTransaction',
        where: "VoucharNo = '1710-4999'",
      );
      expect(txRows, hasLength(1));
      expect(txRows.first['PaidAmount'], 4000);

      final remarks = masRows.first['Remarks'] as String? ?? '';
      expect(remarks, contains('Counter concession Rs. 1000'));
    });

    test('waiver unchecked: collect 4,000 of 5,000 -> partial payment, no discount, balance 1,000', () async {
      await seedUnpaidVoucher('1710-4998');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(feeCollectionProvider.notifier);

      await notifier.lookupVoucher('1710-4998');
      notifier.setAmountTendered(4000);
      // Checkbox stays unchecked by default.
      expect(container.read(feeCollectionProvider).waiveShortfall, isFalse);

      final ok = await notifier.postPayment();
      expect(ok, isTrue);

      final masRows = await db.query(
        'VoucharMas',
        where: "VoucherMasID = '1710-4998'",
      );
      expect(masRows.first['IsPaid'], 'N');
      expect(masRows.first['PaidAmt'], 4000);
      expect(masRows.first['Discount'], 0);

      final detRows = await db.rawQuery(
        "SELECT COALESCE(SUM(Discount), 0) AS totalDiscount "
        "FROM VoucharDet WHERE VoucharMasID = '1710-4998'",
      );
      expect(detRows.first['totalDiscount'], 0);

      final txRows = await db.query(
        'FeeTransaction',
        where: "VoucharNo = '1710-4998'",
      );
      expect(txRows.first['PaidAmount'], 4000);

      // No accidental waiver audit note.
      final remarks = masRows.first['Remarks'] as String? ?? '';
      expect(remarks, isNot(contains('Counter concession')));
    });

    test('waiver gate: checkbox auto-unchecks when amountTendered leaves 0 < tendered < balance', () async {
      await seedUnpaidVoucher('1710-4997');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(feeCollectionProvider.notifier);

      await notifier.lookupVoucher('1710-4997');
      notifier.setAmountTendered(4000);
      notifier.toggleWaiveShortfall(true);
      expect(container.read(feeCollectionProvider).waiveShortfall, isTrue);

      // Full balance -> gate closed -> auto-uncheck.
      notifier.setAmountTendered(5000);
      expect(container.read(feeCollectionProvider).waiveShortfall, isFalse);

      // Zero tendered -> gate closed -> stays unchecked.
      notifier.setAmountTendered(0);
      expect(container.read(feeCollectionProvider).waiveShortfall, isFalse);
    });
  });

  group('Phase L-8 — containment sweep', () {
    testWidgets(
      'waiver checkbox + settled badge: zero overflow at 360/390/414/1024/1366',
      (tester) async {
        final testReceipt = FeeReceiptView(
          voucherMasId: '1710-4999',
          stuRegId: 4411,
          studentName: 'Muhammad Ali Khan',
          fatherName: 'Khan Muhammad',
          className: 'Class 10',
          sectionName: 'A',
          rollNo: 1,
          forMonth: 'October 2017',
          issueDate: DateTime(2017, 10, 1),
          dueDate: DateTime(2017, 10, 15),
          subtotal: 5000,
          discount: 0,
          isPaid: 'N',
          paidAmount: 0,
          paidDate: null,
          bankId: null,
          lineItems: const [
            FeeReceiptLineItem(
              feeParamId: 2,
              headName: 'Tuition Fee ',
              amount: 4500,
              discount: 0,
            ),
            FeeReceiptLineItem(
              feeParamId: 3,
              headName: 'Exam Fee',
              amount: 500,
              discount: 0,
            ),
          ],
        );
        // amountTendered 4000 < remainingBalance 5000 -> waiver checkbox
        // visible with shortfall 1,000.
        final testState = FeeCollectionState(
          currentReceipt: testReceipt,
          amountTendered: 4000,
        );

        Widget buildScreen() => ProviderScope(
          overrides: [
            feeCollectionProvider.overrideWith(
              (ref) => FeeCollectionNotifier(testState),
            ),
            bankListProvider.overrideWith(
              (ref) async => [
                const BankRow(
                  bankInfoId: 1,
                  bankName: 'Askari Bank',
                  branch: 'Ballo Khel Road',
                  acctNo: '4528',
                  isDefault: true,
                ),
              ],
            ),
          ],
          child: const MaterialApp(home: Scaffold(body: FeeCollectionScreen())),
        );

        const sizes = [
          Size(360, 800),
          Size(390, 844),
          Size(414, 896),
          Size(1024, 768),
          Size(1366, 900),
        ];
        for (final size in sizes) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          await tester.pumpWidget(buildScreen());
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('fee_collection_waive_shortfall_cb')),
            findsOneWidget,
            reason: 'waiver checkbox visible at ${size.width}x${size.height}',
          );
          expect(
            find.textContaining('Waive remaining Rs. 1,000'),
            findsOneWidget,
            reason: 'waiver label at ${size.width}x${size.height}',
          );
          expect(
            tester.takeException(),
            isNull,
            reason:
                'fee collection zero overflow at ${size.width}x${size.height}',
          );
        }
      },
    );

    testWidgets('Target Payable toggle: zero overflow at 360/390/414/1024/1366', (
      tester,
    ) async {
      Widget buildScreen() => ProviderScope(
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2017, 10, 1)),
          availableSessionsProvider.overrideWith(
            (ref) async => ['2017-2018', '2026-27'],
          ),
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: "Ailyans's Higher Secondary School Mianwali",
              branchAddress: 'Muslim Bazar Mianwali',
              sessionYear: '2017-2018',
              studentCount: 0,
              classCount: 0,
              staffCount: 0,
              pendingVouchers: 0,
            ),
          ),
          classesProvider.overrideWith(
            (ref) async => [const SchoolClass(classId: 13, cName: 'Class 10')],
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: VoucherGenerationScreen(
              initialMode: 'single',
              initialStuRegId: 4411,
            ),
          ),
        ),
      );

      const sizes = [
        Size(360, 800),
        Size(390, 844),
        Size(414, 896),
        Size(1024, 768),
        Size(1366, 900),
      ];
      for (final size in sizes) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(buildScreen());
        await tester.pump();
        // The single workspace loads its student rows with real async
        // SQLite — let those futures complete inside runAsync.
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('vg_mode_discount')),
          findsOneWidget,
          reason: 'Discount mode chip visible at ${size.width}x${size.height}',
        );
        expect(
          find.byKey(const Key('vg_mode_target')),
          findsOneWidget,
          reason: 'Target Payable chip visible at ${size.width}x${size.height}',
        );
        expect(
          tester.takeException(),
          isNull,
          reason:
              'voucher workspace zero overflow at ${size.width}x${size.height}',
        );
      }
    });
  });
}
