import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/student.dart';
import '../../models/student_enrollment.dart';
import '../../models/student_voucher.dart';
import '../db/database.dart';
import '../db/delete_audit.dart';
import '../sync/node_id_allocator.dart';
import '../utils/biodata_pdf_generator.dart';
import '../utils/student_status_resolver.dart';
import '../utils/voucher_consolidation_helper.dart';

/// Aggregated data bundle for the 360-degree Student Profile Workstation.
class StudentProfileBundle {
  final Student student;
  final List<StudentEnrollment> enrollments;
  final List<StudentVoucher> vouchers;
  final int totalBilled;
  final int totalPaid;
  final int outstandingArrears;
  final int classRollNo;
  final String currentClassName;
  final String currentSectionName;
  final String fatherName;
  final String mobile1;
  final String feeBalanceSummary;

  /// Human-readable admission class name (e.g. `Play Group`, `Nursery`),
  /// resolved from Class.CName via COALESCE(sr.AdmInClass, sr.AdmClass) so the
  /// Biodossier never shows the raw numeric foreign key.
  final String? admittedClassName;
  final List<Map<String, dynamic>> advances;
  final List<Map<String, dynamic>> exams;
  final List<Map<String, dynamic>> attendance;
  final bool isEnrolled;

  /// Shot 2a: true when a school-leaving record (SchLeaving) exists for this
  /// student — the profile must surface `Alumni` / `Left` status and never
  /// present a stale active enrollment as `Active`.
  final bool hasLeftRecord;

  /// Phase L-7d: the student's full SchLeaving history (SLID, LeftDate,
  /// LeftClass + resolved class name, TermOfLeavign, Charactor, Remarks),
  /// newest SLID first. Read-only display data for the Enrollment History
  /// tab's School Leaving (SLC) History card — historical SLC records stay
  /// intact even when the student was later re-admitted.
  final List<Map<String, dynamic>> slcRecords;

  const StudentProfileBundle({
    required this.student,
    required this.enrollments,
    required this.vouchers,
    required this.totalBilled,
    required this.totalPaid,
    required this.outstandingArrears,
    required this.classRollNo,
    required this.currentClassName,
    required this.currentSectionName,
    required this.fatherName,
    required this.mobile1,
    required this.feeBalanceSummary,
    this.admittedClassName,
    required this.advances,
    required this.exams,
    required this.attendance,
    this.isEnrolled = true,
    this.hasLeftRecord = false,
    this.slcRecords = const [],
  });

  /// Canonical school standing resolved via [StudentStatusResolver].
  StudentSchoolStatus get schoolStatus => StudentStatusResolver.resolve(
    hasAuthoritativeLeaving: hasLeftRecord,
    hasActiveSessionEnrollment: isEnrolled,
  );
}

/// Provider managing active tab index on the student profile (0..6).
final selectedStudentTabProvider = StateProvider<int>((ref) => 0);

/// Provider controlling whether the student profile is in View Mode (false) or Edit Mode (true).
final studentEditModeProvider = StateProvider<bool>((ref) => false);

/// First four characters of a voucher id — the `yyMM` billing-month key
/// (`1710-4411` → `1710`). Matches SQL `SUBSTR(VoucherMasID, 1, 4)`.
String _voucherPrefix(String voucherMasId) {
  return voucherMasId.length <= 4 ? voucherMasId : voucherMasId.substring(0, 4);
}

