import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/sync/node_id_allocator.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-3 Commit 3 — Atomic Update, Strict Lock & Arrears/Adv PDF', () {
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
      await NodeIdAllocator(openDb: () async => db).configureNodeBlock('win');
      await DatabaseSeeder.ensureCanonicalFeeParameters(db);
      await db.insert('Class', {'ClassID': 13, 'CName': 'Class 10'});
      await db.insert('ClassSec', {
        'ClassSecID': 1,
        'ClassID': 13,
        'SecName': 'A',
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 1,
        'ClassID': 13,
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 1500.0,
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 2,
        'ClassID': 13,
        'FeeParamID': 3,
        'FeeYr': '2026-27',
        'Fee': 300.0,
      });

      Future<void> seedStudent(int id, String first) async {
        await db.insert('Stu_Reg', {
          'Stu_RegID': id,
          'NameFirst': first,
          'NameLast': 'Student',
          'F_Name': 'Parent',
          'Discount': 0.0,
          'VMDiscount': 0.0,
          'FullDiscount': 0,
        });
        await db.insert('Student_Class', {
          'Stu_RegID': id,
          'ClassID': 13,
          'ClassSecID': 1,
          'ClassRollNo': id % 100,
          'SessionYr': '2026-27',
          'Present': 1,
          'VGen': 'N',
        });
      }

      await seedStudent(9701, 'Update');
      await seedStudent(9702, 'PaidLock');
      await seedStudent(9703, 'CashPartial');
      await seedStudent(9704, 'LegacyPartial');
      await seedStudent(9705, 'Unpaid');

      DatabaseService.instance.setDatabase(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    test(
      'Atomic New -> Update reverses & re-reserves StuAdv, recomputes arrears, '
      'and reconciles PaidAmt without double-spend',
      () async {
        // Prior unpaid Sep-2026 voucher for 9701 (Rs. 1,000).
        await db.insert('VoucharMas', {
          'VoucherMasID': '2609-9701',
          'VDate': '2026-09-01',
          'Student_Class_StuRegID': 9701,
          'SubTotal': 1000.0,
          'ForMonth': 'Sep-2026',
          'ClassID': 13,
          'Discount': 0.0,
          'DueDate': '2026-09-10',
          'IsPaid': 'N',
          'PaidAmt': 0.0,
          'SessionYr': '2026-27',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 1,
          'VoucharMasID': '2609-9701',
          'feeParameterID': 2,
          'Amount': 1000.0,
          'Discount': 0.0,
        });
        await db.insert('StuAdv', {
          'StuAdvID': 1,
          'StuRegID': 9701,
          'AdvAmount': 600.0,
          'MOP': 'Cash',
          'Date': '2026-09-15',
        });

        final container = ProviderContainer(
          overrides: [
            voucherGenFiltersProvider.overrideWith(
              (ref) => VoucherGenFiltersNotifier(
                initialSessionYr: '2026-27',
                sessionResolved: true,
              )..setBillingMonth('Oct-2026', explicit: true),
            ),
          ],
        );
        addTearDown(container.dispose);

        // Step 1 (New): Tuition (1500) + Arrears (1000) = 2500; Adv = 600.
        final s1 = await container
            .read(voucherGenExecutionProvider.notifier)
            .generateForSelectedStudents({9701});
        expect(s1?.generatedCount, 1);

        final v1 = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9701'],
        )).single;
        expect((v1['SubTotal'] as num).toInt(), 2500);
        expect((v1['PaidAmt'] as num).toInt(), 600);
        expect(v1['IsPaid'], 'N');

        // Now add extra prior unpaid Aug-2026 (400), +500 StuAdv, and Exam Fee (300).
        await db.insert('VoucharMas', {
          'VoucherMasID': '2608-9701',
          'VDate': '2026-08-01',
          'Student_Class_StuRegID': 9701,
          'SubTotal': 400.0,
          'ForMonth': 'Aug-2026',
          'ClassID': 13,
          'Discount': 0.0,
          'DueDate': '2026-08-10',
          'IsPaid': 'N',
          'PaidAmt': 0.0,
          'SessionYr': '2026-27',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 50,
          'VoucharMasID': '2608-9701',
          'feeParameterID': 2,
          'Amount': 400.0,
          'Discount': 0.0,
        });
        await db.insert('StuAdv', {
          'StuAdvID': 99,
          'StuRegID': 9701,
          'AdvAmount': 500.0,
          'MOP': 'Cash',
          'Date': '2026-10-02',
        });

        container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
          2,
          3,
        });

        // Step 2 (Update): Tuition 1500 + Exam 300 + Arrears (1000+400=1400) = 3200;
        // reversed old -600 and re-reserved -(600+500) = -1100; net Adv = 0.
        final s2 = await container
            .read(voucherGenExecutionProvider.notifier)
            .generateForSelectedStudents({9701});
        expect(s2?.generatedCount, 1);

        final v2 = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9701'],
        )).single;
        expect((v2['SubTotal'] as num).toInt(), 3200);
        expect((v2['PaidAmt'] as num).toInt(), 1100);
        expect(v2['IsPaid'], 'N');

        final advForVoucher = await db.query(
          'StuAdv',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9701'],
        );
        expect(advForVoucher, hasLength(1));
        expect((advForVoucher.single['AdvAmount'] as num).toInt(), -1100);

        final bal = (await db.rawQuery(
          'SELECT COALESCE(SUM(AdvAmount), 0) AS bal FROM StuAdv WHERE StuRegID = 9701',
        )).first['bal'];
        expect((bal as num).toInt(), 0);
      },
    );

    test(
      'Strict Paid/Partial lock protects Update, Delete Generated, Regenerate, '
      'and surfaces New/Update/Locked in single search',
      () async {
        // Seed Oct-2026 vouchers for 9702 (Paid), 9703 (CashPartial), 9704 (LegacyPartial), 9705 (Unpaid).
        Future<void> seedOct(
          int stuId, {
          required String isPaid,
          required double paidAmt,
        }) async {
          final id = '2610-$stuId';
          await db.insert('VoucharMas', {
            'VoucherMasID': id,
            'VDate': '2026-10-01',
            'Student_Class_StuRegID': stuId,
            'SubTotal': 1500.0,
            'ForMonth': 'Oct-2026',
            'ClassID': 13,
            'Discount': 0.0,
            'DueDate': '2026-10-10',
            'IsPaid': isPaid,
            'PaidAmt': paidAmt,
            'SessionYr': '2026-27',
          });
          await db.insert('VoucharDet', {
            'VoucharDetID': stuId,
            'VoucharMasID': id,
            'feeParameterID': 2,
            'Amount': 1500.0,
            'Discount': 0.0,
          });
        }

        await seedOct(9702, isPaid: 'Y', paidAmt: 1500.0);
        await seedOct(9703, isPaid: 'N', paidAmt: 500.0);
        await db.insert('FeeTransaction', {
          'FeeTransID': 1,
          'BankID': 1,
          'SubmissionDate': '2026-10-03',
          'VoucharNo': '2610-9703',
          'TotalAmount': 1500.0,
          'PaidAmount': 500.0,
          'Detail': 'Cash',
        });
        await seedOct(9704, isPaid: 'N', paidAmt: 300.0);
        await seedOct(9705, isPaid: 'N', paidAmt: 0.0);

        // Single workspace status check: 9701 New, 9702/9703/9704 Locked, 9705 Update.
        final singleRows = await searchStudentsForSingleVoucher(
          sessionYr: '2026-27',
          billingMonth: 'Oct-2026',
        );
        final byId = {for (final r in singleRows) r.stuRegId: r};
        expect(byId[9701]!.hasVoucherThisMonth, isFalse);
        expect(byId[9701]!.isLocked, isFalse);
        expect(byId[9702]!.isLocked, isTrue);
        expect(byId[9702]!.isPaid, 'Y');
        expect(byId[9703]!.isLocked, isTrue);
        expect(byId[9703]!.cashPaid, 500.0);
        expect(byId[9704]!.isLocked, isTrue);
        expect(byId[9704]!.paidAmt, 300.0);
        expect(byId[9705]!.hasVoucherThisMonth, isTrue);
        expect(byId[9705]!.isLocked, isFalse);

        final container = ProviderContainer(
          overrides: [
            voucherGenFiltersProvider.overrideWith(
              (ref) =>
                  VoucherGenFiltersNotifier(
                      initialSessionYr: '2026-27',
                      sessionResolved: true,
                    )
                    ..setClassId(13)
                    ..setBillingMonth('Oct-2026', explicit: true),
            ),
          ],
        );
        addTearDown(container.dispose);

        // Add Exam Fee (300) and run cohort overwrite Update -> only 9701 & 9705 write.
        container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
          2,
          3,
        });
        await container.read(voucherGenPreviewProvider.future);
        final exec = container.read(voucherGenExecutionProvider.notifier);
        final overwriteSummary = await exec.generateVouchers(
          overwriteExisting: true,
        );
        expect(overwriteSummary, isNotNull);
        expect(overwriteSummary!.generatedCount, 2); // 9701 New + 9705 Update
        expect(overwriteSummary.skippedCount, 3); // 9702, 9703, 9704 Locked

        // Verify locked vouchers kept SubTotal=1500 untouched while 9705 updated to 1800.
        Future<int> subTotalOf(String id) async {
          final r = (await db.query(
            'VoucharMas',
            where: 'VoucherMasID = ?',
            whereArgs: [id],
          )).single;
          return (r['SubTotal'] as num).toInt();
        }

        expect(await subTotalOf('2610-9702'), 1500);
        expect(await subTotalOf('2610-9703'), 1500);
        expect(await subTotalOf('2610-9704'), 1500);
        expect(await subTotalOf('2610-9705'), 1800);

        // Regenerate must block when paid OR partial vouchers exist.
        final regenRes = await exec.regenerateUnpaidCohortVouchers();
        expect(regenRes, isNull);
        expect(
          container.read(voucherGenExecutionProvider).error,
          contains('Cannot regenerate: 3 paid voucher(s) exist'),
        );

        // Delete Generated must delete ONLY unpaid 9705 and preserve 9702/9703/9704.
        final deleted = await exec.deleteVouchersByIds({
          '2610-9702',
          '2610-9703',
          '2610-9704',
          '2610-9705',
        });
        expect(deleted, 1);
        expect(
          await db.query(
            'VoucharMas',
            where: 'VoucherMasID = ?',
            whereArgs: ['2610-9705'],
          ),
          isEmpty,
        );
        expect(
          await db.query(
            'VoucharMas',
            where: "VoucherMasID IN ('2610-9702', '2610-9703', '2610-9704')",
          ),
          hasLength(3),
        );
      },
    );

    test(
      'ThreeCopyVouchersPdf renders Fee Arrears (Fees Baqayajat), Advance, Net',
      () async {
        final view = FeeReceiptView.fromFlatMap(
          {
            'VoucherMasID': '2610-9701',
            'ForMonth': 'Oct-2026',
            'VDate': '2026-10-01',
            'DueDate': '2026-10-10',
            'SubTotal': 2500.0,
            'Discount': 200.0,
            'PaidAmt': 600.0,
            'AdvanceDeducted': 600.0,
            'IsPaid': 'N',
            'Stu_RegID': 9701,
            'NameFirst': 'Update',
            'NameLast': 'Student',
            'CName': 'Class 10',
            'SecName': 'A',
            'ClassRollNo': 1,
          },
          lineItems: const [
            {
              'feeParameterID': 2,
              'ParamDesciption': 'Tuition Fee',
              'Amount': 1500.0,
              'Discount': 200.0,
            },
            {
              'feeParameterID': 4,
              'ParamDesciption': 'Arears',
              'Amount': 1000.0,
              'Discount': 0.0,
            },
          ],
        );
        expect(
          view.lineItems.firstWhere((e) => e.feeParamId == 4).amount,
          1000,
        );
        expect(view.advanceDeducted, 600);
        expect(view.netPayable, 2300);
        expect(view.netPayableAfterAdvance, 1700);

        final bytes = await ThreeCopyVouchersPdf.generate(
          vouchers: [view],
          branchName: 'Test School',
          branchAddress: 'Main Rd',
          bankName: 'Askari Bank',
          bankBranch: 'Main',
          bankAcctNo: '4528',
        );
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
        expect(bytes.length, greaterThan(5000));
      },
    );
  });

  group(
    'Phase L-3 Commit 3 — Batch UI Arrears + Advance Visibility & Containment',
    () {
      testWidgets(
        'Batch preview shows Fees Baqayajat alongside Advance Deducted across viewports',
        (tester) async {
          for (final size in const [
            Size(1366, 900),
            Size(1024, 768),
            Size(414, 896),
            Size(390, 844),
            Size(360, 800),
          ]) {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              ProviderScope(
                key: UniqueKey(),
                overrides: [
                  clockProvider.overrideWithValue(() => DateTime(2026, 10, 1)),
                  availableSessionsProvider.overrideWith(
                    (ref) async => ['2026-27'],
                  ),
                  shellMetadataProvider.overrideWith(
                    (ref) async => const ShellMetadata(
                      branchName: 'Test Branch',
                      branchAddress: 'Main',
                      sessionYear: '2026-27',
                      studentCount: 1,
                      classCount: 1,
                      staffCount: 0,
                      pendingVouchers: 0,
                    ),
                  ),
                  classesProvider.overrideWith(
                    (ref) async => [
                      const SchoolClass(classId: 13, cName: 'Class 10'),
                    ],
                  ),
                  sectionsProvider.overrideWith(
                    (ref) async => [
                      const ClassSec(classSecId: 1, classId: 13, secName: 'A'),
                    ],
                  ),
                  voucherBankListProvider.overrideWith(
                    (ref) async => [
                      const BankOption(
                        bankInfoId: 1,
                        bankName: 'Askari Bank',
                        branch: 'Main',
                        acctNo: '4528',
                        isDefault: true,
                      ),
                    ],
                  ),
                  allFeeParametersProvider.overrideWith(
                    (ref) async => const [
                      FeeParamOption(
                        feeParamId: 2,
                        description: 'Tuition Fee',
                        maxFee: 1500.0,
                      ),
                    ],
                  ),
                  voucherClassTariffsProvider(13).overrideWith(
                    (ref) async => const [
                      FeeHeadSummary(
                        feeParamId: 2,
                        description: 'Tuition Fee',
                        fee: 1500.0,
                      ),
                    ],
                  ),
                  voucherGenPreviewProvider.overrideWith(
                    (ref) async => const [
                      VoucherPreviewRow(
                        stuRegId: 9701,
                        studentName: 'Update Student',
                        subtotal: 2500,
                        arrears: 1000,
                        discount: 0,
                        netPayable: 2500,
                        advanceDeducted: 600,
                        status: VoucherPreviewStatus.ready,
                        voucherId: '2610-9701',
                      ),
                    ],
                  ),
                ],
                child: const MaterialApp(
                  home: Scaffold(body: VoucherGenerationScreen()),
                ),
              ),
            );
            await tester.pumpAndSettle(const Duration(milliseconds: 300));
            expect(
              tester.takeException(),
              isNull,
              reason: 'No overflow at $size',
            );
            expect(
              find.textContaining('Fees Baqayajat'),
              findsWidgets,
              reason:
                  'Arrears must not be suppressed by advanceDeducted at $size',
            );
            expect(find.textContaining('-Rs. 600 Adv'), findsWidgets);
          }
        },
      );
    },
  );
}
