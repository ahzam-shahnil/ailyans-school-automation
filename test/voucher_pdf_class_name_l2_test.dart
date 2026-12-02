import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/utils/class_name_display.dart';
import 'package:school_automation/core/utils/receipt_pdf_generator.dart' as rcp;
import 'package:school_automation/core/utils/voucher_pdf_generator.dart';
import 'package:school_automation/models/fee_receipt_view.dart';

/// Decodes every FlateDecode stream inside a generated PDF and joins its
/// `[(...)]TJ` text runs into searchable plain text.
String _extractPdfText(Uint8List pdfBytes) {
  final latin = latin1.decode(pdfBytes, allowInvalid: true);
  final rawStreams = StringBuffer();
  final streamPattern = RegExp(r'stream\r?\n([\s\S]*?)\r?\nendstream');
  for (final m in streamPattern.allMatches(latin)) {
    final raw = latin1.encode(m.group(1)!);
    try {
      final decoded = zlib.decode(raw);
      rawStreams.write('\n');
      rawStreams.write(latin1.decode(decoded, allowInvalid: true));
    } catch (_) {
      // Non-zlib stream (e.g. image/XObject), ignore.
    }
  }
  final tjPattern = RegExp(r'\[\(((?:\\.|[^\\)])*)\)\]TJ');
  final tokens = <String>[];
  for (final m in tjPattern.allMatches(rawStreams.toString())) {
    tokens.add(
      m
          .group(1)!
          .replaceAll(r'\(', '(')
          .replaceAll(r'\)', ')')
          .replaceAll(r'\\', r'\'),
    );
  }
  return tokens.join(' ');
}

FeeReceiptView _sampleVoucher({required String className}) {
  return FeeReceiptView(
    voucherMasId: '2611-9501',
    stuRegId: 9501,
    studentName: 'Play Group Student',
    fatherName: 'Guardian',
    className: className,
    sectionName: 'A',
    rollNo: 1,
    sessionYr: '2026-27',
    forMonth: 'Nov-2026',
    issueDate: DateTime(2026, 11, 1),
    dueDate: DateTime(2026, 11, 10),
    subtotal: 1800,
    discount: 0,
    paidAmount: 0,
    isPaid: 'N',
    lineItems: const [
      FeeReceiptLineItem(
        feeParamId: 2,
        headName: 'Tuition Fee',
        amount: 1500,
        discount: 0,
      ),
      FeeReceiptLineItem(
        feeParamId: 3,
        headName: 'Exam Fee',
        amount: 300,
        discount: 0,
      ),
    ],
  );
}

void main() {
  group('ClassNameDisplay', () {
    test('normalizes Play and Play Group (case/whitespace insensitive)', () {
      expect(ClassNameDisplay.of('Play'), 'Playgroup');
      expect(ClassNameDisplay.of(' play '), 'Playgroup');
      expect(ClassNameDisplay.of('Play Group'), 'Playgroup');
      expect(ClassNameDisplay.of('play group'), 'Playgroup');
      expect(ClassNameDisplay.of('Nursery'), 'Nursery');
      expect(ClassNameDisplay.of(null), '');
    });
  });

  group('Voucher & Receipt PDF class-name normalization', () {
    test(
      'ThreeCopyVouchersPdf renders Play and Play Group as Playgroup',
      () async {
        for (final rawClass in const ['Play', 'Play Group']) {
          final bytes = await ThreeCopyVouchersPdf.generate(
            vouchers: [_sampleVoucher(className: rawClass)],
            branchName: 'Test School',
            branchAddress: 'Main Road',
            bankName: 'Askari Bank',
            bankBranch: 'Main',
            bankAcctNo: '4528',
          );
          final text = _extractPdfText(bytes);
          expect(text, contains('Playgroup-A'));
        }
      },
    );

    test('FeeLedgerVoucherGenerator renders Play as Playgroup', () async {
      final voucher = _sampleVoucher(className: 'Play');
      final gen = FeeLedgerVoucherGenerator(
        institutionName: 'Test School',
        ledgerPeriodTitle: 'Nov-2026',
        transactions: [
          FeeVoucherTransactionRecord.fromFeeReceipt(
            voucher,
            className: voucher.className ?? '',
          ),
        ],
      );
      final bytes = await gen.generatePdf();
      final text = _extractPdfText(bytes);
      expect(text, contains('(Playgroup)'));
    });

    test('ReceiptPdfGenerator renders Play Group as Playgroup', () async {
      final bytes = await rcp.ReceiptPdfGenerator.generateThreeCopyReceipts(
        receipts: [
          rcp.FeeReceiptPrintData(
            feeTransId: 100001,
            voucherMasId: '2611-9501',
            stuRegId: 9501,
            studentName: 'Play Group Student',
            fatherName: 'Guardian',
            className: 'Play Group',
            sectionName: 'A',
            rollNo: 1,
            sessionYr: '2026-27',
            forMonth: 'Nov-2026',
            submissionDate: DateTime(2026, 11, 5),
            subtotal: 1800,
            discount: 0,
            totalAmount: 1800,
            paidAmount: 1800,
            paymentMode: 'Cash',
            bankName: 'Askari Bank',
            lineItems: const [
              rcp.FeeReceiptLineItem(
                feeParamId: 2,
                headName: 'Tuition Fee',
                amount: 1500,
              ),
            ],
          ),
        ],
        branchName: 'Test School',
        branchAddress: 'Main Road',
      );
      final text = _extractPdfText(bytes);
      expect(text, contains('Class: Playgroup-A'));
    });
  });
}
