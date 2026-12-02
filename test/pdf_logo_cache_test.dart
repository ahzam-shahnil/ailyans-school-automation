import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/utils/attendance_pdf_generator.dart';
import 'package:school_automation/core/utils/biodata_pdf_generator.dart';
import 'package:school_automation/core/utils/defaulter_list_pdf_generator.dart';
import 'package:school_automation/core/utils/logo_processor.dart';
import 'package:school_automation/core/utils/receipt_pdf_generator.dart'
    as rcpt;
import 'package:school_automation/core/utils/vb6_table_report_pdf.dart';
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/attendance_roster_row.dart';
import 'package:school_automation/models/fee_receipt_view.dart';
import 'package:school_automation/repositories/logo_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  Uint8List makeOversizedLogo({int size = 1000, int seed = 7}) {
    final rng = Random(seed);
    final image = img.Image(width: size, height: size, numChannels: 3);
    for (int y = 0; y < size; y++) {
      for (int x = 0; x < size; x++) {
        image.setPixelRgb(
          x,
          y,
          (x * 11 + y * 5 + rng.nextInt(80)) & 0xFF,
          (x * 7 + y * 13 + rng.nextInt(80)) & 0xFF,
          (x * 3 + y * 17 + rng.nextInt(80)) & 0xFF,
        );
      }
    }
    return Uint8List.fromList(img.encodePng(image, level: 1));
  }

  FeeReceiptView fakeVoucher(int idx) {
    return FeeReceiptView(
      voucherMasId: '2610-${4400 + idx}',
      stuRegId: 4400 + idx,
      studentName: 'Student $idx',
      fatherName: 'Father $idx',
      className: 'Class 10',
      sectionName: 'A',
      rollNo: idx + 1,
      sessionYr: '2026-27',
      photoPath: null,
      forMonth: 'October 2026',
      issueDate: DateTime(2026, 10, 1),
      dueDate: DateTime(2026, 10, 10),
      subtotal: 2500,
      discount: 0,
      paidAmount: 0,
      paidDate: null,
      bankId: 1,
      isPaid: 'N',
      lineItems: const [
        FeeReceiptLineItem(
          feeParamId: 2,
          headName: 'Tuition Fee',
          amount: 2500,
          discount: 0,
        ),
      ],
      advanceBalance: 0,
    );
  }

  late Database db;

  setUp(() async {
    LogoRepository.clearPdfLogoCache();
    LogoRepository.pdfNormalizeCallCount = 0;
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
    LogoRepository.clearPdfLogoCache();
    DatabaseService.instance.setDatabase(null);
    if (db.isOpen) await db.close();
  });

  test('loadPdfLogoBytes guards oversized legacy logos in memory with zero DB/outbox writes and caches hits', () async {
    final rawLarge = makeOversizedLogo(size: 1000);
    expect(rawLarge.length, greaterThan(LogoRepository.pdfLogoThresholdBytes));

    await db.rawInsert(
      'INSERT OR REPLACE INTO app_config (config_key, config_value) VALUES (?, ?)',
      ['school_logo_base64', base64Encode(rawLarge)],
    );
    await db.delete('_sync_outbox');

    final configBefore = await db.query('app_config');
    final rawRead = await LogoRepository.loadLogoBytes(db);
    expect(rawRead, equals(rawLarge));

    // First PDF load downscales once
    final pdf1 = await LogoRepository.loadPdfLogoBytes(db);
    expect(pdf1, isNotNull);
    expect(pdf1!.length, lessThanOrEqualTo(LogoProcessor.maxBytes));
    expect(LogoRepository.pdfNormalizeCallCount, equals(1));

    // Repeated PDF loads reuse in-memory cached result without re-decoding
    final pdf2 = await LogoRepository.loadPdfLogoBytes(db);
    final pdf3 = await LogoRepository.loadPdfLogoBytes(db);
    expect(identical(pdf1, pdf2), isTrue);
    expect(identical(pdf1, pdf3), isTrue);
    expect(LogoRepository.pdfNormalizeCallCount, equals(1));

    // Pure read: zero DB or outbox mutations
    expect(await db.query('app_config'), equals(configBefore));
    expect(await db.query('_sync_outbox'), isEmpty);

    // Clearing cache or changing stored base64 invalidates cleanly
    LogoRepository.clearPdfLogoCache();
    final pdfAfterClear = await LogoRepository.loadPdfLogoBytes(db);
    expect(pdfAfterClear, equals(pdf1));
    expect(LogoRepository.pdfNormalizeCallCount, equals(2));

    final otherLarge = makeOversizedLogo(size: 1000, seed: 99);
    await db.rawInsert(
      'INSERT OR REPLACE INTO app_config (config_key, config_value) VALUES (?, ?)',
      ['school_logo_base64', base64Encode(otherLarge)],
    );
    final pdfChanged = await LogoRepository.loadPdfLogoBytes(db);
    expect(pdfChanged, isNotNull);
    expect(LogoRepository.pdfNormalizeCallCount, equals(3));
  });

  test('createPdfMemoryImage instantiates pw.MemoryImage once per document and embeds a single PDF image XObject', () async {
    final rawLarge = makeOversizedLogo(size: 1000);
    expect(rawLarge.length, greaterThan(500 * 1024));

    // 10 vouchers * 3 slips = 30 logo renders in one document
    final vouchers = List.generate(10, fakeVoucher);
    final voucherPdf = await ThreeCopyVouchersPdf.generate(
      vouchers: vouchers,
      branchName: 'Test School',
      branchAddress: 'Campus Road',
      bankName: 'Bank Ltd',
      bankBranch: 'Main',
      bankAcctNo: '1234',
      logoBytes: rawLarge,
    );
    expect(String.fromCharCodes(voucherPdf.take(5)), '%PDF-');
    // Normalized once & shared XObjects -> 10-voucher (30-slip) PDF embeds the
    // exact same image XObject count as a 1-voucher PDF (constant across copies
    // and pages) and stays far smaller than the raw >500 KB PNG input.
    expect(voucherPdf.length, lessThan(rawLarge.length ~/ 2));
    final singleVoucherPdf = await ThreeCopyVouchersPdf.generate(
      vouchers: [fakeVoucher(0)],
      branchName: 'Test School',
      branchAddress: 'Campus Road',
      bankName: 'Bank Ltd',
      bankBranch: 'Main',
      bankAcctNo: '1234',
      logoBytes: rawLarge,
    );
    final singleImageCount = RegExp(r'/Subtype\s*/Image')
        .allMatches(String.fromCharCodes(singleVoucherPdf))
        .length;
    final voucherImageCount = RegExp(r'/Subtype\s*/Image')
        .allMatches(String.fromCharCodes(voucherPdf))
        .length;
    expect(singleImageCount, inInclusiveRange(1, 2));
    expect(voucherImageCount, equals(singleImageCount));

    // Multi-page VB6 table report with header closure on every page
    final rows = List.generate(
      180,
      (i) => ['${i + 1}', 'Student $i', 'Class 10'],
    );
    final vb6Pdf = await Vb6TableReportPdf.generate(
      title: 'Multi Page Roster',
      subtitle: 'Session 2026-27',
      branchName: 'Test School',
      branchAddress: 'Campus Road',
      logoBytes: rawLarge,
      headers: const ['Roll', 'Student', 'Class'],
      rows: rows,
    );
    expect(String.fromCharCodes(vb6Pdf.take(5)), '%PDF-');
    final vb6ImageCount = RegExp(r'/Subtype\s*/Image')
        .allMatches(String.fromCharCodes(vb6Pdf))
        .length;
    expect(vb6ImageCount, equals(singleImageCount));

    // Smoke-check all remaining logo-enabled generators against oversized DB logo
    await db.rawInsert(
      'INSERT OR REPLACE INTO app_config (config_key, config_value) VALUES (?, ?)',
      ['school_logo_base64', base64Encode(rawLarge)],
    );

    final receiptPdf = await rcpt.ReceiptPdfGenerator.generateThreeCopyReceipts(
      receipts: List.generate(
        4,
        (i) => rcpt.FeeReceiptPrintData(
          feeTransId: i + 1,
          voucherMasId: '2610-${4400 + i}',
          stuRegId: 4400 + i,
          studentName: 'Student $i',
          fatherName: 'Father $i',
          className: 'Class 10',
          sectionName: 'A',
          rollNo: i + 1,
          sessionYr: '2026-27',
          forMonth: 'October 2026',
          submissionDate: DateTime(2026, 10, 5),
          subtotal: 2500,
          discount: 0,
          totalAmount: 2500,
          paidAmount: 2500,
          paymentMode: 'Cash',
          bankName: 'Bank Ltd',
          lineItems: const [
            rcpt.FeeReceiptLineItem(
              feeParamId: 2,
              headName: 'Tuition Fee',
              amount: 2500,
              discount: 0,
            ),
          ],
        ),
      ),
      branchName: 'Test School',
      branchAddress: 'Campus Road',
    );
    expect(
      RegExp(r'/Subtype\s*/Image')
          .allMatches(String.fromCharCodes(receiptPdf))
          .length,
      equals(singleImageCount),
    );

    final defaulterPdf = await DefaulterListPdfGenerator.generate(
      summary: DefaulterListFilterSummary(
        sessionYr: '2026-27',
        reportMonth: 'October 2026',
        classFilter: 'All',
        totalDefaulters: 1,
        uniqueStudents: 1,
        totalOutstanding: 2500,
        generatedAt: DateTime(2026, 10, 15),
      ),
      branchName: 'Test School',
      branchAddress: 'Campus Road',
      groups: const [],
    );
    expect(String.fromCharCodes(defaulterPdf.take(5)), '%PDF-');

    final attendancePdf = await buildAttendancePdf(
      AttendancePdfData(
        branchName: 'Test School',
        branchAddress: 'Campus Road',
        className: 'Class 10',
        sectionName: 'A',
        teacherName: 'Teacher',
        sessionYear: '2026-27',
        attDate: DateTime(2026, 10, 15),
        roster: const [
          AttendanceRosterRow(
            stuRegId: 4401,
            rollNo: 1,
            nameFirst: 'Ali',
            nameLast: 'Khan',
            fatherName: 'Khan',
            currentStatus: 'Present',
          ),
        ],
        presentCount: 1,
        absentCount: 0,
        leaveCount: 0,
        lateCount: 0,
        totalCount: 1,
      ),
    );
    expect(String.fromCharCodes(attendancePdf.take(5)), '%PDF-');

    final biodataPdf = await BiodataPdfGenerator.generateStudentBiodata(
      data: const StudentBiodataPrintData(
        stuRegId: 4401,
        studentName: 'Ali Khan',
        fatherName: 'Khan',
        fullDiscount: 0,
        enrollmentHistory: [],
        feeTotalBilled: 2500,
        feeTotalPaid: 0,
        feeBalance: 2500,
        currentClassSection: 'Class 10 - A',
      ),
      branchName: 'Test School',
      branchAddress: 'Campus Road',
    );
    expect(String.fromCharCodes(biodataPdf.take(5)), '%PDF-');
  });
}
