import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/providers/enrollment_sync_helper.dart';
import '../../core/providers/school_leaving_provider.dart';
import '../../core/providers/shell_metadata_provider.dart';
import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../core/utils/slc_pdf_generator.dart';
import '../../models/leaving_student_row.dart';
import '../../widgets/mobile/mobile_dropdown_field.dart';
import '../../widgets/mobile/mobile_kpi_card.dart';
import '../../widgets/reports/report_definition.dart';
import '../../widgets/reports/report_preview_modal.dart';

class SchoolLeavingScreen extends ConsumerStatefulWidget {
  const SchoolLeavingScreen({super.key});

  @override
  ConsumerState<SchoolLeavingScreen> createState() =>
      _SchoolLeavingScreenState();
}

class _SchoolLeavingScreenState extends ConsumerState<SchoolLeavingScreen> {
  final TextEditingController _remarksController = TextEditingController();

  // Shot 3f: instant student search — live-filters the Student dropdown by
  // Reg ID / student name / father name / class, shows quick-match chips,
  // and auto-selects the best match on Enter.
  final TextEditingController _studentSearchController =
      TextEditingController();
  String _studentSearchQuery = '';

  // Shot 3d: editable certificate particulars — pre-populated from the
  // selected student, live-edited before printing, and (for Name, Father
  // Name and Address) persisted back to Stu_Reg on Update SLC Record.
  final TextEditingController _studentNameController = TextEditingController();
  final TextEditingController _fatherNameController = TextEditingController();
  final TextEditingController _dobController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _admissionDateController =
      TextEditingController();
  final TextEditingController _classAdmittedController =
      TextEditingController();
  final TextEditingController _classLeavingController = TextEditingController();
  final TextEditingController _duesPaidUpToController = TextEditingController();

  String? _lastSyncedUri;

  // Shot 3i fix 6: the student whose certificateFields enrichment was last
  // pushed into the controllers — a NEW selection always re-fills (the
  // controllers were just cleared), the same student only re-fills when the
  // enrichment CONTENT actually changed.
  int? _lastEnrichedStuRegId;

  // Shot 3a: admin Edit SLC mode — unlocks the date/reason/conduct/remarks
  // fields on an existing SchLeaving record for in-place correction.
  bool _editingSlc = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      final uri = GoRouterState.of(context).uri;
      final uriStr = uri.toString();
      if (_lastSyncedUri == uriStr) return;
      _lastSyncedUri = uriStr;

