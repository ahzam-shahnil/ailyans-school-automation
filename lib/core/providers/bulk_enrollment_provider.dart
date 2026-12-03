import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/enrollment_row.dart';
import '../../models/student.dart';
import '../db/database.dart';
import '../utils/class_biodata_pdf_generator.dart';
import 'dashboard_metrics_provider.dart';
import 'shell_metadata_provider.dart';
import 'student_list_provider.dart';
import 'student_profile_provider.dart';
import 'voucher_generation_provider.dart';

@immutable
class BulkEnrollmentState {
  final int? selectedClassId;
  final int? selectedSecId;
  final String selectedSessionYr;
  final List<String> availableSessions;
  final List<EnrollmentRow> roster;
  final bool isRosterLoaded;
  final bool isLoading;
  final String? errorMessage;

  /// Whether the active academic session has been resolved from
  /// `app_config.default_session_yr` (or the shell metadata). Writes are
  /// refused while this is false so a bulk enrollment can never land in the
  /// hardcoded `'2017-2018'` fallback before the real session arrives.
  final bool isSessionResolved;

  const BulkEnrollmentState({
    this.selectedClassId,
    this.selectedSecId,
    this.selectedSessionYr = '2017-2018',
    this.availableSessions = const ['2026-27', '2025-26', '2017-2018'],
    this.roster = const [],
    this.isRosterLoaded = false,
    this.isLoading = false,
    this.errorMessage,
    this.isSessionResolved = false,
  });

  BulkEnrollmentState copyWith({
    int? Function()? selectedClassId,
    int? Function()? selectedSecId,
    String? selectedSessionYr,
    List<String>? availableSessions,
    List<EnrollmentRow>? roster,
    bool? isRosterLoaded,
    bool? isLoading,
    String? Function()? errorMessage,
    bool? isSessionResolved,
  }) {
    return BulkEnrollmentState(
      selectedClassId: selectedClassId != null
          ? selectedClassId()
          : this.selectedClassId,
      selectedSecId: selectedSecId != null
          ? selectedSecId()
          : this.selectedSecId,
      selectedSessionYr: selectedSessionYr ?? this.selectedSessionYr,
      availableSessions: availableSessions ?? this.availableSessions,
      roster: roster ?? this.roster,
      isRosterLoaded: isRosterLoaded ?? this.isRosterLoaded,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage != null ? errorMessage() : this.errorMessage,
      isSessionResolved: isSessionResolved ?? this.isSessionResolved,
    );
  }
}