/// Riverpod FutureProvider.family fetching all student profile data by registration ID.
///
/// G-10 Shot 10a: `.autoDispose` so the cached `StudentProfileBundle` is
/// dropped as soon as the profile screen unmounts. Re-opening a profile
/// therefore always re-queries local SQLite instead of serving the previous
/// visit's bundle (which could pre-date a pulled cloud delta, e.g. an edited
/// student name synced from another device).
final studentProfileProvider = FutureProvider.autoDispose
    .family<StudentProfileBundle, int>((ref, stuRegId) async {
      final db = await DatabaseService.instance.database;

      // 1. Fetch student demographic record, joining the admission class name.
      // `AdmInClass` (falling back to legacy `AdmClass`) is a foreign key into
      // Class; the LEFT JOIN resolves CName (e.g. `Play Group`) in one query so
      // the Biodossier shows the class name, never the raw ClassID.
      final studentRows = await db.rawQuery(
        '''
    SELECT sr.*, cAdm.CName AS AdmClassName
    FROM Stu_Reg sr
    LEFT JOIN Class cAdm ON cAdm.ClassID = COALESCE(sr.AdmInClass, sr.AdmClass)
    WHERE sr.Stu_RegID = ?
    LIMIT 1
    ''',
        [stuRegId],
      );

      if (studentRows.isEmpty) {
        throw Exception('Student not found');
      }

      final student = Student.fromMap(studentRows.first);
      final admittedClassName = studentRows.first['AdmClassName'] as String?;

      // 2. Fetch academic enrollment history
      final enrollmentRows = await db.rawQuery(
        '''
    SELECT sc.*, c.CName, cs.SecName 
    FROM Student_Class sc
    JOIN Class c ON sc.ClassID = c.ClassID
    LEFT JOIN ClassSec cs ON sc.ClassSecID = cs.ClassSecID
    WHERE sc.Stu_RegID = ?
    ORDER BY sc.SessionYr DESC
    ''',
        [stuRegId],
      );

      final enrollments = enrollmentRows
          .map((r) => StudentEnrollment.fromMap(r))
          .toList();

      // 5. School-leaving record (Shot 2a): the leaving workflow commits into
      // `SchLeaving` and deactivates the enrollment.
      //
      // Enrollment parity: `SchLeaving` keeps one row per student forever, so a
      // student who left and was later re-enrolled (bulk enrollment / promotion)
      // must not be flipped back to Alumni — or have their new `Student_Class`
      // row deactivated — just because a historical leaving row exists. The
      // leaving record is only authoritative when it is not followed by an
      // active enrollment in the same or a later session (the same
      // Present-first rule the Student Directory uses).
      //
      // Phase L-7d: this provider is a READ path (FutureProvider read on every
      // profile open). The Shot 2a reconciliation UPDATE that used to run here
      // (UPDATE Student_Class SET Present = 0, VGen = 'N' when hasLeftRecord)
      // was a silent write-on-read and is removed — status display below is
      // computed purely from the read-only resolver, and the only writers of
      // Student_Class remain the explicit leaving / enrollment / promotion
      // workflows.
      final activeSessionYr =
          await StudentStatusResolver.resolveActiveSessionYr(db);

      final leftRows = await db.query(
        'SchLeaving',
        where: 'StuRegID = ?',
        whereArgs: [stuRegId],
        limit: 1,
      );
      final hasLeftRecord = StudentStatusResolver.hasAuthoritativeLeavingRecord(
        hasLeavingRow: leftRows.isNotEmpty,
        leftDate: leftRows.isEmpty
            ? null
            : leftRows.first['LeftDate']?.toString(),
        enrollments: enrollments.map(
          (e) => (present: e.present, sessionYr: e.sessionYr),
        ),
      );

      // Phase L-7d: full SLC history for the Enrollment History tab. The
      // LEFT JOIN resolves the Class at Leaving name so the card never shows
      // a raw numeric ClassID.
      final slcRecords = (await db.rawQuery(
        '''
        SELECT sl.*, c.CName AS LeftClassName
        FROM SchLeaving sl
        LEFT JOIN Class c ON c.ClassID = sl.LeftClass
        WHERE sl.StuRegID = ?
        ORDER BY sl.SLID DESC
      ''',
        [stuRegId],
      )).map((r) => Map<String, dynamic>.from(r)).toList(growable: false);

      // Current-session enrollment ONLY (decouples prior-session rows so an
      // unenrolled active student never displays a stale historical class).
      final activeEnrollments = enrollments
          .where(
            (e) =>
                e.present == 1 && e.sessionYr.trim() == activeSessionYr.trim(),
          )
          .toList();
      final currentEnrollment = activeEnrollments.isNotEmpty
          ? activeEnrollments.first
          : null;
      final schoolStatus = StudentStatusResolver.resolve(
        hasAuthoritativeLeaving: hasLeftRecord,
        hasActiveSessionEnrollment: currentEnrollment != null,
      );
      final isEnrolled = schoolStatus == StudentSchoolStatus.active;
      final classRollNo = isEnrolled
          ? (currentEnrollment?.classRollNo ?? 0)
          : 0;
      final currentClassName = isEnrolled
          ? currentEnrollment!.className
          : 'Not Enrolled';
      final currentSectionName = isEnrolled
          ? currentEnrollment!.sectionName
          : '';

      // 3. Fetch vouchers with payment totals
      //
      // `VoucharMas` is the single source of truth for the bill (SubTotal,
      // Discount, IsPaid). Payments are reconciled exactly like
      // `LedgerReconciler`: cash = SUM(FeeTransaction.PaidAmount) and advances =
      // SUM(-StuAdv.AdvAmount) for negative rows linked by VoucherMasID.
      //
      // The old query LEFT JOINed FeeTransaction directly, so a voucher with
      // several installments produced one row per payment — duplicating the
      // ledger and inflating `totalBilled`. Aggregate per voucher here instead.
      final voucherRows = await db.rawQuery(
        '''
    SELECT vm.VoucherMasID, vm.VDate, vm.Student_Class_StuRegID, vm.SubTotal,
           vm.ForMonth, vm.ClassID, vm.Remarks, vm.Discount, vm.DueDate, vm.IsPaid,
           vm.SessionYr, COALESCE(vm.PaidAmt, 0) AS PaidAmt, vm.PaidDate
    FROM VoucharMas vm
    WHERE vm.Student_Class_StuRegID = ?
    ''',
        [stuRegId],
      );

      final cashRows = await db.rawQuery(
        '''
    SELECT ft.VoucharNo AS voucherMasId,
           COALESCE(SUM(ft.PaidAmount), 0) AS cashPaid,
           MAX(ft.SubmissionDate) AS lastSubmissionDate
    FROM FeeTransaction ft
    JOIN VoucharMas vm ON vm.VoucherMasID = ft.VoucharNo
    WHERE vm.Student_Class_StuRegID = ?
    GROUP BY ft.VoucharNo
    ''',
        [stuRegId],
      );
      final cashByVoucher = <String, ({int cashPaid, String? lastDate})>{
        for (final r in cashRows)
          r['voucherMasId'] as String: (
            cashPaid: (r['cashPaid'] as num?)?.toInt() ?? 0,
            lastDate: r['lastSubmissionDate'] as String?,
          ),
      };

      final advanceLedgerRows = await db.rawQuery(
        '''
    SELECT sa.VoucherMasID AS voucherMasId,
           COALESCE(SUM(-sa.AdvAmount), 0) AS advancePaid
    FROM StuAdv sa
    JOIN VoucharMas vm ON vm.VoucherMasID = sa.VoucherMasID
    WHERE vm.Student_Class_StuRegID = ? AND sa.AdvAmount < 0
    GROUP BY sa.VoucherMasID
    ''',
        [stuRegId],
      );
      final advanceByVoucher = <String, int>{
        for (final r in advanceLedgerRows)
          r['voucherMasId'] as String: (r['advancePaid'] as num?)?.toInt() ?? 0,
      };

      final vouchers = voucherRows.map((r) {
        final voucherId = r['VoucherMasID'] as String? ?? '';
        final cash = cashByVoucher[voucherId];
        final rawPaid =
            (cash?.cashPaid ?? 0) + (advanceByVoucher[voucherId] ?? 0);
        // `VoucharMas.PaidAmt` is the value LedgerReconciler writes (cash +
        // advance) and what the dashboard/defaulter read. Prefer it, but fall
        // back to the raw ledger when a legacy/unreconciled row still carries
        // 0 while its transactions/advances exist.
        final reconciledPaid = (r['PaidAmt'] as num?)?.toInt() ?? 0;
        final paid = reconciledPaid > rawPaid ? reconciledPaid : rawPaid;
        final map = Map<String, dynamic>.from(r);
        if (paid > 0) {
          map['PaidAmount'] = paid;
        }
        final lastDate = cash?.lastDate;
        final fallbackDate = r['PaidDate'] as String?;
        final paidDate = (lastDate != null && lastDate.isNotEmpty)
            ? lastDate
            : fallbackDate;
        if (paidDate != null && paidDate.isNotEmpty) {
          map['SubmissionDate'] = paidDate;
        }
        return StudentVoucher.fromMap(map);
      }).toList();

      // 4. Financial calculations
      // Shot 2a (Ailyans production `#4810 Ahzam Shah`): the old query billed
      // `SubTotal` while payments settled `SubTotal - Discount`, so every
      // discounted voucher reported a phantom outstanding balance equal to its
      // concession (voucher 2610-4810: SubTotal 4500, Discount 1000, 3500 paid
      // → falsely "Rs. 1,000 outstanding"). Each voucher's unpaid balance is
      // MAX(0, SubTotal - Discount - Paid), and a voucher marked settled
      // (`IsPaid = 'Y'`) can never contribute arrears.
      final consolidatedOverdueIds = await findConsolidatedOverdueVoucherIds(
        db,
        stuRegId,
      );

      int totalBilled = 0; // net billable = SubTotal - Discount
      int totalPaid = 0;
      int outstandingArrears = 0;

      for (final v in vouchers) {
        final net = v.subtotal - v.discount;
        final paid = v.paidAmount ?? 0;
        final isSupersededOverdue =
            v.isPaid == 'O' && consolidatedOverdueIds.contains(v.voucherMasId);
        final balance = (v.isPaid == 'Y' || isSupersededOverdue)
            ? 0
            : (net - paid > 0 ? net - paid : 0);
        totalBilled += net;
        totalPaid += paid;
        outstandingArrears += balance;
      }

      // Ledger order: newest billing month first (the yyMM prefix is the
      // authoritative month key), then issue date DESC parsed with the same
      // flexible parser used by reports — legacy `MM/DD/YY` values would sort
      // incorrectly as raw strings.
      vouchers.sort((a, b) {
        final prefixCmp = _voucherPrefix(b.voucherMasId)
            .compareTo(_voucherPrefix(a.voucherMasId));
        if (prefixCmp != 0) return prefixCmp;
        final dateCmp = b.vDate.compareTo(a.vDate);
        if (dateCmp != 0) return dateCmp;
        return b.voucherMasId.compareTo(a.voucherMasId);
      });

      final currencyFormat = NumberFormat('#,##0');

      final feeBalanceSummary = outstandingArrears <= 0
          ? 'Rs. 0.00 (All clear)'
          : 'Rs. ${currencyFormat.format(outstandingArrears)} outstanding';

      // 5b. Fetch Advances
      final advanceRows = await db.query(
        'StuAdv',
        where: 'StuRegID = ?',
        whereArgs: [stuRegId],
        orderBy: 'Date DESC',
      );

      // 6. Fetch Exams
      final examRows = await db.rawQuery(
        '''
    SELECT em.ExamMasID, em.ExamInfoID, em.ExTermID, em.ClassID, em.ClassSecID,
           em.Stu_RegID, em.SessionYr, et.TermName,
           ed.ObtainedMarks, ed.TotalMarks
    FROM ExamMas em
    LEFT JOIN ExamTerm et ON em.ExTermID = et.ExTermID
    LEFT JOIN ExamDet ed ON em.ExamMasID = ed.ExamMasID
    WHERE em.Stu_RegID = ?
    ORDER BY em.SessionYr DESC
    ''',
        [stuRegId],
      );

      // 7. Fetch Attendance
      final attendanceRows = await db.rawQuery(
        '''
    SELECT ad.AttDetID, ad.AttMasID, ad.Stu_RegID, ad.AttStatus,
           ad.AttRemarks, am.AttDate, am.StudySessionYr
    FROM AttDet ad
    JOIN AttMas am ON ad.AttMasID = am.AttMasID
    WHERE ad.Stu_RegID = ?
    ORDER BY am.AttDate DESC
    ''',
        [stuRegId],
      );

      return StudentProfileBundle(
        student: student,
        enrollments: enrollments,
        vouchers: vouchers,
        totalBilled: totalBilled,
        totalPaid: totalPaid,
        outstandingArrears: outstandingArrears,
        classRollNo: classRollNo,
        currentClassName: currentClassName,
        currentSectionName: currentSectionName,
        fatherName: student.fName ?? '—',
        mobile1: student.mobile1 ?? '—',
        feeBalanceSummary: feeBalanceSummary,
        admittedClassName: admittedClassName,
        advances: advanceRows,
        exams: examRows,
        attendance: attendanceRows,
        isEnrolled: isEnrolled,
        hasLeftRecord: hasLeftRecord,
        slcRecords: slcRecords,
      );
    });

