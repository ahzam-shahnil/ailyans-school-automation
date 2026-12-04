// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../models/fee_receipt_view.dart';
import '../../repositories/logo_repository.dart';
import '../config/build_config.dart';
import 'class_name_display.dart';
import 'fee_head_display.dart';

// ============================================================================
// CORE DESIGN SYSTEM & FORMATTING UTILITIES
// ============================================================================

class ReportTheme {
  static const PdfColor primaryColor = PdfColors.blue900;
  static const PdfColor secondaryColor = PdfColors.blueGrey800;
  static const PdfColor bannerBgColor = PdfColors.blue50;
  static const PdfColor tableHeaderBg = PdfColors.blue900;
  static const PdfColor tableRowAltBg = PdfColors.grey100;
  static const PdfColor borderRuleColor = PdfColors.grey300;
  static const PdfColor dangerTextColor = PdfColors.red800;
  static const PdfColor successTextColor = PdfColors.green800;

  static final NumberFormat currencyFormat = NumberFormat('#,##0.00', 'en_US');
  static final DateFormat dateFormat = DateFormat('dd-MMM-yyyy');

  static String formatCurrency(num? value) {
    if (value == null) return '0.00';
    return currencyFormat.format(value);
  }

  static String formatDate(DateTime? date) {
    if (date == null) return 'N/A';
    return dateFormat.format(date);
  }

  static pw.TextStyle get titleStyle => const pw.TextStyle(
    fontSize: 16,
    fontWeight: pw.FontWeight.bold,
    color: primaryColor,
  );

  static pw.TextStyle get subtitleStyle => const pw.TextStyle(
    fontSize: 10,
    fontWeight: pw.FontWeight.normal,
    color: secondaryColor,
  );

  static pw.TextStyle get sectionBannerStyle => const pw.TextStyle(
    fontSize: 11,
    fontWeight: pw.FontWeight.bold,
    color: primaryColor,
  );

  static pw.TextStyle get tableHeaderStyle => const pw.TextStyle(
    fontSize: 9,
    fontWeight: pw.FontWeight.bold,
    color: PdfColors.white,
  );

  static pw.TextStyle get tableCellStyle =>
      const pw.TextStyle(fontSize: 8.5, color: PdfColors.black);

  static pw.TextStyle get tableFooterStyle => const pw.TextStyle(
    fontSize: 9,
    fontWeight: pw.FontWeight.bold,
    color: primaryColor,
  );

