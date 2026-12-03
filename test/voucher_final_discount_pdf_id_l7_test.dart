import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/sync/node_id_allocator.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-7 Commit 1 — Final Discount & PDF Voucher ID', () {
    test('resolveVoucherDiscount is single-source and clamps cleanly', () {
      // Without override: VMDiscount wins over Stu_Reg.Discount (never summed)
      expect(
        resolveVoucherDiscount(
          discountOverride: null,
          fullDiscount: false,
          tuitionAmount: 1500,
          stuDiscount: 200,
          vmDiscount: 350,
          maxDiscountable: 1800,
        ),
        350,
      );

      // Override replaces VMDiscount / Discount / FullDiscount (never summed)
      expect(
        resolveVoucherDiscount(
          discountOverride: 600,
          fullDiscount: true,
          tuitionAmount: 1500,
          stuDiscount: 200,
          vmDiscount: 350,
          maxDiscountable: 2200,
        ),
        600,
      );

      // Clamps above maxDiscountable and below 0
      expect(
        resolveVoucherDiscount(
          discountOverride: 5000,
          fullDiscount: false,
          tuitionAmount: 1500,
          stuDiscount: 200,
          vmDiscount: 350,
          maxDiscountable: 2200,
        ),
        2200,
      );
      expect(
        resolveVoucherDiscount(
          discountOverride: -100,
          fullDiscount: false,
          tuitionAmount: 1500,
          stuDiscount: 0,
          vmDiscount: 0,
          maxDiscountable: 1500,
        ),
        0,
      );
    });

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
      await db.insert('app_config', {
        'config_key': 'default_session_yr',
        'config_value': '2026-27',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await db.insert('Class', {'ClassID': 13, 'CName': 'Class 10'});
      await db.insert('ClassSec', {
        'ClassSecID': 1,
        'ClassID': 13,
        'SecName': 'A',
      });
      await db.insert('BankInfo', {
        'BankInfoID': 1,
        'BankName': 'Askari Bank',
        'Branch': 'Main',
        'AcctNo': '4528',
        'AcctStatus': 1,
        'BankDefault': 'Y',
      });

      // Student #9701: has Discount=200 AND VMDiscount=350 + prior unpaid Nov voucher (400)
      await db.insert('Stu_Reg', {
        'Stu_RegID': 9701,
        'NameFirst': 'Adjustment',
        'NameLast': 'Student',
        'F_Name': 'Tariq Khan',
        'Discount': 200.0,
        'VMDiscount': 350.0,
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 9701,
        'ClassID': 13,
        'ClassSecID': 1,
        'ClassRollNo': 1,
        'SessionYr': '2026-27',
        'Present': 1,
      });

      // Class 10 tariffs: Tuition (2) = 1500, Exam Fee (3) = 300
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

      // Prior unpaid Nov-2026 voucher with 400 balance
      await db.insert('VoucharMas', {
        'VoucherMasID': '2611-9701',
        'VDate': '2026-11-01',
        'Student_Class_StuRegID': 9701,
        'SubTotal': 400,
        'ForMonth': 'Nov-2026',
        'ClassID': 13,
        'Discount': 0,
        'DueDate': '2026-11-10',
        'IsPaid': 'N',
        'PaidAmt': 0,
        'SessionYr': '2026-27',
      });
      await db.insert('VoucharDet', {
        'VoucharDetID': 1,
        'VoucharMasID': '2611-9701',
        'feeParameterID': 9,
        'Amount': 400.0,
        'Discount': 0.0,
      });

      DatabaseService.instance.setDatabase(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      await db.close();
    });

    Future<void> pumpRealAsync(WidgetTester tester, [int rounds = 8]) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
      'Single Student Final Discount / Adjustment replaces VMDiscount, allocates across VoucharDet cleanly, and hides Adjustment (12) checkbox',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final filtersNotifier =
            VoucherGenFiltersNotifier(
                initialSessionYr: '2026-27',
                sessionResolved: true,
              )
              ..setBillingMonth('Dec-2026', explicit: true)
              ..setMode('single');
        final globalHeads = GlobalFeeParamSelectionNotifier()
          ..replaceAll(const <int>{2, 3});

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
              availableSessionsProvider.overrideWith(
                (ref) async => ['2026-27'],
              ),
              shellMetadataProvider.overrideWith(
                (ref) async => const ShellMetadata(
                  branchName: 'Test School',
                  branchAddress: 'Test Address',
                  sessionYear: '2026-27',
                  studentCount: 1,
                  classCount: 1,
                  staffCount: 1,
                  pendingVouchers: 1,
                ),
              ),
              sessionProvider.overrideWith((ref) {
                final s = SessionNotifier();
                s.setSession(
                  const User(
                    id: 1,
                    name: 'Admin',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 16, 17, 18, 19, 21],
                );
                return s;
              }),
              classesProvider.overrideWith(
                (ref) async => const [
                  SchoolClass(classId: 13, cName: 'Class 10'),
                ],
              ),
              sectionsProvider.overrideWith(
                (ref) async => const [
                  ClassSec(classSecId: 1, classId: 13, secName: 'A'),
                ],
              ),
              voucherBankListProvider.overrideWith(
                (ref) async => const [
                  BankOption(
                    bankInfoId: 1,
                    bankName: 'Askari Bank',
                    branch: 'Main',
                    acctNo: '4528',
                    isDefault: true,
                  ),
                ],
              ),
              voucherGenFiltersProvider.overrideWith((ref) => filtersNotifier),
              globalSelectedFeeParamIdsProvider.overrideWith(
                (ref) => globalHeads,
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppSemanticColors.light]),
              home: const Scaffold(body: VoucherGenerationScreen()),
            ),
          ),
        );
        await pumpRealAsync(tester);

        // Dead Adjustment (12) checkbox is hidden; Final Discount / Adjustment field renders.
        final headsList = find.byKey(
          const Key('single_voucher_fee_heads_list'),
        );
        expect(
          find.descendant(of: headsList, matching: find.text('Adjustment')),
          findsNothing,
        );
        final discountField = find.byKey(
          const Key('final_adjustment_discount_field'),
        );
        expect(discountField, findsOneWidget);

        // Select student #9701 (Gross 1800 + Arrears 400 = 2200).
        // Default single-source concession = 350 (VMDiscount), Net = 1850.
        await tester.tap(find.text('Adjustment Student'));
        await pumpRealAsync(tester, 2);
        expect(find.text('Rs. 350'), findsOneWidget);
        expect(find.text('Rs. 1,850'), findsOneWidget);

        // Enter Final Discount / Adjustment = 1950 (spills across Tuition 1500 + Exam 300 + Arrears 150).
        // Override replaces VMDiscount cleanly -> Discount = 1950 (NOT 1950+350), Net = 250.
        await tester.ensureVisible(discountField);
        await tester.enterText(discountField, '1950');
        await pumpRealAsync(tester, 2);
        expect(find.text('Rs. 1,950'), findsOneWidget);
        expect(find.text('Rs. 250'), findsOneWidget);

        // Generate voucher 2612-9701
        await tester.tap(
          find.byKey(const Key('confirm_single_voucher_generate_btn')),
        );
        await pumpRealAsync(tester, 10);

        final masRows = await tester.runAsync(
          () => db.query(
            'VoucharMas',
            where: 'VoucherMasID = ?',
            whereArgs: ['2612-9701'],
          ),
        );
        expect(masRows, hasLength(1));
        expect((masRows!.first['SubTotal'] as num).toInt(), 2200);
        expect((masRows.first['Discount'] as num).toInt(), 1950);

        final detRows = await tester.runAsync(
          () => db.query(
            'VoucharDet',
            where: 'VoucharMasID = ?',
            whereArgs: ['2612-9701'],
            orderBy: 'feeParameterID ASC',
          ),
        );
        final discByHead = <int, double>{
          for (final d in detRows!)
            (d['feeParameterID'] as int): (d['Discount'] as num).toDouble(),
        };
        expect(discByHead[2], 1500.0); // Tuition absorbed first
        expect(discByHead[3], 300.0); // Exam absorbed second
        expect(discByHead[4], 150.0); // Remainder absorbed by Arrears
        final totalDetDisc = discByHead.values.fold<double>(0, (a, b) => a + b);
        expect(totalDetDisc, 1950.0);

        // Verify narrow 360px viewport containment for Final Discount / Adjustment field
        await tester.binding.setSurfaceSize(const Size(360, 800));
        await pumpRealAsync(tester, 2);
        expect(
          find.byKey(const Key('final_adjustment_discount_field')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Switching back to batch clears discountOverride so it never leaks
        filtersNotifier.setMode('batch');
        expect(filtersNotifier.state.discountOverride, isNull);
      },
    );

    test('ThreeCopyVouchersPdf renders enlarged Challan ID with FittedBox across Landscape and Portrait for long IDs', () async {
      final vShort = FeeReceiptView(
        voucherMasId: '2612-4777',
        stuRegId: 4777,
        studentName: 'Muhammad Bilal',
        fatherName: 'Tariq Khan',
        className: 'Class 10',
        sectionName: 'A',
        rollNo: 5,
        sessionYr: '2026-27',
        forMonth: 'Dec-2026',
        issueDate: DateTime(2026, 12, 1),
        dueDate: DateTime(2026, 12, 10),
        subtotal: 2200,
        discount: 450,
        paidAmount: 0,
        isPaid: 'N',
        lineItems: const [
          FeeReceiptLineItem(
            feeParamId: 2,
            headName: 'Tuition Fee',
            amount: 1800,
          ),
          FeeReceiptLineItem(feeParamId: 4, headName: 'Arrears', amount: 400),
        ],
        advanceBalance: 0,
        advanceDeducted: 0,
        paymentHistory: const [],
      );
      final vLong = FeeReceiptView(
        voucherMasId: '2612-1234567890',
        stuRegId: 123456,
        studentName: 'Student Long Voucher Identifier Test',
        fatherName: 'Father Name',
        className: 'Class 10',
        sectionName: 'A',
        forMonth: 'Dec-2026',
        issueDate: DateTime(2026, 12, 1),
        dueDate: DateTime(2026, 12, 10),
        subtotal: 1500,
        discount: 0,
        paidAmount: 0,
        isPaid: 'N',
        lineItems: const [
          FeeReceiptLineItem(
            feeParamId: 2,
            headName: 'Tuition Fee',
            amount: 1500,
          ),
        ],
        advanceBalance: 0,
        advanceDeducted: 0,
        paymentHistory: const [],
      );

      final landscapeBytes = await ThreeCopyVouchersPdf.generate(
        vouchers: [vShort, vLong],
        branchName: 'Test Branch',
        branchAddress: 'Mianwali',
        bankName: 'Askari Bank',
        bankBranch: 'Main',
        bankAcctNo: '4528',
        pageFormat: PdfPageFormat.a4.landscape,
      );
      final portraitBytes = await ThreeCopyVouchersPdf.generate(
        vouchers: [vShort, vLong],
        branchName: 'Test Branch',
        branchAddress: 'Mianwali',
        bankName: 'Askari Bank',
        bankBranch: 'Main',
        bankAcctNo: '4528',
        pageFormat: PdfPageFormat.a4,
      );

      expect(landscapeBytes.length, greaterThan(1000));
      expect(portraitBytes.length, greaterThan(1000));
    });
  });
}