/// True while running under `flutter test`. Mirrors the guard used by
/// [StudentListFiltersNotifier] so provider factories do not leave pending
/// sqflite timers in fake-async test zones.
bool get _isFlutterTest {
  try {
    return Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

class BulkEnrollmentNotifier extends StateNotifier<BulkEnrollmentState> {
  BulkEnrollmentNotifier({
    this.ref,
    String? initialSessionYr,
    bool? sessionResolved,
  }) : _explicitSessionSelected = false,
       super(
         BulkEnrollmentState(
           selectedSessionYr: initialSessionYr ?? '2017-2018',
           isSessionResolved:
               sessionResolved ?? (initialSessionYr != null || _isFlutterTest),
         ),
       );

  final Ref? ref;

  /// A session chosen by the user must never be overwritten by a late
  /// shell-metadata/bootstrap sync.
  bool _explicitSessionSelected;

  void setClassId(int? classId) {
    if (state.selectedClassId == classId) return;
    state = state.copyWith(
      selectedClassId: () => classId,
      selectedSecId: () => null,
      isRosterLoaded: false,
      roster: const [],
      errorMessage: () => null,
    );
  }

  void setSecId(int? secId) {
    if (state.selectedSecId == secId) return;
    state = state.copyWith(
      selectedSecId: () => secId,
      isRosterLoaded: false,
      roster: const [],
      errorMessage: () => null,
    );
  }

  /// User-initiated session selection. Always clears the roster and marks the
  /// session resolved; a later shell/bootstrap sync must not override it.
  void setSessionYr(String sessionYr) {
    _explicitSessionSelected = true;
    if (state.selectedSessionYr == sessionYr) {
      if (!state.isSessionResolved) {
        state = state.copyWith(isSessionResolved: true);
      }
      return;
    }
    state = state.copyWith(
      selectedSessionYr: sessionYr,
      isRosterLoaded: false,
      roster: const [],
      errorMessage: () => null,
      isSessionResolved: true,
    );
  }

  /// Applies the active session resolved by [shellMetadataProvider] or by the
  /// direct `app_config.default_session_yr` bootstrap. Never overrides an
  /// explicit user selection.
  void syncSessionFromShell(String sessionYr) {
    if (_explicitSessionSelected) return;
    if (sessionYr.trim().isEmpty) {
      if (!state.isSessionResolved) {
        state = state.copyWith(isSessionResolved: true);
      }
      return;
    }
    final changed = state.selectedSessionYr != sessionYr;
    state = state.copyWith(
      selectedSessionYr: sessionYr,
      isRosterLoaded: changed ? false : null,
      roster: changed ? const [] : null,
      errorMessage: changed ? () => null : null,
      isSessionResolved: true,
    );
  }

  /// Authoritative session bootstrap straight from SQLite
  /// (`app_config.default_session_yr`) so the screen never races
  /// [shellMetadataProvider] and never writes into the `'2017-2018'`
  /// constructor fallback. Skipped in `flutter test` unless [force] is set
  /// (same rationale as [StudentListFiltersNotifier]).
  Future<void> bootstrapSessionFromConfig({bool force = false}) async {
    if (_explicitSessionSelected) return;
    if (!force && _isFlutterTest) return;
    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.rawQuery(
        "SELECT config_value FROM app_config "
        "WHERE config_key = 'default_session_yr' LIMIT 1",
      );
      final defaultYr = rows.isEmpty
          ? null
          : (rows.first['config_value'] as String?)?.trim();
      if (_explicitSessionSelected) return;
      if (defaultYr == null || defaultYr.isEmpty) {
        if (!state.isSessionResolved) {
          state = state.copyWith(isSessionResolved: true);
        }
        return;
      }
      syncSessionFromShell(defaultYr);
    } catch (_) {
      // DB unavailable (test/first frame): leave resolution to shellMetadata.
    }
  }

  /// Re-queries every screen/provider whose data is derived from
  /// `Student_Class` after a bulk enrollment mutation.
  void _invalidateEnrollmentDependents() {
    final ref = this.ref;
    if (ref == null) return;
    ref.invalidate(studentProfileProvider);
    ref.invalidate(studentListProvider);
    ref.invalidate(voucherGenPreviewProvider);
    ref.invalidate(shellMetadataProvider);
    ref.invalidate(dashboardMetricsProvider);
  }

  Future<(bool, String)> loadRoster() async {
    if (state.selectedClassId == null) {
      return (false, ' Select Class please');
    }
    if (state.selectedSecId == null) {
      return (false, 'Slect class Sec please');
    }
    if (state.selectedSessionYr.trim().isEmpty) {
      return (false, 'Select Session ');
    }

    state = state.copyWith(isLoading: true, errorMessage: () => null);

    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.rawQuery(
        '''
        SELECT
          sc.Stu_RegID,
          sc.ClassRollNo,
          sr.NameFirst,
          sr.NameMiddle,
          sr.NameLast,
          sr.F_Name,
          sc.Present,
          c.CName as class_name,
          cs.SecName as section_name,
          sc.SessionYr
        FROM Student_Class sc
        JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
        JOIN Class c ON sc.ClassID = c.ClassID
        LEFT JOIN ClassSec cs ON sc.ClassSecID = cs.ClassSecID
        WHERE sc.ClassID = ? AND sc.ClassSecID = ? AND sc.SessionYr = ?
        ORDER BY sc.ClassRollNo ASC, sc.Stu_RegID ASC
        ''',
        [state.selectedClassId, state.selectedSecId, state.selectedSessionYr],
      );

      final rosterList = rows.map(EnrollmentRow.fromMap).toList();
      state = state.copyWith(
        roster: rosterList,
        isRosterLoaded: true,
        isLoading: false,
      );
      return (true, 'Roster loaded');
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: () => e.toString(),
      );
      return (false, 'Failed to load roster: $e');
    }
  }

  Future<(bool, String)> enrollStudent({
    required String regIdText,
    required String rollNoText,
    int? overrideClassId,
    int? overrideClassSecId,
    String? overrideSessionYr,
    bool reloadBulkRoster = true,
  }) async {
    final targetClassId = overrideClassId ?? state.selectedClassId;
    final targetSecId = overrideClassSecId ?? state.selectedSecId;
    final sessionYr = overrideSessionYr?.trim().isNotEmpty == true
        ? overrideSessionYr!.trim()
        : state.selectedSessionYr;

    // 1. Sequential validation chain strictly matching S7 / 0x00426bf8
    if (targetClassId == null) {
      return (false, ' Select Class please');
    }
    if (targetSecId == null) {
      return (false, 'Slect class Sec please');
    }
    if (regIdText.trim().isEmpty) {
      return (false, 'Enter Student Registration ID');
    }
    if (overrideSessionYr == null && !state.isSessionResolved) {
      return (false, 'Academic session is still loading. Please try again.');
    }
    if (sessionYr.trim().isEmpty) {
      return (false, 'Select Session ');
    }
    if (rollNoText.trim().isEmpty) {
      return (false, 'Enter Student Class Roll No');
    }

    final regId = int.tryParse(regIdText.trim());
    if (regId == null || regId <= 0) {
      return (false, 'Registration ID not found');
    }

    final rollNo = int.tryParse(rollNoText.trim());
    if (rollNo == null || rollNo <= 0) {
      return (false, 'Enter Student Class Roll No');
    }

    try {
      final db = await DatabaseService.instance.database;

      String? failure;
      // All reads+writes run on the transaction handle. Using the outer `db`
      // inside `db.transaction` deadlocks sqflite on Android.
      await db.transaction((txn) async {
        // Check if student is already enrolled in this session
        final duplicateCheck = await txn.rawQuery(
          'SELECT 1 FROM Student_Class WHERE Stu_RegID = ? AND SessionYr = ? LIMIT 1',
          [regId, sessionYr],
        );

        if (duplicateCheck.isNotEmpty) {
          failure = 'Student already added in Class Sec';
          return;
        }

        // Check if student exists in registration master
        final regCheck = await txn.rawQuery(
          'SELECT 1 FROM Stu_Reg WHERE Stu_RegID = ? LIMIT 1',
          [regId],
        );

        if (regCheck.isEmpty) {
          failure = 'Registration ID not found';
          return;
        }

        // Insert enrollment
        await txn.rawInsert(
          '''
          INSERT INTO Student_Class (
            Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen
          ) VALUES (?, ?, ?, ?, ?, 1, 'N')
          ''',
          [regId, targetClassId, targetSecId, rollNo, sessionYr],
        );
      });

      if (failure != null) {
        return (false, failure!);
      }

      if (reloadBulkRoster &&
          state.selectedClassId != null &&
          state.selectedSecId != null) {
        await loadRoster();
      }
      _invalidateEnrollmentDependents();

      return (true, 'Student Enrolled Successfully');
    } catch (e) {
      return (false, 'Enrollment failed: $e');
    }
  }

  Future<void> togglePresent(int stuRegId, bool isPresent) async {
    try {
      final db = await DatabaseService.instance.database;
      await db.rawUpdate(
        '''
        UPDATE Student_Class
        SET Present = ?
        WHERE Stu_RegID = ? AND ClassID = ? AND ClassSecID = ? AND SessionYr = ?
        ''',
        [
          isPresent ? 1 : 0,
          stuRegId,
          state.selectedClassId,
          state.selectedSecId,
          state.selectedSessionYr,
        ],
      );

      // Local optimistic update
      final updatedRoster = state.roster.map((row) {
        if (row.stuRegId == stuRegId) {
          return row.copyWith(present: isPresent);
        }
        return row;
      }).toList();

      state = state.copyWith(roster: updatedRoster);
      _invalidateEnrollmentDependents();
    } catch (_) {
      // Revert / reload on error
      await loadRoster();
    }
  }

  Future<(bool, String)> removeStudent(EnrollmentRow student) async {
    try {
      final db = await DatabaseService.instance.database;
      await db.rawDelete(
        '''
        DELETE FROM Student_Class
        WHERE Stu_RegID = ? AND ClassID = ? AND ClassSecID = ? AND SessionYr = ?
        ''',
        [
          student.stuRegId,
          state.selectedClassId,
          state.selectedSecId,
          state.selectedSessionYr,
        ],
      );

      await loadRoster();
      _invalidateEnrollmentDependents();
      return (true, '${student.fullName} Removed');
    } catch (e) {
      return (false, 'Failed to remove student: $e');
    }
  }

  Future<(bool, String)> autoReRollNumbers() async {
    if (!state.isRosterLoaded || state.roster.isEmpty) {
      return (false, 'No Student for Re-Roll-Numbering');
    }

    try {
      final db = await DatabaseService.instance.database;

      final rows = await db.rawQuery(
        '''
        SELECT Stu_RegID
        FROM Student_Class
        WHERE ClassSecID = ? AND SessionYr = ?
        ORDER BY Stu_RegID ASC
        ''',
        [state.selectedSecId, state.selectedSessionYr],
      );

      if (rows.isEmpty) {
        return (false, 'No Student for Re-Roll-Numbering');
      }

      await db.transaction((txn) async {
        for (int i = 0; i < rows.length; i++) {
          final regId = rows[i]['Stu_RegID'] as int;
          final newRollNo = i + 1;
          await txn.rawUpdate(
            '''
            UPDATE Student_Class
            SET ClassRollNo = ?
            WHERE Stu_RegID = ? AND ClassSecID = ? AND SessionYr = ?
            ''',
            [newRollNo, regId, state.selectedSecId, state.selectedSessionYr],
          );
        }
      });

      final className = state.roster.first.className ?? 'Class';
      final secName = state.roster.first.sectionName ?? 'Sec';

      await loadRoster();
      _invalidateEnrollmentDependents();

      return (
        true,
        'New Roll Numbers Assigned to ${rows.length} Students of Class $className Section $secName',
      );
    } catch (e) {
      return (false, 'Auto Re-Roll failed: $e');
    }
  }

  Future<(List<Map<String, dynamic>>, String?)> fetchMissingStudents() async {
    if (state.selectedClassId == null || state.selectedSessionYr.isEmpty) {
      return (const <Map<String, dynamic>>[], 'Select Class and Session first');
    }

    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.rawQuery(
        '''
        SELECT sc.Stu_RegID, c.CName, sr.NameFirst, sr.NameMiddle, sr.NameLast
        FROM Student_Class sc
        INNER JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
        INNER JOIN Class c ON sc.ClassID = c.ClassID
        LEFT JOIN SchLeaving sl ON sl.StuRegID = sc.Stu_RegID
        WHERE sc.ClassID = ? AND sc.SessionYr = ? AND sc.Present = 0 AND sl.StuRegID IS NULL
        ORDER BY sr.NameFirst, sr.NameMiddle, sr.NameLast
        ''',
        [state.selectedClassId, state.selectedSessionYr],
      );

      if (rows.isEmpty) {
        return (const <Map<String, dynamic>>[], 'No Missing Students');
      }

      return (rows, null);
    } catch (e) {
      return (
        const <Map<String, dynamic>>[],
        'Error fetching missing students: $e',
      );
    }
  }

  /// Loads full student records for the loaded roster to render the
  /// Class Biodata & Enrollment Roster PDF.
  Future<List<ClassBiodataStudent>> loadBiodataStudents() async {
    if (state.selectedClassId == null || state.selectedSecId == null) {
      if (state.roster.isNotEmpty) {
        return state.roster
            .map(
              (r) => ClassBiodataStudent(
                rollNo: r.classRollNo,
                regId: r.stuRegId,
                studentName: r.fullName,
                fatherName: r.fatherName ?? '',
              ),
            )
            .toList();
      }
      return const [];
    }

    final dynamic binding = WidgetsBinding.instance;
    bool isWidgetTest = false;
    try {
      isWidgetTest = binding != null && (binding.inTest == true);
    } catch (_) {}

    if (isWidgetTest || !DatabaseService.instance.isOpen) {
      return state.roster
          .map(
            (r) => ClassBiodataStudent(
              rollNo: r.classRollNo,
              regId: r.stuRegId,
              studentName: r.fullName,
              fatherName: r.fatherName ?? '',
            ),
          )
          .toList();
    }

    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.rawQuery(
        '''
        SELECT
          sc.Stu_RegID,
          sc.ClassRollNo,
          sr.NameFirst,
          sr.NameMiddle,
          sr.NameLast,
          sr.F_Name,
          sr.DOB,
          sr.DOAdmission,
          sr.EmerContMobile,
          sr.Mobile1,
          sr.P_Address,
          sr.T_Address
        FROM Student_Class sc
        LEFT JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
        WHERE sc.ClassID = ? AND sc.ClassSecID = ? AND sc.SessionYr = ?
        ORDER BY sc.ClassRollNo ASC, sc.Stu_RegID ASC
        ''',
        [state.selectedClassId, state.selectedSecId, state.selectedSessionYr],
      );

      if (rows.isNotEmpty) {
        return rows.map((r) {
          final name = formatStudentFullName(
            r['NameFirst'] as String?,
            r['NameMiddle'] as String?,
            r['NameLast'] as String?,
          );
          final rawEmer = r['EmerContMobile']?.toString().trim();
          final rawMob = r['Mobile1']?.toString().trim();
          final contact = (rawEmer != null && rawEmer.isNotEmpty)
              ? rawEmer
              : ((rawMob != null && rawMob.isNotEmpty) ? rawMob : null);

          final rawP = r['P_Address']?.toString().trim();
          final rawT = r['T_Address']?.toString().trim();
          final address = (rawP != null && rawP.isNotEmpty)
              ? rawP
              : ((rawT != null && rawT.isNotEmpty) ? rawT : null);

          return ClassBiodataStudent(
            rollNo: (r['ClassRollNo'] as num?)?.toInt() ?? 0,
            regId: (r['Stu_RegID'] as num?)?.toInt() ?? 0,
            studentName: name,
            fatherName: (r['F_Name']?.toString() ?? '').trim(),
            dob: r['DOB']?.toString().trim(),
            admissionDate: r['DOAdmission']?.toString().trim(),
            contactNo: contact,
            address: address,
          );
        }).toList();
      }
    } catch (_) {
      // In tests or if query fails, fall back to current in-memory roster.
    }

    return state.roster
        .map(
          (r) => ClassBiodataStudent(
            rollNo: r.classRollNo,
            regId: r.stuRegId,
            studentName: r.fullName,
            fatherName: r.fatherName ?? '',
          ),
        )
        .toList();
  }
}

final bulkEnrollmentProvider =
    StateNotifierProvider<BulkEnrollmentNotifier, BulkEnrollmentState>((ref) {
      final initialMeta = ref.read(shellMetadataProvider).valueOrNull;
      final initialSession =
          (initialMeta != null && initialMeta.sessionYear.isNotEmpty)
          ? initialMeta.sessionYear
          : null;
      final notifier = BulkEnrollmentNotifier(
        ref: ref,
        initialSessionYr: initialSession,
      );

      // Reactive updates when metadata resolves after mount are wired at the
      // screen layer to avoid holding a listener on the app-scoped notifier.
      unawaited(notifier.bootstrapSessionFromConfig());

      return notifier;
    });