      final sid = uri.queryParameters['studentId'];
      final parsedId = sid != null ? int.tryParse(sid) : null;
      if (parsedId != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref.read(schoolLeavingProvider.notifier).selectStudent(parsedId);
          }
        });
      }
    } catch (_) {
      // Safe fallback if GoRouter is not available in test harness
    }
  }

  @override
  void dispose() {
    _remarksController.dispose();
    _studentSearchController.dispose();
    _studentNameController.dispose();
    _fatherNameController.dispose();
    _dobController.dispose();
    _addressController.dispose();
    _admissionDateController.dispose();
    _classAdmittedController.dispose();
    _classLeavingController.dispose();
    _duesPaidUpToController.dispose();
    super.dispose();
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    final sem = context.sem;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(color: isError ? sem.danger.fg : sem.success.fg),
        ),
        backgroundColor: isError ? sem.danger.bg : sem.success.bg,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHOT 3a — GHOST FILTERING, REASON NORMALIZATION, EDIT / DELETE SLC
  // ─────────────────────────────────────────────────────────────────────────

  /// Legacy MS Access migrations left nameless rows ('0 - -', '1 - . .') in
  /// Stu_Reg / SchLeaving. They are never selectable in the SLC workflow.
  static bool _isGhostRow(LeavingStudentRow s) {
    if (s.stuRegId <= 1) return true;
    final name = s.studentName.replaceAll(RegExp(r'[-.\s]'), '');
    return name.isEmpty;
  }

  /// The student list the selector shows — corrupted ghost rows removed.
  List<LeavingStudentRow> _visibleStudents(SchoolLeavingState state) {
    return state.students.where((s) => !_isGhostRow(s)).toList();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHOT 3f — INSTANT STUDENT SEARCH
  // ─────────────────────────────────────────────────────────────────────────

  /// Live-filters the visible students by the current search query,
  /// matching Reg ID, student name, father name or class case-insensitively.
  List<LeavingStudentRow> _searchFilteredStudents(SchoolLeavingState state) {
    final all = _visibleStudents(state);
    final q = _studentSearchQuery.trim().toLowerCase();
    if (q.isEmpty) return all;
    bool matches(LeavingStudentRow s) {
      if (s.stuRegId.toString().contains(q)) return true;
      if (s.studentName.toLowerCase().contains(q)) return true;
      if ((s.fatherName ?? '').toLowerCase().contains(q)) return true;
      if ((s.className ?? '').toLowerCase().contains(q)) return true;
      if (s.classSecDisplay.toLowerCase().contains(q)) return true;
      return false;
    }

    return all.where(matches).toList();
  }

  /// Shot 3f: Enter in the search box auto-selects the best match — an
  /// exact Reg ID match wins; otherwise a single filtered match selects.
  void _onStudentSearchSubmitted(String value) {
    final q = value.trim().toLowerCase();
    if (q.isEmpty) return;
    final state = ref.read(schoolLeavingProvider);
    final exact = _visibleStudents(state)
        .where((s) => s.stuRegId.toString() == q)
        .toList();
    if (exact.isNotEmpty) {
      _selectSearchedStudent(exact.first);
      return;
    }
    final filtered = _searchFilteredStudents(state);
    if (filtered.length == 1) {
      _selectSearchedStudent(filtered.first);
    }
  }

  /// Shot 3f: selecting from the search chips / Enter — clears the search
  /// box so the full dropdown list is restored immediately.
  void _selectSearchedStudent(LeavingStudentRow student) {
    ref.read(schoolLeavingProvider.notifier).selectStudent(student.stuRegId);
    _studentSearchController.clear();
    if (mounted) {
      setState(() => _studentSearchQuery = '');
    }
  }

  /// Shot 3f: the compact high-contrast search / quick-filter input shown
  /// right above the Student dropdown (desktop + mobile), with a clear
  /// (✕) suffix and a live match counter badge.
  Widget _buildStudentSearchField(SchoolLeavingState state) {
    final queryActive = _studentSearchQuery.trim().isNotEmpty;
    final matchCount = _searchFilteredStudents(state).length;
    final sem = context.sem;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: TextField(
            key: const Key('slcStudentSearchField'),
            controller: _studentSearchController,
            textInputAction: TextInputAction.done,
            style: AppTypography.bodySmall.copyWith(color: sem.textPrimary),
            decoration: InputDecoration(
              hintText:
                  'Search by Reg #, student name, father name, or class...',
              hintStyle: AppTypography.bodySmall.copyWith(color: sem.textMuted),
              isDense: true,
              prefixIcon: Icon(Icons.search, size: 18, color: sem.textMuted),
              suffixIcon: queryActive
                  ? IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close, size: 16, color: sem.textMuted),
                      onPressed: () {
                        _studentSearchController.clear();
                        setState(() => _studentSearchQuery = '');
                      },
                    )
                  : null,
              border: const OutlineInputBorder(),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
            ),
            onChanged: (value) {
              setState(() => _studentSearchQuery = value);
            },
            onSubmitted: _onStudentSearchSubmitted,
          ),
        ),
        if (queryActive) ...[
          const SizedBox(width: 8),
          Text(
            '$matchCount ${matchCount == 1 ? 'match' : 'matches'}',
            maxLines: 1,
            style: AppTypography.label.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: sem.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  /// Shot 3f: up to 5 quick-match chips shown while searching — one tap
  /// selects the student without opening the dropdown.
  Widget _buildStudentMatchChips(List<LeavingStudentRow> filtered) {
    final top = filtered.take(5).toList();
    final sem = context.sem;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final s in top)
          InkWell(
            onTap: () => _selectSearchedStudent(s),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: sem.brandSoft,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(
                  color: sem.brandPrimary.withValues(alpha: 0.4),
                ),
              ),
              child: Text(
                '${s.stuRegId} - ${s.studentName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.label.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: sem.brandPrimary,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Shot 3d: normalize the legacy 'Compeletd Studies' typo stored in
  /// SchLeaving.Reason. Normalize it everywhere it is displayed or matched
  /// against the 'Completed Studies' radio option.
  static String _normalizeReason(String? raw) {
    final r = (raw ?? '').trim();
    if (r.isEmpty) return r;
    final lower = r.toLowerCase();
    if (lower.contains('compeletd') ||
        lower.contains('compeleted') ||
        lower.contains('compleated')) {
      return 'Completed Studies';
    }
    return r;
  }

  /// Shot 3e: left-card 'Admitted:' display — clean dd-MMM-yyyy, '-' when
  /// the DB has no admission date.
  String _admittedDisplay(LeavingStudentRow student) {
    final formatted = _formatCertDate(student.admissionDate);
    return formatted.isEmpty ? '-' : formatted;
  }

  /// Shot 3d: map the raw Character & Conduct value (legacy DB casing like
  /// 'good', 'GOOD', 'Good ', or empty) onto the exact radio option value
  /// so the correct choice is always SELECTED and tappable.
  static String _conductOptionValue(String? raw) {
    switch (SchoolLeavingState.normalizeConduct(raw)) {
      case 'Satisfactory':
        return 'Satisfactory';
      case 'Bad':
        return 'Bad';
      default:
        return 'Good ';
    }
  }

  /// Shot 3e: clean dd-MMM-yyyy rendering for raw SQLite date values
  /// ('2010-09-05 00:00:00', '09/05/10 00:00:00', '04/02/24 00:00:00') —
  /// strips any '00:00:00' timestamp tail. Returns '' for empty input and
  /// passes through values it cannot parse (e.g. '15-Nov-2026').
  static String _formatCertDate(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty || trimmed == '-') return '';

    DateTime? dt = DateTime.tryParse(trimmed);
    if (dt == null) {
      final datePart = trimmed.split(' ').first;
      final slashParts = datePart.split('/');
      if (slashParts.length == 3) {
        final p0 = int.tryParse(slashParts[0]);
        final p1 = int.tryParse(slashParts[1]);
        var p2 = int.tryParse(slashParts[2]);
        if (p0 != null && p1 != null && p2 != null) {
          if (p2 < 100) p2 += 2000;
          if (p0 > 12) {
            // dd/MM/yyyy
            dt = DateTime(p2, p1, p0);
          } else {
            // MM/dd/yy (e.g. 09/05/10 -> 05-Sep-2010)
            dt = DateTime(p2, p0, p1);
          }
        }
      }
    }

    if (dt != null) {
      try {
        return DateFormat('dd-MMM-yyyy').format(dt);
      } catch (_) {}
    }
    return trimmed;
  }

  /// Shot 3d/3e: push the selected student's identity fields into the
  /// editable certificate controllers — Title-Cased names/classes and
  /// clean dd-MMM-yyyy dates (DOB, address, admitted/leaving class and the
  /// dues-paid month arrive via the provider's certificateFields map).
  void _syncCertificateControllers(LeavingStudentRow student) {
    // Shot 3i fix 5: clear ALL certificate controllers FIRST so nothing
    // leaks over from the previously selected student; only then populate
    // from the new student's data. Any field the new student's enrichment
    // does not provide simply stays empty.
    _studentNameController.clear();
    _fatherNameController.clear();
    _dobController.clear();
    _addressController.clear();
    _admissionDateController.clear();
    _classAdmittedController.clear();
    _classLeavingController.clear();
    _duesPaidUpToController.clear();
    _remarksController.clear();
    // Administrative remarks live in provider state (synced at the top of
    // the ref.listen handler) — restore the NEW student's remarks.
    _remarksController.text = ref.read(schoolLeavingProvider).remarks;

    // Shot 3g: the provider's saved overrides (edited via Update SLC Record)
    // win over the raw student row for the identity fields.
    final cert = ref.read(schoolLeavingProvider).certificateFields;
    final certName = (cert['studentName'] ?? '').trim();
    _studentNameController.text = SlcPdfGenerator.formatValue(
      certName.isNotEmpty ? certName : student.studentName,
    );
    final certFather = (cert['fatherName'] ?? '').trim();
    _fatherNameController.text = SlcPdfGenerator.formatValue(
      certFather.isNotEmpty ? certFather : (student.fatherName ?? ''),
    );
    final certAdmission = (cert['admissionDate'] ?? '').trim();
    _admissionDateController.text = _formatCertDate(
      certAdmission.isNotEmpty ? certAdmission : student.admissionDate,
    );
    _setLeavingClassController(student, cert);
  }

  /// Shot 3g fix 1: keep the 'Class at Leaving' box meaningful for alumni
  /// whose active class row is unassigned — fall back to the SLC remarks
  /// inference, and never overwrite a non-empty controller value with
  /// 'Unassigned'.
  void _setLeavingClassController(
    LeavingStudentRow student,
    Map<String, String> cert,
  ) {
    final display = student.classSecDisplay.trim();
    final isUnassigned =
        display.isEmpty || display.toLowerCase() == 'unassigned';
    if (!isUnassigned) {
      _classLeavingController.text = SlcPdfGenerator.formatValue(display);
      return;
    }
    final certLeft = (cert['leftClass'] ?? '').trim();
    final inferred =
        SchoolLeavingNotifier.inferClassFromRemarks(
          student.existingSlcRemarks,
        ) ??
        '';
    final effective = certLeft.isNotEmpty ? certLeft : inferred;
    if (effective.isNotEmpty) {
      _classLeavingController.text = SlcPdfGenerator.formatValue(effective);
    } else if (_classLeavingController.text.trim().isEmpty) {
      _classLeavingController.text = SlcPdfGenerator.formatValue(display);
    }
  }

  /// Shot 3g fix 2: admin edit — persist ALL edited certificate particulars
  /// (Student Name, Father Name, Address, DOB, Admission Date, Class
  /// Admitted, Class at Leaving, Dues Paid Up To) through the provider's
  /// updateSlcRecord, which writes Stu_Reg / SchLeaving / Student_Class and
  /// keeps the edited values in saved overrides so the screen and the
  /// printed PDF never revert them.
  Future<void> _updateSlcRecord() async {
    final state = ref.read(schoolLeavingProvider);
    final student = state.selectedStudent;
    if (student == null) return;

    final (ok, msg) = await ref
        .read(schoolLeavingProvider.notifier)
        .updateSlcRecord(
          stuRegId: student.stuRegId,
          studentName: _studentNameController.text,
          fatherName: _fatherNameController.text,
          address: _addressController.text,
          dob: _dobController.text,
          admissionDate: _admissionDateController.text,
          classAdmitted: _classAdmittedController.text,
          classAtLeaving: _classLeavingController.text,
          duesPaidUpTo: _duesPaidUpToController.text,
        );
    if (!mounted) return;
    if (!ok) {
      _showSnackBar(msg, isError: true);
      return;
    }

    setState(() => _editingSlc = false);
    ref.read(schoolLeavingProvider.notifier).setEditingSlc(false);
    _invalidateDependentProviders();
    await ref
        .read(schoolLeavingProvider.notifier)
        .selectStudent(student.stuRegId);
    if (!mounted) return;
    _showSnackBar(msg);
  }

  /// Shot 3a: admin delete — removes a bogus/corrupted SLC entry. Ghost
  /// students (Reg ID <= 1 or nameless) are purged entirely together with
  /// their enrollment rows.
  Future<void> _deleteSlcRecord() async {
    final state = ref.read(schoolLeavingProvider);
    final student = state.selectedStudent;
    if (student == null) return;
    final isGhost = _isGhostRow(student);

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final sem = dialogContext.sem;
        return AlertDialog(
          backgroundColor: sem.surfaceCard,
          title: Text(
            isGhost
                ? 'Delete corrupted student #${student.stuRegId} and its SLC record?'
                : 'Delete the SLC record for ${student.stuRegId} - ${student.studentName}?',
            style: TextStyle(color: sem.textPrimary),
          ),
          content: Text(
            isGhost
                ? 'This legacy ghost row (no valid student name) will be permanently removed together with its School Leaving record and enrollment rows.'
                : 'This will permanently remove the School Leaving record for this student.',
            style: TextStyle(color: sem.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text('Cancel', style: TextStyle(color: sem.textSecondary)),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: sem.danger.fg,
                foregroundColor: sem.onBrand,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete Record'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    try {
      final db = await DatabaseService.instance.database;
      await db.transaction((txn) async {
        await txn.delete(
          'SchLeaving',
          where: 'StuRegID = ?',
          whereArgs: [student.stuRegId],
        );
        if (isGhost) {
          await txn.delete(
            'Student_Class',
            where: 'Stu_RegID = ?',
            whereArgs: [student.stuRegId],
          );
          await txn.delete(
            'Stu_Reg',
            where: 'Stu_RegID = ?',
            whereArgs: [student.stuRegId],
          );
        }
      });
    } catch (e) {
      debugPrint('Delete SLC record failed: $e');
      if (!mounted) return;
      _showSnackBar('Failed to delete record: $e', isError: true);
      return;
    }
    if (!mounted) return;

    setState(() => _editingSlc = false);
    ref.read(schoolLeavingProvider.notifier).setEditingSlc(false);
    _invalidateDependentProviders();
    await ref.read(schoolLeavingProvider.notifier).loadInitialData();
    if (!mounted) return;
    _showSnackBar(
      isGhost
          ? 'Corrupted ghost record #${student.stuRegId} deleted.'
          : 'SLC record deleted for ${student.stuRegId}.',
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHOT 2b — ENROLLMENT RECONCILIATION + SLC REVOKE
  // ─────────────────────────────────────────────────────────────────────────

  void _invalidateDependentProviders() {
    invalidateEnrollmentAndVoucherDependentsFromWidget(ref);
  }

  /// Shot 2b: a student with an issued SLC must never keep an active
  /// enrollment. Updates ALL Student_Class rows for the student across all
  /// sessions (Present = 0, VGen = 'N').
  ///
  /// Phase L-7d: explicit-commit-only. This runs exclusively from
  /// _handleCommit after the admin confirms Commit School Leaving — never
  /// from a load/select/build path. Viewing or selecting a student performs
  /// zero DB writes.
  Future<void> _reconcileEnrollment(int stuRegId) async {
    try {
      final db = await DatabaseService.instance.database;
      final stale = await db.rawQuery(
        '''
        SELECT COUNT(*) AS n FROM Student_Class
        WHERE Stu_RegID = ?
          AND (COALESCE(Present, 0) = 1 OR COALESCE(VGen, 'Y') = 'Y')
        ''',
        [stuRegId],
      );
      final count = (stale.first['n'] as num?)?.toInt() ?? 0;
      if (count == 0) return;
      await db.rawUpdate(
        '''
        UPDATE Student_Class
        SET Present = 0, VGen = 'N'
        WHERE Stu_RegID = ?
        ''',
        [stuRegId],
      );
      _invalidateDependentProviders();
      debugPrint(
        'Shot 2b: reconciled $count stale Student_Class row(s) for $stuRegId',
      );
    } catch (e) {
      debugPrint('Enrollment reconciliation failed for $stuRegId: $e');
    }
  }

  /// Shot 2b: revoke an SLC issued by mistake — deletes the SchLeaving row
  /// and re-activates the latest Student_Class enrollment (Present = 1,
  /// VGen = 'Y') so the student can be billed again.
  Future<void> _revokeSlc() async {
    final student = ref.read(schoolLeavingProvider).selectedStudent;
    if (student == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final sem = dialogContext.sem;
        return AlertDialog(
          backgroundColor: sem.surfaceCard,
          title: Text(
            'Revoke SLC / Re-Admit ${student.stuRegId} - ${student.studentName}?',
            style: TextStyle(color: sem.textPrimary),
          ),
          content: Text(
            'This will delete the School Leaving record and restore the student\'s active enrollment so vouchers can be generated again.',
            style: TextStyle(color: sem.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text('Cancel', style: TextStyle(color: sem.textSecondary)),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: sem.danger.fg,
                foregroundColor: sem.onBrand,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Revoke SLC / Re-Admit'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    try {
      final db = await DatabaseService.instance.database;
      await db.transaction((txn) async {
        // 1. Remove the School Leaving record(s).
        await txn.delete(
          'SchLeaving',
          where: 'StuRegID = ?',
          whereArgs: [student.stuRegId],
        );
        // 2. Re-activate the latest enrollment row (highest SessionYr).
        await txn.rawUpdate(
          '''
          UPDATE Student_Class
          SET Present = 1, VGen = 'Y'
          WHERE Stu_RegID = ?
            AND SessionYr = (
              SELECT MAX(SessionYr) FROM Student_Class WHERE Stu_RegID = ?
            )
          ''',
          [student.stuRegId, student.stuRegId],
        );
      });
    } catch (e) {
      debugPrint('Revoke SLC failed: $e');
      if (!mounted) return;
      _showSnackBar('Failed to revoke SLC: $e', isError: true);
      return;
    }
    if (!mounted) return;

    _invalidateDependentProviders();
    await ref.read(schoolLeavingProvider.notifier).loadInitialData();
    if (!mounted) return;
    await ref
        .read(schoolLeavingProvider.notifier)
        .selectStudent(student.stuRegId);
    if (!mounted) return;
    _showSnackBar(
      'SLC revoked. ${student.stuRegId} - ${student.studentName} re-admitted.',
    );
  }

  Future<void> _handleCommit() async {
    final state = ref.read(schoolLeavingProvider);
    final (canCommit, error) = ref
        .read(schoolLeavingProvider.notifier)
        .canCommit();

    if (!canCommit) {
      _showSnackBar(error ?? 'Cannot commit school leaving', isError: true);
      return;
    }

    final student = state.selectedStudent!;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final sem = ctx.sem;
        return AlertDialog(
          backgroundColor: sem.surfaceCard,
          title: Text(
            'Confirm School Leaving',
            style: TextStyle(color: sem.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'WARNING. No Vouchers will b egeberated in Future. ARE YOU SURE?',
                  style: AppTypography.label.copyWith(
                    color: sem.danger.fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '1. Active classroom enrollment for ${student.stuRegId} - ${student.studentName} will be deactivated.',
                  style: AppTypography.bodySmall.copyWith(
                    color: sem.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '2. A School Leaving record will be saved with the terms entered.',
                  style: AppTypography.bodySmall.copyWith(
                    color: sem.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '3. No further fee vouchers will be generated for this student.',
                  style: AppTypography.bodySmall.copyWith(
                    color: sem.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            OutlinedButton(
              autofocus: true,
              style: OutlinedButton.styleFrom(
                foregroundColor: sem.textSecondary,
                side: BorderSide(color: sem.borderSubtle),
              ),
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: sem.danger.fg,
                foregroundColor: sem.onBrand,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Commit Withdrawal'),
            ),
          ],
        );
      },
    );

    if (confirmed == true && mounted) {
      final (ok, msg) = await ref
          .read(schoolLeavingProvider.notifier)
          .commitLeaving();
      if (!mounted) return;
      _showSnackBar(msg, isError: !ok);
      if (ok) {
        // Shot 2b: commitLeaving deactivates Present only — also clear VGen
        // on every Student_Class row so voucher generation stops for ALL
        // sessions of this student.
        await _reconcileEnrollment(student.stuRegId);
      }
    }
  }

  Future<void> _handlePrintCertificate() async {
    final slcState = ref.read(schoolLeavingProvider);
    if (!slcState.hasExistingSlc && slcState.committedSlc == null) {
      _showSnackBar('No leaving record available to print', isError: true);
      return;
    }

    final student = slcState.selectedStudent!;
    final meta = ref.read(shellMetadataProvider).valueOrNull;

    // Build the slcData map from available state.
    // Prefer the committedSlc map (just-committed) over the existingSlc fields.
    final String leavingDate;
    final String conduct;
    final String reason;
    final String remarks;

    if (slcState.committedSlc != null) {
      leavingDate = slcState.committedSlc!['LeftDate'] as String? ?? '';
      conduct = slcState.conduct?.trim() ?? '';
      reason = _normalizeReason(slcState.reason);
      remarks = slcState.remarks;
    } else {
      leavingDate = student.existingSlcDate ?? '';
      conduct = student.existingSlcConduct?.trim() ?? '';
      reason = _normalizeReason(student.existingSlcTerm);
      remarks = student.existingSlcRemarks ?? '';
    }

    // Batch 1 (Ailyans): enrich the certificate from the DB — DOB, address,
    // admitted class (AdmInClass/AdmClass), class at the time of leaving, and
    // the latest paid voucher month for 'Dues Paid up to'. Shot 3d: the
    // enrichment lives in provider state (certificateFields, computed on
    // selection), and any field the admin corrected on-screen wins over the
    // DB value so tweaks appear on the printed PDF immediately.
    final enriched = slcState.certificateFields;
    final dob = enriched['dob'] ?? '';
    final address = enriched['address'] ?? '';
    final admittedClassName = enriched['admittedClass'] ?? '';
    final leftClassName = enriched['leftClass'] ?? '';
    final duesPaidUpTo = enriched['duesPaidUpTo'] ?? '';

    String live(String controllerText, String fallback) =>
        controllerText.trim().isNotEmpty ? controllerText.trim() : fallback;

    // Shot 3g fix 2: treat the 'Unassigned' placeholder as empty for the
    // class fields so the printed PDF always reflects what is in the
    // Class Admitted / Class at Leaving text boxes.
    String liveClass(String controllerText, String fallback) {
      final t = controllerText.trim();
      if (t.isEmpty || t.toLowerCase() == 'unassigned') return fallback;
      return t;
    }

    final slcData = <String, dynamic>{
      'admissionNo': '${student.stuRegId}',
      'studentName': live(_studentNameController.text, student.studentName),
      'fatherName': live(_fatherNameController.text, student.fatherName ?? ''),
      'className': student.classSecDisplay,
      'dob': live(_dobController.text, dob),
      'admissionDate': live(
        _admissionDateController.text,
        student.admissionDate ?? '',
      ),
      'address': live(_addressController.text, address),
      'admittedClass': liveClass(
        _classAdmittedController.text,
        // Shot 3i fix 3: an empty admitted class prints '-' — never fall
        // back to the leaving class on a legal document.
        admittedClassName.isNotEmpty ? admittedClassName : '-',
      ),
      'leftClass': liveClass(
        _classLeavingController.text,
        leftClassName.isNotEmpty ? leftClassName : student.classSecDisplay,
      ),
      'duesPaidUpTo': live(_duesPaidUpToController.text, duesPaidUpTo),
      'leavingDate': leavingDate,
      'conduct': conduct,
      'reason': reason,
      'remarks': remarks,
      'leftDate': leavingDate,
      'charactor': conduct,
      'termOfLeaving': reason,
    };

    if (!mounted) return;
    ReportPreviewModal.show(
      context,
      request: ReportRequest(
        type: ReportType.slc,
        id: '${student.stuRegId}',
        extraParams: {
          'slcData': slcData,
          'branchName': meta?.branchName ?? '',
          'branchAddress': meta?.branchAddress ?? '',
        },
      ),
    );
  }

  void _handlePrintRegister() {
    final meta = ref.read(shellMetadataProvider).valueOrNull;
    final state = ref.read(schoolLeavingProvider);

    final leavers = _visibleStudents(state)
        .where((s) => s.hasSLC)
        .map(
          (s) => <String, dynamic>{
            'stuRegId': s.stuRegId.toString(),
            'regId': s.stuRegId.toString(),
            'name': s.studentName,
            'studentName': s.studentName,
            'father': s.fatherName ?? '',
            'fatherName': s.fatherName ?? '',
            'className': s.classSecDisplay,
            'classLeft': s.classSecDisplay,
            'dateLeft': s.existingSlcDate ?? '',
            'leavingDate': s.existingSlcDate ?? '',
            'reason': _normalizeReason(s.existingSlcTerm),
          },
        )
        .toList();

    if (leavers.isEmpty) {
      _showSnackBar('No leaving records available to print', isError: true);
      return;
    }

    ReportPreviewModal.show(
      context,
      request: ReportRequest(
        type: ReportType.slcRegister,
        titleOverride: 'SLC Register',
        extraParams: {
          'sessionYear': meta?.sessionYear ?? '2026-27',
          'leavers': leavers,
          'branchName': meta?.branchName ?? '-',
          'branchAddress': meta?.branchAddress ?? '-',
        },
      ),
    );
  }

  Future<void> _selectLeavingDate() async {
    final state = ref.read(schoolLeavingProvider);
    // Shot 3d: also allow picking a date while admin Edit SLC mode is on.
    if (!state.isFormEditable && !state.editingSlc) return;

    final picked = await showDatePicker(
      context: context,
      initialDate: state.leavingDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2050),
    );

    if (picked != null) {
      ref.read(schoolLeavingProvider.notifier).setLeavingDate(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sem = context.sem;
    final state = ref.watch(schoolLeavingProvider);

    ref.listen<SchoolLeavingState>(schoolLeavingProvider, (prev, next) {
      if (next.errorMessage != null &&
          next.errorMessage != prev?.errorMessage) {
        _showSnackBar(next.errorMessage!, isError: true);
      } else if (next.toast != null && next.toast != prev?.toast) {
        _showSnackBar(next.toast!, isError: false);
      }

      if (next.remarks != _remarksController.text) {
        _remarksController.text = next.remarks;
      }

      // Phase L-7d: selecting a student is 100% read-only. The Shot 2b
      // auto-reconcile that used to fire here (UPDATE Student_Class SET
      // Present = 0 on every selection of a student with an SLC) silently
      // flipped re-admitted students (#4605-shape: historical SchLeaving row
      // + active Present = 1 enrollment) back into Alumni and dropped them
      // from the Students Directory. It is removed — the only remaining
      // enrollment writes on this screen are the explicit Commit School
      // Leaving flow (_handleCommit -> _reconcileEnrollment) and the
      // explicit Revoke SLC / Re-Admit dialog.
      final loaded = next.selectedStudent;
      final previous = prev?.selectedStudent;
      final isNewSelection =
          loaded != null &&
          (previous == null || previous.stuRegId != loaded.stuRegId);

      // Shot 3d: (re)populate the editable certificate particulars whenever
      // a student is newly selected. The DOB / address / classes / dues-paid
      // month enrichment arrives via the provider's certificateFields map
      // (computed inside selectStudent, like computeDues).
      if (isNewSelection) {
        // Shot 3i fix 5: leaving Edit SLC mode on EVERY student selection
        // change — otherwise the edit-mode unlock survives into the next
        // student and defeats the arrears lock for a student with dues.
        setState(() {
          _editingSlc = false;
        });
        ref.read(schoolLeavingProvider.notifier).setEditingSlc(false);
        _syncCertificateControllers(loaded);
      }

      // Shot 3d: DB enrichment landed — fill the enrichment-only fields
      // (leave any immediate identity fields untouched). Shot 3e: dates
      // render as clean dd-MMM-yyyy (no '00:00:00' tails), text fields are
      // Title-Cased, and 'Dues Paid Up To' falls back to the formatted
      // leaving date when no paid voucher exists (matching the PDF).
      final enriched = next.certificateFields;
      final prevEnriched = prev?.certificateFields;
      final selectedNow = next.selectedStudent;
      // Shot 3i fix 6: compare enrichment CONTENT, not map identity. The
      // certificateFields map is recreated on every SchoolLeavingState emit,
      // so the old reference comparison fired on EVERY state change and
      // wiped the admin's unsaved edits to DOB / address / classes / dues.
      // Fill only when a NEW student was selected (the controllers were
      // just cleared, so filling is safe) or when a value actually changed
      // (enrichment for a new StuRegID arrives, or saved overrides landed
      // after Update SLC Record).
      final contentChanged = !mapEquals(
        prevEnriched ?? const <String, String>{},
        enriched,
      );
      if (enriched.isNotEmpty &&
          selectedNow != null &&
          (selectedNow.stuRegId != _lastEnrichedStuRegId || contentChanged)) {
        final sid = selectedNow.stuRegId;
        final duesRaw = enriched['duesPaidUpTo'] ?? '';
        final duesText = duesRaw.trim().isNotEmpty
            ? _formatCertDate(duesRaw)
            : DateFormat('dd-MMM-yyyy').format(next.leavingDate);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final stillSelected = ref.read(schoolLeavingProvider).selectedStudent;
          if (stillSelected?.stuRegId != sid) return;
          _lastEnrichedStuRegId = sid;
          setState(() {
            _dobController.text = _formatCertDate(enriched['dob']);
            final admCert = (enriched['admissionDate'] ?? '').trim();
            if (admCert.isNotEmpty &&
                _admissionDateController.text.trim().isEmpty) {
              _admissionDateController.text = _formatCertDate(admCert);
            }
            _addressController.text = SlcPdfGenerator.formatValue(
              enriched['address'] ?? '',
            );
            final admittedRaw = enriched['admittedClass'] ?? '';
            if (admittedRaw.trim().isNotEmpty) {
              _classAdmittedController.text = SlcPdfGenerator.formatValue(
                admittedRaw,
              );
            }
            final leftRaw = enriched['leftClass'] ?? '';
            if (leftRaw.trim().isNotEmpty) {
              _classLeavingController.text = SlcPdfGenerator.formatValue(
                leftRaw,
              );
            }
            _duesPaidUpToController.text = duesText;
          });
        });
      }
    });

    final student = state.selectedStudent;
    final printEnabled = state.hasExistingSlc || state.committedSlc != null;
    final commitDisabled = state.hasExistingSlc;

    final fromParam = () {
      try {
        return GoRouterState.of(context).uri.queryParameters['from'];
      } catch (_) {
        return null;
      }
    }();
    final backTarget = fromParam;
    final backLabel = backTarget != null && backTarget.startsWith('/students/')
        ? 'Back to Student Profile'
        : 'Back to Students';

    if (ResponsiveBreakpoints.isMobile(context)) {
      return _buildMobileScaffold(
        state,
        student,
        printEnabled,
        commitDisabled,
        backTarget,
        backLabel,
      );
    }

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            _handleCommit,
        const SingleActivator(LogicalKeyboardKey.keyP, control: true): () {
          if (printEnabled) _handlePrintCertificate();
        },
        const SingleActivator(LogicalKeyboardKey.keyT, control: true): () {
          ref.read(schoolLeavingProvider.notifier).setTodayDate();
        },
      },
      child: Focus(
        autofocus: true,
        child: Container(
          color: sem.surfaceCanvas,
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── a) Title Block (~44px) ──
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () =>
                              context.go(backTarget ?? '/students'),
                          icon: const Icon(Icons.arrow_back, size: 14),
                          label: Text(backLabel),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: sem.textPrimary,
                            side: BorderSide(color: sem.borderSubtle),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'School Leaving',
                                style: AppTypography.h2.copyWith(
                                  color: sem.textPrimary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Student withdrawal clearance and School Leaving Certificate (SLC)',
                                style: AppTypography.bodySmall.copyWith(
                                  color: sem.textSecondary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (student != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: state.hasExistingSlc
                            ? sem.info.bg
                            : (state.hasDues ? sem.danger.bg : sem.success.bg),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                          color: state.hasExistingSlc
                              ? sem.info.border
                              : (state.hasDues
                                    ? sem.danger.border
                                    : sem.success.border),
                        ),
                      ),
                      child: Text(
                        state.hasExistingSlc
                            ? 'SLC Issued'
                            : (state.hasDues
                                  ? 'Arrears Blocked'
                                  : 'Clearance Ready'),
                        style: AppTypography.bodySmall.copyWith(
                          color: state.hasExistingSlc
                              ? sem.info.fg
                              : (state.hasDues
                                    ? sem.danger.fg
                                    : sem.success.fg),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),

              // ── b) Two-Column Split (5:7 ratio) ──
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // LEFT CARD: STUDENT CLEARANCE DOSSIER (Flex 5)
                    Expanded(
                      flex: 5,
                      child: Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: sem.surfaceCard,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                          border: Border.all(color: sem.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Header Strip
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.md,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: sem.surfaceSunken,
                                border: Border(
                                  bottom: BorderSide(color: sem.borderSubtle),
                                ),
                              ),
                              child: Text(
                                'STUDENT CLEARANCE DOSSIER',
                                style: AppTypography.label.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                  color: sem.textPrimary,
                                ),
                              ),
                            ),
                            Expanded(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(AppSpacing.md),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    // Shot 3f: instant student search.
                                    _buildStudentSearchField(state),
                                    if (_studentSearchQuery
                                        .trim()
                                        .isNotEmpty) ...[
                                      const SizedBox(height: AppSpacing.sm),
                                      _buildStudentMatchChips(
                                        _searchFilteredStudents(state),
                                      ),
                                    ],
                                    const SizedBox(height: AppSpacing.sm),

                                    // Student Selector
                                    InputDecorator(
                                      decoration: const InputDecoration(
                                        labelText: 'Student',
                                        hintText: 'Search by Reg ID or name',
                                        isDense: true,
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        border: OutlineInputBorder(),
                                      ),
                                      child: DropdownButtonHideUnderline(
                                        child: DropdownButton<int>(
                                          value:
                                              (student != null &&
                                                  _visibleStudents(state).any(
                                                    (s) =>
                                                        s.stuRegId ==
                                                        student.stuRegId,
                                                  ))
                                              ? student.stuRegId
                                              : null,
                                          isDense: true,
                                          isExpanded: true,
                                          menuMaxHeight: 400,
                                          hint: const Text(
                                            'Search by Reg ID or name',
                                          ),
                                          // Shot 3a: ghost rows filtered out.
                                          // Shot 3f: live search filter — the
                                          // selected student is ALWAYS kept in
                                          // the items so DropdownButton's
                                          // value never fails to resolve.
                                          items: _studentDropdownItems(
                                            _searchFilteredStudents(state),
                                            state,
                                          ),
                                          onChanged: (val) {
                                            ref
                                                .read(
                                                  schoolLeavingProvider
                                                      .notifier,
                                                )
                                                .selectStudent(val);
                                          },
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: AppSpacing.md),

                                    // Identity Card (when selected)
                                    if (student != null) ...[
                                      Container(
                                        padding: const EdgeInsets.all(
                                          AppSpacing.md,
                                        ),
                                        decoration: BoxDecoration(
                                          color: sem.surfaceSunken,
                                          borderRadius: BorderRadius.circular(
                                            AppRadius.md,
                                          ),
                                          border: Border.all(
                                            color: sem.borderSubtle,
                                          ),
                                        ),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            // Avatar 64x64
                                            Container(
                                              width: 64,
                                              height: 64,
                                              decoration: BoxDecoration(
                                                color: sem.brandSoft,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppRadius.md,
                                                    ),
                                                border: Border.all(
                                                  color: sem.borderSubtle,
                                                ),
                                              ),
                                              alignment: Alignment.center,
                                              child: Text(
                                                student.nameFirst.isNotEmpty
                                                    ? student.nameFirst[0]
                                                          .toUpperCase()
                                                    : 'S',
                                                style: AppTypography.h2
                                                    .copyWith(
                                                      color: sem.brandPrimary,
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(
                                              width: AppSpacing.md,
                                            ),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    student.studentName,
                                                    style: AppTypography.h3
                                                        .copyWith(
                                                          color:
                                                              sem.textPrimary,
                                                        ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Father: ${student.fatherName ?? '-'}',
                                                    style: AppTypography
                                                        .bodySmall
                                                        .copyWith(
                                                          color:
                                                              sem.textSecondary,
                                                        ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Class: ${student.classSecDisplay}',
                                                    style: AppTypography
                                                        .bodySmall
                                                        .copyWith(
                                                          color:
                                                              sem.textSecondary,
                                                        ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'Admitted: ${_admittedDisplay(student)}',
                                                    style: AppTypography
                                                        .bodySmall
                                                        .copyWith(
                                                          color: sem.textMuted,
                                                        ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: AppSpacing.md),

                                      // Financial Arrears Gate Card
                                      _buildArrearsGateCard(state),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(width: AppSpacing.md),

                    // RIGHT CARD: WITHDRAWAL DETAILS & CERTIFICATE (Flex 7)
                    Expanded(
                      flex: 7,
                      child: Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: sem.surfaceCard,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                          border: Border.all(color: sem.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Header Strip with 4px brand primary accent
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.md,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: sem.surfaceSunken,
                                border: Border(
                                  bottom: BorderSide(color: sem.borderSubtle),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 4,
                                    height: 14,
                                    decoration: BoxDecoration(
                                      color: sem.brandPrimary,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'WITHDRAWAL DETAILS & CERTIFICATE',
                                    style: AppTypography.label.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                      color: sem.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: student == null
                                  ? _buildEmptyState()
                                  : SingleChildScrollView(
                                      padding: const EdgeInsets.all(
                                        AppSpacing.md,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          _buildStatusBanner(state),
                                          const SizedBox(height: AppSpacing.md),
                                          _buildWithdrawalForm(state),
                                        ],
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xs),

              // ── c) Pinned Action Bar (~52px) ──
              Container(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                decoration: BoxDecoration(
                  color: sem.surfaceCard,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: sem.borderSubtle),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _handlePrintRegister,
                        icon: const Icon(Icons.print_outlined, size: 16),
                        label: const Text('Print SLC Register'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: sem.textPrimary,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      OutlinedButton.icon(
                        onPressed: printEnabled
                            ? _handlePrintCertificate
                            : null,
                        icon: const Icon(Icons.description_outlined, size: 16),
                        label: Text(
                          state.hasExistingSlc
                              ? 'Reprint Leaving Certificate'
                              : 'Print Leaving Certificate',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: sem.textPrimary,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      ElevatedButton.icon(
                        onPressed: commitDisabled ? null : _handleCommit,
                        icon: const Icon(Icons.exit_to_app, size: 16),
                        label: const Text('Commit School Leaving'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: sem.danger.fg,
                          foregroundColor: sem.onBrand,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final sem = context.sem;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.person_search_outlined, size: 48, color: sem.textMuted),
          const SizedBox(height: 12),
          Text(
            'Select Student First',
            style: AppTypography.h3.copyWith(color: sem.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Choose a student to view clearance status and record a withdrawal.',
            style: AppTypography.bodySmall.copyWith(color: sem.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildArrearsGateCard(SchoolLeavingState state) {
    final sem = context.sem;
    final dues = state.outstandingDues;
    final months = state.overdueMonths;
    final isBlocked = dues > 0;

    if (isBlocked) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: sem.danger.bg,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: sem.danger.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'OUTSTANDING DUES BALANCE',
                  style: AppTypography.label.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: sem.danger.fg,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: sem.danger.fg,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    'BLOCKED',
                    style: AppTypography.bodySmall.copyWith(
                      color: sem.onBrand,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Rs. ${dues.toStringAsFixed(0)}',
              style: AppTypography.h2.copyWith(
                color: sem.danger.fg,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Student has out standing dues Rs. ${dues.toStringAsFixed(0)} for $months Months. Must pay before left',
              style: AppTypography.bodySmall.copyWith(
                color: sem.danger.fg,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Status: BLOCKED',
              style: AppTypography.bodySmall.copyWith(
                color: sem.danger.fg,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () {
                      final stuId = state.selectedStudent?.stuRegId;
                      final fromParam = () {
                        try {
                          return GoRouterState.of(context)
                              .uri
                              .queryParameters['from'];
                        } catch (_) {
                          return null;
                        }
                      }();
                      final returnToLeavingUrl =
                          '/students/leaving?studentId=$stuId'
                          '${fromParam != null && fromParam.isNotEmpty ? '&from=${Uri.encodeComponent(fromParam)}' : ''}';
                      context.go(
                        '/fees/receipts?studentId=$stuId'
                        '&from=${Uri.encodeComponent(returnToLeavingUrl)}',
                      );
                    },
                    icon: const Icon(Icons.payment, size: 16),
                    label: const Text('Pay Arrears Now'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: sem.danger.fg,
                      foregroundColor: sem.onBrand,
                      minimumSize: const Size(0, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: () {
                    ref
                        .read(schoolLeavingProvider.notifier)
                        .refreshSelectedStudent();
                  },
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Refresh Status'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: sem.danger.fg,
                    side: BorderSide(color: sem.danger.border),
                    minimumSize: const Size(0, 40),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.success.bg,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: sem.success.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'OUTSTANDING DUES BALANCE',
            style: AppTypography.label.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: sem.success.fg,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Rs. 0.00',
            style: AppTypography.h3.copyWith(
              color: sem.success.fg,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Financial Clearance Verified',
            style: AppTypography.bodySmall.copyWith(
              color: sem.success.fg,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBanner(SchoolLeavingState state) {
    final sem = context.sem;
    if (state.committedSlc != null) {
      // Shot 3e: clean dd-MMM-yyyy (strip any raw '2026-11-15' / timestamp).
      final dateStr = _formatCertDate(
        state.committedSlc!['LeftDate']?.toString(),
      );
      final bannerDate = dateStr.isEmpty ? '-' : dateStr;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: sem.success.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: sem.success.border),
        ),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, size: 16, color: sem.success.fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'School leaving committed on $bannerDate. Certificate is ready to print.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.success.fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (state.hasExistingSlc) {
      // Shot 3e: clean dd-MMM-yyyy left date in the banner.
      final formattedLeft = _formatCertDate(
        state.selectedStudent?.existingSlcDate,
      );
      final leftDate = formattedLeft.isEmpty ? '-' : formattedLeft;
      // Shot 3a: normalize the legacy 'Compeletd Studies' typo on display.
      final term = _normalizeReason(state.selectedStudent?.existingSlcTerm);
      final termLabel = term.isEmpty ? '-' : term;
      // Phase L-7d: a re-admitted student (#4605-shape) carries a historical
      // SchLeaving row AND an active Present = 1 enrollment in the current
      // session. They are NOT currently withdrawn — say so explicitly
      // instead of the read-only 'record already exists' wording that
      // implied an active departure.
      final currentSession =
          (ref.read(shellMetadataProvider).valueOrNull?.sessionYear ?? '')
              .trim();
      final selected = state.selectedStudent;
      final isCurrentlyActive =
          selected != null &&
          selected.present == 1 &&
          (currentSession.isEmpty ||
              (selected.sessionYr ?? '').trim() == currentSession);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: sem.info.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: sem.info.border),
        ),
        child: Wrap(
          spacing: 4,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(Icons.info_outline, size: 16, color: sem.info.fg),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                _editingSlc
                    ? 'Editing the existing School Leaving record (left $leftDate, $termLabel). Correct the fields below, then Update SLC Record.'
                    : isCurrentlyActive
                    ? 'Historical SLC on file — Student is currently Active in ${selected.classSecDisplay}.'
                    : 'A School Leaving record already exists for this student (left $leftDate, $termLabel). Fields are read-only.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.info.fg,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            // Shot 3a: admin Edit SLC toggle. Shot 3d: also flips the
            // provider's editingSlc flag so the leaving setters
            // (date/reason/conduct/remarks) accept taps in edit mode.
            TextButton.icon(
              onPressed: () {
                final next = !_editingSlc;
                setState(() => _editingSlc = next);
                ref.read(schoolLeavingProvider.notifier).setEditingSlc(next);
              },
              icon: Icon(
                _editingSlc ? Icons.close_rounded : Icons.edit_outlined,
                size: 14,
              ),
              label: Text(
                _editingSlc ? 'Cancel Edit' : 'Edit SLC',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: TextButton.styleFrom(
                foregroundColor: sem.info.fg,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            if (_editingSlc)
              FilledButton.icon(
                onPressed: _updateSlcRecord,
                icon: const Icon(Icons.save_outlined, size: 14),
                label: const Text(
                  'Update SLC Record',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: sem.brandPrimary,
                  foregroundColor: sem.onBrand,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            // Shot 3a: admin delete for corrupted / bogus entries.
            TextButton.icon(
              onPressed: _deleteSlcRecord,
              icon: const Icon(Icons.delete_outline_rounded, size: 14),
              label: const Text(
                'Delete Record',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              style: TextButton.styleFrom(
                foregroundColor: sem.danger.fg,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            // Shot 2b: escape hatch — an SLC issued by mistake can be
            // revoked and the student re-admitted in one action.
            TextButton.icon(
              onPressed: _revokeSlc,
              icon: const Icon(Icons.settings_backup_restore_rounded, size: 14),
              label: const Text(
                'Revoke SLC / Re-Admit',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              style: TextButton.styleFrom(
                foregroundColor: sem.info.fg,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
      );
    }

    if (state.hasDues) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: sem.warning.bg,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: sem.warning.border),
        ),
        child: Row(
          children: [
            Icon(Icons.lock_outline, size: 16, color: sem.warning.fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Withdrawal details are locked until all arrears are paid.',
                style: AppTypography.bodySmall.copyWith(
                  color: sem.warning.fg,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: sem.success.bg,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.success.border),
      ),
      child: Row(
        children: [
          Icon(Icons.verified_outlined, size: 16, color: sem.success.fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Financial clearance verified. Ready to record withdrawal.',
              style: AppTypography.bodySmall.copyWith(
                color: sem.success.fg,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWithdrawalForm(SchoolLeavingState state) {
    // Shot 3a: Edit SLC mode unlocks the locked read-only form.
    final enabled = state.isFormEditable || _editingSlc;
    final sem = context.sem;

    return Tooltip(
      message: !enabled && state.hasDues
          ? 'Pay arrears first to enable withdrawal details'
          : '',
      child: IgnorePointer(
        ignoring: !enabled,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.65,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Shot 3d: editable certificate particulars — every field
              // printed on the School Leaving Certificate can be corrected
              // on-screen before printing (new SLC or Edit SLC mode).
              _buildCertificateParticulars(enabled),
              const SizedBox(height: AppSpacing.md),

              // Row 1: Effective Leaving Date + Today button
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: enabled ? _selectLeavingDate : null,
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Effective Leaving Date',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          border: OutlineInputBorder(),
                          suffixIcon: Icon(Icons.calendar_today, size: 16),
                        ),
                        child: Text(
                          DateFormat('dd-MMM-yyyy').format(state.leavingDate),
                          style: AppTypography.bodySmall,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  OutlinedButton.icon(
                    onPressed: enabled
                        ? () => ref
                              .read(schoolLeavingProvider.notifier)
                              .setTodayDate()
                        : null,
                    icon: const Icon(Icons.today, size: 16),
                    label: const Text('Today'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: sem.textPrimary,
                      minimumSize: const Size(90, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              // Row 2: Reason for Leaving
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Reason for Leaving',
                    style: AppTypography.label.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sem.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  // Batch 1 (Ailyans): Wrap instead of Row so the two new
                  // reason options ('On Parent's Request', 'Discharge') never
                  // overflow the card at narrow widths.
                  Wrap(
                    spacing: AppSpacing.md,
                    runSpacing: 4,
                    children: [
                      _buildRadioOption<String>(
                        value: 'Leaving',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Leaving',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'On Parent\'s Request',
                        groupValue: _normalizeReason(state.reason),
                        label: 'On Parent\'s Request',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Discharge',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Discharge',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Completed Studies',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Completed Studies',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Dismissed',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Dismissed',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              // Row 3: Character & Conduct
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Character & Conduct',
                    style: AppTypography.label.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sem.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      _buildRadioOption<String>(
                        value: 'Good ',
                        // Shot 3d: match normalized so legacy DB casing
                        // ('good', 'GOOD', 'Good ') still SELECTS Good and
                        // tapping any option always updates state.
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Good',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      _buildRadioOption<String>(
                        value: 'Satisfactory',
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Satisfactory',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      _buildRadioOption<String>(
                        value: 'Bad',
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Bad',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              // Row 4: Administrative Remarks
              TextField(
                controller: _remarksController,
                enabled: enabled,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Administrative Remarks',
                  hintText: 'Enter any remarks for the certificate (optional)',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.all(10),
                ),
                style: AppTypography.bodySmall,
                onChanged: (val) =>
                    ref.read(schoolLeavingProvider.notifier).setRemarks(val),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Shot 3d: the 8 pre-printed certificate particulars as a clean
  /// 2-column grid of compact editable text fields, pre-populated from the
  /// selected student. Values are read live by [_handlePrintCertificate]
  /// so any on-screen tweak shows up on the printed PDF immediately.
  Widget _buildCertificateParticulars(bool enabled) {
    final sem = context.sem;
    Widget field(String label, TextEditingController controller) {
      return TextField(
        controller: controller,
        enabled: enabled,
        maxLines: 1,
        style: AppTypography.bodySmall.copyWith(color: sem.textPrimary),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: sem.textSecondary),
          isDense: true,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
        ),
      );
    }

    Widget row(Widget left, Widget right) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: left),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: right),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 3.5,
              height: 14,
              decoration: BoxDecoration(
                color: sem.brandPrimary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'CERTIFICATE PARTICULARS (editable before print)',
                style: AppTypography.label.copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                  color: sem.textPrimary,
                  letterSpacing: 0.5,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        row(
          field('Student Name', _studentNameController),
          field('Father Name', _fatherNameController),
        ),
        const SizedBox(height: AppSpacing.sm),
        row(
          field('Date of Birth', _dobController),
          field('Admission Date', _admissionDateController),
        ),
        const SizedBox(height: AppSpacing.sm),
        row(
          field('Class Admitted', _classAdmittedController),
          field('Class at Leaving', _classLeavingController),
        ),
        const SizedBox(height: AppSpacing.sm),
        row(
          field('Dues Paid Up To', _duesPaidUpToController),
          field('Address', _addressController),
        ),
      ],
    );
  }

  /// Shot 3f: one desktop dropdown row — 'RegID - Name' + SLC badge.
  DropdownMenuItem<int> _buildStudentDropdownItem(LeavingStudentRow s) {
    final sem = context.sem;
    return DropdownMenuItem<int>(
      value: s.stuRegId,
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${s.stuRegId} - ${s.studentName}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: sem.textPrimary),
            ),
          ),
          if (s.hasExistingSlc)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: sem.info.bg,
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Text(
                'SLC Issued',
                style: AppTypography.bodySmall.copyWith(
                  fontSize: 10,
                  color: sem.info.fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Shot 3f: dropdown items for the (possibly search-filtered) list, with
  /// the currently selected student ALWAYS kept in the list even when the
  /// query doesn't match it — so DropdownButton's `value` never throws the
  /// "There should be exactly one item with [DropdownButton]'s value"
  /// assertion error.
  List<DropdownMenuItem<int>> _studentDropdownItems(
    List<LeavingStudentRow> filtered,
    SchoolLeavingState state,
  ) {
    final items = filtered.map(_buildStudentDropdownItem).toList();
    final selected = state.selectedStudent;
    if (selected != null &&
        !filtered.any((s) => s.stuRegId == selected.stuRegId)) {
      items.insert(0, _buildStudentDropdownItem(selected));
    }
    return items;
  }

  Widget _buildRadioOption<T>({
    required T value,
    required T? groupValue,
    required String label,
    required ValueChanged<T?> onChanged,
  }) {
    final sem = context.sem;
    return InkWell(
      onTap: () => onChanged(value),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Radio<T>(
            value: value,
            // ignore: deprecated_member_use
            groupValue: groupValue,
            // ignore: deprecated_member_use
            onChanged: onChanged,
            activeColor: sem.brandPrimary,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: AppTypography.bodySmall.copyWith(color: sem.textPrimary),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileScaffold(
    SchoolLeavingState state,
    LeavingStudentRow? student,
    bool printEnabled,
    bool commitDisabled,
    String? backTarget,
    String backLabel,
  ) {
    final sem = context.sem;
    return Scaffold(
      backgroundColor: sem.surfaceCanvas,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildMobileHeader(state, student, backTarget, backLabel),
                    const SizedBox(height: AppSpacing.sm),
                    _buildMobileKpiRow(state, student),
                    const SizedBox(height: AppSpacing.sm),
                    _buildMobileStudentSelectorCard(state, student),
                    const SizedBox(height: AppSpacing.sm),
                    if (student != null) ...[
                      _buildMobileStudentIdentityCard(student),
                      const SizedBox(height: AppSpacing.sm),
                      _buildMobileArrearsGateCard(state),
                      const SizedBox(height: AppSpacing.sm),
                      _buildStatusBanner(state),
                      const SizedBox(height: AppSpacing.sm),
                      _buildMobileWithdrawalForm(state),
                      const SizedBox(height: AppSpacing.sm),
                    ] else ...[
                      _buildEmptyState(),
                    ],
                  ],
                ),
              ),
            ),
            _buildMobileStickyActions(state, printEnabled, commitDisabled),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileHeader(
    SchoolLeavingState state,
    LeavingStudentRow? student,
    String? backTarget,
    String backLabel,
  ) {
    final sem = context.sem;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Row(
            children: [
              if (backTarget != null) ...[
                IconButton(
                  icon: const Icon(Icons.arrow_back, size: 20),
                  onPressed: () => context.go(backTarget),
                  tooltip: backLabel,
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'School Leaving',
                      style: AppTypography.h2.copyWith(
                        color: sem.textPrimary,
                        fontSize: 18,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Withdrawal clearance and Leaving Certificate',
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textSecondary,
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (student != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: state.hasExistingSlc
                  ? sem.info.bg
                  : (state.hasDues ? sem.danger.bg : sem.success.bg),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: state.hasExistingSlc
                    ? sem.info.border
                    : (state.hasDues ? sem.danger.border : sem.success.border),
              ),
            ),
            child: Text(
              state.hasExistingSlc
                  ? 'SLC Issued'
                  : (state.hasDues ? 'Blocked' : 'Cleared'),
              style: AppTypography.bodySmall.copyWith(
                color: state.hasExistingSlc
                    ? sem.info.fg
                    : (state.hasDues ? sem.danger.fg : sem.success.fg),
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMobileKpiRow(
    SchoolLeavingState state,
    LeavingStudentRow? student,
  ) {
    final sem = context.sem;
    return Row(
      children: [
        Expanded(
          child: MobileKpiCard(
            label: 'ISSUED CERTIFICATES',
            value: '${_visibleStudents(state).where((s) => s.hasSLC).length}',
            icon: Icons.history_edu,
            accentColor: sem.brandPrimary,
            accentSoftBg: sem.brandSoft,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: MobileKpiCard(
            label: 'CLEARANCE STATUS',
            value: student != null
                ? (state.hasDues ? 'Arrears' : 'Cleared')
                : 'No Student',
            icon: Icons.verified_user_outlined,
            accentColor: state.hasDues ? sem.danger.fg : sem.success.fg,
            accentSoftBg: state.hasDues ? sem.danger.bg : sem.success.bg,
          ),
        ),
      ],
    );
  }

  Widget _buildMobileStudentSelectorCard(
    SchoolLeavingState state,
    LeavingStudentRow? student,
  ) {
    final sem = context.sem;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 3.5,
                height: 14,
                decoration: BoxDecoration(
                  color: sem.brandPrimary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'STUDENT CLEARANCE DOSSIER',
                  style: AppTypography.label.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
                    color: sem.textPrimary,
                    letterSpacing: 0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          // Shot 3f: instant student search (mobile).
          _buildStudentSearchField(state),
          if (_studentSearchQuery.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            _buildStudentMatchChips(_searchFilteredStudents(state)),
          ],
          const SizedBox(height: AppSpacing.sm),
          MobileDropdownField<int>(
            label: 'Student',
            value:
                (student != null &&
                    _visibleStudents(state)
                        .any((s) => s.stuRegId == student.stuRegId))
                ? student.stuRegId
                : null,
            hintText: 'Search by Reg ID or name',
            // Shot 3a: ghost rows filtered out. Shot 3f: live search
            // filter — the selected student is ALWAYS kept in the items
            // so the dropdown's value never fails to resolve.
            items: _studentDropdownItems(_searchFilteredStudents(state), state),
            onChanged: (val) {
              ref.read(schoolLeavingProvider.notifier).selectStudent(val);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMobileStudentIdentityCard(LeavingStudentRow student) {
    final sem = context.sem;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: sem.brandSoft,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: sem.borderSubtle),
            ),
            alignment: Alignment.center,
            child: Text(
              student.nameFirst.isNotEmpty
                  ? student.nameFirst[0].toUpperCase()
                  : 'S',
              style: AppTypography.h3.copyWith(color: sem.brandPrimary),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  student.studentName,
                  style: AppTypography.label.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: sem.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'Father: ${student.fatherName ?? '-'}',
                  style: AppTypography.bodySmall.copyWith(
                    color: sem.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'Class: ${student.classSecDisplay}',
                  style: AppTypography.bodySmall.copyWith(
                    color: sem.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Admitted: ${_admittedDisplay(student)}',
                  style: AppTypography.bodySmall.copyWith(color: sem.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileArrearsGateCard(SchoolLeavingState state) {
    final dues = state.outstandingDues;
    final isBlocked = dues > 0;
    final sem = context.sem;

    if (isBlocked) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: sem.danger.bg,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: sem.danger.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'OUTSTANDING DUES BALANCE',
                    style: AppTypography.label.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: sem.danger.fg,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: sem.danger.fg,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    'BLOCKED',
                    style: AppTypography.bodySmall.copyWith(
                      color: sem.onBrand,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Rs. ${dues.toStringAsFixed(0)}',
              style: AppTypography.h3.copyWith(
                color: sem.danger.fg,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Status: BLOCKED',
              style: AppTypography.bodySmall.copyWith(
                color: sem.danger.fg,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () {
                final stuId = state.selectedStudent?.stuRegId;
                final fromParam = () {
                  try {
                    return GoRouterState.of(context)
                        .uri
                        .queryParameters['from'];
                  } catch (_) {
                    return null;
                  }
                }();
                final returnToLeavingUrl =
                    '/students/leaving?studentId=$stuId'
                    '${fromParam != null && fromParam.isNotEmpty ? '&from=${Uri.encodeComponent(fromParam)}' : ''}';
                context.go(
                  '/fees/receipts?studentId=$stuId'
                  '&from=${Uri.encodeComponent(returnToLeavingUrl)}',
                );
              },
              icon: const Icon(Icons.payment, size: 16),
              label: const Text('Pay Arrears Now'),
              style: ElevatedButton.styleFrom(
                backgroundColor: sem.danger.fg,
                foregroundColor: sem.onBrand,
                minimumSize: const Size(0, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            OutlinedButton.icon(
              onPressed: () {
                ref
                    .read(schoolLeavingProvider.notifier)
                    .refreshSelectedStudent();
              },
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Refresh Status'),
              style: OutlinedButton.styleFrom(
                foregroundColor: sem.danger.fg,
                side: BorderSide(color: sem.danger.border),
                minimumSize: const Size(0, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return _buildArrearsGateCard(state);
  }

  Widget _buildMobileWithdrawalForm(SchoolLeavingState state) {
    final enabled = state.isFormEditable;
    final sem = context.sem;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 3.5,
                height: 14,
                decoration: BoxDecoration(
                  color: sem.brandPrimary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'WITHDRAWAL DETAILS',
                  style: AppTypography.label.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
                    color: sem.textPrimary,
                    letterSpacing: 0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          IgnorePointer(
            ignoring: !enabled,
            child: Opacity(
              opacity: enabled ? 1.0 : 0.65,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Effective Leaving Date + Today
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: enabled ? _selectLeavingDate : null,
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: 'Effective Leaving Date',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              border: OutlineInputBorder(),
                              suffixIcon: Icon(Icons.calendar_today, size: 16),
                            ),
                            child: Text(
                              DateFormat('dd-MMM-yyyy')
                                  .format(state.leavingDate),
                              style: AppTypography.bodySmall,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      OutlinedButton(
                        onPressed: enabled
                            ? () => ref
                                  .read(schoolLeavingProvider.notifier)
                                  .setTodayDate()
                            : null,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: sem.textPrimary,
                          minimumSize: const Size(60, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                        child: const Text('Today'),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Reason for Leaving
                  Text(
                    'Reason for Leaving',
                    style: AppTypography.label.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sem.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: 4,
                    children: [
                      _buildRadioOption<String>(
                        value: 'Leaving',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Leaving',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'On Parent\'s Request',
                        groupValue: _normalizeReason(state.reason),
                        label: 'On Parent\'s Request',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Discharge',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Discharge',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Completed Studies',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Completed Studies',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Dismissed',
                        groupValue: _normalizeReason(state.reason),
                        label: 'Dismissed',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setReason(val),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Character & Conduct
                  Text(
                    'Character & Conduct',
                    style: AppTypography.label.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sem.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: 4,
                    children: [
                      _buildRadioOption<String>(
                        value: 'Good ',
                        // Shot 3d: normalized matching (see desktop form).
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Good',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Satisfactory',
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Satisfactory',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                      _buildRadioOption<String>(
                        value: 'Bad',
                        groupValue: _conductOptionValue(state.conduct),
                        label: 'Bad',
                        onChanged: (val) => ref
                            .read(schoolLeavingProvider.notifier)
                            .setConduct(val),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Remarks
                  TextField(
                    controller: _remarksController,
                    enabled: enabled,
                    minLines: 2,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Administrative Remarks',
                      hintText: 'Enter any remarks for the certificate',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.all(10),
                    ),
                    style: AppTypography.bodySmall,
                    onChanged: (val) => ref
                        .read(schoolLeavingProvider.notifier)
                        .setRemarks(val),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileStickyActions(
    SchoolLeavingState state,
    bool printEnabled,
    bool commitDisabled,
  ) {
    final student = state.selectedStudent;
    final sem = context.sem;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        border: Border(top: BorderSide(color: sem.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _handlePrintRegister,
                  icon: const Icon(Icons.print_outlined, size: 16),
                  label: const Text('SLC Register'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: sem.textPrimary,
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: printEnabled ? _handlePrintCertificate : null,
                  icon: const Icon(Icons.description_outlined, size: 16),
                  label: Text(
                    state.hasExistingSlc ? 'Reprint SLC' : 'Print SLC',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: sem.textPrimary,
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (student != null && !commitDisabled) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 44,
              child: ElevatedButton.icon(
                onPressed: commitDisabled ? null : _handleCommit,
                icon: const Icon(Icons.exit_to_app, size: 16),
                label: const Text('Commit School Leaving'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: sem.danger.fg,
                  foregroundColor: sem.onBrand,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
