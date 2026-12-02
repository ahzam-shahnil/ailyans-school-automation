import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/providers/fee_collection_provider.dart';
import 'package:school_automation/core/providers/report_preview_provider.dart';
import 'package:school_automation/core/utils/defaulter_list_pdf_generator.dart';
import 'package:school_automation/core/utils/platform_compat.dart';
import 'package:school_automation/widgets/reports/report_definition.dart';
import 'package:school_automation/widgets/reports/report_preview_modal.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group(
    'Phase L-4 Commit 2 — Defaulter List PDF, maxPages & Windows Filenames',
    () {
      test('empty defaulter list generates valid PDF and shows Windows 8.1 Open PDF dialog', () async {
        final summary = DefaulterListFilterSummary(
          sessionYr: '2026-27',
          totalDefaulters: 0,
          uniqueStudents: 0,
          totalOutstanding: 0,
          reportMonth: 'Dec-2026',
          generatedAt: DateTime(2026, 12, 2),
        );

        for (final type in const [
          ReportType.defaulterList,
          ReportType.classDefaulters,
        ]) {
          final request = ReportRequest(
            type: type,
            naturalPageFormat: PdfPageFormat.a4.landscape,
            vouchers: const <DefaulterClassGroup>[],
            extraParams: {
              'summary': summary,
              'branchName': 'Test School',
              'branchAddress': 'Main Rd',
            },
          );
          final container = ProviderContainer();
          addTearDown(container.dispose);

          final key = ReportPreviewKey(request: request);
          await container.read(reportPreviewProvider(key).notifier).generate();
          final state = container.read(reportPreviewProvider(key));
          expect(
            state.error,
            isNull,
            reason: 'Should not throw on empty $type',
          );
          expect(state.bytes, isNotNull);
          expect(String.fromCharCodes(state.bytes!.take(5)), '%PDF-');
        }
      });

      testWidgets(
        'ReportPreviewModal with empty defaulterList renders Windows 8.1 Open PDF card',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final request = ReportRequest(
            type: ReportType.defaulterList,
            naturalPageFormat: PdfPageFormat.a4.landscape,
            vouchers: const <DefaulterClassGroup>[],
            extraParams: {
              'summary': DefaulterListFilterSummary(
                sessionYr: '2026-27',
                totalDefaulters: 0,
                uniqueStudents: 0,
                totalOutstanding: 0,
                reportMonth: 'Dec-2026',
                generatedAt: DateTime(2026, 12, 2),
              ),
              'branchName': 'Test School',
              'branchAddress': 'Main Rd',
            },
          );

          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Scaffold(
                  body: ReportPreviewModal(
                    request: request,
                    isLegacyWindowsOverride: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Failed to generate report'), findsNothing);
          expect(
            find.byKey(const ValueKey('report_legacy_open')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('report_legacy_export')),
            findsOneWidget,
          );
        },
      );

      test('DefaulterListPdfGenerator renders > 20 pages without TooManyPagesException', () async {
        final groups = List<DefaulterClassGroup>.generate(16, (g) {
          final rows = List<DefaulterListRow>.generate(
            50,
            (i) => DefaulterListRow(
              voucherMasId: '2611-${1000 + g * 50 + i}',
              stuRegId: 1000 + g * 50 + i,
              studentName: 'Student $g-$i',
              fatherName: 'Father $g-$i',
              mobile1: '03001234567',
              className: 'Class ${g + 1}',
              sectionName: 'A',
              rollNo: i + 1,
              forMonth: 'Nov-2026',
              subtotal: 2000,
              discount: 0,
              paidAmt: 0,
              netPayable: 2000,
              isPaid: 'N',
              dueDate: DateTime(2026, 11, 10),
              daysOverdue: 22,
            ),
          );
          return DefaulterClassGroup(
            classLabel: 'Class ${g + 1} - Section A',
            rows: rows,
            subtotal: rows.length * 2000,
          );
        });

        final bytes = await DefaulterListPdfGenerator.generate(
          groups: groups,
          summary: DefaulterListFilterSummary(
            sessionYr: '2026-27',
            totalDefaulters: 800,
            uniqueStudents: 800,
            totalOutstanding: 1600000,
            reportMonth: 'Nov-2026',
            generatedAt: DateTime(2026, 12, 2),
          ),
          branchName: 'Test School',
          branchAddress: 'Main Rd',
        );
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
        expect(bytes.length, greaterThan(10000));
      });

      test('buildDefaulterListData parses legacy MM/DD/YY DueDate and non-String cells', () async {
        final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        await SchemaMigrations.migrate(db);
        await db.insert('Class', {'ClassID': 13, 'CName': 'Class 10'});
        await db.insert('ClassSec', {
          'ClassSecID': 1,
          'ClassID': 13,
          'SecName': 'A',
        });
        await db.insert('Stu_Reg', {
          'Stu_RegID': 8801,
          'NameFirst': 'Legacy',
          'NameLast': 'Student',
          'F_Name': 9988, // numeric value in legacy text column
          'Mobile1': 3001234567,
          'FullDiscount': 0,
        });
        await db.insert('Student_Class', {
          'Stu_RegID': 8801,
          'ClassID': 13,
          'ClassSecID': 1,
          'ClassRollNo': 5,
          'SessionYr': '2026-27',
          'Present': 1,
          'VGen': 'N',
        });
        await db.insert('VoucharMas', {
          'VoucherMasID': 26108801, // numeric id stored in text column
          'VDate': '10/01/26 00:00:00',
          'Student_Class_StuRegID': 8801,
          'SubTotal': 1500.0,
          'ForMonth': 'Oct-2026',
          'ClassID': 13,
          'Discount': 0.0,
          'DueDate': '10/10/26 00:00:00',
          'IsPaid': 'N',
          'PaidAmt': 0.0,
          'SessionYr': '2026-27',
        });
        DatabaseService.instance.setDatabase(db);

        final result = await buildDefaulterListData(
          sessionYr: '2026-27',
          nowFn: () => DateTime(2026, 10, 20),
        );
        expect(result.groups, hasLength(1));
        final row = result.groups.single.rows.single;
        expect(row.voucherMasId, '26108801');
        expect(row.fatherName, '9988');
        expect(row.dueDate, DateTime(2026, 10, 10));
        expect(row.daysOverdue, 10);

        await db.close();
        DatabaseService.instance.setDatabase(null);
      });

      test(
        'sanitizeWindowsFileName & ReportRequest.effectiveFileName remove '
        'Windows-forbidden characters, trailing dots/spaces, and ensure .pdf',
        () {
          expect(
            sanitizeWindowsFileName('fee/voucher:2026*10?"<a|b>. '),
            'fee_voucher_2026_10___a_b_.pdf',
          );
          expect(
            sanitizeWindowsFileName('defaulter:list/2026*?. '),
            'defaulter_list_2026__.pdf',
          );
          expect(
            sanitizeWindowsFileName('bad\x00name\x1F...   '),
            'bad_name_.pdf',
          );
          expect(sanitizeWindowsFileName('///:::...   '), 'report.pdf');
          expect(sanitizeWindowsFileName(''), 'report.pdf');
          expect(sanitizeWindowsFileName('custom_name.PDF'), 'custom_name.pdf');

          const req = ReportRequest(
            type: ReportType.defaulterList,
            id: '10/26:class*1.. ',
          );
          expect(req.effectiveFileName, 'defaulter-list_10_26_class_1.pdf');
        },
      );
    },
  );
}