/// Function signature for saving an updated student profile to persistence.
typedef StudentProfileSaver = Future<void> Function(Student student);

/// Riverpod provider delivering the profile saving function.
final studentProfileSaverProvider = Provider<StudentProfileSaver>((ref) {
  return (student) => saveStudentProfile(student);
});

/// Helper to persist modified student record to SQLite.
Future<void> saveStudentProfile(Student updatedStudent) async {
  final db = await DatabaseService.instance.database;
  await db.update(
    'Stu_Reg',
    updatedStudent.toMap(),
    where: 'Stu_RegID = ?',
    whereArgs: [updatedStudent.stuRegId],
  );
}

/// Builds student biodata print model from profile bundle, SQLite enrollments and fee vouchers.
Future<StudentBiodataPrintData> buildBiodataPrintData(
  int stuRegId,
  WidgetRef ref,
) async {
  // Read the bundle from studentProfileProvider.family(stuRegId).future
  final bundle = await ref.read(studentProfileProvider(stuRegId).future);

  final student = bundle.student;
  final enrollments = bundle.enrollments;

  // Load fee summary
  final db = await DatabaseService.instance.database;
  final feeRows = await db.rawQuery(
    '''
    SELECT COALESCE(SUM(SubTotal - COALESCE(Discount, 0)), 0) as total_billed,
           COALESCE(SUM(COALESCE(PaidAmt, 0)), 0) as total_paid
    FROM VoucharMas WHERE Student_Class_StuRegID = ?
    ''',
    [stuRegId],
  );
  final feeTotalBilled = (feeRows.first['total_billed'] as int?) ?? 0;
  final feeTotalPaid = (feeRows.first['total_paid'] as int?) ?? 0;
  final feeBalance = feeTotalBilled - feeTotalPaid;

  // Admission class name already resolved by the bundle's
  // `LEFT JOIN Class cAdm ON cAdm.ClassID = COALESCE(sr.AdmInClass, sr.AdmClass)`
  // query — same source the SLC/report generator uses.
  final admClassName = bundle.admittedClassName;

  // Resolve currentClassSection (active enrollment)
  String currentClassSection = 'Not Enrolled';
  final currentEnrollment = enrollments.where((e) => e.isActive).toList();
  if (currentEnrollment.isNotEmpty) {
    final e = currentEnrollment.first;
    currentClassSection = '${e.className}-${e.sectionName}';
  } else if (enrollments.isNotEmpty) {
    final e = enrollments.first;
    currentClassSection = '${e.className}-${e.sectionName}';
  }

  return StudentBiodataPrintData(
    stuRegId: stuRegId,
    studentName: student.fullName,
    nameMiddle: student.nameMiddle,
    dob: student.dob,
    sex: student.sex,
    religion: student.religion,
    nationality: student.nationality,
    bFormNo: student.bFormNo,
    photoPath: student.photoPath,
    fatherName: student.fName,
    cnicNo: student.cnicNo,
    occupation: student.occupation,
    mobile1: student.mobile1,
    mobile2: student.mobile2,
    phoneOffice: student.phoneOffice,
    phoneRes: student.phoneRes,
    emerContName: student.emerContName,
    emerContMobile: student.emerContMobile,
    pAddress: student.pAddress,
    tAddress: student.tAddress,
    pSchool: student.pSchool,
    pClass: student.pClass,
    slCertificate: student.slCertificate,
    admInClass: student.admInClass,
    admClassName: admClassName,
    doAdmission: student.doAdmission,
    discount: student.discount,
    vmDiscount: student.vmDiscount,
    fullDiscount: student.fullDiscount,
    officeFile: student.officeFile,
    remarks: student.remarls,
    enrollmentHistory: enrollments
        .map(
          (e) => StudentEnrollmentHistoryRow(
            sessionYr: e.sessionYr,
            className: e.className,
            sectionName: e.sectionName,
            classRollNo: e.classRollNo,
            isPresent: e.present == 1,
          ),
        )
        .toList(),
    feeTotalBilled: feeTotalBilled,
    feeTotalPaid: feeTotalPaid,
    feeBalance: feeBalance,
    currentClassSection: currentClassSection,
  );
}

