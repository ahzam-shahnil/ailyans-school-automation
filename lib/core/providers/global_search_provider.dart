import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/database.dart';
import '../utils/student_status_resolver.dart';

/// Hit for a student search result.
class StudentSearchHit {
  final int stuRegId;
  final String fullName;
  final String? fatherName;
  final String? className;
  final String? secName;
  final int? rollNo;
  final String? mobile;
  final bool isPresent;
  final StudentSchoolStatus schoolStatus;

  /// Shot 2a: father CNIC (or student B-Form when no CNIC is on file) so the
  /// omni-search subtitle can surface the ID document that was typed.
  final String? cnic;

  const StudentSearchHit({
    required this.stuRegId,
    required this.fullName,
    this.fatherName,
    this.className,
    this.secName,
    this.rollNo,
    this.mobile,
    required this.isPresent,
    StudentSchoolStatus? schoolStatus,
    this.cnic,
  }) : schoolStatus =
           schoolStatus ??
           (isPresent
               ? StudentSchoolStatus.active
               : StudentSchoolStatus.alumni);

  String get classSectionDisplay {
    final parts = <String>[];
    if (className != null && className!.isNotEmpty) parts.add(className!);
    if (secName != null && secName!.isNotEmpty) parts.add('Sec $secName');
    if (rollNo != null) parts.add('Roll #$rollNo');
    // Shot 2a: append the matched CNIC / B-Form to the result subtitle.
    if (cnic != null && cnic!.isNotEmpty) parts.add('CNIC: $cnic');
    return parts.isEmpty ? 'Not Enrolled' : parts.join(' - ');
  }
}

/// Hit for a fee voucher search result.
class VoucherSearchHit {
  final String voucherId;
  final int stuRegId;
  final String studentName;
  final String? className;
  final String forMonth;
  final String? sessionYr;
  final int subTotal;
  final int discount;
  final int paidAmt;
  final int netDue;
  final String isPaid; // 'Y', 'N', 'O'
  final DateTime? dueDate;

  const VoucherSearchHit({
    required this.voucherId,
    required this.stuRegId,
    required this.studentName,
    this.className,
    required this.forMonth,
    this.sessionYr,
    required this.subTotal,
    required this.discount,
    required this.paidAmt,
    required this.netDue,
    required this.isPaid,
    this.dueDate,
  });

  bool get isPaidStatus => isPaid == 'Y';
  bool get isRolledOver => isPaid == 'O';
  bool get isUnpaid => isPaid == 'N';

  String get statusLabel {
    if (isPaidStatus) return 'Paid';
    if (isRolledOver) return 'Rolled Over';
    return 'Unpaid';
  }
}

/// Hit for a teacher / staff search result.
class StaffSearchHit {
  final int teacherId;
  final String name;
  final String? fatherName;
  final String category;
  final String? subject;
  final String? phone;
  final bool isPresent;

  const StaffSearchHit({
    required this.teacherId,
    required this.name,
    this.fatherName,
    required this.category,
    this.subject,
    this.phone,
    required this.isPresent,
  });
}

/// Hit for a library book search result.
class BookSearchHit {
  final String bookId;
  final String bookName;
  final String? author;
  final String? publisher;
  final String? categoryName;
  final double? price;

  const BookSearchHit({
    required this.bookId,
    required this.bookName,
    this.author,
    this.publisher,
    this.categoryName,
    this.price,
  });
}

/// Combined container for omni-search hits across 4 categories.
class GlobalSearchResults {
  final String query;
  final List<StudentSearchHit> students;
  final List<VoucherSearchHit> vouchers;
  final List<StaffSearchHit> staff;
  final List<BookSearchHit> books;

  const GlobalSearchResults({
    required this.query,
    this.students = const [],
    this.vouchers = const [],
    this.staff = const [],
    this.books = const [],
  });

  const GlobalSearchResults.empty([String q = ''])
    : query = q,
      students = const [],
      vouchers = const [],
      staff = const [],
      books = const [];

  int get totalCount =>
      students.length + vouchers.length + staff.length + books.length;
}

