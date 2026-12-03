import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Canonical enrollment standing shared across Students Directory, Student
/// Profile, Global Omni-Search, and Voucher Cohort selection.
enum StudentSchoolStatus {
  active,
  unenrolled,
  alumni;

  /// User-facing status badge label.
  String get label => switch (this) {
    StudentSchoolStatus.active => 'Active',
    StudentSchoolStatus.unenrolled => 'Active • Unenrolled',
    StudentSchoolStatus.alumni => 'Alumni',
  };

  /// Student Directory SQL / filter value.
  String get directoryValue => switch (this) {
    StudentSchoolStatus.active => 'Active',
    StudentSchoolStatus.unenrolled => 'Unenrolled',
    StudentSchoolStatus.alumni => 'Left',
  };
}

/// Single source of truth for resolving active academic session, authoritative
/// school-leaving standing, and unified student standing (`Alumni` > `Active` >
/// `Active • Unenrolled`).
class StudentStatusResolver {
  const StudentStatusResolver._();

  /// Extracts the first four-digit year from a session (`2026-27`,
  /// `2017-2018`) or date (`2020-04-10`, `04/10/2020`).
  static int? extractFourDigitYear(dynamic value) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    final match = RegExp(r'(\d{4})').firstMatch(text);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// Resolves the canonical current academic session from
  /// `app_config.default_session_yr`, falling back on unconfigured test
  /// fixtures to the latest active `Student_Class` session or `'2017-2018'`.
  static Future<String> resolveActiveSessionYr(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT config_value FROM app_config "
      "WHERE config_key = 'default_session_yr' LIMIT 1",
    );
    final configured = rows.isEmpty
        ? null
        : (rows.first['config_value'] as String?)?.trim();
    if (configured != null && configured.isNotEmpty) {
      return configured;
    }

    final latest = await db.rawQuery(
      'SELECT SessionYr FROM Student_Class WHERE COALESCE(Present, 1) = 1 '
      "AND SessionYr IS NOT NULL AND TRIM(SessionYr) != '' "
      'GROUP BY SessionYr ORDER BY SessionYr DESC LIMIT 1',
    );
    if (latest.isNotEmpty) {
      final yr = (latest.first['SessionYr'] as String?)?.trim();
      if (yr != null && yr.isNotEmpty) return yr;
    }
    return '2017-2018';
  }

  /// Precedence #1: `SchLeaving` row is authoritative unless followed by an
  /// active (`Present = 1`) re-enrollment in a strictly later session year (or
  /// any `Present = 1` enrollment if `LeftDate` carries no 4-digit year).
  static bool hasAuthoritativeLeavingRecord({
    required bool hasLeavingRow,
    String? leftDate,
    Iterable<({int present, String sessionYr})> enrollments = const [],
  }) {
    if (!hasLeavingRow) return false;
    final leavingYear = extractFourDigitYear(leftDate);
    if (leavingYear == null) {
      return !enrollments.any((e) => e.present == 1);
    }
    final reEnrolledLater = enrollments.any(
      (e) =>
          e.present == 1 &&
          (extractFourDigitYear(e.sessionYr) ?? 0) > leavingYear,
    );
    return !reEnrolledLater;
  }

  /// Canonical standing precedence:
  /// 1. `hasAuthoritativeLeaving` -> `Alumni`
  /// 2. `hasActiveSessionEnrollment` -> `Active`
  /// 3. Otherwise -> `Active • Unenrolled`
  static StudentSchoolStatus resolve({
    required bool hasAuthoritativeLeaving,
    required bool hasActiveSessionEnrollment,
  }) {
    if (hasAuthoritativeLeaving) return StudentSchoolStatus.alumni;
    if (hasActiveSessionEnrollment) return StudentSchoolStatus.active;
    return StudentSchoolStatus.unenrolled;
  }

  /// Parses [StudentSchoolStatus] from a Directory status string (`'Active'`,
  /// `'Unenrolled'`, `'Left'`).
  static StudentSchoolStatus fromDirectoryStatus(String? status) {
    switch (status?.trim().toLowerCase()) {
      case 'active':
        return StudentSchoolStatus.active;
      case 'unenrolled':
        return StudentSchoolStatus.unenrolled;
      default:
        return StudentSchoolStatus.alumni;
    }
  }

  /// SQLite `EXISTS (...)` predicate mirroring [hasAuthoritativeLeavingRecord]
  /// for a row identified by [stuRegIdExpr].
  static String sqlAuthoritativeLeavingPredicate({
    String stuRegIdExpr = 'sr.Stu_RegID',
  }) {
    return '''
      EXISTS (
        SELECT 1 FROM SchLeaving sl_chk
        WHERE sl_chk.StuRegID = $stuRegIdExpr
          AND NOT EXISTS (
            SELECT 1 FROM Student_Class sc_later
            WHERE sc_later.Stu_RegID = $stuRegIdExpr
              AND COALESCE(sc_later.Present, 1) = 1
              AND (
                sl_chk.LeftDate IS NULL
                OR TRIM(sl_chk.LeftDate) = ''
                OR CAST(SUBSTR(TRIM(sc_later.SessionYr), 1, 4) AS INTEGER) >
                   CAST(
                     CASE
                       WHEN TRIM(sl_chk.LeftDate) GLOB '[0-9][0-9][0-9][0-9]*'
                         THEN SUBSTR(TRIM(sl_chk.LeftDate), 1, 4)
                       WHEN TRIM(sl_chk.LeftDate) GLOB '*[0-9][0-9][0-9][0-9]'
                         THEN SUBSTR(TRIM(sl_chk.LeftDate), LENGTH(TRIM(sl_chk.LeftDate)) - 3, 4)
                       ELSE '0'
                     END AS INTEGER
                   )
              )
          )
      )
    ''';
  }

  /// SQLite `EXISTS (...)` predicate: TRUE when [stuRegIdExpr] is eligible for
  /// the active session [sessionYrExpr].
  ///
  /// This is the single source of truth shared by voucher cohorts, single
  /// voucher search, whole-school candidate counts, defaulter rosters, and
  /// dashboard metrics:
  /// - a `COALESCE(sc.Present, 1) = 1` enrollment in the active session keeps a
  ///   re-admitted student eligible, overriding an older `SchLeaving` row;
  /// - an authoritative `SchLeaving` row (no later active enrollment) excludes
  ///   genuinely departed students without deleting their SLC history.
  static String sqlActiveSessionEligibilityPredicate({
    String stuRegIdExpr = 'sr.Stu_RegID',
    String sessionYrExpr = '?',
  }) {
    final authoritativeLeaving = sqlAuthoritativeLeavingPredicate(
      stuRegIdExpr: stuRegIdExpr,
    );
    return '''
      EXISTS (
        SELECT 1 FROM Student_Class sc_elig
        WHERE sc_elig.Stu_RegID = $stuRegIdExpr
          AND COALESCE(sc_elig.Present, 1) = 1
          AND sc_elig.SessionYr = $sessionYrExpr
          AND NOT ($authoritativeLeaving)
      )
    ''';
  }
}