// ─────────────────────────────────────────────────────────────────────────
// Shot 2a — Mutations: voucher delete, concession settings, student purge.
// Sync note: `_sync_outbox` AFTER DELETE triggers (Migration 009) capture
// tombstones automatically for every synced table touched below, as long as
// the writes run with `is_applying_remote = 0` (the default for local UX).
// ─────────────────────────────────────────────────────────────────────────

/// Deletes one voucher and all of its dependent rows (payment transactions,
/// voucher details, master row) inside a single transaction. Returns true if
/// the master row was removed.
Future<bool> deleteStudentVoucher(String voucherMasId) async {
  final db = await DatabaseService.instance.database;
  int deleted = 0;
  await db.transaction((txn) async {
    final ownerRows = await txn.rawQuery(
      'SELECT Student_Class_StuRegID FROM VoucharMas WHERE VoucherMasID = ? LIMIT 1',
      [voucherMasId],
    );
    final stuRegId = ownerRows.isNotEmpty
        ? (ownerRows.first['Student_Class_StuRegID'] as num?)?.toInt()
        : null;
    await txn.rawDelete(
      'DELETE FROM StuAdv WHERE VoucherMasID = ? AND AdvAmount < 0',
      [voucherMasId],
    );
    await txn.rawDelete('DELETE FROM FeeTransaction WHERE VoucharNo = ?', [
      voucherMasId,
    ]);
    await txn.rawDelete('DELETE FROM VoucharDet WHERE VoucharMasID = ?', [
      voucherMasId,
    ]);
    deleted = await txn.rawDelete(
      'DELETE FROM VoucharMas WHERE VoucherMasID = ?',
      [voucherMasId],
    );
    if (deleted > 0 && stuRegId != null) {
      await restoreOrphanedRolledOverVouchers(txn, [stuRegId]);
    }
  });
  return deleted > 0;
}

