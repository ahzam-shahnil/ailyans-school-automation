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
import 'package:school_automation/core/theme/app_theme_tokens.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-2 Commit 2 — non-compounding arrears + paid/partial snapshot lock +
/// responsive Recalculate Arrears containment.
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
    await db.delete('VoucharDet');
    await db.delete('VoucharMas');

    await db.rawInsert(
      'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
      "VALUES (9301, 'Arrears', 'Unpaid', 'Parent', 0, 0, 0)",
    );
    await db.rawInsert(
      'INSERT INTO Student_Class '
      '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
      "VALUES (9301, 13, 25, 1, '2026-27', 1, 'N')",
    );
    await db.rawInsert(
      'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
      "VALUES (9302, 'Arrears', 'Partial', 'Parent', 0, 0, 0)",
    );
    await db.rawInsert(
      'INSERT INTO Student_Class '
      '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
      "VALUES (9302, 13, 25, 2, '2026-27', 1, 'N')",
    );
    await db.rawInsert(
      'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, Discount, VMDiscount, FullDiscount) '
      "VALUES (9303, 'Arrears', 'Paid', 'Parent', 0, 0, 0)",
    );
    await db.rawInsert(
      'INSERT INTO Student_Class '
      '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
      "VALUES (9303, 13, 25, 3, '2026-27', 1, 'N')",
    );

    await db.delete(
      'Cls_Param_Fee',
      where: 'ClassID = ? AND FeeYr = ?',
      whereArgs: [13, '2026-27'],
    );
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 301,
      'ClassID': 13,
      'FeeParamID': 2,
      'FeeYr': '2026-27',
      'Fee': 1500.0,
    });
    await db.insert('Cls_Param_Fee', {
      'Cls_Param_Fee_ID': 302,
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

  group('Non-compounding arrears & accounting lock', () {
    test('retroactive Oct after Nov recalculates unpaid Nov once (Dec = 3600, NOT 5400) '
        'and permanently locks paid/partial vouchers', () async {
      final container = ProviderContainer(
        overrides: [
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

      // 1. Generate November 2026 first (0 prior arrears -> 1800 each).
      await container.read(voucherGenPreviewProvider.future);
      final novSummary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();
      expect(novSummary?.generatedCount, 3);

      // Lock 9302 as partially paid (PaidAmt = 500) and 9303 as fully paid.
      await db.rawUpdate(
        "UPDATE VoucharMas SET PaidAmt = 500, IsPaid = 'N' WHERE VoucherMasID = '2611-9302'",
      );
      await db.rawUpdate(
        "UPDATE VoucharMas SET PaidAmt = 1800, IsPaid = 'Y' WHERE VoucherMasID = '2611-9303'",
      );

      // 2. Retroactively generate October 2026 (1800 unpaid each).
      container
          .read(voucherGenFiltersProvider.notifier)
          .setBillingMonth('October 2026');
      container.read(voucherGenExecutionProvider.notifier).clearSummary();
      await container.read(voucherGenPreviewProvider.future);
      final octSummary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();
      expect(octSummary?.generatedCount, 3);

      // 3. Recalculate Arrears on November 2026: only unpaid 9301 updates;
      //    9302 (partial) and 9303 (paid) stay locked.
      container
          .read(voucherGenFiltersProvider.notifier)
          .setBillingMonth('November 2026');
      container.read(voucherGenExecutionProvider.notifier).clearSummary();

      final recalc = await container
          .read(voucherGenExecutionProvider.notifier)
          .recalculateUnpaidCohortArrears();
      expect(recalc, isNotNull);
      expect(recalc!.updatedCount, 1);
      expect(recalc.lockedCount, 2);

      final novUnpaid = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2611-9301'],
      )).single;
      expect((novUnpaid['SubTotal'] as num).toInt(), 3600);
      final novUnpaidArr = await db.query(
        'VoucharDet',
        where: 'VoucharMasID = ? AND feeParameterID = 4',
        whereArgs: ['2611-9301'],
      );
      expect(novUnpaidArr, hasLength(1));
      expect((novUnpaidArr.single['Amount'] as num).toInt(), 1800);

      final oct9301 = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2610-9301'],
      )).single;
      expect(oct9301['IsPaid'], 'O');

      // Paid & partial November rows stayed untouched.
      final novPartial = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2611-9302'],
      )).single;
      expect((novPartial['SubTotal'] as num).toInt(), 1800);
      expect((novPartial['PaidAmt'] as num).toInt(), 500);

      final novPaid = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2611-9303'],
      )).single;
      expect((novPaid['SubTotal'] as num).toInt(), 1800);
      expect(novPaid['IsPaid'], 'Y');

      // 4. Generate December 2026: 9301 arrears MUST be 3600 (Oct 1800 + Nov
      //    1800 counted once each, NOT 5400); 9302 arrears = 1800 + (1800 - 500) = 3100;
      //    9303 arrears = Oct 1800 (Nov 1800 was paid).
      container
          .read(voucherGenFiltersProvider.notifier)
          .setBillingMonth('December 2026');
      container.read(voucherGenExecutionProvider.notifier).clearSummary();
      final decPreview = await container.read(voucherGenPreviewProvider.future);
      expect(decPreview.singleWhere((r) => r.stuRegId == 9301).arrears, 3600);
      expect(decPreview.singleWhere((r) => r.stuRegId == 9302).arrears, 3100);
      expect(decPreview.singleWhere((r) => r.stuRegId == 9303).arrears, 1800);

      await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers();
      final decDet9301 = (await db.query(
        'VoucharDet',
        where: 'VoucharMasID = ? AND feeParameterID = 4',
        whereArgs: ['2612-9301'],
      )).single;
      expect((decDet9301['Amount'] as num).toInt(), 3600);
    });

    test('settled voucher with embedded arrears clears prior IsPaid=O rollover '
        'for both reconciled and legacy PaidAmt=0 rows', () async {
      await db.insert('VoucharMas', {
        'VoucherMasID': '2610-9301',
        'VDate': '2026-10-01',
        'Student_Class_StuRegID': 9301,
        'SubTotal': 1800,
        'ForMonth': 'Oct-2026',
        'ClassID': 13,
        'Discount': 0,
        'DueDate': '2026-10-10',
        'IsPaid': 'O',
        'PaidAmt': 0,
        'SessionYr': '2026-27',
      });
      // Nov settled (IsPaid = 'Y', legacy PaidAmt = 0) carrying 1800 arrears.
      await db.insert('VoucharMas', {
        'VoucherMasID': '2611-9301',
        'VDate': '2026-11-01',
        'Student_Class_StuRegID': 9301,
        'SubTotal': 3600,
        'ForMonth': 'Nov-2026',
        'ClassID': 13,
        'Discount': 0,
        'DueDate': '2026-11-10',
        'IsPaid': 'Y',
        'PaidAmt': 0,
        'SessionYr': '2026-27',
      });
      await db.insert('VoucharDet', {
        'VoucharDetID': 1,
        'VoucharMasID': '2611-9301',
        'feeParameterID': 2,
        'Amount': 1800,
        'Discount': 0,
      });
      await db.insert('VoucharDet', {
        'VoucharDetID': 2,
        'VoucharMasID': '2611-9301',
        'feeParameterID': 4,
        'Amount': 1800,
        'Discount': 0,
      });

      final decArrears = await computeNonCompoundingArrears(
        db,
        stuRegId: 9301,
        beforeYyMm: '2612',
      );
      expect(decArrears, 0);
    });
  });

  group('Recalculate Arrears UI containment across viewports', () {
    for (final width in const [360.0, 390.0, 414.0, 1366.0]) {
      testWidgets('renders cleanly with zero overflow at width $width', (
        tester,
      ) async {
        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details);
        };
        addTearDown(() => FlutterError.onError = prevOnError);

        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              clockProvider.overrideWithValue(() => DateTime(2026, 11, 1)),
              availableSessionsProvider.overrideWith(
                (ref) async => ['2026-27'],
              ),
              shellMetadataProvider.overrideWith(
                (ref) async => const ShellMetadata(
                  branchName: 'Main',
                  branchAddress: 'Test Street',
                  sessionYear: '2026-27',
                  studentCount: 3,
                  classCount: 1,
                  staffCount: 1,
                  pendingVouchers: 1,
                ),
              ),
              classesProvider.overrideWith(
                (ref) async => [
                  const SchoolClass(classId: 13, cName: 'Class 10'),
                ],
              ),
              sectionsProvider.overrideWith(
                (ref) async => [
                  const ClassSec(classSecId: 25, classId: 13, secName: 'A'),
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
              voucherClassTariffsProvider(13).overrideWith(
                (ref) async => [
                  const FeeHeadSummary(
                    feeParamId: 2,
                    description: 'Tuition Fee',
                    fee: 1500.0,
                  ),
                ],
              ),
              allFeeParametersProvider.overrideWith(
                (ref) async => [
                  const FeeParamOption(
                    feeParamId: 2,
                    description: 'Tuition Fee',
                    maxFee: 1500.0,
                  ),
                ],
              ),
              voucherGenPreviewProvider.overrideWith(
                (ref) async => [
                  const VoucherPreviewRow(
                    stuRegId: 9301,
                    studentName: 'Arrears Unpaid',
                    subtotal: 1800,
                    arrears: 0,
                    discount: 0,
                    netPayable: 1800,
                    status: VoucherPreviewStatus.alreadyGenerated,
                    voucherId: '2611-9301',
                  ),
                ],
              ),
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
            child: MaterialApp(
              theme: appTheme,
              home: const Scaffold(body: VoucherGenerationScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 300));

        expect(find.text('Recalculate Arrears'), findsOneWidget);
        expect(errors, isEmpty);
      });
    }
  });
}