  static pw.Widget buildStandardFooter(
    pw.Context context, {
    String? branchName,
  }) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 12),
      padding: const pw.EdgeInsets.only(top: 6),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          top: pw.BorderSide(color: borderRuleColor, width: 0.8),
        ),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            branchName ??
                (BuildConfig.isAilyansEdition
                    ? 'Alams High School Mianwali - Automated School System'
                    : 'ByteWave School - Automated School System'),
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
          pw.Text(
            'Generated: ${formatDate(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
          pw.Text(
            'Page ${context.pageNumber} of ${context.pagesCount}',
            style: const pw.TextStyle(
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
              color: secondaryColor,
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget sectionTitle(String title) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 6, bottom: 2),
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: const pw.BoxDecoration(
        color: bannerBgColor,
        border: pw.Border(left: pw.BorderSide(color: primaryColor, width: 3)),
      ),
      child: pw.Text(title, style: sectionBannerStyle),
    );
  }

  static pw.Widget infoField(String label, String? value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5, horizontal: 4),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            label,
            style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
          ),
          pw.SizedBox(height: 1),
          pw.Text(
            (value == null || value.trim().isEmpty) ? '-' : value,
            style: const pw.TextStyle(fontSize: 8.5),
          ),
        ],
      ),
    );
  }

  static pw.Widget signatureFooter({
    String leftLabel = 'Prepared By',
    String rightLabel = 'Principal Signature',
    String thirdLabel = 'School Stamp',
  }) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 12),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          _sigBox(leftLabel),
          _sigBox(rightLabel),
          _sigBox(thirdLabel),
        ],
      ),
    );
  }

  static pw.Widget _sigBox(String label) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.Container(
          width: 130,
          height: 1,
          color: PdfColors.grey400,
          margin: const pw.EdgeInsets.only(bottom: 3),
        ),
        pw.Text(
          label,
          style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey700),
        ),
      ],
    );
  }

  static pw.Widget fullWidthSectionHeader(String code, String title) {
    return pw.Container(
      width: double.infinity,
      margin: const pw.EdgeInsets.only(top: 8),
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: const pw.BoxDecoration(
        color: PdfColor.fromInt(0xFF1E3A8A),
        borderRadius: pw.BorderRadius.only(
          topLeft: pw.Radius.circular(2),
          topRight: pw.Radius.circular(2),
        ),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            title,
            style: const pw.TextStyle(
              fontSize: 8.5,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              letterSpacing: 0.5,
            ),
          ),
          pw.Text(
            code,
            style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey300),
          ),
        ],
      ),
    );
  }

  static pw.Widget gridCell(
    String label,
    String? value, {
    bool isBold = false,
    PdfColor? valueColor,
    pw.Alignment alignment = pw.Alignment.topLeft,
  }) {
    final display =
        (value == null || value.trim().isEmpty || value.trim() == '-')
        ? '-'
        : value.trim();
    final isEmpty = display == '-';
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      alignment: alignment,
      child: pw.Column(
        crossAxisAlignment:
            alignment == pw.Alignment.topRight ||
                alignment == pw.Alignment.centerRight
            ? pw.CrossAxisAlignment.end
            : (alignment == pw.Alignment.topCenter ||
                      alignment == pw.Alignment.center
                  ? pw.CrossAxisAlignment.center
                  : pw.CrossAxisAlignment.start),
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          if (label.isNotEmpty) ...[
            pw.Text(
              label,
              style: const pw.TextStyle(
                fontSize: 6.5,
                color: PdfColors.grey600,
              ),
            ),
            pw.SizedBox(height: 2),
          ],
          pw.Text(
            display,
            style: pw.TextStyle(
              fontSize: 8.5,
              fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: isEmpty
                  ? PdfColors.grey400
                  : (valueColor ?? PdfColors.black),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget borderedTable({
    required List<pw.TableRow> children,
    List<int>? flexColumnWidths,
    List<double>? fixedColumnWidths,
  }) {
    final Map<int, pw.TableColumnWidth> widths = {};
    if (flexColumnWidths != null) {
      for (int i = 0; i < flexColumnWidths.length; i++) {
        widths[i] = pw.FlexColumnWidth(flexColumnWidths[i].toDouble());
      }
    }
    if (fixedColumnWidths != null) {
      for (int i = 0; i < fixedColumnWidths.length; i++) {
        widths[i] = pw.FixedColumnWidth(fixedColumnWidths[i]);
      }
    }
    return pw.Table(
      border: pw.TableBorder.all(
        color: const PdfColor.fromInt(0xFFCBD5E1),
        width: 0.5,
      ),
      columnWidths: widths.isEmpty ? null : widths,
      children: children,
    );
  }
}

// ============================================================================
// DATA MODELS: 1. LIST OF CLASSES WITH SECTIONS
// ============================================================================

class StudentSectionRecord {
  final int stuRegId; // Stu_Reg.Stu_RegID / Student_Class.Stu_RegID
  final String classRollNo; // Student_Class.ClassRollNo
  final String nameFirst; // Stu_Reg.NameFirst
  final String nameMiddle; // Stu_Reg.NameMiddle
  final String nameLast; // Stu_Reg.NameLast
  final String fatherName; // Stu_Reg.F_Name
  final bool isPresent; // Student_Class.Present

  const StudentSectionRecord({
    required this.stuRegId,
    required this.classRollNo,
    required this.nameFirst,
    this.nameMiddle = '',
    this.nameLast = '',
    required this.fatherName,
    this.isPresent = true,
  });

  String get fullName => [
    nameFirst,
    nameMiddle,
    nameLast,
  ].where((part) => part.trim().isNotEmpty).join(' ');

  factory StudentSectionRecord.fromMap(Map<String, dynamic> map) {
    return StudentSectionRecord(
      stuRegId:
          int.tryParse(
            (map['Student_Class_StuRegID'] ?? map['Stu_RegID'] ?? '0')
                .toString(),
          ) ??
          0,
      classRollNo: (map['ClassRollNo'] ?? '').toString(),
      nameFirst: (map['NameFirst'] ?? '').toString(),
      nameMiddle: (map['NameMiddle'] ?? '').toString(),
      nameLast: (map['NameLast'] ?? '').toString(),
      fatherName: (map['F_Name'] ?? '').toString(),
      isPresent:
          map['Present'] == true ||
          map['Present']?.toString().toLowerCase() == 'yes' ||
          map['Present'] == 1,
    );
  }
}

class ClassSectionGroup {
  final int classId; // Class.ClassID
  final int classSecId; // ClassSec.ClassSecID
  final String className; // Class.CName
  final String sectionName; // ClassSec.SecName
  final String sectionTeacher; // Teachers.TName (via ClassSec.SecTeacher)
  final String sectionProctor; // ClassSec.SecProctor
  final String roomNo; // ClassSec.RoomNo
  final String remarks; // ClassSec.Remarks
  final String sessionYear; // Student_Class.SessionYr
  final List<StudentSectionRecord> students;

  const ClassSectionGroup({
    required this.classId,
    required this.classSecId,
    required this.className,
    required this.sectionName,
    required this.sectionTeacher,
    required this.sectionProctor,
    required this.roomNo,
    this.remarks = '',
    required this.sessionYear,
    required this.students,
  });

  factory ClassSectionGroup.fromMap(Map<String, dynamic> map) {
    final rawStudents = map['students'] as List<dynamic>? ?? [];
    return ClassSectionGroup(
      classId: int.tryParse((map['ClassID'] ?? '0').toString()) ?? 0,
      classSecId: int.tryParse((map['ClassSecID'] ?? '0').toString()) ?? 0,
      className: (map['CName'] ?? '').toString(),
      sectionName: (map['SecName'] ?? '').toString(),
      sectionTeacher: (map['SecTeacher'] ?? map['TName'] ?? 'Unassigned')
          .toString(),
      sectionProctor: (map['SecProctor'] ?? 'N/A').toString(),
      roomNo: (map['RoomNo'] ?? 'N/A').toString(),
      remarks: (map['Remarks'] ?? '').toString(),
      sessionYear: (map['SessionYr'] ?? '').toString(),
      students: rawStudents
          .map(
            (e) => e is StudentSectionRecord
                ? e
                : StudentSectionRecord.fromMap(
                    Map<String, dynamic>.from(e as Map),
                  ),
          )
          .toList(),
    );
  }
}

// ============================================================================
// GENERATOR 1: ClassSectionListGenerator
// ============================================================================

class ClassSectionListGenerator {
  final String institutionName;
  final String reportTitle;
  final List<ClassSectionGroup> sectionGroups;

  const ClassSectionListGenerator({
    this.institutionName = 'ByteWave School',
    this.reportTitle = 'Academic Class & Section Structural Roster',
    required this.sectionGroups,
  });

  Future<Uint8List> generatePdf({PdfPageFormat? pageFormat}) async {
    final doc = pw.Document(title: reportTitle, author: institutionName);

    final totalSections = sectionGroups.length;
    final totalStudents = sectionGroups.fold<int>(
      0,
      (sum, group) => sum + group.students.length,
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat ?? PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        header: (context) => _buildHeader(context),
        footer: (context) => ReportTheme.buildStandardFooter(
          context,
          branchName: institutionName,
        ),
        build: (context) => [
          ...sectionGroups.map(_buildSectionBlock),
          pw.SizedBox(height: 12),
          _buildGrandSummaryBanner(totalSections, totalStudents),
        ],
      ),
    );

    return doc.save();
  }

  pw.Widget _buildHeader(pw.Context context) {
    final sessionLabel = sectionGroups.isNotEmpty
        ? sectionGroups.first.sessionYear
        : 'Current Session';

    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 16),
      padding: const pw.EdgeInsets.only(bottom: 10),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: ReportTheme.primaryColor, width: 1.5),
        ),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(institutionName, style: ReportTheme.titleStyle),
              pw.SizedBox(height: 2),
              pw.Text(reportTitle, style: ReportTheme.subtitleStyle),
            ],
          ),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: pw.BoxDecoration(
              color: ReportTheme.bannerBgColor,
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              border: pw.Border.all(color: ReportTheme.borderRuleColor),
            ),
            child: pw.Text(
              'Academic Session: $sessionLabel',
              style: const pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: ReportTheme.primaryColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget _buildSectionBlock(ClassSectionGroup group) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
          margin: const pw.EdgeInsets.only(top: 10),
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
            color: ReportTheme.bannerBgColor,
            border: pw.Border.all(color: ReportTheme.primaryColor, width: 0.6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Class: ${ClassNameDisplay.of(group.className)} (ID: ${group.classId})  |  Section: ${group.sectionName} (SecID: ${group.classSecId})',
                    style: ReportTheme.sectionBannerStyle,
                  ),
                  pw.Text(
                    'Room No: ${group.roomNo}',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                      color: ReportTheme.secondaryColor,
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 4),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Class Teacher: ${group.sectionTeacher}',
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                  pw.Text(
                    'Section Proctor: ${group.sectionProctor}',
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                  pw.Text(
                    'Enrolled Students: ${group.students.length}',
                    style: const pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
              if (group.remarks.trim().isNotEmpty) ...[
                pw.SizedBox(height: 3),
                pw.Text(
                  'Remarks: ${group.remarks}',
                  style: const pw.TextStyle(
                    fontSize: 8,
                    fontStyle: pw.FontStyle.italic,
                    color: PdfColors.grey700,
                  ),
                ),
              ],
            ],
          ),
        ),
        _buildStudentsTable(group.students),
        pw.SizedBox(height: 8),
      ],
    );
  }

  pw.Widget _buildStudentsTable(List<StudentSectionRecord> students) {
    if (students.isEmpty) {
      return pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: ReportTheme.borderRuleColor),
        ),
        child: pw.Text(
          'No students registered in this section.',
          style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600),
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(
        color: ReportTheme.borderRuleColor,
        width: 0.5,
      ),
      columnWidths: const {
        0: pw.FixedColumnWidth(35), // S.No
        1: pw.FixedColumnWidth(65), // Reg ID
        2: pw.FixedColumnWidth(65), // Roll No
        3: pw.FlexColumnWidth(2.2), // Student Full Name
        4: pw.FlexColumnWidth(2.0), // Father Name
        5: pw.FixedColumnWidth(55), // Status
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: ReportTheme.tableHeaderBg),
          children: [
            _cell('S.No', isHeader: true, align: pw.Alignment.center),
            _cell('Reg ID', isHeader: true, align: pw.Alignment.center),
            _cell('Roll No', isHeader: true, align: pw.Alignment.center),
            _cell(
              'Student Full Name',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _cell(
              'Father / Guardian Name',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _cell('Status', isHeader: true, align: pw.Alignment.center),
          ],
        ),
        ...List.generate(students.length, (index) {
          final stu = students[index];
          final isEven = index.isEven;
          return pw.TableRow(
            decoration: pw.BoxDecoration(
              color: isEven ? PdfColors.white : ReportTheme.tableRowAltBg,
            ),
            children: [
              _cell('${index + 1}', align: pw.Alignment.center),
              _cell('${stu.stuRegId}', align: pw.Alignment.center),
              _cell(stu.classRollNo, align: pw.Alignment.center),
              _cell(stu.fullName, align: pw.Alignment.centerLeft),
              _cell(stu.fatherName, align: pw.Alignment.centerLeft),
              _cell(
                stu.isPresent ? 'Active' : 'Inactive',
                align: pw.Alignment.center,
                textColor: stu.isPresent
                    ? ReportTheme.successTextColor
                    : ReportTheme.dangerTextColor,
              ),
            ],
          );
        }),
      ],
    );
  }

  pw.Widget _buildGrandSummaryBanner(int totalSections, int totalStudents) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: const pw.BoxDecoration(
        color: ReportTheme.primaryColor,
        borderRadius: pw.BorderRadius.all(pw.Radius.circular(3)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'GRAND ROSTER SUMMARY',
            style: const pw.TextStyle(
              fontSize: 9.5,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
            ),
          ),
          pw.Text(
            'Total Sections: $totalSections   |   Total Enrolled Students: $totalStudents',
            style: const pw.TextStyle(
              fontSize: 9.5,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget _cell(
    String text, {
    bool isHeader = false,
    pw.Alignment align = pw.Alignment.centerLeft,
    PdfColor? textColor,
  }) {
    final baseStyle = isHeader
        ? ReportTheme.tableHeaderStyle
        : ReportTheme.tableCellStyle;
    return pw.Container(
      alignment: align,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: pw.Text(
        text,
        style: textColor != null
            ? baseStyle.copyWith(color: textColor)
            : baseStyle,
      ),
    );
  }
}

// ============================================================================
// DATA MODELS: 2. FEE TRANSACTION & MASTER LEDGER
// ============================================================================

class VoucherFeeDetailItem {
  final int feeParamId; // VoucharDet.FeeParamID / feeParameterID
  final String parameterTitle; // Fee parameter description
  final double amount; // VoucharDet.Amount

  const VoucherFeeDetailItem({
    required this.feeParamId,
    required this.parameterTitle,
    required this.amount,
  });

  factory VoucherFeeDetailItem.fromMap(Map<String, dynamic> map) {
    return VoucherFeeDetailItem(
      feeParamId:
          int.tryParse(
            (map['FeeParamID'] ?? map['feeParameterID'] ?? '0').toString(),
          ) ??
          0,
      parameterTitle: FeeHeadDisplay.of(
        (map['ParamDescription'] ?? map['Detail'] ?? 'Fee Head').toString(),
      ),
      amount: double.tryParse((map['Amount'] ?? '0').toString()) ?? 0.0,
    );
  }
}

class FeeVoucherTransactionRecord {
  final int voucherMasId; // VoucharMas.VoucherMasID
  final String voucharNo; // VoucharMas.VoucharNo / FeeTransaction.VoucharNo
  final int stuRegId; // Student_Class_StuRegID / Stu_Reg.Stu_RegID
  final String studentFullName; // NameFirst + NameMiddle + NameLast
  final String className; // Class.CName
  final String forMonth; // VoucharMas.ForMonth (e.g. "Jan-2017")
  final bool isPaid; // VoucharMas.IsPaid
  final DateTime? dueDate; // VoucharMas.DueDate
  final DateTime? submissionDate; // FeeTransaction.SubmissionDate
  final double subTotal; // VoucharMas.SubTotal
  final double discount; // VoucharMas.Discount / SumOfDiscount
  final double totalAmount; // FeeTransaction.TotalAmount
  final double paidAmount; // FeeTransaction.PaidAmount
  final List<VoucherFeeDetailItem> feeBreakdown;

  const FeeVoucherTransactionRecord({
    required this.voucherMasId,
    required this.voucharNo,
    required this.stuRegId,
    required this.studentFullName,
    required this.className,
    required this.forMonth,
    required this.isPaid,
    this.dueDate,
    this.submissionDate,
    required this.subTotal,
    required this.discount,
    required this.totalAmount,
    required this.paidAmount,
    this.feeBreakdown = const [],
  });

  /// Net payable computed directly if totalAmount is zero/unpopulated
  double get computedNetPayable =>
      totalAmount > 0 ? totalAmount : (subTotal - discount);

  /// Balance arrears per transaction
  double get balanceAmount => computedNetPayable - paidAmount;

  factory FeeVoucherTransactionRecord.fromMap(Map<String, dynamic> map) {
    final first = (map['NameFirst'] ?? '').toString().trim();
    final middle = (map['NameMiddle'] ?? '').toString().trim();
    final last = (map['NameLast'] ?? '').toString().trim();
    final combinedName = [
      first,
      middle,
      last,
    ].where((s) => s.isNotEmpty).join(' ');

    final rawBreakdown = map['feeBreakdown'] as List<dynamic>? ?? [];
    final parsedDetails = rawBreakdown
        .map(
          (e) => e is VoucherFeeDetailItem
              ? e
              : VoucherFeeDetailItem.fromMap(
                  Map<String, dynamic>.from(e as Map),
                ),
        )
        .toList();

    final parsedSubTotal =
        double.tryParse(
          (map['SubTotal'] ?? map['SumOfAmount'] ?? '0').toString(),
        ) ??
        parsedDetails.fold<double>(0.0, (s, item) => s + item.amount);

    final parsedDiscount =
        double.tryParse(
          (map['Discount'] ?? map['SumOfDiscount'] ?? '0').toString(),
        ) ??
        0.0;

    final parsedTotal =
        double.tryParse((map['TotalAmount'] ?? '0').toString()) ??
        (parsedSubTotal - parsedDiscount);

    return FeeVoucherTransactionRecord(
      voucherMasId: int.tryParse((map['VoucherMasID'] ?? '0').toString()) ?? 0,
      voucharNo: (map['VoucharNo'] ?? map['VoucherMasID'] ?? '').toString(),
      stuRegId:
          int.tryParse(
            (map['Student_Class_StuRegID'] ?? map['Stu_RegID'] ?? '0')
                .toString(),
          ) ??
          0,
      studentFullName: combinedName.isNotEmpty
          ? combinedName
          : (map['StudentName'] ?? 'Unknown Student').toString(),
      className: (map['CName'] ?? 'N/A').toString(),
      forMonth: (map['ForMonth'] ?? 'N/A').toString(),
      isPaid:
          map['IsPaid'] == true ||
          map['IsPaid']?.toString().toUpperCase() == 'Y' ||
          map['IsPaid']?.toString().toLowerCase() == 'yes' ||
          map['IsPaid'] == 1,
      dueDate: map['DueDate'] is DateTime
          ? map['DueDate'] as DateTime
          : DateTime.tryParse((map['DueDate'] ?? '').toString()),
      submissionDate: map['SubmissionDate'] is DateTime
          ? map['SubmissionDate'] as DateTime
          : DateTime.tryParse((map['SubmissionDate'] ?? '').toString()),
      subTotal: parsedSubTotal,
      discount: parsedDiscount,
      totalAmount: parsedTotal,
      paidAmount: double.tryParse((map['PaidAmount'] ?? '0').toString()) ?? 0.0,
      feeBreakdown: parsedDetails,
    );
  }

  factory FeeVoucherTransactionRecord.fromFeeReceipt(
    FeeReceiptView receipt, {
    required String className,
  }) {
    final syntheticId =
        int.tryParse(
          '${receipt.voucherMasId.split("-").first}${receipt.stuRegId}',
        ) ??
        0;
    return FeeVoucherTransactionRecord(
      voucherMasId: syntheticId,
      voucharNo: receipt.voucherMasId,
      stuRegId: receipt.stuRegId,
      studentFullName: receipt.studentName,
      className: className,
      forMonth: receipt.forMonth,
      isPaid: receipt.isPaid == 'Y',
      dueDate: receipt.dueDate,
      submissionDate: receipt.paidDate,
      subTotal: receipt.subtotal.toDouble(),
      discount: receipt.discount.toDouble(),
      totalAmount: receipt.netPayable.toDouble(),
      paidAmount: receipt.paidAmount.toDouble(),
      feeBreakdown: receipt.lineItems
          .map(
            (li) => VoucherFeeDetailItem(
              feeParamId: li.feeParamId,
              parameterTitle: FeeHeadDisplay.of(li.headName),
              amount: li.amount.toDouble(),
            ),
          )
          .toList(),
    );
  }
}

// ============================================================================
// GENERATOR 2: FeeLedgerVoucherGenerator
// ============================================================================

class FeeLedgerVoucherGenerator {
  final String institutionName;
  final String ledgerPeriodTitle;
  final List<FeeVoucherTransactionRecord> transactions;
  final bool includeParameterBreakdown;

  const FeeLedgerVoucherGenerator({
    this.institutionName = 'ByteWave School',
    this.ledgerPeriodTitle = 'Fee Transaction & Master Financial Ledger',
    required this.transactions,
    this.includeParameterBreakdown = true,
  });

  Future<Uint8List> generatePdf({PdfPageFormat? pageFormat}) async {
    final doc = pw.Document(title: ledgerPeriodTitle, author: institutionName);

    // Pre-calculate ledger totals
    double grandSubTotal = 0;
    double grandDiscount = 0;
    double grandNetTotal = 0;
    double grandPaidTotal = 0;
    double grandBalanceTotal = 0;
    int paidCount = 0;
    int unpaidCount = 0;

    for (final tx in transactions) {
      grandSubTotal += tx.subTotal;
      grandDiscount += tx.discount;
      grandNetTotal += tx.computedNetPayable;
      grandPaidTotal += tx.paidAmount;
      grandBalanceTotal += tx.balanceAmount;
      if (tx.isPaid) {
        paidCount++;
      } else {
        unpaidCount++;
      }
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat ?? PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        header: (context) =>
            _buildLedgerHeader(paidCount: paidCount, unpaidCount: unpaidCount),
        footer: (context) => ReportTheme.buildStandardFooter(
          context,
          branchName: institutionName,
        ),
        build: (context) => [
          _buildMasterTransactionTable(
            grandSubTotal: grandSubTotal,
            grandDiscount: grandDiscount,
            grandNetTotal: grandNetTotal,
            grandPaidTotal: grandPaidTotal,
            grandBalanceTotal: grandBalanceTotal,
          ),
          if (includeParameterBreakdown &&
              transactions.any((t) => t.feeBreakdown.isNotEmpty)) ...[
            pw.SizedBox(height: 18),
            _buildFeeParameterSubLedger(),
          ],
        ],
      ),
    );

    return doc.save();
  }

  pw.Widget _buildLedgerHeader({
    required int paidCount,
    required int unpaidCount,
  }) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 14),
      padding: const pw.EdgeInsets.only(bottom: 8),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: ReportTheme.primaryColor, width: 1.5),
        ),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(institutionName, style: ReportTheme.titleStyle),
              pw.SizedBox(height: 2),
              pw.Text(ledgerPeriodTitle, style: ReportTheme.subtitleStyle),
            ],
          ),
          pw.Row(
            children: [
              _buildBadge(
                'Paid Vouchers: $paidCount',
                ReportTheme.successTextColor,
              ),
              pw.SizedBox(width: 8),
              _buildBadge(
                'Unpaid Vouchers: $unpaidCount',
                ReportTheme.dangerTextColor,
              ),
            ],
          ),
        ],
      ),
    );
  }

  pw.Widget _buildBadge(String label, PdfColor color) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: color, width: 0.8),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3)),
      ),
      child: pw.Text(
        label,
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: pw.FontWeight.bold,
          color: color,
        ),
      ),
    );
  }

  pw.Widget _buildMasterTransactionTable({
    required double grandSubTotal,
    required double grandDiscount,
    required double grandNetTotal,
    required double grandPaidTotal,
    required double grandBalanceTotal,
  }) {
    return pw.Table(
      border: pw.TableBorder.all(
        color: ReportTheme.borderRuleColor,
        width: 0.5,
      ),
      columnWidths: const {
        0: pw.FixedColumnWidth(42), // VoucherNo
        1: pw.FixedColumnWidth(38), // RegID
        2: pw.FlexColumnWidth(2.2), // Student & Class
        3: pw.FixedColumnWidth(46), // ForMonth
        4: pw.FixedColumnWidth(52), // Due / Sub Date
        5: pw.FixedColumnWidth(54), // SubTotal
        6: pw.FixedColumnWidth(46), // Discount
        7: pw.FixedColumnWidth(54), // Net Total
        8: pw.FixedColumnWidth(54), // Paid
        9: pw.FixedColumnWidth(54), // Balance
      },
      children: [
        // Table Header
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: ReportTheme.tableHeaderBg),
          children: [
            _ledgerCell('V.No', isHeader: true, align: pw.Alignment.centerLeft),
            _ledgerCell(
              'RegID',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              'Student Name (Class)',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              'Month',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              'Sub. Date',
              isHeader: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              'SubTotal',
              isHeader: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              'Discount',
              isHeader: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              'Net Amt',
              isHeader: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              'Paid Amt',
              isHeader: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              'Balance',
              isHeader: true,
              align: pw.Alignment.centerRight,
            ),
          ],
        ),
        // Data Rows
        ...List.generate(transactions.length, (index) {
          final tx = transactions[index];
          final isEven = index.isEven;
          final dateLabel = tx.submissionDate != null
              ? ReportTheme.formatDate(tx.submissionDate)
              : (tx.dueDate != null
                    ? 'Due: ${ReportTheme.formatDate(tx.dueDate)}'
                    : 'Unpaid');

          return pw.TableRow(
            decoration: pw.BoxDecoration(
              color: isEven ? PdfColors.white : ReportTheme.tableRowAltBg,
            ),
            children: [
              _ledgerCell(tx.voucharNo, align: pw.Alignment.centerLeft),
              _ledgerCell('${tx.stuRegId}', align: pw.Alignment.centerLeft),
              _ledgerCell(
                '${tx.studentFullName} (${ClassNameDisplay.of(tx.className)})',
                align: pw.Alignment.centerLeft,
              ),
              _ledgerCell(tx.forMonth, align: pw.Alignment.centerLeft),
              _ledgerCell(dateLabel, align: pw.Alignment.centerLeft),
              _ledgerCell(
                ReportTheme.formatCurrency(tx.subTotal),
                align: pw.Alignment.centerRight,
              ),
              _ledgerCell(
                ReportTheme.formatCurrency(tx.discount),
                align: pw.Alignment.centerRight,
              ),
              _ledgerCell(
                ReportTheme.formatCurrency(tx.computedNetPayable),
                align: pw.Alignment.centerRight,
              ),
              _ledgerCell(
                ReportTheme.formatCurrency(tx.paidAmount),
                align: pw.Alignment.centerRight,
                textColor: tx.isPaid
                    ? ReportTheme.successTextColor
                    : ReportTheme.dangerTextColor,
              ),
              _ledgerCell(
                ReportTheme.formatCurrency(tx.balanceAmount),
                align: pw.Alignment.centerRight,
                textColor: tx.balanceAmount > 0.009
                    ? ReportTheme.dangerTextColor
                    : PdfColors.black,
              ),
            ],
          );
        }),
        // Auto-Calculated Summary Footer Row
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: ReportTheme.bannerBgColor),
          children: [
            _ledgerCell(
              'TOTAL',
              isFooter: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              '${transactions.length} Recs',
              isFooter: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell(
              'Grand Financial Totals',
              isFooter: true,
              align: pw.Alignment.centerLeft,
            ),
            _ledgerCell('-', isFooter: true, align: pw.Alignment.centerLeft),
            _ledgerCell('-', isFooter: true, align: pw.Alignment.centerLeft),
            _ledgerCell(
              ReportTheme.formatCurrency(grandSubTotal),
              isFooter: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              ReportTheme.formatCurrency(grandDiscount),
              isFooter: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              ReportTheme.formatCurrency(grandNetTotal),
              isFooter: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              ReportTheme.formatCurrency(grandPaidTotal),
              isFooter: true,
              align: pw.Alignment.centerRight,
            ),
            _ledgerCell(
              ReportTheme.formatCurrency(grandBalanceTotal),
              isFooter: true,
              align: pw.Alignment.centerRight,
            ),
          ],
        ),
      ],
    );
  }

  /// Aggregates VoucharDet fee parameters (FeeParamID / feeParameterID & Amount)
  pw.Widget _buildFeeParameterSubLedger() {
    final Map<int, String> paramNames = {};
    final Map<int, double> paramTotals = {};

    for (final tx in transactions) {
      for (final item in tx.feeBreakdown) {
        paramNames[item.feeParamId] = item.parameterTitle;
        paramTotals[item.feeParamId] =
            (paramTotals[item.feeParamId] ?? 0.0) + item.amount;
      }
    }

    final sortedParamIds = paramTotals.keys.toList()..sort();
    final double totalBreakdownSum = paramTotals.values.fold(
      0.0,
      (sum, val) => sum + val,
    );

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: const pw.BoxDecoration(
            color: ReportTheme.bannerBgColor,
            border: pw.Border(
              left: pw.BorderSide(color: ReportTheme.primaryColor, width: 3),
            ),
          ),
          child: pw.Text(
            'Voucher Detail Breakdown by Fee Parameter Head (VoucharDet)',
            style: ReportTheme.sectionBannerStyle,
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Table(
          border: pw.TableBorder.all(
            color: ReportTheme.borderRuleColor,
            width: 0.5,
          ),
          columnWidths: const {
            0: pw.FixedColumnWidth(80),
            1: pw.FlexColumnWidth(3),
            2: pw.FixedColumnWidth(110),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(
                color: ReportTheme.tableHeaderBg,
              ),
              children: [
                _ledgerCell(
                  'FeeParamID',
                  isHeader: true,
                  align: pw.Alignment.centerLeft,
                ),
                _ledgerCell(
                  'Fee Parameter Description',
                  isHeader: true,
                  align: pw.Alignment.centerLeft,
                ),
                _ledgerCell(
                  'Aggregated Amount',
                  isHeader: true,
                  align: pw.Alignment.centerRight,
                ),
              ],
            ),
            ...sortedParamIds.map((id) {
              return pw.TableRow(
                children: [
                  _ledgerCell('$id', align: pw.Alignment.centerLeft),
                  _ledgerCell(
                    paramNames[id] ?? 'Parameter #$id',
                    align: pw.Alignment.centerLeft,
                  ),
                  _ledgerCell(
                    ReportTheme.formatCurrency(paramTotals[id]),
                    align: pw.Alignment.centerRight,
                  ),
                ],
              );
            }),
            pw.TableRow(
              decoration: const pw.BoxDecoration(
                color: ReportTheme.bannerBgColor,
              ),
              children: [
                _ledgerCell(
                  'NET HEADS',
                  isFooter: true,
                  align: pw.Alignment.centerLeft,
                ),
                _ledgerCell(
                  'Total Gross Parameter Allocation',
                  isFooter: true,
                  align: pw.Alignment.centerLeft,
                ),
                _ledgerCell(
                  ReportTheme.formatCurrency(totalBreakdownSum),
                  isFooter: true,
                  align: pw.Alignment.centerRight,
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  pw.Widget _ledgerCell(
    String text, {
    bool isHeader = false,
    bool isFooter = false,
    required pw.Alignment align,
    PdfColor? textColor,
  }) {
    pw.TextStyle style = ReportTheme.tableCellStyle;
    if (isHeader) {
      style = ReportTheme.tableHeaderStyle;
    } else if (isFooter) {
      style = ReportTheme.tableFooterStyle;
    }
    if (textColor != null) {
      style = style.copyWith(color: textColor);
    }

    return pw.Container(
      alignment: align,
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: pw.Text(text, style: style),
    );
  }
}

// ============================================================================
// DATA MODELS: 3. CLASS PARAMETER FEES & BRANCH CONFIGURATION
// ============================================================================

class InstitutionBranchProfile {
  final String branchName; // InstBranch.BranchName
  final String branchAddress; // InstBranch.BranchAddress
  final String brContactPerson; // InstBranch.BrContactPerson
  final String brPrincipal; // InstBranch.BrPrincipal
  final String brPhone; // InstBranch.BrPhone
  final String brEmailAddress; // InstBranch.BrEmailAddress

  const InstitutionBranchProfile({
    required this.branchName,
    required this.branchAddress,
    required this.brContactPerson,
    required this.brPrincipal,
    required this.brPhone,
    required this.brEmailAddress,
  });

  factory InstitutionBranchProfile.fromMap(Map<String, dynamic> map) {
    return InstitutionBranchProfile(
      branchName:
          (map['BranchName'] ??
                  (BuildConfig.isAilyansEdition
                      ? 'Alams High School Mianwali'
                      : 'ByteWave School'))
              .toString(),
      branchAddress:
          (map['BranchAddress'] ??
                  (BuildConfig.isAilyansEdition ? 'Mianwali, Punjab' : ''))
              .toString(),
      brContactPerson: (map['BrContactPerson'] ?? 'Admin').toString(),
      brPrincipal: (map['BrPrincipal'] ?? 'Principal').toString(),
      brPhone: (map['BrPhone'] ?? 'N/A').toString(),
      brEmailAddress: (map['BrEmailAddress'] ?? 'N/A').toString(),
    );
  }
}

class ClassFeeParamItem {
  final int clsParamFeeId; // Cls_Param_Fee.Cls_Param_Fee_ID
  final int classId; // Class.ClassID
  final String className; // Class.CName
  final String feeYr; // Cls_Param_Fee.FeeYr
  final String paramDescription; // Cls_Param_Fee.ParamDescription
  final double allocatedAmount; // Baseline fee amount

  const ClassFeeParamItem({
    required this.clsParamFeeId,
    required this.classId,
    required this.className,
    required this.feeYr,
    required this.paramDescription,
    required this.allocatedAmount,
  });

  factory ClassFeeParamItem.fromMap(Map<String, dynamic> map) {
    return ClassFeeParamItem(
      clsParamFeeId:
          int.tryParse((map['Cls_Param_Fee_ID'] ?? '0').toString()) ?? 0,
      classId: int.tryParse((map['ClassID'] ?? '0').toString()) ?? 0,
      className: (map['CName'] ?? 'Uncategorized Class').toString(),
      feeYr: (map['FeeYr'] ?? 'Current').toString(),
      paramDescription: (map['ParamDescription'] ?? '').toString(),
      allocatedAmount:
          double.tryParse(
            (map['Amount'] ?? map['FeeAmount'] ?? '0').toString(),
          ) ??
          0.0,
    );
  }
}

// ============================================================================
// GENERATOR 3: ClassFeeParamGenerator
// ============================================================================

class ClassFeeParamGenerator {
  final InstitutionBranchProfile branchProfile;
  final List<ClassFeeParamItem> feeParameters;

  const ClassFeeParamGenerator({
    required this.branchProfile,
    required this.feeParameters,
  });

  Future<Uint8List> generatePdf({PdfPageFormat? pageFormat}) async {
    final doc = pw.Document(
      title: 'Class Parameter Fees Matrix - ${branchProfile.branchName}',
      author: branchProfile.branchName,
    );

    // Group parameters by ClassName + FeeYr for clean structural sections
    final Map<String, List<ClassFeeParamItem>> groupedByClass = {};
    for (final item in feeParameters) {
      final key = '${item.className}  (Fee Year: ${item.feeYr})';
      groupedByClass.putIfAbsent(key, () => []).add(item);
    }

    final double grandBaselineTotal = feeParameters.fold<double>(
      0.0,
      (sum, item) => sum + item.allocatedAmount,
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat ?? PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        header: (context) => _buildBranchHeader(),
        footer: (context) => ReportTheme.buildStandardFooter(
          context,
          branchName: branchProfile.branchName,
        ),
        build: (context) => [
          ...groupedByClass.entries.map(
            (entry) => _buildClassFeeGroupSection(entry.key, entry.value),
          ),
          pw.SizedBox(height: 10),
          _buildGrandBaselineFooter(grandBaselineTotal),
        ],
      ),
    );

    return doc.save();
  }

  pw.Widget _buildBranchHeader() {
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 16),
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: ReportTheme.bannerBgColor,
        border: pw.Border.all(color: ReportTheme.primaryColor, width: 1),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(branchProfile.branchName, style: ReportTheme.titleStyle),
              pw.Text(
                'CLASS PARAMETER FEES CONFIGURATION',
                style: const pw.TextStyle(
                  fontSize: 10,
                  fontWeight: pw.FontWeight.bold,
                  color: ReportTheme.secondaryColor,
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Address: ${branchProfile.branchAddress}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 4),
          pw.Divider(color: ReportTheme.borderRuleColor, height: 1),
          pw.SizedBox(height: 4),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Principal: ${branchProfile.brPrincipal}',
                style: const pw.TextStyle(
                  fontSize: 8.5,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.Text(
                'Contact Person: ${branchProfile.brContactPerson}',
                style: const pw.TextStyle(fontSize: 8.5),
              ),
              pw.Text(
                'Phone: ${branchProfile.brPhone}',
                style: const pw.TextStyle(fontSize: 8.5),
              ),
              pw.Text(
                'Email: ${branchProfile.brEmailAddress}',
                style: const pw.TextStyle(fontSize: 8.5),
              ),
            ],
          ),
        ],
      ),
    );
  }

  pw.Widget _buildClassFeeGroupSection(
    String groupTitle,
    List<ClassFeeParamItem> items,
  ) {
    final double classSubTotal = items.fold<double>(
      0.0,
      (sum, item) => sum + item.allocatedAmount,
    );

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
          margin: const pw.EdgeInsets.only(top: 8),
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: const pw.BoxDecoration(color: ReportTheme.primaryColor),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                groupTitle,
                style: const pw.TextStyle(
                  fontSize: 9.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
              ),
              pw.Text(
                'Parameters: ${items.length}',
                style: const pw.TextStyle(
                  fontSize: 8.5,
                  color: PdfColors.white,
                ),
              ),
            ],
          ),
        ),
        pw.Table(
          border: pw.TableBorder.all(
            color: ReportTheme.borderRuleColor,
            width: 0.5,
          ),
          columnWidths: const {
            0: pw.FixedColumnWidth(75), // Cls_Param_Fee_ID
            1: pw.FixedColumnWidth(70), // FeeYr
            2: pw.FlexColumnWidth(3), // ParamDescription
            3: pw.FixedColumnWidth(100), // Amount
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(
                color: ReportTheme.secondaryColor,
              ),
              children: [
                _paramCell(
                  'Param ID',
                  isHeader: true,
                  align: pw.Alignment.centerLeft,
                ),
                _paramCell(
                  'Fee Year',
                  isHeader: true,
                  align: pw.Alignment.centerLeft,
                ),
                _paramCell(
                  'Parameter Description',
                  isHeader: true,
                  align: pw.Alignment.centerLeft,
                ),
                _paramCell(
                  'Baseline Fee',
                  isHeader: true,
                  align: pw.Alignment.centerRight,
                ),
              ],
            ),
            ...List.generate(items.length, (idx) {
              final item = items[idx];
              return pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: idx.isEven
                      ? PdfColors.white
                      : ReportTheme.tableRowAltBg,
                ),
                children: [
                  _paramCell(
                    '${item.clsParamFeeId}',
                    align: pw.Alignment.centerLeft,
                  ),
                  _paramCell(item.feeYr, align: pw.Alignment.centerLeft),
                  _paramCell(
                    item.paramDescription,
                    align: pw.Alignment.centerLeft,
                  ),
                  _paramCell(
                    ReportTheme.formatCurrency(item.allocatedAmount),
                    align: pw.Alignment.centerRight,
                  ),
                ],
              );
            }),
            pw.TableRow(
              decoration: const pw.BoxDecoration(
                color: ReportTheme.bannerBgColor,
              ),
              children: [
                _paramCell(
                  'SUBTOTAL',
                  isFooter: true,
                  align: pw.Alignment.centerLeft,
                ),
                _paramCell('-', isFooter: true, align: pw.Alignment.centerLeft),
                _paramCell(
                  'Total Class Baseline Package',
                  isFooter: true,
                  align: pw.Alignment.centerLeft,
                ),
                _paramCell(
                  ReportTheme.formatCurrency(classSubTotal),
                  isFooter: true,
                  align: pw.Alignment.centerRight,
                ),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 6),
      ],
    );
  }

  pw.Widget _buildGrandBaselineFooter(double grandTotal) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: pw.BoxDecoration(
        color: ReportTheme.bannerBgColor,
        border: pw.Border.all(color: ReportTheme.primaryColor, width: 1),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'CUMULATIVE INSTITUTIONAL FEE MATRIX TOTAL (${feeParameters.length} Heads)',
            style: ReportTheme.tableFooterStyle,
          ),
          pw.Text(
            ReportTheme.formatCurrency(grandTotal),
            style: ReportTheme.tableFooterStyle.copyWith(fontSize: 10.5),
          ),
        ],
      ),
    );
  }

  pw.Widget _paramCell(
    String text, {
    bool isHeader = false,
    bool isFooter = false,
    required pw.Alignment align,
  }) {
    pw.TextStyle style = ReportTheme.tableCellStyle;
    if (isHeader) {
      style = ReportTheme.tableHeaderStyle;
    } else if (isFooter) {
      style = ReportTheme.tableFooterStyle;
    }

    return pw.Container(
      alignment: align,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: pw.Text(text, style: style),
    );
  }
}