/// Persists the Fee Concessions & Advance Credit panel onto `Stu_Reg`
/// (`Discount` = monthly tuition concession, `VMDiscount` = voucher
/// adjustment credit, `FullDiscount` = 100% free-ship waiver flag).
Future<void> updateStudentConcessions({
  required int stuRegId,
  required double tuitionConcession,
  required int voucherAdjustmentCredit,
  required int fullFeeWaiver,
}) async {
  final db = await DatabaseService.instance.database;
  await db.update(
    'Stu_Reg',
    {
      'Discount': tuitionConcession,
      'VMDiscount': voucherAdjustmentCredit,
      'FullDiscount': fullFeeWaiver,
    },
    where: 'Stu_RegID = ?',
    whereArgs: [stuRegId],
  );
}

/// Records a positive advance-credit deposit into `StuAdv`.
Future<void> addStudentAdvanceCredit({
  required int stuRegId,
  required int amount,
  required DateTime date,
  String depositedBy = 'Office',
}) async {
  final db = await DatabaseService.instance.database;
  await db.transaction((txn) async {
    final nextAdvId = await NodeIdAllocator.allocateInTransaction(
      txn,
      tableName: 'StuAdv',
      pkColumn: 'StuAdvID',
    );
    await txn.insert('StuAdv', {
      'StuAdvID': nextAdvId,
      'StuRegID': stuRegId,
      'AdvAmount': amount,
      'MOP': 'Cash',
      'Date': DateFormat('yyyy-MM-dd').format(date),
      'DepositedBy': depositedBy,
      'Detail': 'Advance fee credit deposited from student profile',
    });
  });
}