/// Auto-disposing future provider executing omni-search across all 4 categories.
final globalSearchProvider = FutureProvider.autoDispose
    .family<GlobalSearchResults, String>((ref, rawQuery) async {
      final q = rawQuery.trim();
      if (q.isEmpty) {
        return const GlobalSearchResults(
          query: '',
          students: [],
          vouchers: [],
          staff: [],
          books: [],
        );
      }

      final db = await DatabaseService.instance.database;
      final pattern = '%${q.toLowerCase()}%';
      // Shot 2a: CNIC / B-Form search must match both the formatted
      // (`38302-1234567-1`) and the hyphen-free (`3830212345671`) spelling,
      // so the hyphens are stripped from the pattern before the LIKE test.
      final digitsPattern =
          '%${q.replaceAll('-', '').replaceAll(' ', '').toLowerCase()}%';

      final activeSessionYr =
          await StudentStatusResolver.resolveActiveSessionYr(db);
      final leavingPred =
          StudentStatusResolver.sqlAuthoritativeLeavingPredicate(
            stuRegIdExpr: 'sr.Stu_RegID',
          );

      // 1. Students — join strictly the active-session enrollment (never a
      // stale historical class) and check authoritative SchLeaving precedence.
      final studentRows = await db.rawQuery(
        '''
    SELECT sr.Stu_RegID, sr.NameFirst, sr.NameMiddle, sr.NameLast, sr.F_Name, sr.Mobile1,
           sr.CNIC_No, sr.B_Form_No,
           sc.ClassRollNo, sc.Present, c.CName, cs.SecName,
           ($leavingPred) AS is_alumni
    FROM Stu_Reg sr
    LEFT JOIN Student_Class sc ON sc.rowid = (
      SELECT sc2.rowid
      FROM Student_Class sc2
      WHERE sc2.Stu_RegID = sr.Stu_RegID
        AND sc2.SessionYr = ?
        AND COALESCE(sc2.Present, 1) = 1
      ORDER BY sc2.rowid DESC
      LIMIT 1
    )
    LEFT JOIN Class c ON c.ClassID = sc.ClassID
    LEFT JOIN ClassSec cs ON cs.ClassSecID = sc.ClassSecID
    WHERE LOWER(TRIM(COALESCE(sr.NameFirst,'') || ' ' || COALESCE(sr.NameMiddle,'') || ' ' || COALESCE(sr.NameLast,''))) LIKE ?
       OR LOWER(COALESCE(sr.F_Name,'')) LIKE ?
       OR CAST(sr.Stu_RegID AS TEXT) LIKE ?
       OR LOWER(COALESCE(sr.Mobile1,'')) LIKE ?
       OR REPLACE(COALESCE(sr.CNIC_No,''), '-', '') LIKE ?
       OR REPLACE(COALESCE(sr.B_Form_No,''), '-', '') LIKE ?
    GROUP BY sr.Stu_RegID
    ORDER BY CASE
        WHEN CAST(sr.Stu_RegID AS TEXT) = ? THEN 0
        WHEN CAST(sr.Stu_RegID AS TEXT) LIKE ? THEN 1
        ELSE 2
      END,
      sr.Stu_RegID DESC
    LIMIT 25
    ''',
        [
          activeSessionYr,
          pattern,
          pattern,
          pattern,
          pattern,
          digitsPattern,
          digitsPattern,
          q,
          pattern,
        ],
      );

      final students = studentRows.map((r) {
        final f = (r['NameFirst'] as String?)?.trim() ?? '';
        final m = (r['NameMiddle'] as String?)?.trim() ?? '';
        final l = (r['NameLast'] as String?)?.trim() ?? '';
        final full = [f, m, l].where((s) => s.isNotEmpty).join(' ');
        final hasActiveRow = (r['Present'] as num?)?.toInt() == 1;
        final isAlumni = ((r['is_alumni'] as num?)?.toInt() ?? 0) == 1;
        final schoolStatus = StudentStatusResolver.resolve(
          hasAuthoritativeLeaving: isAlumni,
          hasActiveSessionEnrollment: hasActiveRow,
        );
        final isEnrolledNow = schoolStatus == StudentSchoolStatus.active;

        return StudentSearchHit(
          stuRegId: (r['Stu_RegID'] as num).toInt(),
          fullName: full.isNotEmpty ? full : 'Student #${r['Stu_RegID']}',
          fatherName: (r['F_Name'] as String?)?.trim(),
          className: isEnrolledNow ? (r['CName'] as String?)?.trim() : null,
          secName: isEnrolledNow ? (r['SecName'] as String?)?.trim() : null,
          rollNo: isEnrolledNow ? (r['ClassRollNo'] as num?)?.toInt() : null,
          mobile: (r['Mobile1'] as String?)?.trim(),
          isPresent: isEnrolledNow,
          schoolStatus: schoolStatus,
          cnic: ((r['CNIC_No'] as String?)?.trim().isNotEmpty == true)
              ? (r['CNIC_No'] as String).trim()
              : (r['B_Form_No'] as String?)?.trim(),
        );
      }).toList();

      // 2. Vouchers
      // Shot 6k: GROUP BY vm.VoucherMasID guarantees one row per voucher even
      // if the join graph ever fans out through multi-enrollment students.
      final voucherRows = await db.rawQuery(
        '''
    SELECT vm.VoucherMasID, vm.Student_Class_StuRegID AS StuRegID, vm.ForMonth, vm.SessionYr,
           vm.SubTotal, COALESCE(vm.Discount, 0) AS Discount, COALESCE(vm.PaidAmt, 0) AS PaidAmt,
           vm.IsPaid, vm.DueDate, sr.NameFirst, sr.NameMiddle, sr.NameLast, c.CName
    FROM VoucharMas vm
    LEFT JOIN Stu_Reg sr ON sr.Stu_RegID = vm.Student_Class_StuRegID
    LEFT JOIN Class c ON c.ClassID = vm.ClassID
    WHERE LOWER(vm.VoucherMasID) LIKE ?
       OR CAST(vm.Student_Class_StuRegID AS TEXT) LIKE ?
       OR LOWER(COALESCE(vm.ForMonth,'')) LIKE ?
       OR LOWER(TRIM(COALESCE(sr.NameFirst,'') || ' ' || COALESCE(sr.NameMiddle,'') || ' ' || COALESCE(sr.NameLast,''))) LIKE ?
    GROUP BY vm.VoucherMasID
    ORDER BY SUBSTR(vm.VoucherMasID, 1, 4) DESC, vm.VoucherMasID DESC
    LIMIT 25
    ''',
        [pattern, pattern, pattern, pattern],
      );

      final vouchers = voucherRows.map((r) {
        final f = (r['NameFirst'] as String?)?.trim() ?? '';
        final m = (r['NameMiddle'] as String?)?.trim() ?? '';
        final l = (r['NameLast'] as String?)?.trim() ?? '';
        final full = [f, m, l].where((s) => s.isNotEmpty).join(' ');

        final subTotal = (r['SubTotal'] as num?)?.toInt() ?? 0;
        final discount = (r['Discount'] as num?)?.toInt() ?? 0;
        final paidAmt = (r['PaidAmt'] as num?)?.toInt() ?? 0;
        final isPaid = (r['IsPaid'] as String?)?.trim() ?? 'N';

        final netDue = isPaid == 'Y'
            ? 0
            : math.max(0, subTotal - discount - paidAmt);

        DateTime? dueDate;
        final dueRaw = r['DueDate'];
        if (dueRaw != null) {
          dueDate = DateTime.tryParse(dueRaw.toString());
        }

        return VoucherSearchHit(
          voucherId: (r['VoucherMasID'] as String?) ?? '',
          stuRegId: (r['StuRegID'] as num?)?.toInt() ?? 0,
          studentName: full.isNotEmpty ? full : 'Student #${r['StuRegID']}',
          className: (r['CName'] as String?)?.trim(),
          forMonth: (r['ForMonth'] as String?)?.trim() ?? '',
          sessionYr: (r['SessionYr'] as String?)?.trim(),
          subTotal: subTotal,
          discount: discount,
          paidAmt: paidAmt,
          netDue: netDue,
          isPaid: isPaid,
          dueDate: dueDate,
        );
      }).toList();

      // 3. Staff
      final staffRows = await db.rawQuery(
        '''
    SELECT TeacherID, TName, TFName, TCat, TSubject, TContactNo1, TIsPresent
    FROM Teachers
    WHERE LOWER(COALESCE(TName,'')) LIKE ?
       OR LOWER(COALESCE(TFName,'')) LIKE ?
       OR LOWER(COALESCE(TCat,'')) LIKE ?
       OR LOWER(COALESCE(TContactNo1,'')) LIKE ?
       OR CAST(TeacherID AS TEXT) LIKE ?
    ORDER BY TeacherID ASC
    LIMIT 20
    ''',
        [pattern, pattern, pattern, pattern, pattern],
      );

      final staff = staffRows.map((r) {
        return StaffSearchHit(
          teacherId: (r['TeacherID'] as num).toInt(),
          name: (r['TName'] as String?)?.trim() ?? 'Teacher #${r['TeacherID']}',
          fatherName: (r['TFName'] as String?)?.trim(),
          category: (r['TCat'] as String?)?.trim() ?? 'Teacher',
          subject: (r['TSubject'] as String?)?.trim(),
          phone: (r['TContactNo1'] as String?)?.trim(),
          isPresent: (r['TIsPresent'] as String?)?.trim().toUpperCase() == 'Y',
        );
      }).toList();

      // 4. Books
      final bookRows = await db.rawQuery(
        '''
    SELECT b.BookID, b.BookName, b.BAuthor, b.PulishedBy, b.BookPrice, s.SubjName AS CategoryName
    FROM Books b
    LEFT JOIN Subject s ON s.SubjID = b.BookCatSubj
    WHERE LOWER(COALESCE(b.BookName,'')) LIKE ?
       OR LOWER(COALESCE(b.BAuthor,'')) LIKE ?
       OR LOWER(COALESCE(b.PulishedBy,'')) LIKE ?
       OR CAST(b.BookID AS TEXT) LIKE ?
    ORDER BY b.BookID ASC
    LIMIT 20
    ''',
        [pattern, pattern, pattern, pattern],
      );

      final books = bookRows.map((r) {
        return BookSearchHit(
          bookId: r['BookID']?.toString() ?? '',
          bookName: (r['BookName'] as String?)?.trim() ?? 'Untitled Book',
          author: (r['BAuthor'] as String?)?.trim(),
          publisher: (r['PulishedBy'] as String?)?.trim(),
          categoryName: (r['CategoryName'] as String?)?.trim(),
          price: (r['BookPrice'] as num?)?.toDouble(),
        );
      }).toList();

      return GlobalSearchResults(
        query: q,
        students: students,
        vouchers: vouchers,
        staff: staff,
        books: books,
      );
    });
