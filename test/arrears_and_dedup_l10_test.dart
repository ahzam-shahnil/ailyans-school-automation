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
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-10 — non-compounding arrears on update, VoucharDet idempotency,
/// batch arrears chip, and manual arrears override.
///
/// Live repro (#4685): 2611-4685 (IsPaid='N', SubTotal=4000, Discount=2400,
/// PaidAmt=0) received ZERO arrears on 2612 even after Update Selected with
/// Previous Arrears checked, while 2612-4648 (whose prior was 'O') got 870.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        onConfigure: (d) async {
          await d.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    await NodeIdAllocator(openDb: () async => db).configureNodeBlock('win');
    await DatabaseSeeder.ensureCanonicalFeeParameters(db);
    await db.insert('Class', {'ClassID': 13, 'CName': 'Class 10'});
    await db.insert('ClassSec', {
      'ClassSecID': 25,
      'ClassID': 13,
      'SecName': 'A',
    });
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    if (db.isOpen) await db.close();
  });

  Future<void> seedStudent(int stuRegId) async {
    await db.insert('Stu_Reg', {
      'Stu_RegID': stuRegId,
      'NameFirst': 'Student',
      'NameLast': '$stuRegId',
      'F_Name': 'Father $stuRegId',
      'Discount': 0,
      'VMDiscount': 0,
      'FullDiscount': 0,
      'Sex': 'Male',
    });
    await db.insert('Student_Class', {
      'Stu_RegID': stuRegId,
      'ClassID': 13,
      'ClassSecID': 25,
      'ClassRollNo': 1,
      'SessionYr': '2026-2027',
      'Present': 1,
      'VGen': 'Y',
    });
    await db.delete(
      'Cls_Param_Fee',
      where: "ClassID = 13 AND FeeYr = '2026-2027'",
    );
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 601,
      'ClassID': 13,
      'FeeParamID': 2,
      'FeeYr': '2026-2027',
      'Fee': 2000.0,
    });
  }

  /// Seeds the exact #4685 prior-voucher shape: IsPaid='N', SubTotal=4000,
  /// Discount=2400 (net 1600), PaidAmt=0, tuition detail row.
  Future<void> seed4685Prior(int stuRegId, String priorId) async {
    await seedStudent(stuRegId);
    await db.insert('VoucharMas', {
      'VoucherMasID': priorId,
      'VDate': '2026-11-01',
      'Student_Class_StuRegID': stuRegId,
      'SubTotal': 4000,
      'ForMonth': 'Nov-2026',
      'ClassID': 13,
      'Discount': 2400,
      'DueDate': '2026-11-10',
      'IsPaid': 'N',
      'PaidAmt': 0,
      'SessionYr': '2026-2027',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': int.parse('${stuRegId}01'),
      'VoucharMasID': priorId,
      'feeParameterID': 2,
      'Amount': 4000,
      'Discount': 2400,
    });
  }

  ProviderContainer makeContainer({String billingMonth = 'December 2026'}) {
    final container = ProviderContainer(
      overrides: [
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
        voucherGenFiltersProvider.overrideWith(
          (ref) =>
              VoucherGenFiltersNotifier(
                  initialSessionYr: '2026-2027',
                  sessionResolved: true,
                )
                ..setMode('single')
                ..setBillingMonth(billingMonth, explicit: true)
                ..setIncludeArrears(true)
                // Real Single-mode runs exclude every head except the checked
                // ones (so no default Annually head is force-added).
                ..setExcludedFeeParamIds({16}),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<List<Map<String, Object?>>> arrearsRows(String voucherId) {
    return db.query(
      'VoucharDet',
      where: 'VoucharMasID = ? AND feeParameterID = 4',
      whereArgs: [voucherId],
    );
  }

  Future<Map<String, Object?>> voucherMas(String voucherId) async {
    final rows = await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: [voucherId],
    );
    return rows.single;
  }

  // ---------------------------------------------------------------------------
  // 1. #4685 non-compounding arrears — Generate, Update Selected, Recalculate
  // ---------------------------------------------------------------------------
  test(
    "#4685 IsPaid='N' non-compounding arrears: Generate, Update Selected and "
    'Recalculate Arrears all add 1600, flip the prior voucher to O, and never '
    'compound on re-run',
    () async {
      // ---- Path A: fresh Generate (no current-month voucher yet) ----
      await seed4685Prior(4690, '2611-4690');
      final generateContainer = makeContainer();
      generateContainer
          .read(voucherGenFiltersProvider.notifier)
          .setSelectedStuRegId(4690);
      await generateContainer.read(voucherGenPreviewProvider.future);

      final generateSummary = await generateContainer
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();
      expect(generateSummary, isNotNull);
      expect(generateSummary!.generatedCount, 1);

      var rows = await arrearsRows('2612-4690');
      expect(rows, hasLength(1));
      expect((rows.single['Amount'] as num).toInt(), 1600);
      expect((await voucherMas('2611-4690'))['IsPaid'], 'O');
      expect((await voucherMas('2612-4690'))['SubTotal'], 3600);

      // ---- Path B: Update Selected over an existing current-month voucher ----
      await seed4685Prior(4685, '2611-4685');
      await db.insert('VoucharMas', {
        'VoucherMasID': '2612-4685',
        'VDate': '2026-12-01',
        'Student_Class_StuRegID': 4685,
        'SubTotal': 2000,
        'ForMonth': 'Dec-2026',
        'ClassID': 13,
        'Discount': 0,
        'DueDate': '2026-12-10',
        'IsPaid': 'N',
        'PaidAmt': 0,
        'SessionYr': '2026-2027',
      });
      await db.insert('VoucharDet', {
        'VoucharDetID': 468502,
        'VoucharMasID': '2612-4685',
        'feeParameterID': 2,
        'Amount': 2000,
        'Discount': 0,
      });

      final container = makeContainer();
      container
          .read(voucherGenFiltersProvider.notifier)
          .setSelectedStuRegId(4685);
      await container.read(voucherGenPreviewProvider.future);

      // Update Selected => generateForSelectedStudents with overwriteExisting.
      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({4685});
      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      // 2612-4685 must carry feeParameterID = 4 with 4000 - 2400 = 1600.
      rows = await arrearsRows('2612-4685');
      expect(rows, hasLength(1));
      expect((rows.single['Amount'] as num).toInt(), 1600);
      expect((await voucherMas('2612-4685'))['SubTotal'], 3600);
      expect((await voucherMas('2611-4685'))['IsPaid'], 'O');

      // Re-run (idempotency): arrears must NOT compound.
      await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({4685});
      rows = await arrearsRows('2612-4685');
      expect(rows, hasLength(1));
      expect((rows.single['Amount'] as num).toInt(), 1600);

      // ---- Path C: Recalculate Arrears (batch path) ----
      await seed4685Prior(4691, '2611-4691');
      await db.insert('VoucharMas', {
        'VoucherMasID': '2612-4691',
        'VDate': '2026-12-01',
        'Student_Class_StuRegID': 4691,
        'SubTotal': 2000,
        'ForMonth': 'Dec-2026',
        'ClassID': 13,
        'Discount': 0,
        'DueDate': '2026-12-10',
        'IsPaid': 'N',
        'PaidAmt': 0,
        'SessionYr': '2026-2027',
      });
      await db.insert('VoucharDet', {
        'VoucharDetID': 469200,
        'VoucharMasID': '2612-4691',
        'feeParameterID': 2,
        'Amount': 2000,
        'Discount': 0,
      });

      final recalcContainer = makeContainer();
      recalcContainer
          .read(voucherGenFiltersProvider.notifier)
          .setSelectedStuRegId(4691);
      final recalc = await recalcContainer
          .read(voucherGenExecutionProvider.notifier)
          .recalculateUnpaidCohortArrears();
      expect(recalc, isNotNull);
      expect(recalc!.updatedCount, 1);

      rows = await arrearsRows('2612-4691');
      expect(rows, hasLength(1));
      expect((rows.single['Amount'] as num).toInt(), 1600);
      expect((await voucherMas('2612-4691'))['SubTotal'], 3600);
      expect((await voucherMas('2611-4691'))['IsPaid'], 'O');

      // Re-run Recalculate: still 1600, never 3200.
      await recalcContainer
          .read(voucherGenExecutionProvider.notifier)
          .recalculateUnpaidCohortArrears();
      rows = await arrearsRows('2612-4691');
      expect(rows, hasLength(1));
      expect((rows.single['Amount'] as num).toInt(), 1600);
    },
  );

  // ---------------------------------------------------------------------------
  // 2. VoucharDet update idempotency + PDF dedupe
  // ---------------------------------------------------------------------------
  test('VoucharDet update idempotency & PDF dedupe: updating twice over '
      'pre-existing duplicate head-2 rows leaves exactly 1 row per '
      'feeParameterID, and the PDF groups legacy duplicate rows', () async {
    await seedStudent(4686);

    // Pre-existing voucher with DUPLICATE Tuition rows (Windows bug shape).
    await db.insert('VoucharMas', {
      'VoucherMasID': '2612-4686',
      'VDate': '2026-12-01',
      'Student_Class_StuRegID': 4686,
      'SubTotal': 4000,
      'ForMonth': 'Dec-2026',
      'ClassID': 13,
      'Discount': 0,
      'DueDate': '2026-12-10',
      'IsPaid': 'N',
      'PaidAmt': 0,
      'SessionYr': '2026-2027',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 46861,
      'VoucharMasID': '2612-4686',
      'feeParameterID': 2,
      'Amount': 2000,
      'Discount': 0,
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 46862,
      'VoucharMasID': '2612-4686',
      'feeParameterID': 2,
      'Amount': 2000,
      'Discount': 0,
    });

    final container = makeContainer();
    container
        .read(voucherGenFiltersProvider.notifier)
        .setSelectedStuRegId(4686);
    await container.read(voucherGenPreviewProvider.future);

    // Update #1 (over the duplicated rows).
    await container
        .read(voucherGenExecutionProvider.notifier)
        .generateForSelectedStudents({4686});
    // Update #2 (idempotency).
    await container
        .read(voucherGenExecutionProvider.notifier)
        .generateForSelectedStudents({4686});

    final detRows = await db.query(
      'VoucharDet',
      where: 'VoucharMasID = ?',
      whereArgs: ['2612-4686'],
    );
    // Exactly 1 row per feeParameterID (just Tuition = 2 here).
    expect(detRows, hasLength(1));
    expect(detRows.single['feeParameterID'], 2);
    expect((detRows.single['Amount'] as num).toInt(), 2000);
    expect((await voucherMas('2612-4686'))['SubTotal'], 2000);

    // PDF dedupe: legacy duplicate head-2 rows print ONCE per head.
    final receipt = FeeReceiptView(
      voucherMasId: '2612-4686',
      stuRegId: 4686,
      studentName: 'Student 4686',
      fatherName: 'Father 4686',
      forMonth: 'Dec-2026',
      issueDate: DateTime(2026, 12, 1),
      dueDate: DateTime(2026, 12, 10),
      subtotal: 4000,
      discount: 0,
      paidAmount: 0,
      isPaid: 'N',
      lineItems: const [
        FeeReceiptLineItem(
          feeParamId: 2,
          headName: 'Tuition Fee',
          amount: 2000,
        ),
        FeeReceiptLineItem(
          feeParamId: 2,
          headName: 'Tuition Fee',
          amount: 2000,
        ),
      ],
    );
    final deduped = ThreeCopyVouchersPdf.dedupeLineItems(receipt.lineItems);
    expect(deduped, hasLength(1));
    expect(deduped.single.feeParamId, 2);
    // Amounts merged so the printed total still equals SubTotal.
    expect(deduped.single.amount, 4000);
  });

  // ---------------------------------------------------------------------------
  // 3. Batch Arrears chip
  // ---------------------------------------------------------------------------
  testWidgets(
    'Batch Arrears chip counts Ready + Generated rows with arrears > 0',
    (tester) async {
      final filtersNotifier =
          VoucherGenFiltersNotifier(
              initialSessionYr: '2026-27',
              sessionResolved: true,
            )
            ..setMode('batch')
            ..setBillingMonth('Oct-2026', explicit: true);

      var currentRows = const <VoucherPreviewRow>[
        VoucherPreviewRow(
          stuRegId: 4410,
          studentName: 'Zain',
          subtotal: 3000,
          arrears: 500,
          discount: 0,
          netPayable: 3500,
          status: VoucherPreviewStatus.ready,
          voucherId: '2610-4410',
        ),
        VoucherPreviewRow(
          stuRegId: 4411,
          studentName: 'Ali',
          subtotal: 3000,
          arrears: 870,
          discount: 0,
          netPayable: 3870,
          status: VoucherPreviewStatus.alreadyGenerated,
          voucherId: '2610-4411',
        ),
        VoucherPreviewRow(
          stuRegId: 4412,
          studentName: 'Sara',
          subtotal: 3000,
          arrears: 2450,
          discount: 0,
          netPayable: 5450,
          status: VoucherPreviewStatus.alreadyGenerated,
          voucherId: '2610-4412',
        ),
        VoucherPreviewRow(
          stuRegId: 4413,
          studentName: 'Hina',
          subtotal: 3000,
          arrears: 0,
          discount: 0,
          netPayable: 3000,
          status: VoucherPreviewStatus.ready,
          voucherId: '2610-4413',
        ),
      ];

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1366, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clockProvider.overrideWithValue(() => DateTime(2026, 10, 1)),
            availableSessionsProvider.overrideWith((ref) async => ['2026-27']),
            shellMetadataProvider.overrideWith(
              (ref) async => const ShellMetadata(
                branchName: 'Test Branch',
                branchAddress: 'Test Address',
                sessionYear: '2026-27',
                studentCount: 4,
                classCount: 1,
                staffCount: 1,
                pendingVouchers: 0,
              ),
            ),
            classesProvider.overrideWith(
              (ref) async => [
                const SchoolClass(classId: 13, cName: 'Class 10'),
              ],
            ),
            sectionsProvider.overrideWith((ref) async => const <ClassSec>[]),
            voucherBankListProvider.overrideWith(
              (ref) async => const <BankOption>[],
            ),
            voucherClassTariffsProvider.overrideWith(
              (ref, classId) async => const [],
            ),
            allFeeParametersProvider.overrideWith((ref) async => const []),
            singleVoucherFeeParametersProvider.overrideWith(
              (ref) async => const [],
            ),
            unenrolledActiveStudentsCountProvider.overrideWith(
              (ref) async => 0,
            ),
            voucherGenFiltersProvider.overrideWith((ref) => filtersNotifier),
            voucherGenPreviewProvider.overrideWith((ref) async => currentRows),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [AppSemanticColors.light]),
            home: const Scaffold(body: VoucherGenerationScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1 Ready (arrears > 0) + 2 Generated (arrears > 0) = 3 Arrears.
      expect(find.text('3 Arrears'), findsOneWidget);
      expect(find.text('2 Ready'), findsOneWidget);
      expect(find.text('2 Generated'), findsOneWidget);

      // Invalidating preview (as Regenerate does) refreshes the Arrears chip.
      currentRows = const <VoucherPreviewRow>[
        VoucherPreviewRow(
          stuRegId: 4410,
          studentName: 'Zain',
          subtotal: 3000,
          arrears: 500,
          discount: 0,
          netPayable: 3500,
          status: VoucherPreviewStatus.alreadyGenerated,
          voucherId: '2610-4410',
        ),
      ];
      final container = ProviderScope.containerOf(
        tester.element(find.byType(VoucherGenerationScreen)),
      );
      container.invalidate(voucherGenPreviewProvider);
      await tester.pumpAndSettle();
      expect(find.text('1 Arrears'), findsOneWidget);
      expect(find.text('0 Ready'), findsOneWidget);
      expect(find.text('1 Generated'), findsOneWidget);
    },
  );

  // ---------------------------------------------------------------------------
  // 4. Manual Arrears replaces auto
  // ---------------------------------------------------------------------------
  testWidgets(
    'Manual Arrears replaces auto: entering 1200 in vg_manual_arrears_input '
    'overrides auto-arrears (never sums), negative clamps to 0, blank clears, '
    'and generation persists a single head-4 row of 1200',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1366, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.runAsync(() async {
        await seedStudent(4687);
        // Prior unpaid voucher: auto-arrears for Dec-2026 is 2000 - 1000.
        await db.insert('VoucharMas', {
          'VoucherMasID': '2611-4687',
          'VDate': '2026-11-01',
          'Student_Class_StuRegID': 4687,
          'SubTotal': 2000,
          'ForMonth': 'Nov-2026',
          'ClassID': 13,
          'Discount': 1000,
          'DueDate': '2026-11-10',
          'IsPaid': 'N',
          'PaidAmt': 0,
          'SessionYr': '2026-2027',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 46871,
          'VoucharMasID': '2611-4687',
          'feeParameterID': 2,
          'Amount': 2000,
          'Discount': 1000,
        });
      });

      final filtersNotifier =
          VoucherGenFiltersNotifier(
              initialSessionYr: '2026-2027',
              sessionResolved: true,
            )
            ..setBillingMonth('December 2026', explicit: true)
            ..setMode('single')
            ..setIncludeArrears(true);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
            availableSessionsProvider.overrideWith(
              (ref) async => ['2026-2027'],
            ),
            shellMetadataProvider.overrideWith(
              (ref) async => const ShellMetadata(
                branchName: 'Test Branch',
                branchAddress: 'Test Address',
                sessionYear: '2026-2027',
                studentCount: 1,
                classCount: 1,
                staffCount: 1,
                pendingVouchers: 0,
              ),
            ),
            classesProvider.overrideWith(
              (ref) async => [
                const SchoolClass(classId: 13, cName: 'Class 10'),
              ],
            ),
            sectionsProvider.overrideWith((ref) async => const <ClassSec>[]),
            voucherBankListProvider.overrideWith(
              (ref) async => const <BankOption>[],
            ),
            voucherGenPreviewProvider.overrideWith(
              (ref) async => const [
                VoucherPreviewRow(
                  stuRegId: 4687,
                  studentName: 'Student 4687',
                  subtotal: 2000,
                  arrears: 1000,
                  discount: 0,
                  netPayable: 3000,
                  status: VoucherPreviewStatus.ready,
                  voucherId: '2612-4687',
                ),
              ],
            ),
            voucherClassTariffsProvider.overrideWith(
              (ref, classId) async => const [],
            ),
            allFeeParametersProvider.overrideWith((ref) async => const []),
            singleVoucherFeeParametersProvider.overrideWith(
              (ref) async => const [
                FeeParamOption(
                  feeParamId: 2,
                  description: 'Tuition Fee',
                  maxFee: 2000,
                ),
                FeeParamOption(
                  feeParamId: 16,
                  description: 'Annually Charges',
                  defaultFee: 1200,
                ),
              ],
            ),
            unenrolledActiveStudentsCountProvider.overrideWith(
              (ref) async => 0,
            ),
            voucherGenFiltersProvider.overrideWith((ref) => filtersNotifier),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [AppSemanticColors.light]),
            home: const Scaffold(body: VoucherGenerationScreen()),
          ),
        ),
      );

      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
            find.text('Student 4687').evaluate().isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      final manualField = find.byKey(const ValueKey('vg_manual_arrears_input'));
      expect(manualField, findsOneWidget);
      // Select Student 4687 in the workspace table (just like a user before
      // clicking Update Selected) so the live preview applies overrides.
      await tester.tap(find.text('Student 4687'));
      await tester.pumpAndSettle();
      // Before override: 2000 Tuition + 1000 auto arrears = Rs. 3,000.
      expect(find.text('Rs. 3,000'), findsWidgets);

      // 1. Entering 1200 REPLACES auto (never sums with the 1000 auto value).
      await tester.enterText(manualField, '1200');
      await tester.pumpAndSettle();
      expect(filtersNotifier.state.manualArrearsOverride, 1200);
      expect(find.text('Rs. 3,200'), findsWidgets);

      // Persist through the same Update Selected path the workspace uses.
      final container = ProviderScope.containerOf(tester.element(manualField));
      container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
        2,
      });
      BatchGenerationSummary? summary;
      var genDone = false;
      container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({4687})
          .then((s) {
            summary = s;
            genDone = true;
          });
      for (var i = 0; i < 60 && !genDone; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 35));
      }
      expect(genDone, isTrue);
      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      // Let any post-generation workspace reload finish cleanly.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      final arrRows = await tester.runAsync(() {
        return db.query(
          'VoucharDet',
          where: 'VoucharMasID = ? AND feeParameterID = 4',
          whereArgs: ['2612-4687'],
        );
      });
      expect(arrRows, isNotNull);
      expect(arrRows!, hasLength(1));
      // Manual 1200 replaces auto 1000 — NOT 2200.
      expect((arrRows.single['Amount'] as num).toInt(), 1200);
      final masRow = await tester.runAsync(() => voucherMas('2612-4687'));
      expect(masRow!['SubTotal'], 3200);

      // 2. Negative clamps to 0 at the filter boundary.
      filtersNotifier.setManualArrearsOverride(-500);
      expect(filtersNotifier.state.manualArrearsOverride, 0);

      // 3. Blank clears the override back to auto (null).
      await tester.enterText(manualField, '');
      await tester.pump(const Duration(milliseconds: 350));
      expect(filtersNotifier.state.manualArrearsOverride, isNull);
    },
  );

  // ---------------------------------------------------------------------------
  // 5. Containment sweep
  // ---------------------------------------------------------------------------
  testWidgets('Containment sweep: zero overflow at 360/390/414/1024/1366 with '
      'vg_manual_arrears_input mounted', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1366, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await seedStudent(4688);
    });

    final filtersNotifier =
        VoucherGenFiltersNotifier(
            initialSessionYr: '2026-2027',
            sessionResolved: true,
          )
          ..setMode('single')
          ..setBillingMonth('December 2026', explicit: true)
          ..setIncludeArrears(true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
          availableSessionsProvider.overrideWith((ref) async => ['2026-2027']),
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: 'Test Branch',
              branchAddress: 'Test Address',
              sessionYear: '2026-2027',
              studentCount: 1,
              classCount: 1,
              staffCount: 1,
              pendingVouchers: 0,
            ),
          ),
          classesProvider.overrideWith(
            (ref) async => [const SchoolClass(classId: 13, cName: 'Class 10')],
          ),
          sectionsProvider.overrideWith((ref) async => const <ClassSec>[]),
          voucherBankListProvider.overrideWith(
            (ref) async => const <BankOption>[],
          ),
          voucherGenPreviewProvider.overrideWith((ref) async => const []),
          voucherClassTariffsProvider.overrideWith(
            (ref, classId) async => const [],
          ),
          allFeeParametersProvider.overrideWith((ref) async => const []),
          singleVoucherFeeParametersProvider.overrideWith(
            (ref) async => const [],
          ),
          unenrolledActiveStudentsCountProvider.overrideWith((ref) async => 0),
          voucherGenFiltersProvider.overrideWith((ref) => filtersNotifier),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: const [AppSemanticColors.light]),
          home: const Scaffold(body: VoucherGenerationScreen()),
        ),
      ),
    );

    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
          find.text('Student 4688').evaluate().isNotEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    expect(
      find.byKey(const ValueKey('vg_manual_arrears_input')),
      findsOneWidget,
    );
    for (final w in const [360.0, 390.0, 414.0, 1024.0, 1366.0]) {
      tester.view.physicalSize = Size(w, 844);
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: 'Overflow detected at width $w',
      );
    }
    await tester.pump(const Duration(milliseconds: 350));
  });

  // ---------------------------------------------------------------------------
  // 6. #4685 chronological rollover credit (L-10b)
  // ---------------------------------------------------------------------------
  test('#4685 historical paid rollover does not eat future unpaid month', () async {
    await seedStudent(4685);

    // Historical paid rollovers from 2025: 2511-4685 (15,000 embedded arrears)
    // and 2512-4685 (12,200 embedded arrears) together carry 24,400 in settled
    // rollover credit that must NOT wipe out future unpaid 2611-4685.
    await db.insert('VoucharMas', {
      'VoucherMasID': '2511-4685',
      'VDate': '2025-11-01',
      'Student_Class_StuRegID': 4685,
      'SubTotal': 25100,
      'ForMonth': 'Nov-2025',
      'ClassID': 13,
      'Discount': 12900,
      'DueDate': '2025-11-10',
      'IsPaid': 'Y',
      'PaidAmt': 12200,
      'SessionYr': '2025-2026',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 468511,
      'VoucharMasID': '2511-4685',
      'feeParameterID': 2,
      'Amount': 10100,
      'Discount': 12900,
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 468512,
      'VoucharMasID': '2511-4685',
      'feeParameterID': 4,
      'Amount': 15000,
      'Discount': 0,
    });

    await db.insert('VoucharMas', {
      'VoucherMasID': '2512-4685',
      'VDate': '2025-12-01',
      'Student_Class_StuRegID': 4685,
      'SubTotal': 16200,
      'ForMonth': 'Dec-2025',
      'ClassID': 13,
      'Discount': 2400,
      'DueDate': '2025-12-10',
      'IsPaid': 'Y',
      'PaidAmt': 13800,
      'SessionYr': '2025-2026',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 468521,
      'VoucharMasID': '2512-4685',
      'feeParameterID': 2,
      'Amount': 4000,
      'Discount': 2400,
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 468522,
      'VoucharMasID': '2512-4685',
      'feeParameterID': 4,
      'Amount': 12200,
      'Discount': 0,
    });

    // Future unpaid voucher (IsPaid='O', baseNet = 4000 - 2400 = 1600).
    await db.insert('VoucharMas', {
      'VoucherMasID': '2611-4685',
      'VDate': '2026-11-01',
      'Student_Class_StuRegID': 4685,
      'SubTotal': 4000,
      'ForMonth': 'Nov-2026',
      'ClassID': 13,
      'Discount': 2400,
      'DueDate': '2026-11-10',
      'IsPaid': 'O',
      'PaidAmt': 0,
      'SessionYr': '2026-2027',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 468531,
      'VoucharMasID': '2611-4685',
      'feeParameterID': 2,
      'Amount': 4000,
      'Discount': 2400,
    });

    expect(
      await computeNonCompoundingArrears(
        db,
        stuRegId: 4685,
        beforeYyMm: '2612',
      ),
      1600,
    );

    // L-2 non-compounding preserved: a prior open voucher BEFORE a paid
    // rollover IS still settled to 0.
    await seedStudent(4695);
    await db.insert('VoucharMas', {
      'VoucherMasID': '2609-4695',
      'VDate': '2026-09-01',
      'Student_Class_StuRegID': 4695,
      'SubTotal': 1000,
      'ForMonth': 'Sep-2026',
      'ClassID': 13,
      'Discount': 0,
      'DueDate': '2026-09-10',
      'IsPaid': 'O',
      'PaidAmt': 0,
      'SessionYr': '2026-2027',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 469511,
      'VoucharMasID': '2609-4695',
      'feeParameterID': 2,
      'Amount': 1000,
      'Discount': 0,
    });
    await db.insert('VoucharMas', {
      'VoucherMasID': '2610-4695',
      'VDate': '2026-10-01',
      'Student_Class_StuRegID': 4695,
      'SubTotal': 2500,
      'ForMonth': 'Oct-2026',
      'ClassID': 13,
      'Discount': 0,
      'DueDate': '2026-10-10',
      'IsPaid': 'Y',
      'PaidAmt': 2500,
      'SessionYr': '2026-2027',
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 469521,
      'VoucharMasID': '2610-4695',
      'feeParameterID': 2,
      'Amount': 1500,
      'Discount': 0,
    });
    await db.insert('VoucharDet', {
      'VoucharDetID': 469522,
      'VoucharMasID': '2610-4695',
      'feeParameterID': 4,
      'Amount': 1000,
      'Discount': 0,
    });

    expect(
      await computeNonCompoundingArrears(
        db,
        stuRegId: 4695,
        beforeYyMm: '2611',
      ),
      0,
    );
  });
}