/// Shot 2c: updates an existing advance-credit row in `StuAdv`.
Future<void> updateStudentAdvance({
  required int stuAdvId,
  required int stuRegId,
  required int amount,
  required DateTime date,
  String depositedBy = 'Office',
  String? remarks,
}) async {
  final db = await DatabaseService.instance.database;
  await db.update(
    'StuAdv',
    {
      'AdvAmount': amount,
      'Date': DateFormat('yyyy-MM-dd').format(date),
      'DepositedBy': depositedBy,
      'Detail': (remarks == null || remarks.trim().isEmpty)
          ? 'Advance fee credit updated from student profile'
          : remarks.trim(),
    },
    where: 'StuAdvID = ? AND StuRegID = ?',
    whereArgs: [stuAdvId, stuRegId],
  );
}

/// Shot 2c: deletes an advance-credit row from `StuAdv`. AFTER DELETE
/// triggers (Migration 009) capture the sync tombstone automatically.
Future<void> deleteStudentAdvance({
  required int stuAdvId,
  required int stuRegId,
}) async {
  final db = await DatabaseService.instance.database;
  await db.delete(
    'StuAdv',
    where: 'StuAdvID = ? AND StuRegID = ?',
    whereArgs: [stuAdvId, stuRegId],
  );
}

/// Permanently deletes a student and every dependent record inside one
/// transaction: fee transactions, voucher details, voucher masters,
/// attendance detail rows, school-leaving record, exam marks, advance
/// credits, enrollments, and finally the `Stu_Reg` demographic row.
///
/// Phase K-6-c item 4: additive audit instrumentation. [auditAttemptId] is
/// the `_delete_audit` row the call site recorded after the type-DELETE
/// dialog; direct invocations (null) self-record a 'confirmed' row at
/// entry. The DELETE statements and their order are UNCHANGED. Outcome
/// marks run OUTSIDE the delete transaction (a 'failed' record survives
/// the ROLLBACK) and every audit call is wrapped in its own swallowing
/// try/catch — an audit failure must never alter the delete outcome.
/// Error propagation is unchanged: exceptions rethrow to the caller.
Future<void> permanentlyDeleteStudent(
  int stuRegId, {
  int? auditAttemptId,
}) async {
  final db = await DatabaseService.instance.database;

  int? attemptId = auditAttemptId;
  if (attemptId == null) {
    try {
      attemptId = await recordDeleteConfirmed(db, stuRegId: stuRegId);
    } catch (e) {
      debugPrint('[delete-audit] self-confirm insert failed: $e');
    }
  }

  try {
    await db.transaction((txn) async {
      final voucherRows = await txn.rawQuery(
        'SELECT VoucherMasID FROM VoucharMas WHERE Student_Class_StuRegID = ?',
        [stuRegId],
      );
      final voucherIds = voucherRows
          .map((r) => r['VoucherMasID'] as String)
          .toList(growable: false);
      if (voucherIds.isNotEmpty) {
        final placeholders = List.filled(voucherIds.length, '?').join(',');
        await txn.rawDelete(
          'DELETE FROM FeeTransaction WHERE VoucharNo IN ($placeholders)',
          voucherIds,
        );
        await txn.rawDelete(
          'DELETE FROM VoucharDet WHERE VoucharMasID IN ($placeholders)',
          voucherIds,
        );
      }
      await txn.rawDelete(
        'DELETE FROM VoucharMas WHERE Student_Class_StuRegID = ?',
        [stuRegId],
      );
      await txn.rawDelete('DELETE FROM AttDet WHERE Stu_RegID = ?', [stuRegId]);
      await txn.rawDelete('DELETE FROM SchLeaving WHERE StuRegID = ?', [
        stuRegId,
      ]);
      final examRows = await txn.rawQuery(
        'SELECT ExamMasID FROM ExamMas WHERE Stu_RegID = ?',
        [stuRegId],
      );
      final examIds = examRows
          .map((r) => r['ExamMasID'] as num)
          .toList(growable: false);
      if (examIds.isNotEmpty) {
        final placeholders = List.filled(examIds.length, '?').join(',');
        await txn.rawDelete(
          'DELETE FROM ExamDet WHERE ExamMasID IN ($placeholders)',
          examIds,
        );
      }
      await txn.rawDelete('DELETE FROM ExamMas WHERE Stu_RegID = ?', [
        stuRegId,
      ]);
      await txn.rawDelete('DELETE FROM StuAdv WHERE StuRegID = ?', [stuRegId]);
      await txn.rawDelete(
        'DELETE FROM Sibling_Links WHERE Stu1_RegID = ? OR Stu2_RegID = ?',
        [stuRegId, stuRegId],
      );
      await txn.rawDelete('DELETE FROM Student_Class WHERE Stu_RegID = ?', [
        stuRegId,
      ]);
      await txn.rawDelete('DELETE FROM Stu_Reg WHERE Stu_RegID = ?', [
        stuRegId,
      ]);
    });
    // Outcome writes happen AFTER the transaction committed (outside it).
    if (attemptId != null) {
      try {
        await markDeleteSuccess(db, attemptId);
      } catch (e) {
        debugPrint('[delete-audit] success mark failed: $e');
      }
    }
  } catch (e) {
    // Outcome writes happen OUTSIDE the rolled-back delete transaction, so
    // the 'failed' record survives the ROLLBACK. The original error still
    // rethrows — the screen's catch/SnackBar behavior is untouched.
    if (attemptId != null) {
      try {
        await markDeleteFailed(db, attemptId, e);
      } catch (e2) {
        debugPrint('[delete-audit] failure mark failed: $e2');
      }
    }
    rethrow;
  }
}
