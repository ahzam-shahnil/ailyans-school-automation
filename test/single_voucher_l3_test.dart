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
import 'package:school_automation/core/utils/date_parse.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-3 Commit 2 — Single Voucher DB, Canonical Params & Dedupe', () {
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
      // Student with concession + advance + prior unpaid September voucher.
      await db.insert('Stu_Reg', {
        'Stu_RegID': 9601,
        'NameFirst': 'Amina',
        'NameLast': 'Khan',
        'F_Name': 'Tariq Khan',
        'Discount': 200.0,
        'VMDiscount': 0.0,
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 9601,
        'ClassID': 13,
        'ClassSecID': 1,
        'ClassRollNo': 1,
        'SessionYr': '2026-27',
        'Present': 1,
        'VGen': 'N',
      });
      // Student advance credit: Rs. 500 available.
      await db.insert('StuAdv', {
        'StuAdvID': 1,
        'StuRegID': 9601,
        'AdvAmount': 500.0,
        'MOP': 'Cash',
        'Date': '2026-09-15',
        'DepositedBy': 'Parent',
      });
      // Prior unpaid Sep-2026 voucher: SubTotal = 1000.
      await db.insert('VoucharMas', {
        'VoucherMasID': '2609-9601',
        'VDate': '2026-09-01',
        'Student_Class_StuRegID': 9601,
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
        'VoucharMasID': '2609-9601',
        'feeParameterID': 2,
        'Amount': 1000.0,
        'Discount': 0.0,
      });

      // Legacy/imported Cls_Param_Fee tables can lack the composite PK,
      // allowing duplicate (ClassID, FeeParamID, FeeYr) rows.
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

      // Duplicate Tuition rows in Cls_Param_Fee (only head 2 configured!).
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
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 9999.0,
      });

      DatabaseService.instance.setDatabase(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    test(
      'singleVoucherFeeParametersProvider exposes all 10 canonical heads '
      'with Rs. 1,200 default on Annually Charges and dedupes tariffs',
      () async {
        final container = ProviderContainer(
          overrides: [
            voucherGenFiltersProvider.overrideWith(
              (ref) => VoucherGenFiltersNotifier(
                initialSessionYr: '2026-27',
                sessionResolved: true,
              )..setBillingMonth('Oct-2026'),
            ),
          ],
        );
        addTearDown(container.dispose);

        final singleParams = await container.read(
          singleVoucherFeeParametersProvider.future,
        );
        final ids = singleParams.map((e) => e.feeParamId).toSet();
        expect(ids, containsAll({1, 2, 3, 4, 5, 8, 9, 14, 16}));
        expect(ids.contains(12), isFalse);
        final annually = singleParams.firstWhere((e) => e.feeParamId == 16);
        expect(annually.defaultFee, 1200.0);
        expect(
          singleParams.firstWhere((e) => e.feeParamId == 4).isAutoFill,
          true,
        );
        expect(
          singleParams.firstWhere((e) => e.feeParamId == 8).isAutoFill,
          true,
        );
        expect(
          singleParams.firstWhere((e) => e.feeParamId == 14).isAutoFill,
          true,
        );

        // loadClassTariffMapForSession keeps first row (1500, NOT 9999).
        final tariffs = await loadClassTariffMapForSession(
          sessionYr: '2026-27',
        );
        expect(tariffs[13]?[2], 1500.0);
      },
    );

    test('Single generation with Annually Charges (16) default + flexible dates '
        'persists normalized ForMonth, VDate, DueDate, deduped VoucharDet & StuAdv', () async {
      final parsedStart = parseFlexibleDate('11/05/2026');
      final parsedDue = parseFlexibleDate('11/20/2026');
      expect(parsedStart, DateTime(2026, 11, 5));
      expect(parsedDue, DateTime(2026, 11, 20));

      final container = ProviderContainer(
        overrides: [
          voucherGenFiltersProvider.overrideWith(
            (ref) =>
                VoucherGenFiltersNotifier(
                    initialSessionYr: '2026-27',
                    sessionResolved: true,
                  )
                  ..setBillingMonth('November 2026', explicit: true)
                  ..setIssueDate(parsedStart!)
                  ..setDueDate(parsedDue!),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Select Tuition Fee (2) + Annually Charges (16, no Cls_Param_Fee row!).
      container.read(globalSelectedFeeParamIdsProvider.notifier).replaceAll({
        2,
        16,
      });

      final rowsOct = await searchStudentsForSingleVoucher(
        sessionYr: '2026-27',
        billingMonth: 'Nov-2026',
      );
      expect(rowsOct, hasLength(1));
      expect(rowsOct.single.arrears, 1000.0);
      expect(rowsOct.single.availableAdvance, 500.0);
      expect(rowsOct.single.hasVoucherThisMonth, isFalse);

      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateForSelectedStudents({9601});
      expect(summary, isNotNull);
      expect(summary!.generatedCount, 1);

      final mas = (await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['2611-9601'],
      )).single;
      expect(mas['ForMonth'], 'Nov-2026');
      expect(mas['VDate'], '2026-11-05');
      expect(mas['DueDate'], '2026-11-20');
      // 1500 (deduped Tuition) + 1200 (default Annually Charges) + 1000 (Arrears) = 3700
      expect((mas['SubTotal'] as num).toInt(), 3700);

      final det = await db.query(
        'VoucharDet',
        where: 'VoucharMasID = ?',
        whereArgs: ['2611-9601'],
        orderBy: 'feeParameterID ASC',
      );
      expect(det.map((d) => d['feeParameterID']).toList(), [2, 4, 16]);
      expect((det[0]['Amount'] as num).toInt(), 1500);
      expect((det[1]['Amount'] as num).toInt(), 1000);
      expect((det[2]['Amount'] as num).toInt(), 1200);

      // Switching search back to Sep-2026 sees duplicate; Oct-2026 is Ready.
      final rowsSep = await searchStudentsForSingleVoucher(
        sessionYr: '2026-27',
        billingMonth: 'Sep-2026',
      );
      expect(rowsSep.single.hasVoucherThisMonth, isTrue);
      final rowsOctAfter = await searchStudentsForSingleVoucher(
        sessionYr: '2026-27',
        billingMonth: 'Oct-2026',
      );
      expect(rowsOctAfter.single.hasVoucherThisMonth, isFalse);
    });
  });

  group('Phase L-3 Commit 2 — Single Workspace Widget UI & Containment', () {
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
      await db.insert('Stu_Reg', {
        'Stu_RegID': 9602,
        'NameFirst': 'Bilal',
        'NameLast': 'Raza',
        'F_Name': 'Raza Ali',
        'Discount': 0.0,
        'VMDiscount': 0.0,
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 9602,
        'ClassID': 13,
        'ClassSecID': 1,
        'ClassRollNo': 1,
        'SessionYr': '2026-27',
        'Present': 1,
        'VGen': 'N',
      });
      await db.insert('Cls_Param_Fee', {
        'Cls_Param_Fee_ID': 1,
        'ClassID': 13,
        'FeeParamID': 2,
        'FeeYr': '2026-27',
        'Fee': 1500.0,
      });
      // Existing Oct-2026 voucher so changing Month to Nov-2026 flips status!
      await db.insert('VoucharMas', {
        'VoucherMasID': '2610-9602',
        'VDate': '2026-10-01',
        'Student_Class_StuRegID': 9602,
        'SubTotal': 1500.0,
        'ForMonth': 'Oct-2026',
        'ClassID': 13,
        'Discount': 0.0,
        'DueDate': '2026-10-10',
        'IsPaid': 'N',
        'PaidAmt': 0.0,
        'SessionYr': '2026-27',
      });
      await db.insert('StuAdv', {
        'StuAdvID': 1,
        'StuRegID': 9602,
        'AdvAmount': 400.0,
        'MOP': 'Cash',
        'Date': '2026-10-01',
      });
      DatabaseService.instance.setDatabase(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    Future<void> waitForAsyncLoad(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
            find.text('Bilal Raza').evaluate().isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
    }

    Future<VoucherGenFiltersNotifier> pumpSingleWorkspace(
      WidgetTester tester,
      Size size,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final filtersNotifier =
          VoucherGenFiltersNotifier(
              initialSessionYr: '2026-27',
              sessionResolved: true,
            )
            ..setBillingMonth('Oct-2026', explicit: true)
            ..setMode('single');

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            clockProvider.overrideWithValue(() => DateTime(2026, 10, 1)),
            availableSessionsProvider.overrideWith((ref) async => ['2026-27']),
            shellMetadataProvider.overrideWith(
              (ref) async => const ShellMetadata(
                branchName: 'Test Branch',
                branchAddress: 'Test Address',
                sessionYear: '2026-27',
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
            voucherGenPreviewProvider.overrideWith((ref) async => const []),
            voucherClassTariffsProvider.overrideWith(
              (ref, classId) async => const [],
            ),
            allFeeParametersProvider.overrideWith((ref) async => const []),
            voucherGenFiltersProvider.overrideWith((ref) => filtersNotifier),
          ],
          child: const MaterialApp(
            home: Scaffold(body: VoucherGenerationScreen()),
          ),
        ),
      );
      await waitForAsyncLoad(tester);
      return filtersNotifier;
    }

    testWidgets(
      'Single workspace renders 10 params, edits Month/Start/End dates, updates advance+net & reloads status',
      (tester) async {
        final notifier = await pumpSingleWorkspace(
          tester,
          const Size(1366, 900),
        );

        expect(find.byKey(const Key('single_voucher_dialog')), findsOneWidget);
        expect(find.text('Update'), findsOneWidget);

        // Canonical parameters (10) rendered including unconfigured ones.
        final headsList = find.byKey(
          const Key('single_voucher_fee_heads_list'),
        );
        expect(
          find.descendant(of: headsList, matching: find.text('Admission Fee')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: headsList,
            matching: find.text('Annually Charges'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: headsList, matching: find.text('Adjustment')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('final_adjustment_discount_field')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: headsList, matching: find.text('SLC.Fee/')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: headsList,
            matching: find.text('Default Rs. 1,200'),
          ),
          findsOneWidget,
        );

        // Toggle Annually Charges (16): Net goes from 1500-400=1100 to 2700-400=2300.
        expect(find.text('Rs. 1,100'), findsOneWidget);
        await tester.ensureVisible(
          find.descendant(
            of: headsList,
            matching: find.text('Annually Charges'),
          ),
        );
        await tester.tap(
          find.descendant(
            of: headsList,
            matching: find.text('Annually Charges'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Rs. 2,300'), findsOneWidget);

        // Edit Month dropdown to Nov-2026 -> triggers reload -> Ready!
        final monthDropdown = find.byKey(
          const Key('single_voucher_month_dropdown'),
        );
        await tester.ensureVisible(monthDropdown);
        await tester.pumpAndSettle();
        await tester.tap(monthDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Nov-2026').last);
        await tester.pump();
        await waitForAsyncLoad(tester);
        expect(notifier.state.billingMonth, 'Nov-2026');
        expect(find.text('New'), findsOneWidget);

        // Edit Start & End dates using MM/DD/YYYY (parseFlexibleDate).
        await tester.enterText(
          find.byKey(const Key('single_voucher_start_date_field')),
          '11/05/2026',
        );
        await tester.enterText(
          find.byKey(const Key('single_voucher_end_date_field')),
          '11/20/2026',
        );
        await tester.pumpAndSettle();
        expect(notifier.state.issueDate, DateTime(2026, 11, 5));
        expect(notifier.state.dueDate, DateTime(2026, 11, 20));
      },
    );

    testWidgets(
      'Single workspace zero RenderFlex overflow across 360/390/414/1024/1366',
      (tester) async {
        for (final size in const [
          Size(1366, 900),
          Size(1024, 768),
          Size(414, 896),
          Size(390, 844),
          Size(360, 800),
        ]) {
          await pumpSingleWorkspace(tester, size);
          expect(
            tester.takeException(),
            isNull,
            reason: 'Zero overflow expected in Single mode at $size',
          );
        }
      },
    );
  });
}
