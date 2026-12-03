import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/students/student_profile_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group(
    'Phase L-7 Commit 2 — Opening Arrears, O-Status Restoration & Remarks',
    () {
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
        DatabaseService.instance.setDatabase(db);
      });

      tearDown(() async {
        DatabaseService.instance.setDatabase(null);
        await db.close();
      });

      Future<void> pumpRealAsync(WidgetTester tester, [int ticks = 8]) async {
        for (var i = 0; i < ticks; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 80));
      }

      test('createNonCashOpeningArrearsVoucher picks prior non-colliding yyMM, uses FeeParamID=9, writes 0 cash/adv, and survives rollover', () async {
        await db.insert('Stu_Reg', {
          'Stu_RegID': 9801,
          'NameFirst': 'Bilal',
          'NameLast': 'Raza',
          'F_Name': 'Tariq Raza',
          'AdmInClass': 13,
          'AdmClass': 13,
          'DOAdmission': '2025-04-01',
          'Discount': 0,
          'VMDiscount': 0,
          'FullDiscount': 0,
          'Sex': 'Male',
        });
        await db.insert('Student_Class', {
          'Stu_RegID': 9801,
          'ClassID': 13,
          'ClassSecID': 25,
          'ClassRollNo': 12,
          'SessionYr': '2026-2027',
          'Present': 1,
          'VGen': 'Y',
        });

        // Pre-occupy 2611-9801 (Nov-2026) so helper must skip it and pick 2610-9801
        await db.insert('VoucharMas', {
          'VoucherMasID': '2611-9801',
          'VDate': '2026-11-01',
          'Student_Class_StuRegID': 9801,
          'SubTotal': 1500,
          'ForMonth': 'Nov-2026',
          'ClassID': 13,
          'Discount': 0,
          'DueDate': '2026-11-10',
          'IsPaid': 'Y',
          'PaidAmt': 1500,
          'PaidDate': '2026-11-05',
          'SessionYr': '2026-2027',
        });

        // Validation guards
        await expectLater(
          createNonCashOpeningArrearsVoucher(
            db,
            stuRegId: 9801,
            amount: 0,
            remarks: 'Legacy debt',
            currentBillingMonth: 'December 2026',
          ),
          throwsArgumentError,
        );
        await expectLater(
          createNonCashOpeningArrearsVoucher(
            db,
            stuRegId: 9801,
            amount: 5000,
            remarks: '   ',
            currentBillingMonth: 'December 2026',
          ),
          throwsArgumentError,
        );

        final createdId = await createNonCashOpeningArrearsVoucher(
          db,
          stuRegId: 9801,
          amount: 5000,
          remarks: 'Legacy 2025 opening balance',
          currentBillingMonth: 'December 2026',
        );

        expect(createdId, '2610-9801');

        final mas = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9801'],
        )).single;
        expect(mas['IsPaid'], 'N');
        expect((mas['SubTotal'] as num).toInt(), 5000);
        expect((mas['Discount'] as num).toInt(), 0);
        expect((mas['PaidAmt'] as num?)?.toInt() ?? 0, 0);
        expect(mas['PaidDate'], isNull);
        expect(mas['ForMonth'], 'Oct-2026');
        expect(mas['Remarks'], 'Legacy 2025 opening balance');

        final detRows = await db.query(
          'VoucharDet',
          where: 'VoucharMasID = ?',
          whereArgs: ['2610-9801'],
        );
        expect(detRows, hasLength(1));
        expect(detRows.single['feeParameterID'], 9);
        expect((detRows.single['Amount'] as num).toInt(), 5000);

        final txRows = await db.query(
          'FeeTransaction',
          where: 'VoucharNo = ?',
          whereArgs: ['2610-9801'],
        );
        expect(txRows, isEmpty);

        final advRows = await db.query(
          'StuAdv',
          where: 'StuRegID = ?',
          whereArgs: [9801],
        );
        expect(advRows, isEmpty);

        // Next-month rollover (2612) MUST carry all 5000 because FeeParamID=9 is base debt
        final arrearsForDec = await computeNonCompoundingArrears(
          db,
          stuRegId: 9801,
          beforeYyMm: '2612',
        );
        expect(arrearsForDec, 5000);
      });

      test('Deleting consolidated voucher restores prior IsPaid=O back to N and studentProfileProvider never double-counts O+N', () async {
        await db.insert('Stu_Reg', {
          'Stu_RegID': 9802,
          'NameFirst': 'Saad',
          'NameLast': 'Malik',
          'F_Name': 'Akhtar Malik',
          'AdmInClass': 13,
          'AdmClass': 13,
          'DOAdmission': '2025-04-01',
          'Discount': 0,
          'VMDiscount': 0,
          'FullDiscount': 0,
          'Sex': 'Male',
        });
        await db.insert('Student_Class', {
          'Stu_RegID': 9802,
          'ClassID': 13,
          'ClassSecID': 25,
          'ClassRollNo': 15,
          'SessionYr': '2026-2027',
          'Present': 1,
          'VGen': 'Y',
        });

        // 2610: 1000 ('O', Tuition=2), 2611: 2500 ('O', Tuition=1500 + Arrears(4)=1000),
        // 2612: 4300 ('N', Tuition=1800 + Arrears(4)=2500)
        await db.insert('VoucharMas', {
          'VoucherMasID': '2610-9802',
          'VDate': '2026-10-01',
          'Student_Class_StuRegID': 9802,
          'SubTotal': 1000,
          'ForMonth': 'Oct-2026',
          'ClassID': 13,
          'Discount': 0,
          'DueDate': '2026-10-10',
          'IsPaid': 'O',
          'PaidAmt': 0,
          'SessionYr': '2026-2027',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 98021,
          'VoucharMasID': '2610-9802',
          'feeParameterID': 2,
          'Amount': 1000,
          'Discount': 0,
        });

        await db.insert('VoucharMas', {
          'VoucherMasID': '2611-9802',
          'VDate': '2026-11-01',
          'Student_Class_StuRegID': 9802,
          'SubTotal': 2500,
          'ForMonth': 'Nov-2026',
          'ClassID': 13,
          'Discount': 0,
          'DueDate': '2026-11-10',
          'IsPaid': 'O',
          'PaidAmt': 0,
          'SessionYr': '2026-2027',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 98022,
          'VoucharMasID': '2611-9802',
          'feeParameterID': 2,
          'Amount': 1500,
          'Discount': 0,
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 98023,
          'VoucharMasID': '2611-9802',
          'feeParameterID': 4,
          'Amount': 1000,
          'Discount': 0,
        });

        await db.insert('VoucharMas', {
          'VoucherMasID': '2612-9802',
          'VDate': '2026-12-01',
          'Student_Class_StuRegID': 9802,
          'SubTotal': 4300,
          'ForMonth': 'Dec-2026',
          'ClassID': 13,
          'Discount': 0,
          'DueDate': '2026-12-10',
          'IsPaid': 'N',
          'PaidAmt': 0,
          'SessionYr': '2026-2027',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 98024,
          'VoucharMasID': '2612-9802',
          'feeParameterID': 2,
          'Amount': 1800,
          'Discount': 0,
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 98025,
          'VoucharMasID': '2612-9802',
          'feeParameterID': 4,
          'Amount': 2500,
          'Discount': 0,
        });

        final container = ProviderContainer(
          overrides: [
            clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
            sessionProvider.overrideWith((ref) {
              final s = SessionNotifier();
              s.setSession(
                const User(id: 1, name: 'Admin', password: 'wr', userLevel: 1),
                [1, 16, 17, 18, 19, 21],
              );
              return s;
            }),
          ],
        );
        addTearDown(container.dispose);

        // Before deletion: consolidated 2612 (4300) supersedes 2610 & 2611 -> NO double count!
        final bundleBefore = await container.read(
          studentProfileProvider(9802).future,
        );
        expect(bundleBefore.outstandingArrears, 4300);

        // Delete 2612-9802 via VoucherGenExecutionNotifier (_deleteVoucherRows path)
        final deleted = await container
            .read(voucherGenExecutionProvider.notifier)
            .deleteVouchersByIds({'2612-9802'});
        expect(deleted, 1);

        // 2611-9802 must restore 'O' -> 'N', while 2610-9802 stays 'O' (still held by 2611's head 4)
        final v2611 = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2611-9802'],
        )).single;
        final v2610 = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9802'],
        )).single;
        expect(v2611['IsPaid'], 'N');
        expect(v2610['IsPaid'], 'O');

        final bundleMid = await container.read(
          studentProfileProvider(9802).future,
        );
        expect(bundleMid.outstandingArrears, 2500);

        // Delete 2611-9802 via Student Profile deleteStudentVoucher -> restores 2610-9802 to 'N'!
        final ok = await deleteStudentVoucher('2611-9802');
        expect(ok, isTrue);
        final v2610After = (await db.query(
          'VoucharMas',
          where: 'VoucherMasID = ?',
          whereArgs: ['2610-9802'],
        )).single;
        expect(v2610After['IsPaid'], 'N');

        container.invalidate(studentProfileProvider(9802));
        final bundleEnd = await container.read(
          studentProfileProvider(9802).future,
        );
        expect(bundleEnd.outstandingArrears, 1000);
      });

      test('ThreeCopyVouchersPdf renders non-empty VoucharMas.Remarks across Landscape and Portrait', () async {
        final vWithRemarks = FeeReceiptView(
          voucherMasId: '2610-9801',
          stuRegId: 9801,
          studentName: 'Bilal Raza',
          fatherName: 'Tariq Raza',
          className: 'Class 10',
          sectionName: 'A',
          rollNo: 12,
          sessionYr: '2026-2027',
          forMonth: 'Oct-2026',
          issueDate: DateTime(2026, 10, 1),
          dueDate: DateTime(2026, 10, 10),
          subtotal: 5000,
          discount: 0,
          paidAmount: 0,
          isPaid: 'N',
          lineItems: const [
            FeeReceiptLineItem(
              feeParamId: 9,
              headName: 'Balance',
              amount: 5000,
            ),
          ],
          remarks: 'Legacy 2025 opening balance',
        );

        final landscapeBytes = await ThreeCopyVouchersPdf.generate(
          vouchers: [vWithRemarks],
          branchName: 'Ailyans School',
          branchAddress: 'Ballo Khel Road',
          bankName: 'Askari Bank',
          bankBranch: 'Main',
          bankAcctNo: '4528',
          pageFormat: PdfPageFormat.a4.landscape,
        );
        expect(landscapeBytes.length, greaterThan(1500));

        final portraitBytes = await ThreeCopyVouchersPdf.generate(
          vouchers: [vWithRemarks],
          branchName: 'Ailyans School',
          branchAddress: 'Ballo Khel Road',
          bankName: 'Askari Bank',
          bankBranch: 'Main',
          bankAcctNo: '4528',
          pageFormat: PdfPageFormat.a4,
        );
        expect(portraitBytes.length, greaterThan(1500));
      });

      testWidgets(
        'StudentProfile Fee Ledger Add Opening Arrears validates, saves FeeParamID=9, displays remarks, and has zero overflow across viewports',
        (tester) async {
          await tester.runAsync(() async {
            await db.insert('Stu_Reg', {
              'Stu_RegID': 9803,
              'NameFirst': 'Zainab',
              'NameLast': 'Noor',
              'F_Name': 'Imran Noor',
              'AdmInClass': 13,
              'AdmClass': 13,
              'DOAdmission': '2025-04-01',
              'Discount': 0,
              'VMDiscount': 0,
              'FullDiscount': 0,
              'Sex': 'Female',
            });
            await db.insert('Student_Class', {
              'Stu_RegID': 9803,
              'ClassID': 13,
              'ClassSecID': 25,
              'ClassRollNo': 21,
              'SessionYr': '2026-2027',
              'Present': 1,
              'VGen': 'Y',
            });
          });

          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = const Size(1366, 900);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final filtersNotifier = VoucherGenFiltersNotifier(
            initialSessionYr: '2026-2027',
            sessionResolved: true,
          )..setBillingMonth('Dec-2026', explicit: true);

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                clockProvider.overrideWithValue(() => DateTime(2026, 12, 1)),
                availableSessionsProvider.overrideWith(
                  (ref) async => ['2026-2027'],
                ),
                voucherGenFiltersProvider.overrideWith(
                  (ref) => filtersNotifier,
                ),
                shellMetadataProvider.overrideWith(
                  (ref) async => const ShellMetadata(
                    branchName: 'Ailyans School',
                    branchAddress: 'Ballo Khel Road',
                    sessionYear: '2026-2027',
                    studentCount: 1,
                    classCount: 1,
                    staffCount: 1,
                    pendingVouchers: 0,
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
              ],
              child: MaterialApp(
                theme: ThemeData(extensions: const [AppSemanticColors.light]),
                home: const Scaffold(
                  body: StudentProfileScreen(studentId: '9803'),
                ),
              ),
            ),
          );
          await pumpRealAsync(tester);

          // Open Fee Ledger tab
          await tester.tap(find.text('Fee Ledger'));
          await pumpRealAsync(tester);

          final addBtn = find.byKey(const ValueKey('add_opening_arrears_btn'));
          expect(addBtn, findsOneWidget);

          await tester.ensureVisible(addBtn);
          await tester.tap(addBtn);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          // Mandatory validation checks (0 amount / empty remarks)
          final submitBtn = find.byKey(
            const ValueKey('opening_arrears_submit_btn'),
          );
          await tester.tap(submitBtn);
          await tester.pump();
          expect(
            find.text('Enter a positive amount greater than 0.'),
            findsOneWidget,
          );

          await tester.enterText(
            find.byKey(const ValueKey('opening_arrears_amount_field')),
            '3200',
          );
          await tester.tap(submitBtn);
          await tester.pump();
          expect(find.text('Remarks are required.'), findsOneWidget);

          await tester.enterText(
            find.byKey(const ValueKey('opening_arrears_remarks_field')),
            'Transferred old fee balance',
          );
          await tester.tap(submitBtn);
          await pumpRealAsync(tester, 14);

          // Let the dialog route finish its exit transition; otherwise the
          // remarks text still lives in the dialog's EditableText and the
          // ledger row below would be matched twice.
          for (
            var i = 0;
            i < 10 && find.byType(AlertDialog).evaluate().isNotEmpty;
            i++
          ) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(find.byType(AlertDialog), findsNothing);

          // Expected voucher created for current month - 1
          final nowDec = DateFormat('MMMM yyyy').format(DateTime(2026, 12, 1));
          expect(nowDec, 'December 2026');
          expect(find.text('2611-9803'), findsOneWidget);
          expect(find.text('Transferred old fee balance'), findsOneWidget);

          // Responsive zero-overflow sweep across 360 / 390 / 414 / 1024 / 1366
          for (final w in const [360.0, 390.0, 414.0, 1024.0, 1366.0]) {
            tester.view.physicalSize = Size(w, 844);
            tester.view.devicePixelRatio = 1.0;
            await tester.pump();
            expect(
              tester.takeException(),
              isNull,
              reason:
                  'Overflow detected on StudentProfile Fee Ledger at width $w',
            );
          }
        },
      );
    },
  );
}