// ============================================================================
// GENERATOR 4: ThreeCopyVouchersPdf (SCHOOL | BANK | STUDENT)
// ============================================================================

class ThreeCopyVouchersPdf {
  static Future<Uint8List> generate({
    required List<FeeReceiptView> vouchers,
    required String branchName,
    required String branchAddress,
    required String bankName,
    required String bankBranch,
    required String bankAcctNo,
    PdfPageFormat? pageFormat,
    Uint8List? logoBytes,
  }) async {
    logoBytes ??= await LogoRepository.loadPdfLogoBytes();
    final logoImage = LogoRepository.createPdfMemoryImage(logoBytes);
    final doc = pw.Document(
      title: 'Fee Vouchers - $branchName',
      author: branchName,
    );
    final activeFormat = pageFormat ?? PdfPageFormat.a4.landscape;
    final isLandscape = activeFormat.width > activeFormat.height;

    for (final v in vouchers) {
      if (isLandscape) {
        doc.addPage(
          pw.Page(
            pageFormat: activeFormat,
            margin: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            build: (ctx) => pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Expanded(
                  flex: 1,
                  child: _buildLandscapeCopy(
                    v: v,
                    copyLabel: 'BANK COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
                _buildCutSeparator(),
                pw.Expanded(
                  flex: 1,
                  child: _buildLandscapeCopy(
                    v: v,
                    copyLabel: 'SCHOOL COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
                _buildCutSeparator(),
                pw.Expanded(
                  flex: 1,
                  child: _buildLandscapeCopy(
                    v: v,
                    copyLabel: 'STUDENT COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
              ],
            ),
          ),
        );
      } else {
        // Portrait: 3 copies stacked vertically in a pw.Column
        doc.addPage(
          pw.Page(
            pageFormat: activeFormat,
            margin: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            build: (ctx) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Expanded(
                  flex: 1,
                  child: _buildPortraitCopy(
                    v: v,
                    copyLabel: 'BANK COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
                _buildHorizontalCutSeparator(),
                pw.Expanded(
                  flex: 1,
                  child: _buildPortraitCopy(
                    v: v,
                    copyLabel: 'SCHOOL COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
                _buildHorizontalCutSeparator(),
                pw.Expanded(
                  flex: 1,
                  child: _buildPortraitCopy(
                    v: v,
                    copyLabel: 'STUDENT COPY',
                    branchName: branchName,
                    branchAddress: branchAddress,
                    bankName: bankName,
                    bankBranch: bankBranch,
                    bankAcctNo: bankAcctNo,
                    logoImage: logoImage,
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }
    return doc.save();
  }

  static pw.Widget _buildCutSeparator() {
    return pw.Container(
      width: 8,
      margin: const pw.EdgeInsets.symmetric(horizontal: 2),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          right: pw.BorderSide(
            color: PdfColors.grey400,
            width: 0.6,
            style: pw.BorderStyle.dashed,
          ),
        ),
      ),
    );
  }

  static pw.Widget _buildHorizontalCutSeparator() {
    return pw.Container(
      height: 8,
      margin: const pw.EdgeInsets.symmetric(vertical: 2),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(
            color: PdfColors.grey400,
            width: 0.6,
            style: pw.BorderStyle.dashed,
          ),
        ),
      ),
    );
  }

  /// 3-line school header with logo
  static pw.Widget _buildSchoolHeader({
    required String branchName,
    required String branchAddress,
    pw.MemoryImage? logoImage,
  }) {
    final nameUpper = branchName.toUpperCase();
    String line1 = "AILYAN'S";
    String line2 = "HIGHER SECONDARY SCHOOL";
    String line3 = "MIANWALI";

    if (!nameUpper.contains('AILYAN')) {
      final words = branchName.trim().split(RegExp(r'\s+'));
      if (words.length >= 3) {
        line1 = words.first.toUpperCase();
        line2 = words.sublist(1).join(' ').toUpperCase();
      } else {
        line1 = branchName.toUpperCase();
        line2 = 'HIGHER SECONDARY SCHOOL';
      }
      line3 = branchAddress.isNotEmpty && branchAddress != '-'
          ? branchAddress.toUpperCase()
          : '';
    }

    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        if (logoImage != null)
          pw.Container(
            width: 34,
            height: 34,
            margin: const pw.EdgeInsets.only(right: 6),
            alignment: pw.Alignment.center,
            child: pw.Image(logoImage, fit: pw.BoxFit.contain),
          )
        else
          pw.Container(
            width: 34,
            height: 34,
            margin: const pw.EdgeInsets.only(right: 6),
            decoration: const pw.BoxDecoration(
              color: ReportTheme.primaryColor,
              borderRadius: pw.BorderRadius.all(pw.Radius.circular(3)),
            ),
            alignment: pw.Alignment.center,
            child: pw.Text(
              'AH',
              style: const pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
              ),
            ),
          ),
        pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            mainAxisSize: pw.MainAxisSize.min,
            children: [
              pw.Text(
                line1,
                style: const pw.TextStyle(
                  fontSize: 14.5,
                  fontWeight: pw.FontWeight.bold,
                  color: ReportTheme.primaryColor,
                ),
              ),
              pw.Text(
                line2,
                style: const pw.TextStyle(
                  fontSize: 11.0,
                  fontWeight: pw.FontWeight.bold,
                  color: ReportTheme.primaryColor,
                ),
              ),
              pw.Text(
                line3,
                style: const pw.TextStyle(
                  fontSize: 11.5,
                  fontWeight: pw.FontWeight.bold,
                  color: ReportTheme.primaryColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static pw.Widget _buildCopyHeaderBar(String copyLabel) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: const pw.BoxDecoration(
        color: ReportTheme.primaryColor,
        borderRadius: pw.BorderRadius.all(pw.Radius.circular(2)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Flexible(
            child: pw.Text(
              'FEE CHALLAN',
              style: const pw.TextStyle(
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
                letterSpacing: 0.5,
              ),
              maxLines: 1,
            ),
          ),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(
              horizontal: 5,
              vertical: 1.5,
            ),
            decoration: const pw.BoxDecoration(
              color: PdfColors.amber600,
              borderRadius: pw.BorderRadius.all(pw.Radius.circular(2)),
            ),
            child: pw.Text(
              copyLabel,
              style: const pw.TextStyle(
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.black,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildBankDetailsBox({
    required String bankName,
    required String bankBranch,
    required String branchName,
    required String bankAcctNo,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: pw.BoxDecoration(
        color: ReportTheme.bannerBgColor,
        border: pw.Border.all(color: PdfColors.blue200, width: 0.5),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            children: [
              pw.Expanded(
                flex: 3,
                child: pw.Text(
                  'Bank: $bankName',
                  style: const pw.TextStyle(
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.primaryColor,
                  ),
                  maxLines: 1,
                ),
              ),
              if (bankBranch.isNotEmpty) ...[
                pw.SizedBox(width: 6),
                pw.Expanded(
                  flex: 2,
                  child: pw.Text(
                    'Branch: $bankBranch',
                    style: const pw.TextStyle(
                      fontSize: 9.0,
                      color: PdfColors.grey700,
                    ),
                    textAlign: pw.TextAlign.right,
                    maxLines: 1,
                  ),
                ),
              ],
            ],
          ),
          pw.SizedBox(height: 1.5),
          pw.Text(
            'A/C Title: $branchName',
            style: const pw.TextStyle(fontSize: 9.0),
          ),
          pw.SizedBox(height: 1.5),
          pw.Row(
            children: [
              pw.Expanded(
                child: pw.RichText(
                  text: pw.TextSpan(
                    children: [
                      const pw.TextSpan(
                        text: 'A/C No: ',
                        style: pw.TextStyle(
                          fontSize: 9.0,
                          color: PdfColors.grey800,
                        ),
                      ),
                      pw.TextSpan(
                        text: bankAcctNo,
                        style: const pw.TextStyle(
                          fontSize: 10.0,
                          fontWeight: pw.FontWeight.bold,
                          color: ReportTheme.primaryColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildVoucherMetaStrip(FeeReceiptView v) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 2.5),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ReportTheme.borderRuleColor, width: 0.5),
        color: PdfColors.grey50,
      ),
      child: pw.Column(
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                flex: 3,
                child: pw.Align(
                  alignment: pw.Alignment.centerLeft,
                  child: pw.FittedBox(
                    fit: pw.BoxFit.scaleDown,
                    child: pw.Text(
                      'Challan No: ${v.voucherMasId}',
                      style: const pw.TextStyle(
                        fontSize: 15.0,
                        fontWeight: pw.FontWeight.bold,
                        color: ReportTheme.primaryColor,
                      ),
                      maxLines: 1,
                    ),
                  ),
                ),
              ),
              pw.SizedBox(width: 4),
              pw.Flexible(
                flex: 2,
                child: pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  alignment: pw.Alignment.centerRight,
                  child: pw.Text(
                    'Month: ${v.forMonth}',
                    style: const pw.TextStyle(
                      fontSize: 10.0,
                      fontWeight: pw.FontWeight.bold,
                    ),
                    textAlign: pw.TextAlign.right,
                    maxLines: 1,
                  ),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 1.5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                child: pw.Text(
                  'Issue: ${ReportTheme.formatDate(v.issueDate)}',
                  style: const pw.TextStyle(
                    fontSize: 9.5,
                    color: PdfColors.grey700,
                  ),
                  maxLines: 1,
                ),
              ),
              pw.SizedBox(width: 4),
              pw.Flexible(
                child: pw.Text(
                  'Due Date: ${ReportTheme.formatDate(v.dueDate)}',
                  style: const pw.TextStyle(
                    fontSize: 10.0,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.dangerTextColor,
                  ),
                  textAlign: pw.TextAlign.right,
                  maxLines: 1,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildStudentIdentityBox(FeeReceiptView v) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ReportTheme.borderRuleColor, width: 0.5),
        color: PdfColors.white,
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Student: ${v.studentName}',
            style: const pw.TextStyle(
              fontSize: 10.5,
              fontWeight: pw.FontWeight.bold,
            ),
            maxLines: 1,
          ),
          pw.SizedBox(height: 1.5),
          pw.Text(
            'Father: ${v.fatherName.isEmpty ? "N/A" : v.fatherName}',
            style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey800),
            maxLines: 1,
          ),
          pw.SizedBox(height: 1.5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Flexible(
                flex: 2,
                child: pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  alignment: pw.Alignment.centerLeft,
                  child: pw.Text(
                    'Class: ${(v.className != null && v.className!.trim().isNotEmpty) ? ClassNameDisplay.of(v.className) : "Unknown"}-${v.sectionName ?? "A"}',
                    style: const pw.TextStyle(fontSize: 9.0),
                    maxLines: 1,
                  ),
                ),
              ),
              pw.SizedBox(width: 4),
              pw.Flexible(
                child: pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  alignment: pw.Alignment.centerLeft,
                  child: pw.Text(
                    'Reg #: ${v.stuRegId}',
                    style: const pw.TextStyle(
                      fontSize: 9.0,
                      fontWeight: pw.FontWeight.bold,
                      color: ReportTheme.primaryColor,
                    ),
                    maxLines: 1,
                  ),
                ),
              ),
              if (v.rollNo != null) ...[
                pw.SizedBox(width: 4),
                pw.Flexible(
                  child: pw.FittedBox(
                    fit: pw.BoxFit.scaleDown,
                    alignment: pw.Alignment.centerLeft,
                    child: pw.Text(
                      'Roll No: ${v.rollNo}',
                      style: const pw.TextStyle(fontSize: 9.0),
                      maxLines: 1,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildFeeParticularsTable(List<FeeReceiptLineItem> items) {
    return pw.Table(
      border: pw.TableBorder.all(
        color: ReportTheme.borderRuleColor,
        width: 0.5,
      ),
      columnWidths: const {
        0: pw.FlexColumnWidth(3.2),
        1: pw.FlexColumnWidth(1.8),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: ReportTheme.tableHeaderBg),
          children: [
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 2.5,
              ),
              child: pw.Text(
                'Fee Particulars',
                style: const pw.TextStyle(
                  fontSize: 10.0,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
              ),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 2.5,
              ),
              child: pw.Text(
                'Amount (Rs.)',
                style: const pw.TextStyle(
                  fontSize: 10.0,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
                textAlign: pw.TextAlign.right,
              ),
            ),
          ],
        ),
        ...items.asMap().entries.map((entry) {
          final idx = entry.key;
          final li = entry.value;
          final isEven = idx % 2 == 0;
          return pw.TableRow(
            decoration: pw.BoxDecoration(
              color: isEven ? PdfColors.white : ReportTheme.tableRowAltBg,
            ),
            children: [
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 2,
                ),
                child: pw.Text(
                  FeeHeadDisplay.of(li.headName),
                  style: const pw.TextStyle(fontSize: 9.5),
                ),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 2,
                ),
                child: pw.Text(
                  ReportTheme.formatCurrency(li.amount),
                  style: const pw.TextStyle(fontSize: 9.5),
                  textAlign: pw.TextAlign.right,
                ),
              ),
            ],
          );
        }),
      ],
    );
  }

  static pw.Widget _buildFinancialSummary({
    required int grossTotal,
    required int discount,
    required int arrearsAmount,
    required int netPayable,
    int advanceDeducted = 0,
    required bool isFullyPaid,
    DateTime? paidDate,
    required int paidAmount,
  }) {
    final finalPayable = math.max(0, netPayable - advanceDeducted);
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ReportTheme.borderRuleColor, width: 0.5),
        color: PdfColors.grey50,
      ),
      child: pw.Column(
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                child: pw.Text(
                  'Gross Total:',
                  style: const pw.TextStyle(fontSize: 9.5),
                ),
              ),
              pw.Text(
                'Rs. ${ReportTheme.formatCurrency(grossTotal)}',
                style: const pw.TextStyle(fontSize: 9.5),
              ),
            ],
          ),
          if (discount > 0) ...[
            pw.SizedBox(height: 1),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'Less Concession / Discount:',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      color: ReportTheme.dangerTextColor,
                    ),
                  ),
                ),
                pw.Text(
                  '- Rs. ${ReportTheme.formatCurrency(discount)}',
                  style: const pw.TextStyle(
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.dangerTextColor,
                  ),
                ),
              ],
            ),
          ],
          if (arrearsAmount > 0) ...[
            pw.SizedBox(height: 1),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'Fee Arrears (Fees Baqayajat):',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      color: ReportTheme.dangerTextColor,
                    ),
                  ),
                ),
                pw.Text(
                  '+ Rs. ${ReportTheme.formatCurrency(arrearsAmount)}',
                  style: const pw.TextStyle(
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.dangerTextColor,
                  ),
                ),
              ],
            ),
          ],
          if (advanceDeducted > 0) ...[
            pw.SizedBox(height: 1),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'Advance Deducted:',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      color: ReportTheme.successTextColor,
                    ),
                  ),
                ),
                pw.Text(
                  '- Rs. ${ReportTheme.formatCurrency(advanceDeducted)}',
                  style: const pw.TextStyle(
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.successTextColor,
                  ),
                ),
              ],
            ),
          ],
          pw.Divider(
            color: ReportTheme.primaryColor,
            height: 4,
            thickness: 0.5,
          ),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: const pw.BoxDecoration(
              color: ReportTheme.bannerBgColor,
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'Net Payable (Within Due Date):',
                    style: const pw.TextStyle(
                      fontSize: 10.5,
                      fontWeight: pw.FontWeight.bold,
                      color: ReportTheme.primaryColor,
                    ),
                  ),
                ),
                pw.Text(
                  'Rs. ${ReportTheme.formatCurrency(finalPayable)}',
                  style: const pw.TextStyle(
                    fontSize: 11.0,
                    fontWeight: pw.FontWeight.bold,
                    color: ReportTheme.primaryColor,
                  ),
                ),
              ],
            ),
          ),
          if (isFullyPaid) ...[
            pw.SizedBox(height: 2),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 1.5,
              ),
              decoration: const pw.BoxDecoration(color: PdfColors.green50),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      'PAID: ${ReportTheme.formatDate(paidDate)}',
                      style: const pw.TextStyle(
                        fontSize: 9.5,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.green900,
                      ),
                    ),
                  ),
                  pw.Text(
                    'Rs. ${ReportTheme.formatCurrency(paidAmount)}',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.green900,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static pw.Widget _buildDepositInstructions() {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            '- Fee must be deposited in cash on or before the due date.',
            style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700),
          ),
          pw.Text(
            '- A late surcharge applies if deposited after the due date.',
            style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildSignatures() {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Flexible(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(width: 80, height: 0.5, color: PdfColors.black),
                pw.SizedBox(height: 2),
                pw.Text(
                  'Cashier Signature',
                  style: const pw.TextStyle(
                    fontSize: 8.0,
                    color: PdfColors.grey800,
                  ),
                ),
              ],
            ),
          ),
          pw.Flexible(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Container(width: 80, height: 0.5, color: PdfColors.black),
                pw.SizedBox(height: 2),
                pw.Text(
                  'Bank Stamp / Officer',
                  style: const pw.TextStyle(
                    fontSize: 8.0,
                    color: PdfColors.grey800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildBarcodeStrip(String voucherMasId) {
    return pw.Container(
      height: 19,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey100,
        border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Flexible(
            child: pw.Text(
              '|||| | ||| |||||| | || |||',
              style: pw.TextStyle(
                font: pw.Font.courier(),
                fontSize: 8,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey700,
              ),
              maxLines: 1,
            ),
          ),
          pw.Flexible(
            child: pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                '* $voucherMasId *',
                style: pw.TextStyle(
                  font: pw.Font.courier(),
                  fontSize: 10.5,
                  fontWeight: pw.FontWeight.bold,
                  letterSpacing: 1,
                  color: PdfColors.black,
                ),
                textAlign: pw.TextAlign.right,
                maxLines: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Phase L-10: defensively deduplicates line items by [FeeReceiptLineItem.
  /// feeParamId] (first-wins, summing Amount/Discount) so legacy or synced
  /// duplicate `VoucharDet` rows (same feeParameterID, different
  /// VoucharDetID) never print the same head twice on the 3-copy challan.
  static List<FeeReceiptLineItem> dedupeLineItems(
    List<FeeReceiptLineItem> items,
  ) {
    final byHead = <int, FeeReceiptLineItem>{};
    final order = <int>[];
    for (final item in items) {
      final existing = byHead[item.feeParamId];
      if (existing == null) {
        byHead[item.feeParamId] = item;
        order.add(item.feeParamId);
      } else {
        byHead[item.feeParamId] = FeeReceiptLineItem(
          feeParamId: item.feeParamId,
          headName: existing.headName,
          amount: existing.amount + item.amount,
          discount: existing.discount + item.discount,
        );
      }
    }
    return [for (final id in order) byHead[id]!];
  }

  static pw.Widget _buildLandscapeCopy({
    required FeeReceiptView v,
    required String copyLabel,
    required String branchName,
    required String branchAddress,
    required String bankName,
    required String bankBranch,
    required String bankAcctNo,
    pw.MemoryImage? logoImage,
  }) {
    // Phase L-10: dedupe BEFORE splitting arrears — duplicate Tuition rows
    // would otherwise print twice while VoucharMas.SubTotal sums them once.
    final dedupedItems = dedupeLineItems(v.lineItems);
    final arrearsAmount = dedupedItems
        .where((li) => li.headName.toLowerCase().contains('arrear'))
        .fold<int>(0, (sum, item) => sum + item.amount);

    final hasArrearsSummaryRow = arrearsAmount > 0;
    final particularsItems = hasArrearsSummaryRow
        ? dedupedItems
              .where((li) => !li.headName.toLowerCase().contains('arrear'))
              .toList()
        : dedupedItems;
    final grossTotal = v.subtotal - (hasArrearsSummaryRow ? arrearsAmount : 0);

    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 6),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ReportTheme.primaryColor, width: 0.8),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          _buildCopyHeaderBar(copyLabel),
          pw.SizedBox(height: 3),
          _buildSchoolHeader(
            branchName: branchName,
            branchAddress: branchAddress,
            logoImage: logoImage,
          ),
          pw.SizedBox(height: 3),
          _buildBarcodeStrip(v.voucherMasId),
          pw.SizedBox(height: 3),
          _buildBankDetailsBox(
            bankName: bankName,
            bankBranch: bankBranch,
            branchName: branchName,
            bankAcctNo: bankAcctNo,
          ),
          pw.SizedBox(height: 3),
          _buildVoucherMetaStrip(v),
          pw.SizedBox(height: 3),
          _buildStudentIdentityBox(v),
          pw.SizedBox(height: 3),
          _buildFeeParticularsTable(particularsItems),
          pw.SizedBox(height: 3),
          _buildFinancialSummary(
            grossTotal: grossTotal,
            discount: v.discount,
            arrearsAmount: arrearsAmount,
            netPayable: v.netPayable,
            advanceDeducted: v.advanceDeducted,
            isFullyPaid: v.isFullyPaid,
            paidDate: v.paidDate,
            paidAmount: v.paidAmount,
          ),
          pw.SizedBox(height: 2),
          if (_buildRemarksStrip(v.remarks) case final remarksWidget?) ...[
            remarksWidget,
            pw.SizedBox(height: 2),
          ],
          _buildDepositInstructions(),
          pw.Spacer(),
          _buildSignatures(),
        ],
      ),
    );
  }

  static pw.Widget _buildPortraitCopy({
    required FeeReceiptView v,
    required String copyLabel,
    required String branchName,
    required String branchAddress,
    required String bankName,
    required String bankBranch,
    required String bankAcctNo,
    pw.MemoryImage? logoImage,
  }) {
    // Phase L-10: dedupe BEFORE splitting arrears (same as landscape copy).
    final dedupedItems = dedupeLineItems(v.lineItems);
    final arrearsAmount = dedupedItems
        .where((li) => li.headName.toLowerCase().contains('arrear'))
        .fold<int>(0, (sum, item) => sum + item.amount);

    final hasArrearsSummaryRow = arrearsAmount > 0;
    final particularsItems = hasArrearsSummaryRow
        ? dedupedItems
              .where((li) => !li.headName.toLowerCase().contains('arrear'))
              .toList()
        : dedupedItems;
    final grossTotal = v.subtotal - (hasArrearsSummaryRow ? arrearsAmount : 0);

    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ReportTheme.primaryColor, width: 0.8),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          // Left Column: Header + Logo + Bank + Student Identity
          pw.Expanded(
            flex: 11,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                _buildCopyHeaderBar(copyLabel),
                pw.SizedBox(height: 3),
                _buildSchoolHeader(
                  branchName: branchName,
                  branchAddress: branchAddress,
                  logoImage: logoImage,
                ),
                pw.SizedBox(height: 3),
                _buildBankDetailsBox(
                  bankName: bankName,
                  bankBranch: bankBranch,
                  branchName: branchName,
                  bankAcctNo: bankAcctNo,
                ),
                pw.SizedBox(height: 3),
                _buildStudentIdentityBox(v),
              ],
            ),
          ),
          pw.SizedBox(width: 8),
          // Right Column: Metadata + Fees + Financial Summary + Signatures
          pw.Expanded(
            flex: 12,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                _buildVoucherMetaStrip(v),
                pw.SizedBox(height: 2),
                _buildFeeParticularsTable(particularsItems),
                pw.SizedBox(height: 2),
                _buildFinancialSummary(
                  grossTotal: grossTotal,
                  discount: v.discount,
                  arrearsAmount: arrearsAmount,
                  netPayable: v.netPayable,
                  advanceDeducted: v.advanceDeducted,
                  isFullyPaid: v.isFullyPaid,
                  paidDate: v.paidDate,
                  paidAmount: v.paidAmount,
                ),
                if (_buildRemarksStrip(v.remarks) case final remarksWidget?)
                  remarksWidget,
                pw.Spacer(),
                _buildSignatures(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget? _buildRemarksStrip(String? remarks) {
    final text = remarks?.trim() ?? '';
    if (text.isEmpty) return null;
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      margin: const pw.EdgeInsets.only(top: 2),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey100,
        border: pw.Border.all(color: PdfColors.grey400, width: 0.4),
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(1.5)),
      ),
      child: pw.Text(
        'Remarks: $text',
        maxLines: 2,
        overflow: pw.TextOverflow.clip,
        style: const pw.TextStyle(fontSize: 6.2, color: PdfColors.grey900),
      ),
    );
  }
}
