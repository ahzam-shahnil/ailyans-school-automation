import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';

import '../../core/db/database.dart';
import '../../core/providers/available_sessions_provider.dart';
import '../../core/providers/clock_provider.dart';
import '../../core/providers/student_list_provider.dart';
import '../../core/providers/voucher_generation_provider.dart';
import '../../core/theme/app_semantic_colors.dart';
import '../../core/theme/app_theme_tokens.dart';
import '../../core/utils/date_parse.dart';
import '../../core/utils/platform_compat.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../core/utils/tenant_storage.dart';
import '../../core/utils/voucher_pdf_generator.dart';
import '../../models/fee_receipt_view.dart';
import '../../models/school_class.dart';
import '../../models/voucher_preview_row.dart';
import '../../core/providers/dashboard_metrics_provider.dart';
import '../../core/providers/shell_metadata_provider.dart';
import '../../core/sync/sync_provider.dart';
import '../../widgets/reports/report_definition.dart';
import '../../widgets/reports/report_preview_modal.dart';
import '../../widgets/voucher/voucher.dart';

/// Production VoucherGenerationScreen hosted within AppShell.
/// Matches locked designs:
/// - fees-vouchers-v1-configuration.png
/// - fees-vouchers-v1-batch-progress.png
/// - fees-vouchers-v1-batch-complete.png
///
/// UI refactor: grouped inputs, pill late-fine control, fee-head chip grid,
/// dashboard KPI strip, zebra table with sticky header + pill status badges.

// Refined institutional palette for the voucher engine mapped to canonical tokens.
mixin _VoucherPalette {
  AppSemanticColors get sem;

  Color get _vgInkPrimary => sem.textPrimary;
  Color get _vgInputBorderRest => sem.borderSubtle;
  Color get _vgDeepNavy => sem.brandPrimary;
  Color get _vgOxfordBlue => sem.info.fg;
  Color get _vgBlueTint => sem.info.bg;
  Color get _vgTeal => sem.accentVouchers;
  Color get _vgTealTint => sem.surfaceSunken;
  Color get _vgIndigoTint => sem.surfaceSunken;
  Color get _vgBlueBorder => sem.borderStrong;
  Color get _vgVioletBorder => sem.borderSubtle;
  Color get _vgVioletDeep => sem.brandPrimary;
  Color get _vgVioletTint => sem.surfaceSunken;
  Color get _vgEmeraldBorder => sem.success.border;
  Color get _vgEmerald => sem.success.fg;
  Color get _vgEmeraldTint => sem.success.bg;
  Color get _vgAmberBorder => sem.warning.border;
  Color get _vgAmberTint => sem.warning.border;
  Color get _vgAmberTintLight => sem.warning.bg;
  Color get _vgSlateHeader => sem.surfaceSunken;
  Color get _vgRowBorder => sem.borderSubtle;

  InputDecoration _vgInputDecoration({
    String? labelText,
    String? hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    bool dense = true,
    EdgeInsetsGeometry? contentPadding,
  }) => _buildVgInputDecoration(
    sem,
    labelText: labelText,
    hintText: hintText,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    dense: dense,
    contentPadding: contentPadding,
  );
}

/// Reloads every voucher generated for the given [filters], used by the
/// print/share path. `VoucharMas.ForMonth` stores the normalized label
/// (`'Oct-2026'`), so the lookup must normalize the human label
/// (`'October 2026'`) before querying or generated vouchers are invisible.
Future<List<FeeReceiptView>> loadGeneratedVouchersForFilters(
  dynamic db,
  VoucherGenFilters filters, {
  bool wholeSchool = false,
  Set<int>? stuRegIds,
}) async {
  final forMonth = normalizeBillingMonthForStorage(filters.billingMonth);
  final yyMm = billingMonthToYyMm(filters.billingMonth);
  final isSingle =
      !wholeSchool &&
      filters.mode == 'single' &&
      filters.selectedStuRegId != null;
  final stuRegIdParam = isSingle ? filters.selectedStuRegId : null;
  final classIdParam = isSingle ? null : filters.classId;
  final stuInFilter = (stuRegIds == null || stuRegIds.isEmpty)
      ? ''
      : 'AND vm.Student_Class_StuRegID IN (${stuRegIds.join(',')})';

  final rows = await db.rawQuery(
    '''
    SELECT vm.*, sr.NameFirst, sr.NameMiddle, sr.NameLast, sr.F_Name,
           c.CName AS class_name, cs.SecName AS section_name,
           sc.ClassRollNo, sc.SessionYr,
           COALESCE((
             SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
             WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
           ), 0) AS AdvanceDeducted
    FROM VoucharMas vm
    JOIN Stu_Reg sr ON vm.student_class_StuRegId = sr.Stu_RegID
    LEFT JOIN Student_Class sc
      ON sr.Stu_RegID = sc.Stu_RegID AND sc.SessionYr = vm.SessionYr
    LEFT JOIN Class c ON sc.ClassID = c.ClassID
    LEFT JOIN ClassSec cs ON sc.ClassSecID = cs.ClassSecID
    WHERE vm.ForMonth = ?
      AND SUBSTR(vm.VoucherMasID, 1, 4) = ?
      AND (? IS NULL OR vm.ClassID = ?)
      AND (? IS NULL OR vm.Student_Class_StuRegID = ?)
      $stuInFilter
    ORDER BY COALESCE(sc.ClassID, vm.ClassID) ASC,
             COALESCE(cs.SecName, '') ASC,
             COALESCE(sc.ClassRollNo, 999999) ASC,
             vm.Student_Class_StuRegID ASC
  ''',
    [forMonth, yyMm, classIdParam, classIdParam, stuRegIdParam, stuRegIdParam],
  );

  final out = <FeeReceiptView>[];
  for (final row in rows) {
    final vid = row['VoucherMasID'] as String;
    final det = await db.rawQuery(
      '''
      SELECT vd.feeParameterID, vd.Amount, vd.Discount,
             fp.ParamDesciption
      FROM VoucharDet vd
      LEFT JOIN FeeParameters fp ON vd.feeParameterID = fp.FeeParamID
      WHERE vd.VoucharMasID = ?
      ORDER BY vd.feeParameterID ASC
    ''',
      [vid],
    ) as List<Map<String, Object?>>;
    out.add(
      FeeReceiptView.fromFlatMap(
        Map<String, dynamic>.from(row),
        lineItems: det.map((m) => Map<String, dynamic>.from(m)).toList(),
      ),
    );
  }
  return out;
}

class VoucherGenerationScreen extends ConsumerStatefulWidget {
  const VoucherGenerationScreen({
    super.key,
    this.initialMode,
    this.initialStuRegId,
  });

  /// Deep link payload from Student Profile:
  /// `/fees/vouchers?mode=single&stuRegId=...`.
  final String? initialMode;
  final int? initialStuRegId;

  @override
  ConsumerState<VoucherGenerationScreen> createState() =>
      _VoucherGenerationScreenState();
}

class _VoucherGenerationScreenState
    extends ConsumerState<VoucherGenerationScreen>
    with _VoucherPalette {
  @override
  AppSemanticColors get sem => context.sem;

  final currencyFormat = NumberFormat('#,##0');
  final dateFormat = DateFormat('dd-MMM-yyyy');
  late final TextEditingController _lateFineController;
  bool _hasValidated = false;
  bool _isParamExpanded = true;
  bool _hasAutoCollapsed = false;
  bool _hasAutoOpenedSheet = false;

  // Shot 6c: when true the Single/Selected Student Voucher workspace renders
  // inline across the full screen instead of the old cramped AlertDialog.
  bool _isSingleStudentFullScreen = false;

  // Shot 6e: last non-zero late fine amount, restored when the fee-table
  // Late Fine checkbox is re-checked.
  int? _lastNonZeroLateFine;

  /// Shot 6j: true only while the initState post-frame callback applies the
  /// open-time 'All Classes' default, so the filter-change listener does not
  /// mistake it for a user cohort edit and dismiss the completion summary.
  bool _applyingOpenDefault = false;

  // Layout constants for the preview table.
  static const double _kIdColWidth = 82;
  static const double _kStatusColWidth = 112;
  static const double _kPrintColWidth = 36;
  static const double _kDeleteColWidth = 36;
  static const double _kColGap = 6;
  static const double _kRowHeight = 40;

  @override
  void initState() {
    super.initState();
    _lateFineController = TextEditingController(text: '100');
    // Sync sessionYr to the app's active session (from app_config default_session_yr).
    // In production, AppShell pre-loads shellMetadataProvider before any screen mounts,
    // so the value is available immediately. In tests (no DB), the provider isn't
    // loaded — skip the sync rather than triggering a DB query that leaves a timer pending.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      // 0. Deep link payload from Student Profile
      // (`/fees/vouchers?mode=single&stuRegId=...`). Apply it before the
      // open-default logic so single mode is never flipped back to batch and
      // the initial session sync below preserves the selected student.
      final deepLinkMode = widget.initialMode;
      final deepLinkStuRegId = widget.initialStuRegId;
      if (deepLinkMode != null || deepLinkStuRegId != null) {
        ref
            .read(voucherGenFiltersProvider.notifier)
            .applyDeepLink(mode: deepLinkMode, stuRegId: deepLinkStuRegId);
      }

      // 0b. Shot 6j: opening the screen in batch mode defaults the cohort
      // filter to 'All Classes' (classId == null) so every eligible student
      // across the school shows immediately. Single-student deep-links
      // (Student Profile '+ Generate Single Voucher') keep their payload.
      final openFilters = ref.read(voucherGenFiltersProvider);
      if (openFilters.mode == 'batch' && openFilters.classId != null) {
        _applyingOpenDefault = true;
        ref.read(voucherGenFiltersProvider.notifier).setClassId(null);
        _applyingOpenDefault = false;
      }

      // 1. Session year — this is the *initial* sync, so it must preserve a
      // deep-linked selectedStuRegId. A user-initiated setSessionYr still
      // clears it.
      final metaAsync = ref.read(shellMetadataProvider);
      if (metaAsync.hasValue) {
        final meta = metaAsync.valueOrNull;
        if (meta != null) {
          final current = ref.read(voucherGenFiltersProvider).sessionYr;
          if (current != meta.sessionYear) {
            ref
                .read(voucherGenFiltersProvider.notifier)
                .syncSessionFromShell(meta.sessionYear);
          }
        }
      }

      // 2. Billing month + dates from clockProvider in MMM-yyyy format (e.g. Oct-2026)
      final now = ref.read(clockProvider)();
      const monthNames = [
        'January',
        'February',
        'March',
        'April',
        'May',
        'June',
        'July',
        'August',
        'September',
        'October',
        'November',
        'December',
      ];
      final expectedMonth = now.year >= 2020
          ? DateFormat('MMM-yyyy').format(DateTime(now.year, now.month, 1))
          : '${monthNames[now.month - 1]} ${now.year}';
      final filters = ref.read(voucherGenFiltersProvider);
      if ((filters.billingMonth.isEmpty || !filters.isBillingMonthExplicit) &&
          filters.billingMonth != expectedMonth) {
        final notifier = ref.read(voucherGenFiltersProvider.notifier);
        notifier.setBillingMonth(expectedMonth, explicit: false);
        notifier.setIssueDate(DateTime(now.year, now.month, 1));
        notifier.setDueDate(DateTime(now.year, now.month, 10));
      }

      // 3. Shot 6c deep-link: arriving with single mode or a pre-selected
      // student (e.g. from Student Profile's '+ Generate Single Voucher')
      // opens the full-screen single-student workspace automatically.
      final linked = ref.read(voucherGenFiltersProvider);
      if (linked.mode == 'single' || linked.selectedStuRegId != null) {
        setState(() => _isSingleStudentFullScreen = true);
      }
    });
  }

  @override
  void dispose() {
    _lateFineController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // LOGIC (unchanged)
  // ---------------------------------------------------------------------------

  /// The unified fee structure table starts expanded by default so fee heads
  /// and Late Fine controls are immediately visible without an extra click.
  bool _isFeeStructureExpanded = true;

  Future<void> _handleGenerateTrigger(int eligibleCount) async {
    final execState = ref.read(voucherGenExecutionProvider);
    if (execState.isGenerating) return;

    final filters = ref.read(voucherGenFiltersProvider);
    if (filters.sessionYr.isEmpty ||
        filters.billingMonth.isEmpty ||
        filters.dueDate.isBefore(filters.issueDate)) {
      setState(() => _hasValidated = true);
      return;
    }

    if (eligibleCount <= 0) return;

    // Shot 6f: 'All Classes' (classId == null) means whole-school billing —
    // route to the school-wide confirm + generate + summary/print flow
    // instead of aborting. A specific class keeps the per-class flow.
    if (filters.classId == null) {
      await _confirmGenerateAllSchool(context);
      return;
    }

    final classesAsync = ref.read(classesProvider);
    final classes = classesAsync.valueOrNull ?? [];
    final match = classes
        .where((c) => c.classId == filters.classId)
        .firstOrNull;
    final rawClassName = match?.cName ?? '${filters.classId}';
    final classLabel = rawClassName.replaceFirst(
      RegExp(r'^Class\s*', caseSensitive: false),
      '',
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Create $eligibleCount vouchers for Class $classLabel, ${filters.billingMonth}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: sem.brandPrimary,
              foregroundColor: sem.onBrand,
            ),
            child: const Text('Create'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await _onGenerate();
    }
  }

  Future<void> _onGenerate() async {
    final execState = ref.read(voucherGenExecutionProvider);
    if (execState.isGenerating) return;

    // Shot 6a: Generate overwrites existing UNPAID vouchers for the month so
    // a cohort with 'Generated' rows can be re-generated in one click. Paid
    // vouchers are never touched.
    await ref
        .read(voucherGenExecutionProvider.notifier)
        .generateVouchers(overwriteExisting: true);
  }

  /// Deletes every already-generated UNPAID voucher in the current preview cohort
  /// (`VoucharDet` + `VoucharMas`), keeping Paid and Partially-Paid vouchers locked.
  Future<void> _deleteGeneratedVouchers(
    List<VoucherPreviewRow> generatedRows,
  ) async {
    if (generatedRows.isEmpty) return;
    final deleted = await ref
        .read(voucherGenExecutionProvider.notifier)
        .deleteVouchersByIds({for (final r in generatedRows) r.voucherId});
    if (!mounted) return;
    final locked = generatedRows.length - deleted;
    if (locked > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            deleted > 0
                ? 'Deleted $deleted unpaid voucher(s); $locked paid/partial voucher(s) remain locked.'
                : 'Cannot delete: $locked paid/partial voucher(s) remain permanently locked.',
          ),
          backgroundColor: sem.warning.fg,
        ),
      );
    }
  }

  Future<void> _onRegenerateUnpaid() async {
    final filters = ref.read(voucherGenFiltersProvider);

    // Shot 6f: with 'All Classes' selected, Regenerate means the whole
    // school — reuse the school-wide confirm + generate + summary flow.
    if (filters.classId == null) {
      await _confirmGenerateAllSchool(context);
      return;
    }

    final classesAsync = ref.read(classesProvider);
    final classes = classesAsync.valueOrNull ?? [];
    final match = classes
        .where((c) => c.classId == filters.classId)
        .firstOrNull;
    final resolvedClassName = match?.cName ?? 'Class ${filters.classId}';
    final sectionLabel = filters.classSecId == null
        ? 'All Sections'
        : 'Section ${filters.classSecId}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Regenerate Vouchers'),
        content: Text(
          'Cohort: $resolvedClassName / $sectionLabel / ${filters.billingMonth} / ${filters.sessionYr}\n\n'
          'This will delete all UNPAID vouchers for this cohort and regenerate them '
          'with the current fee-head configuration.\n\n'
          'Paid vouchers are never touched. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: sem.brandPrimary,
              foregroundColor: sem.onBrand,
            ),
            child: const Text('Regenerate'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final summary = await ref
        .read(voucherGenExecutionProvider.notifier)
        .regenerateUnpaidCohortVouchers();
    if (!mounted) return;

    // Phase L-10: refresh the summary chips (Ready/Generated/Arrears) so a
    // Regenerate that adds/removes arrears is reflected immediately.
    ref.invalidate(voucherGenPreviewProvider);

    if (summary != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Regenerated ${summary.generatedCount} voucher(s) with current configuration.',
          ),
          backgroundColor: sem.success.fg,
        ),
      );
    } else {
      final error = ref.read(voucherGenExecutionProvider).error;
      if (error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error), backgroundColor: sem.danger.fg),
        );
      }
    }
  }

  Future<void> _onRecalculateArrears() async {
    final result = await ref
        .read(voucherGenExecutionProvider.notifier)
        .recalculateUnpaidCohortArrears();
    if (!mounted) return;
    if (result == null) {
      final error = ref.read(voucherGenExecutionProvider).error;
      if (error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error), backgroundColor: sem.danger.fg),
        );
      }
      return;
    }
    final lockedNote = result.lockedCount > 0
        ? ' (${result.lockedCount} paid/partial locked)'
        : '';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Recalculated arrears for ${result.updatedCount} unpaid voucher(s)$lockedNote.',
        ),
        backgroundColor: sem.success.fg,
      ),
    );
  }

  void _onEscape() {
    final execState = ref.read(voucherGenExecutionProvider);
    if (execState.completionSummary != null) {
      ref.read(voucherGenExecutionProvider.notifier).clearSummary();
    }
  }

  void _onGenerateAnother() {
    ref.read(voucherGenExecutionProvider.notifier).clearSummary();
    ref.read(voucherGenFiltersProvider.notifier).clearFilters();
    if (ResponsiveBreakpoints.isMobile(context)) {
      setState(() => _isParamExpanded = true);
      final updatedFilters = ref.read(voucherGenFiltersProvider);
      _openParamSheet(context, updatedFilters, 0, 0, false);
    }
  }

  Future<void> _openPrintPreview({
    List<FeeReceiptView>? specific,
    bool wholeSchool = false,
  }) async {
    List<FeeReceiptView> receipts;
    try {
      receipts =
          specific ?? await _loadGeneratedVouchers(wholeSchool: wholeSchool);
      // Shot 2b fix: if the month-scoped query found nothing for the
      // single-student workspace, fall back to that student's latest
      // voucher regardless of billing month so Print never dead-ends
      // right after generation.
      if (receipts.isEmpty &&
          !wholeSchool &&
          ref.read(voucherGenFiltersProvider).selectedStuRegId != null) {
        receipts = await _loadLatestVouchersForStudents({
          ref.read(voucherGenFiltersProvider).selectedStuRegId!,
        });
      }
    } catch (e, st) {
      debugPrint('Print preview load failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed to load vouchers: $e')));
      return;
    }
    if (receipts.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No generated vouchers to print')),
      );
      return;
    }
    if (!mounted) return;
    await ReportPreviewModal.show(
      context,
      request: ReportRequest(
        type: ReportType.feeVoucher,
        vouchers: receipts,
        extraParams: _resolveBranchPrintParams(),
      ),
    );
  }

  Map<String, String> _resolveBranchPrintParams() {
    final meta = ref.read(shellMetadataProvider).valueOrNull;
    final isAilyans = TenantStorage.isAilyansBrand(meta);
    final branchName =
        (meta?.branchName != null && meta!.branchName.trim().isNotEmpty)
        ? meta.branchName.trim()
        : (isAilyans ? 'Ailyans Higher Secondary School' : 'ByteWave School');
    final branchAddress =
        (meta?.branchAddress != null && meta!.branchAddress.trim().isNotEmpty)
        ? meta.branchAddress.trim()
        : '-';
    return {
      'branchName': branchName,
      'branchAddress': branchAddress,
      'bankName': 'Askari Bank Limited',
      'bankBranch': isAilyans ? 'Ballo Khel Road' : 'Main Branch',
      'bankAcctNo': '4528',
    };
  }

  /// Shot 6d: opens the print preview for the given students' generated
  /// vouchers (per-row print icon, Print Selected, post-generation dialog).
  Future<void> _printVouchersForStudents(Set<int> stuRegIds) async {
    if (stuRegIds.isEmpty) return;
    List<FeeReceiptView> receipts;
    try {
      receipts = await _loadGeneratedVouchers(stuRegIds: stuRegIds);
      // Shot 2b fix: clicking Print 0.1s after generating a single voucher
      // must ALWAYS open the preview. If the month-scoped query misses
      // (ForMonth text mismatch, prefix mismatch), fall back to the latest
      // VoucherMasID for these students queried straight from SQLite.
      if (receipts.isEmpty) {
        receipts = await _loadLatestVouchersForStudents(stuRegIds);
      }
    } catch (e, st) {
      debugPrint('Print voucher load failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed to load vouchers: $e')));
      return;
    }
    if (receipts.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No generated vouchers to print')),
      );
      return;
    }
    if (!mounted) return;
    await ReportPreviewModal.show(
      context,
      request: ReportRequest(
        type: ReportType.feeVoucher,
        vouchers: receipts,
        extraParams: _resolveBranchPrintParams(),
      ),
    );
  }

  Future<void> _sharePdf() async {
    List<FeeReceiptView> receipts;
    try {
      receipts = await _loadGeneratedVouchers();
    } catch (e, st) {
      debugPrint('Share PDF voucher load failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed to load vouchers: $e')));
      return;
    }
    if (receipts.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No generated vouchers to share')),
      );
      return;
    }
    try {
      final printParams = _resolveBranchPrintParams();
      final bytes = await ThreeCopyVouchersPdf.generate(
        vouchers: receipts,
        branchName: printParams['branchName']!,
        branchAddress: printParams['branchAddress']!,
        bankName: printParams['bankName']!,
        bankBranch: printParams['bankBranch']!,
        bankAcctNo: printParams['bankAcctNo']!,
      );
      final monthStr = ref
          .read(voucherGenFiltersProvider)
          .billingMonth
          .replaceAll(' ', '_');
      if (isLegacyWindows()) {
        await openPdfExternal(
          bytes: bytes,
          fileName: 'Fee_Vouchers_$monthStr.pdf',
        );
      } else {
        await Printing.sharePdf(
          bytes: bytes,
          filename: 'Fee_Vouchers_$monthStr.pdf',
        );
      }
    } catch (e, st) {
      debugPrint('Share PDF failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed to share PDF: $e')));
    }
  }

  Future<List<FeeReceiptView>> _loadGeneratedVouchers({
    bool wholeSchool = false,
    Set<int>? stuRegIds,
  }) async {
    final filters = ref.read(voucherGenFiltersProvider);
    final db = await DatabaseService.instance.database;
    return loadGeneratedVouchersForFilters(
      db,
      filters,
      wholeSchool: wholeSchool,
      stuRegIds: stuRegIds,
    );
  }

  /// Shot 2b fix: loads each student's LATEST voucher (highest
  /// VoucherMasID) directly from SQLite, ignoring the billing-month filter.
  /// Used as the print fallback right after single-student generation.
  Future<List<FeeReceiptView>> _loadLatestVouchersForStudents(
    Set<int> stuRegIds,
  ) async {
    if (stuRegIds.isEmpty) return const [];
    final db = await DatabaseService.instance.database;
    final ids = stuRegIds.join(',');
    final rows = await db.rawQuery('''
      SELECT vm.*, sr.NameFirst, sr.NameMiddle, sr.NameLast, sr.F_Name,
             c.CName AS class_name, cs.SecName AS section_name,
             sc.ClassRollNo, sc.SessionYr,
             COALESCE((
               SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
               WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
             ), 0) AS AdvanceDeducted
      FROM VoucharMas vm
      JOIN Stu_Reg sr ON vm.student_class_StuRegId = sr.Stu_RegID
      LEFT JOIN Student_Class sc
        ON sr.Stu_RegID = sc.Stu_RegID AND sc.SessionYr = vm.SessionYr
      LEFT JOIN Class c ON sc.ClassID = c.ClassID
      LEFT JOIN ClassSec cs ON sc.ClassSecID = cs.ClassSecID
      WHERE vm.VoucherMasID IN (
        SELECT MAX(VoucherMasID) FROM VoucharMas
        WHERE Student_Class_StuRegID IN ($ids)
      )
      ORDER BY COALESCE(sc.ClassID, vm.ClassID) ASC,
               COALESCE(cs.SecName, '') ASC,
               COALESCE(sc.ClassRollNo, 999999) ASC,
               vm.Student_Class_StuRegID ASC
    ''');

    final out = <FeeReceiptView>[];
    for (final row in rows) {
      final vid = row['VoucherMasID'] as String;
      final det = await db.rawQuery(
        '''
        SELECT vd.feeParameterID, vd.Amount, vd.Discount,
               fp.ParamDesciption
        FROM VoucharDet vd
        LEFT JOIN FeeParameters fp ON vd.feeParameterID = fp.FeeParamID
        WHERE vd.VoucharMasID = ?
        ORDER BY vd.feeParameterID ASC
      ''',
        [vid],
      );
      out.add(
        FeeReceiptView.fromFlatMap(
          Map<String, dynamic>.from(row),
          lineItems: det.map((m) => Map<String, dynamic>.from(m)).toList(),
        ),
      );
    }
    return out;
  }

  Future<void> _pickDate(
    BuildContext context,
    DateTime initialDate,
    ValueChanged<DateTime> onPicked,
  ) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2010),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      onPicked(picked);
    }
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final filters = ref.watch(voucherGenFiltersProvider);

    // Reactive session sync: adopt the active session once metadata resolves
    // after mount, without clearing a deep-linked student (initial sync
    // semantics). A user-initiated setSessionYr still clears it.
    ref.listen<AsyncValue<ShellMetadata>>(shellMetadataProvider, (
      previous,
      next,
    ) {
      next.whenData((meta) {
        if (meta.sessionYear.isNotEmpty) {
          ref
              .read(voucherGenFiltersProvider.notifier)
              .syncSessionFromShell(meta.sessionYear);
        }
      });
    });

    final previewAsync = ref.watch(voucherGenPreviewProvider);
    final execState = ref.watch(voucherGenExecutionProvider);

    final previewList = previewAsync.valueOrNull ?? [];
    final eligibleCount = previewList.length;
    final readyRows = previewList
        .where((r) => r.status != VoucherPreviewStatus.alreadyGenerated)
        .toList();
    final generatedRows = previewList
        .where((r) => r.status == VoucherPreviewStatus.alreadyGenerated)
        .toList();

    final readyCount = readyRows.length;
    final generatedCount = generatedRows.length;
    final waiverCount = previewList
        .where((r) => r.status == VoucherPreviewStatus.fullWaiver)
        .length;

    final int displayBilled;
    final String displayLabel;

    if (readyRows.isNotEmpty) {
      displayBilled = readyRows.fold<int>(0, (s, r) => s + r.netPayable);
      displayLabel = 'Estimated Net Billed';
    } else if (generatedRows.isNotEmpty) {
      displayBilled = generatedRows.fold<int>(0, (s, r) => s + r.netPayable);
      displayLabel = 'Cohort Total Billed';
    } else {
      displayBilled = 0;
      displayLabel = 'Estimated Net Billed';
    }

    // Error feedback
    ref.listen<VoucherGenState>(voucherGenExecutionProvider, (prev, next) {
      if (next.error != null && next.error != prev?.error) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(next.error!), backgroundColor: sem.danger.fg),
        );
      }
    });

    // Preview auto-collapse listener for medium tier
    ref.listen<AsyncValue<List<VoucherPreviewRow>>>(voucherGenPreviewProvider, (
      prev,
      next,
    ) {
      if (mounted &&
          (prev?.valueOrNull == null || prev!.valueOrNull!.isEmpty) &&
          next.valueOrNull != null &&
          next.valueOrNull!.isNotEmpty) {
        setState(() {
          _hasAutoCollapsed = true;
          _isParamExpanded = false;
        });
      }
    });

    // Filter change listener: dismiss completion summary when cohort/filter
    // changes. The Shot 6j open-time default (All Classes) is applied by the
    // initState post-frame callback below and is NOT a user edit, so it must
    // not dismiss an already-visible completion summary.
    ref.listen<VoucherGenFilters>(voucherGenFiltersProvider, (prev, next) {
      if (prev == null) return;
      if (prev.classId != next.classId ||
          prev.classSecId != next.classSecId ||
          prev.billingMonth != next.billingMonth ||
          prev.sessionYr != next.sessionYr ||
          prev.mode != next.mode ||
          prev.selectedStuRegId != next.selectedStuRegId) {
        if (_applyingOpenDefault) return;
        if (ref.read(voucherGenExecutionProvider).completionSummary != null) {
          ref.read(voucherGenExecutionProvider.notifier).clearSummary();
        }
      }
    });

    // Shot 6c: full-screen Single/Selected Student Voucher workspace.
    if (_isSingleStudentFullScreen) {
      final classesAsync = ref.read(classesProvider);
      final classList = classesAsync.valueOrNull ?? const <SchoolClass>[];
      final preSelected = filters.selectedStuRegId;
      return Container(
        color: sem.surfaceCanvas,
        child: _SingleVoucherWorkspace(
          sessionYr: filters.sessionYr,
          billingMonth: filters.billingMonth,
          classes: classList
              .map((c) => (id: c.classId, label: c.cName))
              .toList(),
          initialStuRegId: filters.selectedStuRegId,
          onPrintVouchers: _printVouchersForStudents,
          initialSelected: preSelected != null
              ? <int>{preSelected}
              : const <int>{},
          onBack: () {
            ref.read(voucherGenFiltersProvider.notifier).setMode('batch');
            setState(() => _isSingleStudentFullScreen = false);
          },
        ),
      );
    }

    if (ResponsiveBreakpoints.isMobile(context)) {
      if (filters.classId == null && !_hasAutoOpenedSheet) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_hasAutoOpenedSheet) {
            _hasAutoOpenedSheet = true;
            _openParamSheet(
              context,
              filters,
              readyCount,
              generatedCount,
              execState.isGenerating,
            );
          }
        });
      }
      return _buildCompactLayout(
        context,
        filters,
        previewAsync,
        previewList,
        eligibleCount,
        waiverCount,
        displayLabel,
        displayBilled,
        readyCount,
        generatedCount,
        execState,
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyG, control: true): () =>
            _handleGenerateTrigger(eligibleCount),
        const SingleActivator(LogicalKeyboardKey.keyG, meta: true): () =>
            _handleGenerateTrigger(eligibleCount),
        const SingleActivator(LogicalKeyboardKey.escape): _onEscape,
      },
      child: Focus(
        autofocus: true,
        child: Container(
          color: sem.surfaceCanvas,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 1024) {
                return _buildMediumLayout(
                  context,
                  filters,
                  previewAsync,
                  previewList,
                  eligibleCount,
                  waiverCount,
                  displayLabel,
                  displayBilled,
                  readyCount,
                  generatedCount,
                  execState,
                );
              }

              return _buildExpandedLayout(
                context,
                constraints,
                filters,
                previewAsync,
                previewList,
                eligibleCount,
                waiverCount,
                displayLabel,
                displayBilled,
                readyCount,
                generatedCount,
                execState,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedLayout(
    BuildContext context,
    BoxConstraints constraints,
    VoucherGenFilters filters,
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount,
    VoucherGenState execState,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Main workspace: Left column (Title + Parameters, 34%) aligned at
        // the exact same top edge as Right preview pane (66%).
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 34,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(eligibleCount, filters, execState),
                    const SizedBox(height: AppSpacing.xs),
                    Expanded(
                      child: _buildConfigurationCard(
                        context,
                        filters,
                        readyCount,
                        generatedCount,
                        execState.isGenerating,
                        showCohortFilters: false,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                flex: 66,
                child: _buildPreviewPane(
                  context,
                  filters,
                  previewAsync,
                  previewList,
                  eligibleCount,
                  waiverCount,
                  displayLabel,
                  displayBilled,
                  readyCount,
                  generatedCount,
                  execState,
                  showCohortFilter: true,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: AppSpacing.sm),

        // Sticky bottom action bar or progress panel
        if (execState.isGenerating)
          _buildVoucherProgressPanel(execState)
        else
          VoucherActionBar(
            impactState: execState.error != null
                ? VoucherImpactState.error
                : (eligibleCount == 0
                      ? VoucherImpactState.zero
                      : VoucherImpactState.normal),
            count: eligibleCount,
            errorText: execState.error,
            isGenerating: execState.isGenerating,
            onGenerate: (eligibleCount > 0 && !execState.isGenerating)
                ? () => _handleGenerateTrigger(eligibleCount)
                : null,
          ),
      ],
    );
  }

  Widget _buildMediumLayout(
    BuildContext context,
    VoucherGenFilters filters,
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount,
    VoucherGenState execState,
  ) {
    if (!_hasAutoCollapsed && previewList.isNotEmpty) {
      _hasAutoCollapsed = true;
      _isParamExpanded = false;
    }
    final showParamCard = _isParamExpanded || previewList.isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(eligibleCount, filters, execState, isMedium: true),
        const SizedBox(height: AppSpacing.sm),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: showParamCard
                    ? _buildConfigurationCard(
                        context,
                        filters,
                        readyCount,
                        generatedCount,
                        execState.isGenerating,
                        columnCount: 2,
                      )
                    : _buildParamSummaryCard(filters),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 580,
                  child: _buildPreviewPane(
                    context,
                    filters,
                    previewAsync,
                    previewList,
                    eligibleCount,
                    waiverCount,
                    displayLabel,
                    displayBilled,
                    readyCount,
                    generatedCount,
                    execState,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (execState.isGenerating)
          _buildVoucherProgressPanel(execState)
        else
          VoucherActionBar(
            impactState: execState.error != null
                ? VoucherImpactState.error
                : (eligibleCount == 0
                      ? VoucherImpactState.zero
                      : VoucherImpactState.normal),
            count: eligibleCount,
            errorText: execState.error,
            isGenerating: execState.isGenerating,
            onGenerate: (eligibleCount > 0 && !execState.isGenerating)
                ? () => _handleGenerateTrigger(eligibleCount)
                : null,
          ),
      ],
    );
  }

  Widget _buildParamSummaryCard(VoucherGenFilters filters) {
    final classesAsync = ref.watch(classesProvider);
    final classes = classesAsync.valueOrNull ?? [];
    final matchClass = classes
        .where((c) => c.classId == filters.classId)
        .firstOrNull;
    final classLabel =
        matchClass?.cName ??
        (filters.classId == null ? 'All Classes' : 'Class ${filters.classId}');

    final sectionsAsync = ref.watch(sectionsProvider);
    final sections = sectionsAsync.valueOrNull ?? [];
    final matchSec = sections
        .where((s) => s.classSecId == filters.classSecId)
        .firstOrNull;
    final sectionLabel = filters.classSecId == null
        ? 'All Sections'
        : 'Section ${matchSec?.secName ?? filters.classSecId}';

    final summaryText = '$classLabel · $sectionLabel · ${filters.billingMonth}';

    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              summaryText,
              style: AppTypography.body.copyWith(
                color: sem.textPrimary,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () => setState(() => _isParamExpanded = true),
            child: const Text('Edit'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // SHARED CARD CHROME
  // ---------------------------------------------------------------------------

  BoxDecoration _cardDecoration() => BoxDecoration(
    color: sem.surfaceCard,
    borderRadius: BorderRadius.circular(AppRadius.lg),
    border: Border.all(color: sem.borderSubtle),
    boxShadow: const [
      BoxShadow(color: Color(0x0A0F172A), blurRadius: 8, offset: Offset(0, 2)),
    ],
  );

  // ---------------------------------------------------------------------------
  // HEADER
  // ---------------------------------------------------------------------------

  Widget _buildHeader(
    int eligibleCount,
    VoucherGenFilters filters,
    VoucherGenState execState, {
    bool isMedium = false,
  }) {
    final from = _getFromOrigin(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (from != null && from.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => context.go(from),
                icon: const Icon(Icons.arrow_back, size: 14),
                label: Text(
                  from.contains('dashboard') ? 'Back to Dashboard' : 'Back',
                  style: const TextStyle(fontSize: 12),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                  foregroundColor: sem.textPrimary,
                  side: BorderSide(color: sem.borderSubtle),
                  splashFactory: NoSplash.splashFactory,
                  animationDuration: AppDuration.micro,
                ),
              ),
            Text(
              'Monthly Voucher Generation Engine',
              style: (isMedium ? AppTypography.h1 : AppTypography.h2).copyWith(
                color: sem.textPrimary,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        if (isMedium) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [_buildModeSwitch(filters)],
          ),
          const SizedBox(height: AppSpacing.xs),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _buildStepIndicator(filters, execState),
          ),
        ],
      ],
    );
  }

  Widget _buildModeSwitch(VoucherGenFilters filters) {
    final isBatch = filters.mode == 'batch';
    return Container(
      decoration: BoxDecoration(
        color: sem.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _modeButton(
            label: 'Batch (Cohort)',
            icon: Icons.dynamic_feed_outlined,
            isSelected: isBatch,
            onTap: () {
              ref.read(voucherGenFiltersProvider.notifier).setMode('batch');
              ref.read(voucherGenExecutionProvider.notifier).clearSummary();
            },
          ),
          _modeButton(
            label: 'Single Student',
            icon: Icons.person_outline,
            isSelected: !isBatch,
            onTap: () {
              ref.read(voucherGenFiltersProvider.notifier).setMode('single');
              ref.read(voucherGenExecutionProvider.notifier).clearSummary();
              // Unified single-student entry point: the full-screen
              // checkable student workspace (same one the fast-actions
              // button opens).
              _openSingleStudentWorkspace();
            },
          ),
        ],
      ),
    );
  }

  Widget _modeButton({
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? sem.surfaceCard : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          boxShadow: isSelected
              ? const [
                  BoxShadow(
                    color: Color(0x0A0F172A),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: isSelected ? sem.brandPrimary : sem.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppTypography.bodySmall.copyWith(
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                color: isSelected ? sem.textPrimary : sem.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepIndicator(
    VoucherGenFilters filters,
    VoucherGenState execState,
  ) {
    final int activeIndex;
    if (execState.completionSummary != null) {
      activeIndex = 3;
    } else if (execState.isGenerating) {
      activeIndex = 2;
    } else if (filters.classId != null) {
      activeIndex = 1;
    } else {
      activeIndex = 0;
    }

    const steps = ['Select', 'Preview', 'Confirm', 'Print'];

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Icon(
                Icons.chevron_right,
                size: 14,
                color: i <= activeIndex ? sem.brandPrimary : sem.textMuted,
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: i == activeIndex
                  ? sem.brandPrimary.withAlpha(20)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 18,
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: i < activeIndex
                        ? sem.brandPrimary
                        : (i == activeIndex
                              ? sem.brandPrimary
                              : sem.surfaceSunken),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: i <= activeIndex
                          ? sem.brandPrimary
                          : sem.borderSubtle,
                    ),
                  ),
                  child: i < activeIndex
                      ? Icon(Icons.check, size: 10, color: sem.onBrand)
                      : Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: i == activeIndex
                                ? sem.onBrand
                                : sem.textSecondary,
                          ),
                        ),
                ),
                const SizedBox(width: 6),
                Text(
                  steps[i],
                  style: AppTypography.bodySmall.copyWith(
                    fontWeight: i == activeIndex
                        ? FontWeight.bold
                        : FontWeight.normal,
                    color: i <= activeIndex ? sem.textPrimary : sem.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // LEFT CARD — BATCH GENERATION PARAMETERS
  // ---------------------------------------------------------------------------

  List<String> _effectiveBillingMonths(String billingMonth, String sessionYr) =>
      _sortedBillingMonths(billingMonth, sessionYr);

  /// Shot 1c — full-bleed numbered institutional header band (38px) with a
  /// 2.5px solid bottom accent border.
  Widget _buildSectionBand({
    required String number,
    required String title,
    required Color tint,
    required Color borderColor,
    Color? titleColor,
  }) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: tint,
        border: Border(bottom: BorderSide(color: borderColor, width: 2.5)),
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: borderColor,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              number,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: sem.onBrand,
                height: 1.0,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                color: titleColor ?? _vgDeepNavy,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConfigurationCard(
    BuildContext context,
    VoucherGenFilters filters,
    int readyCount,
    int generatedCount,
    bool isGenerating, {
    int columnCount = 1,
    bool showCohortFilters = true,
  }) {
    final classesAsync = ref.watch(classesProvider);
    final sectionsAsync = ref.watch(sectionsProvider);
    final bankListAsync = ref.watch(voucherBankListProvider);
    final availableSessionsAsync = ref.watch(availableSessionsProvider);

    final availableSessions =
        availableSessionsAsync.valueOrNull ?? const <String>[];
    final effectiveSessions = <String>{
      if (filters.sessionYr.isNotEmpty) filters.sessionYr,
      ...availableSessions,
      '2017-2018',
    }.toList()..sort((a, b) => b.compareTo(a));

    final classList = classesAsync.valueOrNull ?? const <SchoolClass>[];
    final classesData = classList
        .map((c) => (id: c.classId, label: c.cName))
        .toList();

    final sectionList = sectionsAsync.valueOrNull ?? const <ClassSec>[];
    final filteredSections = filters.classId == null
        ? sectionList
        : sectionList.where((s) => s.classId == filters.classId).toList();
    final sectionsData = filteredSections
        .map((s) => (id: s.classSecId, label: s.secName))
        .toList();

    final bankList = bankListAsync.valueOrNull ?? const <BankOption>[];
    final banksData = bankList
        .map((b) => (id: b.bankInfoId, label: '${b.bankName} - ${b.branch}'))
        .toList();

    final effectiveBillingMonths = _effectiveBillingMonths(
      filters.billingMonth,
      filters.sessionYr,
    );

    return SingleChildScrollView(
      child: Container(
        decoration: _cardDecoration(),
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Shot 1c: full-bleed numbered header band.
            _buildSectionBand(
              number: '1',
              title: 'Batch Generation Parameters',
              tint: _vgBlueTint,
              borderColor: _vgDeepNavy,
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // VB6-style fast actions: 1-click whole-school batch and the
                  // Single / Selected Student voucher modal.
                  _buildFastActionsRow(context, filters, isGenerating),
                  const SizedBox(height: AppSpacing.sm),
                  VoucherParameterCard(
                    sessionYear: filters.sessionYr,
                    sessionYears: effectiveSessions,
                    sessionYearError: _hasValidated && filters.sessionYr.isEmpty
                        ? 'Select a session year'
                        : null,
                    billingMonth: filters.billingMonth,
                    billingMonths: effectiveBillingMonths,
                    billingMonthError:
                        _hasValidated && filters.billingMonth.isEmpty
                        ? 'Select a billing month'
                        : null,
                    classId: filters.classId,
                    classes: classesData,
                    classError: _hasValidated && filters.classId == null
                        ? 'Select a class to continue'
                        : null,
                    sectionId: filters.classSecId,
                    sections: sectionsData,
                    issueDate: filters.issueDate,
                    issueDateError: null,
                    dueDate: filters.dueDate,
                    dueDateError: filters.dueDate.isBefore(filters.issueDate)
                        ? 'Due date must be on or after the issue date'
                        : null,
                    bankId: filters.bankId,
                    banks: banksData,
                    bankError: null,
                    lateFineAmount: filters.lateFineAmount,
                    includeArrears: filters.includeArrears,
                    onIncludeArrearsChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setIncludeArrears(val);
                    },
                    columnCount: columnCount,
                    // Shot 6e: on desktop the cohort filter lives in the right
                    // preview header — the left card stays scroll-free.
                    showCohortFilters: showCohortFilters,
                    onSessionYearChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setSessionYr(val);
                    },
                    onBillingMonthChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setBillingMonth(val);
                    },
                    onClassChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setClassId(val);
                    },
                    onSectionChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setClassSecId(val);
                    },
                    onIssueDateChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setIssueDate(val);
                    },
                    onDueDateChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setDueDate(val);
                    },
                    onBankChanged: (val) {
                      if (val != null) {
                        ref
                            .read(voucherGenFiltersProvider.notifier)
                            .setBankId(val);
                      }
                    },
                    onLateFineChanged: (val) {
                      ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setLateFineAmount(val);
                    },
                    onPickIssueDate: () => _pickDate(
                      context,
                      filters.issueDate,
                      (d) => ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setIssueDate(d),
                    ),
                    onPickDueDate: () => _pickDate(
                      context,
                      filters.dueDate,
                      (d) => ref
                          .read(voucherGenFiltersProvider.notifier)
                          .setDueDate(d),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // VB6 FAST ACTIONS — whole-school batch + single/selected student modal
  // ---------------------------------------------------------------------------

  /// Two primary VB6 actions: 1-click whole-school batch and the
  /// Single / Selected Student voucher modal. Disabled while generating.
  Widget _buildFastActionsRow(
    BuildContext context,
    VoucherGenFilters filters,
    bool isGenerating,
  ) {
    final execState = ref.watch(voucherGenExecutionProvider);
    final busy = isGenerating || execState.isGenerating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ElevatedButton.icon(
          key: const Key('generate_all_school_vouchers_btn'),
          onPressed: busy ? null : () => _confirmGenerateAllSchool(context),
          icon: const Icon(Icons.school_outlined, size: 16),
          label: const Text('Generate All School Vouchers (All Students)'),
          style: ElevatedButton.styleFrom(
            backgroundColor: _vgOxfordBlue,
            foregroundColor: sem.onBrand,
            textStyle: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
            ),
            padding: const EdgeInsets.symmetric(
              vertical: 10,
              horizontal: AppSpacing.md,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        OutlinedButton.icon(
          key: const Key('open_single_voucher_dialog_btn'),
          onPressed: busy ? null : _openSingleStudentWorkspace,
          icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
          label: const Text('Single / Selected Student Voucher'),
          style: OutlinedButton.styleFrom(
            foregroundColor: _vgTeal,
            backgroundColor: _vgTealTint,
            side: BorderSide(color: _vgTeal, width: 1.5),
            padding: const EdgeInsets.symmetric(
              vertical: 10,
              horizontal: AppSpacing.md,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
          ),
        ),
      ],
    );
  }

  /// Shot 6e: toggles the Late Fine row inside the fee-heads checklist.
  /// Checking restores the last non-zero amount (default 100); unchecking
  /// zeroes it. Keeps the inline TextField in sync (called outside build).
  void _toggleLateFine(bool? value) {
    final notifier = ref.read(voucherGenFiltersProvider.notifier);
    if (value == true) {
      final amount = _lastNonZeroLateFine ?? 100;
      notifier.setLateFineAmount(amount);
      _lateFineController.text = amount.toString();
    } else {
      final current = ref.read(voucherGenFiltersProvider).lateFineAmount;
      if (current > 0) _lastNonZeroLateFine = current;
      notifier.setLateFineAmount(0);
      _lateFineController.text = '0';
    }
  }

  /// Shot 6e: toggles the Previous Arrears row inside the fee-heads
  /// checklist.
  void _toggleIncludeArrears(bool? value) {
    ref
        .read(voucherGenFiltersProvider.notifier)
        .setIncludeArrears(value ?? true);
  }

  /// Confirms the 1-click whole-school batch with the live eligible-student
  /// count, then runs [VoucherGenExecutionNotifier.generateAllSchoolVouchers].
  Future<void> _confirmGenerateAllSchool(BuildContext context) async {
    final filters = ref.read(voucherGenFiltersProvider);
    final execState = ref.read(voucherGenExecutionProvider);
    if (execState.isGenerating) return;

    int candidates = 0;
    try {
      candidates = await countSchoolVoucherCandidates(
        sessionYr: filters.sessionYr,
        billingMonth: filters.billingMonth,
      );
    } catch (_) {
      candidates = 0;
    }

    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Generate All School Vouchers'),
        content: Text(
          'Create vouchers for $candidates eligible student(s) across all '
          'active classes, for ${filters.billingMonth}, using the checked '
          'fee heads. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final summary = await ref
        .read(voucherGenExecutionProvider.notifier)
        .generateAllSchoolVouchers();
    if (!context.mounted) return;
    if (summary == null) {
      final err =
          ref.read(voucherGenExecutionProvider).error ??
          'Whole-school generation failed.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }

    // Shot 6c: batch completion summary with a one-click Print All action.
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('batch_generation_complete_dialog'),
        title: const Text('School Vouchers Generated'),
        content: Text(
          'Successfully generated ${summary.generatedCount} voucher(s) '
          'across active classes for ${filters.billingMonth}.',
        ),
        actions: [
          ElevatedButton.icon(
            key: const Key('print_all_school_vouchers_btn'),
            onPressed: () {
              Navigator.of(ctx).pop();
              _openPrintPreview(wholeSchool: true);
            },
            icon: const Icon(Icons.print_outlined, size: 16),
            label: const Text('Print All Generated Vouchers (PDF)'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  /// Opens the full-screen Single/Selected Student Voucher workspace
  /// (Shot 6c — replaces the old cramped AlertDialog). Generation is run
  /// from inside the workspace via [VoucherGenExecutionNotifier
  /// .generateForSelectedStudents].
  void _openSingleStudentWorkspace() {
    ref.read(voucherGenFiltersProvider.notifier).setMode('single');
    ref.read(voucherGenExecutionProvider.notifier).clearSummary();
    setState(() => _isSingleStudentFullScreen = true);
  }

  /// Unified fee-head toggle for the VB6 fee structure table: updates the
  /// class-level exclusion (driving the preview, Estimated Net Billed KPI and
  /// single-class Generate) AND mirrors the resulting included set into
  /// [globalSelectedFeeParamIdsProvider] so the whole-school batch and the
  /// single/selected-student modal agree with the visible check state.
  void _toggleFeeHeadUnified(int feeParamId) {
    final filters = ref.read(voucherGenFiltersProvider);
    final allIds =
        (ref.read(allFeeParametersProvider).valueOrNull ??
                const <FeeParamOption>[])
            .map((e) => e.feeParamId)
            .toSet();

    if (filters.classId != null) {
      ref.read(voucherGenFiltersProvider.notifier).toggleFeeHead(feeParamId);
      final newExcluded = ref
          .read(voucherGenFiltersProvider)
          .excludedFeeParamIds;
      ref
          .read(globalSelectedFeeParamIdsProvider.notifier)
          .replaceAll(allIds.difference(newExcluded));
    } else {
      ref.read(globalSelectedFeeParamIdsProvider.notifier).toggle(feeParamId);
      final newGlobal = ref.read(globalSelectedFeeParamIdsProvider);
      ref
          .read(voucherGenFiltersProvider.notifier)
          .setExcludedFeeParamIds(allIds.difference(newGlobal));
    }
  }

  /// THE single VB6 fee structure table (`ID | Fee Head | Class Tariff (Rs.) |
  /// Check`). Replaces the old disconnected checkbox wrap AND the bottom
  /// class-tariff accordion: checking/unchecking a row live-updates the
  /// per-student rate, the Estimated Net Billed KPI, the preview table, and
  /// drives whole-school / single-class / selected-student generation alike.
  ///
  /// The 16 rows live in a bounded, internally-scrolling region so the card
  /// can never push the preview pane past its available height.
  /// Phase H Shot 5e — the ONE fee-head control on this screen: a single
  /// card whose header is the [FeeHeadsAccordion] summary bar
  /// ('N fee heads · Rs X per student', reactive) and whose always-visible
  /// body is the unified VB6 grid `ID | Fee Head | Class Tariff (Rs.) |
  /// Check` plus the Edit tariffs shortcut. No duplicate collapsed bar.
  Widget _buildFeeStructureTable({
    double tableHeight = 180.0,
    bool compact = false,
    bool isExpanded = true,
    VoidCallback? onToggleHeader,
  }) {
    final rows = ref.watch(voucherFeeStructureProvider);
    final filters = ref.watch(voucherGenFiltersProvider);
    final globalSelection = ref.watch(globalSelectedFeeParamIdsProvider);

    final checkedIds = filters.classId != null
        ? {
            for (final r in rows)
              if (!filters.excludedFeeParamIds.contains(r.feeParamId))
                r.feeParamId,
          }
        : globalSelection;

    return Container(
      key: const Key('fee_parameters_checklist'),
      decoration: BoxDecoration(
        color: _vgAmberTintLight,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _vgAmberBorder, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Reactive summary bar: 'N fee heads · Rs X per student'.
          // Shot 6f: IgnorePointer keeps the accordion's internal duplicate
          // checkbox grid permanently suppressed. Shot 6g: the bar itself is
          // wrapped in a GestureDetector that toggles the unified fee table
          // below (collapsed by default on load).
          // Shot 1c: high-visibility amber collapsible summary bar.
          Container(
            decoration: BoxDecoration(
              color: _vgAmberTint,
              borderRadius: BorderRadius.circular(8),
            ),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggleHeader,
              child: IgnorePointer(
                ignoring: true,
                child: FeeHeadsAccordion(
                  initiallyExpanded: false,
                  heads: [
                    for (final row in rows)
                      FeeHeadItem(
                        feeParamId: row.feeParamId,
                        name: row.description.isEmpty
                            ? 'Fee Head ${row.feeParamId}'
                            : row.description,
                        amount: row.classTariff?.toInt() ?? 0,
                        isChecked: checkedIds.contains(row.feeParamId),
                      ),
                  ],
                  isLoading: false,
                  errorMessage: null,
                  noTariffMessage: null,
                  onToggleHead: _toggleFeeHeadUnified,
                  onRetry: () => ref.invalidate(
                    voucherClassTariffsProvider(filters.classId),
                  ),
                  onOpenFeeParams: () => context.go('/fees/parameters'),
                  onEditTariffs: null,
                ),
              ),
            ),
          ),
          // Shot 6g: the table rows + Edit tariffs footer only render when
          // the summary bar is expanded (collapsed by default on load).
          if (isExpanded) ...[
            // Column header.
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: compact ? 2 : 4,
              ),
              decoration: BoxDecoration(
                color: _vgSlateHeader,
                border: Border(bottom: BorderSide(color: sem.borderSubtle)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Text(
                      'ID',
                      style: AppTypography.label.copyWith(
                        color: _vgInkPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'Fee Head',
                      style: AppTypography.label.copyWith(
                        color: _vgInkPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: compact ? 66 : 110,
                    child: Text(
                      'Class Tariff (Rs.)',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      style: AppTypography.label.copyWith(
                        color: _vgInkPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    child: Center(
                      child: Text(
                        'Check',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: sem.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Bounded, internally-scrolling body. Height adapts to the number
            // of CONFIGURED fee heads (typically 2-3 rows per class) so the
            // card stays compact instead of reserving the full tableHeight.
            SizedBox(
              height: rows.isEmpty
                  ? 40.0
                  : (rows.length * (compact ? 30.0 : 36.0)).clamp(
                      48.0,
                      tableHeight,
                    ),
              child: rows.isEmpty
                  ? Center(
                      child: Text(
                        'Fee heads load from the FeeParameters table.',
                        style: AppTypography.bodySmall.copyWith(
                          color: sem.textSecondary,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final isChecked = checkedIds.contains(row.feeParamId);
                        return InkWell(
                          onTap: () => _toggleFeeHeadUnified(row.feeParamId),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                              vertical: compact ? 1 : 2,
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 30,
                                  child: Text(
                                    '${row.feeParamId}',
                                    style: AppTypography.monospace.copyWith(
                                      fontSize: 12,
                                      color: sem.textSecondary,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    row.description.isEmpty
                                        ? 'Fee Head ${row.feeParamId}'
                                        : row.description,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.bodySmall.copyWith(
                                      color: sem.textPrimary,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: compact ? 66 : 110,
                                  child: Text(
                                    row.classTariff == null
                                        ? '—'
                                        : 'Rs. ${currencyFormat.format(row.classTariff!)}',
                                    textAlign: TextAlign.right,
                                    maxLines: 1,
                                    style: AppTypography.monospace.copyWith(
                                      fontSize: 12,
                                      color: row.classTariff == null
                                          ? sem.textMuted
                                          : sem.textPrimary,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 40,
                                  height: compact ? 28 : 32,
                                  child: Checkbox(
                                    value: isChecked,
                                    onChanged: (_) =>
                                        _toggleFeeHeadUnified(row.feeParamId),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            // Shot 6e: Previous Arrears + Late Fine live INSIDE the fee-heads
            // checklist as dedicated toggleable rows (replaces the old
            // 'Advanced Options' section in the parameter card).
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: compact ? 1 : 2,
              ),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: sem.borderSubtle)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Text(
                      '\u2014',
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: sem.textMuted,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'Previous Arrears',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textPrimary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: compact ? 66 : 110,
                    child: Text(
                      'Auto (Unpaid)',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      style: AppTypography.label.copyWith(
                        fontSize: 11,
                        color: sem.textSecondary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    height: compact ? 28 : 32,
                    child: Checkbox(
                      value: filters.includeArrears,
                      onChanged: _toggleIncludeArrears,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: compact ? 1 : 2,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Text(
                      '\u2014',
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        color: sem.textMuted,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'Late Fine (Rs.)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall.copyWith(
                        color: sem.textPrimary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: compact ? 66 : 110,
                    child: TextField(
                      controller: _lateFineController,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.right,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _vgInkPrimary,
                      ),
                      decoration: _vgInputDecoration(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                      ),
                      onChanged: (text) {
                        final parsed = int.tryParse(text.trim());
                        if (parsed != null) {
                          if (parsed > 0) _lastNonZeroLateFine = parsed;
                          ref
                              .read(voucherGenFiltersProvider.notifier)
                              .setLateFineAmount(parsed);
                        }
                      },
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    height: compact ? 28 : 32,
                    child: Checkbox(
                      value: filters.lateFineAmount > 0,
                      onChanged: _toggleLateFine,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ),
            // Always-visible Edit tariffs shortcut (single instance on screen).
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.sm,
                0,
                AppSpacing.xs,
                compact ? 2 : 4,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => context.go('/fees/parameters'),
                  icon: const Icon(Icons.tune, size: 14),
                  label: const Text('Edit tariffs'),
                  style: TextButton.styleFrom(
                    foregroundColor: sem.brandPrimary,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Mobile: quick actions + always-visible fee-heads card, placed between
  /// the parameter summary and the preview pane.
  Widget _buildMobileFastActionsCard(
    BuildContext context,
    VoucherGenFilters filters,
    VoucherGenState execState,
  ) {
    return Container(
      decoration: _cardDecoration(),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Quick Actions',
            style: AppTypography.h3.copyWith(color: sem.textPrimary),
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildFastActionsRow(context, filters, execState.isGenerating),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Fee Heads',
            style: AppTypography.h3.copyWith(color: sem.textPrimary),
          ),
          const SizedBox(height: AppSpacing.xs),
          _buildFeeStructureTable(tableHeight: 200, compact: true),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // RIGHT CARD — COHORT BILLING AUDIT & LEDGER PREVIEW
  // ---------------------------------------------------------------------------

  VoucherResultKind _resultKindFor(BatchGenerationSummary s) {
    if (s.generatedCount == 0) return VoucherResultKind.cancelled;
    final total = ref.read(voucherGenExecutionProvider).totalToGenerate;
    final effectiveTotal = total > 0
        ? total
        : (s.generatedCount + s.skippedCount);
    if (s.generatedCount >= effectiveTotal) return VoucherResultKind.success;
    return VoucherResultKind.partial;
  }

  Widget _buildVoucherProgressPanel(VoucherGenState execState) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: sem.surfaceCard,
        border: Border(top: BorderSide(color: sem.borderSubtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  'Creating vouchers…',
                  style: AppTypography.bodySmall.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Spacer(),
              Text(
                '${execState.generatedCount} of ${execState.totalToGenerate}',
                style: AppTypography.monospace,
              ),
              const Spacer(),
              TextButton(
                onPressed: () => ref
                    .read(voucherGenExecutionProvider.notifier)
                    .cancelGeneration(),
                child: Text('Cancel', style: TextStyle(color: sem.danger.fg)),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.full),
            child: LinearProgressIndicator(
              value: execState.totalToGenerate > 0
                  ? execState.generatedCount / execState.totalToGenerate
                  : 0.0,
              minHeight: 8,
              backgroundColor: sem.surfaceSunken,
              valueColor: AlwaysStoppedAnimation<Color>(sem.brandPrimary),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  execState.currentProgressText ?? '',
                  style: AppTypography.bodySmall.copyWith(color: sem.textMuted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVoucherResultPanel(BatchGenerationSummary s) {
    final total = ref.read(voucherGenExecutionProvider).totalToGenerate;
    final effectiveTotal = total > 0
        ? total
        : (s.generatedCount + s.skippedCount);
    return Container(
      decoration: _cardDecoration(),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: VoucherResultPanel(
        kind: _resultKindFor(s),
        createdCount: s.generatedCount,
        totalCount: effectiveTotal,
        totalAmount: s.totalBilled,
        onPrintAll: () => _openPrintPreview(),
        onSavePdf: () {
          // Dev-1 in spec: PDF generators return Uint8List, no save path.
          // Route Save PDF to print preview for now.
          _openPrintPreview();
        },
        onShare: ResponsiveBreakpoints.isMobile(context) ? _sharePdf : null,
        onGenerateAnother: _onGenerateAnother,
        onResumeRemaining:
            (s.generatedCount > 0 && s.generatedCount < effectiveTotal)
            ? _onGenerate
            : null,
      ),
    );
  }

  Widget _buildPreviewPane(
    BuildContext context,
    VoucherGenFilters filters,
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount,
    VoucherGenState execState, {
    bool showCohortFilter = false,
  }) {
    if (execState.completionSummary != null) {
      return _buildVoucherResultPanel(execState.completionSummary!);
    }

    return _buildPreviewCard(
      previewAsync,
      previewList,
      eligibleCount,
      waiverCount,
      displayLabel,
      displayBilled,
      readyCount,
      generatedCount,
      showCohortFilter: showCohortFilter,
    );
  }

  /// Shot 6e: compact Class + Section cohort filter shown in the right
  /// preview card header on desktop (the left parameter card no longer
  /// carries the Target Class / Target Section dropdowns there). Same
  /// bindings/handlers as the old left-card dropdowns.
  Widget? _buildCohortHeaderFilter(VoucherGenFilters filters) {
    final classesAsync = ref.watch(classesProvider);
    final classList = classesAsync.valueOrNull ?? const <SchoolClass>[];
    final sectionsAsync = ref.watch(sectionsProvider);
    final sectionList = sectionsAsync.valueOrNull ?? const <ClassSec>[];
    final filteredSections = filters.classId == null
        ? sectionList
        : sectionList.where((s) => s.classId == filters.classId).toList();
    // Defensive (same as the old left-card dropdowns): only bind the value
    // when it actually exists in the loaded list, otherwise the Dropdown
    // assertion fires when classes/sections are still loading.
    final effectiveClassId = classList.any((c) => c.classId == filters.classId)
        ? filters.classId
        : null;
    final effectiveSectionId =
        filteredSections.any((s) => s.classSecId == filters.classSecId)
        ? filters.classSecId
        : null;

    // Plain reactive DropdownButtons (not FormFields): the value must track
    // external filter changes (e.g. 'Generate another' resetting the class).
    Widget dropdown({
      required int? value,
      required String allLabel,
      required List<DropdownMenuItem<int?>> items,
      required ValueChanged<int?>? onChanged,
      required double width,
    }) {
      return Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: sem.surfaceCard,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: _vgInputBorderRest, width: 1.5),
        ),
        height: 34,
        child: DropdownButton<int?>(
          value: value,
          // DropdownButton shows the hint whenever value is null — the
          // all-classes/all-sections placeholder doubles as the hint.
          hint: Text(
            allLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodySmall.copyWith(color: sem.textPrimary),
          ),
          isDense: true,
          isExpanded: true,
          underline: const SizedBox.shrink(),
          style: AppTypography.bodySmall.copyWith(color: sem.textPrimary),
          iconEnabledColor: sem.textSecondary,
          items: items,
          onChanged: onChanged,
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dropdown(
          value: effectiveClassId,
          width: 150,
          allLabel: 'All Classes',
          items: [
            const DropdownMenuItem<int?>(
              value: null,
              child: Text(
                'All Classes',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ...classList.map(
              (c) => DropdownMenuItem<int?>(
                value: c.classId,
                child: Text(
                  c.cName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          onChanged: (val) =>
              ref.read(voucherGenFiltersProvider.notifier).setClassId(val),
        ),
        const SizedBox(width: AppSpacing.sm),
        dropdown(
          value: effectiveSectionId,
          width: 120,
          allLabel: 'All Sections',
          items: [
            const DropdownMenuItem<int?>(
              value: null,
              child: Text(
                'All Sections',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ...filteredSections.map(
              (s) => DropdownMenuItem<int?>(
                value: s.classSecId,
                child: Text(
                  s.secName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          onChanged: (val) =>
              ref.read(voucherGenFiltersProvider.notifier).setClassSecId(val),
        ),
      ],
    );
  }

  Widget _buildPreviewCard(
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount, {
    bool showCohortFilter = false,
  }) {
    final filters = ref.watch(voucherGenFiltersProvider);
    final execState = ref.watch(voucherGenExecutionProvider);
    final generatedRows = previewList
        .where((r) => r.status == VoucherPreviewStatus.alreadyGenerated)
        .toList();
    final readyRows = previewList
        .where((r) => r.status != VoucherPreviewStatus.alreadyGenerated)
        .toList();

    final persistedSum = generatedRows.isNotEmpty
        ? generatedRows.first.subtotal
        : null;

    int? currentToggleSum = readyRows.firstOrNull?.subtotal;
    if (currentToggleSum == null && filters.classId != null) {
      final tariffsAsync = ref.watch(
        voucherClassTariffsProvider(filters.classId),
      );
      currentToggleSum = tariffsAsync.maybeWhen(
        data: (tariffs) {
          final activeTariffs = tariffs
              .where((t) => !filters.excludedFeeParamIds.contains(t.feeParamId))
              .toList();
          return activeTariffs.fold<int>(0, (s, t) => s + t.fee.toInt());
        },
        orElse: () => null,
      );
    }

    final bool hasDrift =
        persistedSum != null &&
        currentToggleSum != null &&
        currentToggleSum != persistedSum;

    final cohortFilter = showCohortFilter
        ? _buildCohortHeaderFilter(filters)
        : null;

    return Container(
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Shot 1c: full-bleed indigo header band + compact action strip.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: _vgIndigoTint,
              border: Border(
                bottom: BorderSide(color: _vgOxfordBlue, width: 2.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Cohort Billing Audit & Ledger Preview',
                            style: AppTypography.h2.copyWith(
                              color: _vgDeepNavy,
                              fontWeight: FontWeight.w800,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 1),
                          Text(
                            'Live calculation state prior to permanent database commit',
                            style: AppTypography.bodySmall.copyWith(
                              color: sem.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (cohortFilter != null) ...[
                      const SizedBox(width: AppSpacing.sm),
                      cohortFilter,
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                LayoutBuilder(
                  builder: (context, actionConstraints) {
                    final collectFeeBtn = OutlinedButton.icon(
                      key: const Key('preview_collect_fee_btn'),
                      onPressed: () =>
                          context.go('/fees/receipts?from=vouchers'),
                      icon: const Icon(Icons.point_of_sale_outlined, size: 15),
                      label: const Text(
                        'Collect Fee',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: sem.textPrimary,
                        side: BorderSide(color: sem.borderSubtle),
                        splashFactory: NoSplash.splashFactory,
                        animationDuration: AppDuration.micro,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                      ),
                    );
                    final viewLedgerBtn = OutlinedButton.icon(
                      key: const Key('preview_view_full_ledger_btn'),
                      onPressed: () => context.go('/fees/ledger'),
                      icon: const Icon(Icons.assessment_outlined, size: 15),
                      label: const Text(
                        'View Full Ledger',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: sem.textPrimary,
                        side: BorderSide(color: sem.borderSubtle),
                        splashFactory: NoSplash.splashFactory,
                        animationDuration: AppDuration.micro,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                      ),
                    );

                    final actionButtons = <Widget>[
                      if (generatedCount > 0) ...[
                        ElevatedButton.icon(
                          key: const Key('print_generated_vouchers_btn'),
                          onPressed: () => _openPrintPreview(),
                          icon: const Icon(Icons.print, size: 15),
                          label: Text(
                            'Print $generatedCount Vouchers (Ctrl+P)',
                            style: const TextStyle(fontSize: 12),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: sem.brandPrimary,
                            foregroundColor: sem.onBrand,
                            splashFactory: NoSplash.splashFactory,
                            animationDuration: AppDuration.micro,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('delete_generated_vouchers_btn'),
                          onPressed: execState.isGenerating
                              ? null
                              : () => _deleteGeneratedVouchers(generatedRows),
                          icon: const Icon(Icons.delete_outline, size: 15),
                          label: const Text(
                            'Delete Generated',
                            style: TextStyle(fontSize: 12),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: sem.danger.fg,
                            side: BorderSide(color: sem.danger.border),
                            splashFactory: NoSplash.splashFactory,
                            animationDuration: AppDuration.micro,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('regenerate_unpaid_vouchers_btn'),
                          onPressed: execState.isGenerating
                              ? null
                              : _onRegenerateUnpaid,
                          icon: const Icon(Icons.refresh, size: 15),
                          label: const Text(
                            'Regenerate',
                            style: TextStyle(fontSize: 12),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: sem.brandPrimary,
                            side: BorderSide(color: sem.brandPrimary),
                            splashFactory: NoSplash.splashFactory,
                            animationDuration: AppDuration.micro,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('recalculate_arrears_btn'),
                          onPressed: execState.isGenerating
                              ? null
                              : _onRecalculateArrears,
                          icon: const Icon(Icons.calculate_outlined, size: 15),
                          label: const Text(
                            'Recalculate Arrears',
                            style: TextStyle(fontSize: 12),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: sem.textPrimary,
                            side: BorderSide(color: sem.borderSubtle),
                            splashFactory: NoSplash.splashFactory,
                            animationDuration: AppDuration.micro,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                          ),
                        ),
                        collectFeeBtn,
                        viewLedgerBtn,
                      ] else ...[
                        OutlinedButton.icon(
                          key: const Key('preview_recalculate_btn'),
                          icon: const Icon(Icons.refresh, size: 15),
                          label: const Text(
                            'Re-calculate',
                            style: TextStyle(fontSize: 12),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: sem.textPrimary,
                            side: BorderSide(color: sem.borderSubtle),
                            splashFactory: NoSplash.splashFactory,
                            animationDuration: AppDuration.micro,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                          ),
                          onPressed: () =>
                              ref.invalidate(voucherGenPreviewProvider),
                        ),
                        collectFeeBtn,
                        viewLedgerBtn,
                      ],
                    ];

                    if (actionConstraints.maxWidth >= 650) {
                      return Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (
                                var i = 0;
                                i < actionButtons.length;
                                i++
                              ) ...[
                                if (i > 0) const SizedBox(width: AppSpacing.xs),
                                actionButtons[i],
                              ],
                            ],
                          ),
                        ),
                      );
                    }

                    return Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        children: actionButtons,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.xs,
                AppSpacing.sm,
                AppSpacing.sm,
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Unenrolled active students safeguard banner
                    Builder(
                      builder: (context) {
                        final unenrolledCount =
                            ref.watch(cachedUnenrolledBySessionProvider)[filters
                                .sessionYr
                                .trim()] ??
                            0;
                        if (unenrolledCount <= 0) {
                          return const SizedBox.shrink();
                        }
                        final noun = unenrolledCount == 1
                            ? 'student is'
                            : 'students are';
                        return Container(
                          key: const ValueKey(
                            'unenrolled_billing_warning_banner',
                          ),
                          margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xs,
                          ),
                          decoration: BoxDecoration(
                            color: sem.warning.bg,
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(color: sem.warning.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: sem.warning.fg,
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Expanded(
                                child: Text(
                                  '$unenrolledCount active $noun unenrolled for ${filters.sessionYr} and excluded from billing.',
                                  style: AppTypography.bodySmall.copyWith(
                                    fontSize: 11.5,
                                    color: sem.textPrimary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Wrap(
                                spacing: 4,
                                runSpacing: 2,
                                children: [
                                  TextButton(
                                    onPressed: () => context.go(
                                      '/students?status=Unenrolled',
                                    ),
                                    style: TextButton.styleFrom(
                                      foregroundColor: sem.warning.fg,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      splashFactory: NoSplash.splashFactory,
                                    ),
                                    child: Text(
                                      'View Unenrolled',
                                      style: AppTypography.label.copyWith(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: sem.warning.fg,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        context.go('/students/enrollment/bulk'),
                                    style: TextButton.styleFrom(
                                      foregroundColor: sem.brandPrimary,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      splashFactory: NoSplash.splashFactory,
                                    ),
                                    child: Text(
                                      'Bulk Enroll',
                                      style: AppTypography.label.copyWith(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: sem.brandPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    // KPI strip
                    Row(
                      children: [
                        Expanded(
                          child: _buildKpiCard(
                            title: 'Eligible Students',
                            value: '$eligibleCount students',
                            icon: Icons.people_outline,
                            color: _vgOxfordBlue,
                            bg: _vgBlueTint,
                            border: _vgBlueBorder,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _buildKpiCard(
                            title: 'Full Tuition Waiver',
                            value: '$waiverCount students',
                            icon: Icons.card_membership_outlined,
                            color: _vgVioletDeep,
                            bg: _vgVioletTint,
                            border: _vgVioletBorder,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _buildKpiCard(
                            title: displayLabel,
                            value:
                                'Rs. ${currencyFormat.format(displayBilled)}',
                            icon: Icons.payments_outlined,
                            color: _vgEmerald,
                            bg: _vgEmeraldTint,
                            border: _vgEmeraldBorder,
                            emphasize: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // Unified VB6 fee structure table (`ID | Fee Head | Class
                    // Tariff (Rs.) | Check`) — the ONE fee-head control on this
                    // screen. Collapsed by default (Shot 6g); the
                    // 'N fee heads · Rs X per student' bar toggles it.
                    _buildFeeStructureTable(
                      tableHeight: ResponsiveBreakpoints.isTablet(context)
                          ? 110
                          : 180,
                      isExpanded: _isFeeStructureExpanded,
                      onToggleHeader: () => setState(() {
                        _isFeeStructureExpanded = !_isFeeStructureExpanded;
                      }),
                    ),

                    const SizedBox(height: AppSpacing.sm),

                    if (hasDrift) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: sem.warning.bg,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border: Border.all(color: sem.warning.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline,
                              size: 16,
                              color: sem.warning.fg,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Fee head configuration changed. Click Regenerate to apply.',
                                style: AppTypography.bodySmall.copyWith(
                                  color: sem.warning.fg,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    // Preview table (shrinkWrap: it scrolls with the card body
                    // instead of managing its own viewport).
                    previewAsync.when(
                      data: (rows) {
                        if (rows.isEmpty) return _buildEmptyState();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildCohortSummaryChips(rows),
                            const SizedBox(height: AppSpacing.sm),
                            _buildTable(
                              rows,
                              readyCount,
                              generatedCount,
                              shrinkWrap: true,
                            ),
                          ],
                        );
                      },
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (err, __) => Center(
                        child: Text(
                          'Error loading preview: $err',
                          style: TextStyle(color: sem.danger.fg),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    required Color bg,
    required Color border,
    bool emphasize = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs + 2,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: border, width: 1.5),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: sem.surfaceSunken,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySmall.copyWith(
                    color: _vgInkPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    maxLines: 1,
                    style: AppTypography.h2.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                      fontSize: emphasize ? 20 : 17,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TABLE
  // ---------------------------------------------------------------------------

  Widget _buildTable(
    List<VoucherPreviewRow> rows,
    int readyCount,
    int generatedCount, {
    bool shrinkWrap = false,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: sem.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Column(
          mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
          children: [
            // Sticky header
            Container(
              height: 36,
              color: sem.surfaceSunken,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: Row(
                children: [
                  _headerCell('Voucher ID', width: _kIdColWidth),
                  const SizedBox(width: _kColGap),
                  _headerCell('Student Name', flex: 30),
                  const SizedBox(width: _kColGap),
                  _headerCell('SubTotal (Rs)', flex: 16, right: true),
                  const SizedBox(width: _kColGap),
                  _headerCell('Arrears', flex: 13, right: true),
                  const SizedBox(width: _kColGap),
                  _headerCell('Discount', flex: 13, right: true),
                  const SizedBox(width: _kColGap),
                  _headerCell('Net Pay (Rs)', flex: 18, right: true),
                  const SizedBox(width: _kColGap),
                  _headerCell('Status', width: _kStatusColWidth, center: true),
                  const SizedBox(width: _kColGap),
                  const SizedBox(width: _kPrintColWidth),
                  const SizedBox(width: _kDeleteColWidth),
                ],
              ),
            ),
            Divider(height: 1, color: sem.borderSubtle),

            // Body (internal scroll only if the cohort is large). In
            // shrinkWrap mode the table scrolls with the surrounding card
            // body instead of managing its own viewport.
            shrinkWrap
                ? ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: rows.length,
                    itemExtent: _kRowHeight,
                    itemBuilder: (context, index) =>
                        _buildPreviewRow(rows[index], index),
                  )
                : Expanded(
                    child: ListView.builder(
                      itemCount: rows.length,
                      itemExtent: _kRowHeight,
                      itemBuilder: (context, index) =>
                          _buildPreviewRow(rows[index], index),
                    ),
                  ),

            // Footer summary
            Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              decoration: BoxDecoration(
                color: sem.surfaceSunken,
                border: Border(top: BorderSide(color: sem.borderSubtle)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Showing 1-${rows.length} of ${rows.length} eligible records in cohort',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall,
                    ),
                  ),
                  Text(
                    '$readyCount ready  ·  $generatedCount generated',
                    maxLines: 1,
                    style: AppTypography.bodySmall.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sem.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerCell(
    String text, {
    double? width,
    int? flex,
    bool right = false,
    bool center = false,
  }) {
    final cell = Text(
      text,
      textAlign: right
          ? TextAlign.right
          : (center ? TextAlign.center : TextAlign.left),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.label.copyWith(
        fontSize: 11,
        letterSpacing: 0.5,
        fontWeight: FontWeight.w700,
        color: sem.textMuted,
      ),
    );
    if (width != null) return SizedBox(width: width, child: cell);
    return Expanded(flex: flex ?? 1, child: cell);
  }

  /// Phase L-10: the Arrears chip counts every visible cohort row carrying
  /// arrears — both `Ready` and `Generated` (`alreadyGenerated`) rows can
  /// have `arrears > 0` (e.g. 870, 2,450 in the field). Status-only counting
  /// (`arrearsRollover`) showed `0 Arrears` while the table showed arrears.
  int _countArrearsRows(List<VoucherPreviewRow> rows) =>
      rows.where((r) => r.arrears > 0).length;

  Widget _buildCohortSummaryChips(List<VoucherPreviewRow> rows) {
    final ready = rows
        .where((r) => r.status == VoucherPreviewStatus.ready)
        .length;
    final generated = rows
        .where((r) => r.status == VoucherPreviewStatus.alreadyGenerated)
        .length;
    final arrears = _countArrearsRows(rows);
    final waiver = rows
        .where((r) => r.status == VoucherPreviewStatus.fullWaiver)
        .length;

    Widget chip(String text, Color bg, Color fg, Color border) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.full),
          border: Border.all(color: border),
        ),
        child: Text(
          text,
          style: AppTypography.bodySmall.copyWith(
            color: fg,
            fontWeight: FontWeight.w600,
            fontSize: 11.5,
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        chip(
          '$ready Ready',
          AppStatusPill.readyBg,
          AppStatusPill.readyText,
          AppStatusPill.readyBorder,
        ),
        chip(
          '$generated Generated',
          AppStatusPill.generatedBg,
          AppStatusPill.generatedText,
          AppStatusPill.generatedBorder,
        ),
        chip(
          '$arrears Arrears',
          AppStatusPill.rolloverBg,
          AppStatusPill.rolloverText,
          AppStatusPill.rolloverBorder,
        ),
        chip(
          '$waiver Waiver',
          AppStatusPill.waiverBg,
          AppStatusPill.waiverText,
          AppStatusPill.waiverBorder,
        ),
      ],
    );
  }

  Widget _buildPreviewRow(VoucherPreviewRow row, int index) {
    final rowBg = index.isEven ? sem.surfaceCard : sem.surfaceSunken;

    return Material(
      color: rowBg,
      child: InkWell(
        hoverColor: sem.surfaceCard,
        onTap: () {},
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: sem.surfaceSunken)),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: _kIdColWidth,
                  child: Text(
                    row.voucherId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.monospace.copyWith(
                      color: sem.brandPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: _kColGap),
                Expanded(
                  flex: 30,
                  child: Text(
                    row.studentName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.body.copyWith(
                      color: sem.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: _kColGap),
                _numCell(
                  currencyFormat.format(row.subtotal),
                  flex: 16,
                  color: sem.textPrimary,
                ),
                const SizedBox(width: _kColGap),
                _numCell(
                  currencyFormat.format(row.arrears),
                  flex: 13,
                  color: row.arrears > 0 ? sem.warning.fg : sem.textMuted,
                  weight: row.arrears > 0 ? FontWeight.w600 : FontWeight.w400,
                ),
                const SizedBox(width: _kColGap),
                _numCell(
                  currencyFormat.format(row.discount),
                  flex: 13,
                  color: row.discount > 0 ? sem.info.fg : sem.textMuted,
                  weight: row.discount > 0 ? FontWeight.w600 : FontWeight.w400,
                ),
                const SizedBox(width: _kColGap),
                Expanded(
                  flex: 18,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        currencyFormat.format(row.payableAfterAdvance),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.monospace.copyWith(
                          color: sem.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                      if (row.arrears > 0 ||
                          row.advanceDeducted > 0 ||
                          row.discount > 0)
                        Text(
                          [
                            if (row.arrears > 0)
                              '+Rs. ${currencyFormat.format(row.arrears)} Fees Baqayajat',
                            if (row.advanceDeducted > 0)
                              '-Rs. ${currencyFormat.format(row.advanceDeducted)} Adv',
                            if (row.discount > 0)
                              '-Rs. ${currencyFormat.format(row.discount)} Disc',
                          ].join(' \u00b7 '),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall.copyWith(
                            fontSize: 9.5,
                            color: row.advanceDeducted > 0
                                ? sem.info.fg
                                : (row.arrears > 0
                                      ? sem.warning.fg
                                      : sem.success.fg),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: _kColGap),
                SizedBox(
                  width: _kStatusColWidth,
                  child: Center(child: _buildStatusBadge(row.status)),
                ),
                const SizedBox(width: _kColGap),
                SizedBox(
                  width: _kPrintColWidth,
                  child: IconButton(
                    icon: const Icon(Icons.print_outlined, size: 16),
                    color: sem.textMuted,
                    tooltip: 'Print this voucher',
                    padding: EdgeInsets.zero,
                    onPressed: () async {
                      final filters = ref.read(voucherGenFiltersProvider);
                      final all = await _loadGeneratedVouchers();
                      final match = all
                          .where(
                            (r) =>
                                r.stuRegId == row.stuRegId &&
                                r.forMonth == filters.billingMonth,
                          )
                          .toList();
                      if (match.isNotEmpty && mounted) {
                        await _openPrintPreview(specific: match);
                      }
                    },
                  ),
                ),
                const SizedBox(width: _kColGap),
                SizedBox(
                  width: _kDeleteColWidth,
                  child: row.status == VoucherPreviewStatus.alreadyGenerated
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline, size: 16),
                          color: sem.danger.fg,
                          tooltip: 'Delete Voucher',
                          padding: EdgeInsets.zero,
                          onPressed: () => ref
                              .read(voucherGenExecutionProvider.notifier)
                              .deleteVouchersByIds({row.voucherId}),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _numCell(
    String text, {
    required int flex,
    required Color color,
    FontWeight weight = FontWeight.w400,
  }) {
    return Expanded(
      flex: flex,
      child: Text(
        text,
        textAlign: TextAlign.right,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.monospace.copyWith(
          color: color,
          fontWeight: weight,
          fontSize: 12,
        ),
      ),
    );
  }

  /// Modern pill using AppStatusPill tokens
  Widget _buildStatusBadge(VoucherPreviewStatus status) {
    final String label;
    final Color bg;
    final Color fg;
    final Color border;

    switch (status) {
      case VoucherPreviewStatus.ready:
        label = 'Ready';
        bg = AppStatusPill.readyBg;
        fg = AppStatusPill.readyText;
        border = AppStatusPill.readyBorder;
        break;
      case VoucherPreviewStatus.alreadyGenerated:
        label = 'Generated';
        bg = AppStatusPill.generatedBg;
        fg = AppStatusPill.generatedText;
        border = AppStatusPill.generatedBorder;
        break;
      case VoucherPreviewStatus.arrearsRollover:
        label = 'Arrears';
        bg = AppStatusPill.rolloverBg;
        fg = AppStatusPill.rolloverText;
        border = AppStatusPill.rolloverBorder;
        break;
      case VoucherPreviewStatus.fullWaiver:
        label = 'Waiver';
        bg = AppStatusPill.waiverBg;
        fg = AppStatusPill.waiverText;
        border = AppStatusPill.waiverBorder;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.bodySmall.copyWith(
          fontSize: 11,
          color: fg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.school_outlined, size: 48, color: sem.textMuted),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'No eligible students for this cohort',
            style: AppTypography.h3.copyWith(color: sem.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Try selecting a different academic class, section, or session year.',
            style: AppTypography.bodySmall.copyWith(color: sem.textSecondary),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // COMPACT (<600) LAYOUT
  // ---------------------------------------------------------------------------

  Widget _buildCompactLayout(
    BuildContext context,
    VoucherGenFilters filters,
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount,
    VoucherGenState execState,
  ) {
    return Scaffold(
      backgroundColor: sem.surfaceCanvas,
      appBar: AppBar(
        title: const Text('Vouchers'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            final from = _getFromOrigin(context);
            if (from != null && from.isNotEmpty) {
              context.go(from);
            } else if (Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            } else {
              context.go('/fees/ledger');
            }
          },
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (val) {
              if (val == 'collect') {
                context.go('/fees/receipts?from=vouchers');
              } else if (val == 'ledger') {
                context.go('/fees/ledger');
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'collect',
                child: Row(
                  children: [
                    Icon(Icons.point_of_sale_outlined, size: 16),
                    SizedBox(width: AppSpacing.sm),
                    Text('Collect Fee'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'ledger',
                child: Row(
                  children: [
                    Icon(Icons.assessment_outlined, size: 16),
                    SizedBox(width: AppSpacing.sm),
                    Text('View Full Ledger'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildCompactModeSwitch(filters),
                  const SizedBox(height: AppSpacing.xs),
                  _buildCompactStepIndicator(execState, previewList),
                  const SizedBox(height: AppSpacing.sm),
                  _buildCompactParamSummary(
                    context: context,
                    filters: filters,
                    onEdit: () => _openParamSheet(
                      context,
                      filters,
                      readyCount,
                      generatedCount,
                      execState.isGenerating,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  // Mobile: VB6 quick actions + always-visible fee heads card.
                  _buildMobileFastActionsCard(context, filters, execState),
                  const SizedBox(height: AppSpacing.md),
                  _buildCompactPreviewPane(
                    context,
                    filters,
                    previewAsync,
                    previewList,
                    eligibleCount,
                    waiverCount,
                    displayLabel,
                    displayBilled,
                    readyCount,
                    generatedCount,
                    execState,
                  ),
                ],
              ),
            ),
          ),
          if (execState.isGenerating)
            _buildVoucherProgressPanel(execState)
          else
            VoucherActionBar(
              impactState: execState.error != null
                  ? VoucherImpactState.error
                  : (eligibleCount == 0
                        ? VoucherImpactState.zero
                        : VoucherImpactState.normal),
              count: eligibleCount,
              errorText: execState.error,
              isGenerating: execState.isGenerating,
              onGenerate: (eligibleCount > 0 && !execState.isGenerating)
                  ? () => _handleGenerateTrigger(eligibleCount)
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _buildCompactModeSwitch(VoucherGenFilters filters) {
    final isBatch = filters.mode == 'batch';
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: sem.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sem.borderSubtle),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                ref.read(voucherGenFiltersProvider.notifier).setMode('batch');
                ref.read(voucherGenExecutionProvider.notifier).clearSummary();
              },
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isBatch ? sem.surfaceCard : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  boxShadow: isBatch
                      ? const [
                          BoxShadow(
                            color: Color(0x0A0F172A),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.dynamic_feed_outlined,
                      size: 16,
                      color: isBatch ? sem.brandPrimary : sem.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Batch',
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: isBatch
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: isBatch ? sem.textPrimary : sem.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: InkWell(
              onTap: () {
                ref.read(voucherGenFiltersProvider.notifier).setMode('single');
                ref.read(voucherGenExecutionProvider.notifier).clearSummary();
                // Unified single-student entry point (VB6 checkable grid).
                _openSingleStudentWorkspace();
              },
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: !isBatch ? sem.surfaceCard : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  boxShadow: !isBatch
                      ? const [
                          BoxShadow(
                            color: Color(0x0A0F172A),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.person_outline,
                      size: 16,
                      color: !isBatch ? sem.brandPrimary : sem.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Single',
                      style: AppTypography.bodySmall.copyWith(
                        fontWeight: !isBatch
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: !isBatch ? sem.textPrimary : sem.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactStepIndicator(
    VoucherGenState execState,
    List<VoucherPreviewRow> previewList,
  ) {
    final filters = ref.watch(voucherGenFiltersProvider);
    final int activeIndex;
    if (execState.completionSummary != null) {
      activeIndex = 3;
    } else if (execState.isGenerating) {
      activeIndex = 2;
    } else if (filters.classId != null || previewList.isNotEmpty) {
      activeIndex = 1;
    } else {
      activeIndex = 0;
    }

    const steps = ['Select', 'Preview', 'Confirm', 'Print'];

    return Container(
      height: 32,
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < steps.length; i++) ...[
            if (i > 0)
              Container(
                width: 16,
                height: 2,
                color: i <= activeIndex ? sem.brandPrimary : sem.borderSubtle,
              ),
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i <= activeIndex ? sem.brandPrimary : sem.surfaceSunken,
                border: Border.all(
                  color: i <= activeIndex ? sem.brandPrimary : sem.borderSubtle,
                  width: 1.5,
                ),
              ),
            ),
          ],
          const SizedBox(width: AppSpacing.sm),
          Text(
            'Step ${activeIndex + 1}: ${steps[activeIndex]}',
            style: AppTypography.bodySmall.copyWith(
              fontWeight: FontWeight.w600,
              color: sem.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactParamSummary({
    required BuildContext context,
    required VoucherGenFilters filters,
    required VoidCallback onEdit,
  }) {
    final classesAsync = ref.watch(classesProvider);
    final classes = classesAsync.valueOrNull ?? [];
    final matchClass = classes
        .where((c) => c.classId == filters.classId)
        .firstOrNull;
    final classLabel =
        matchClass?.cName ??
        (filters.classId == null ? 'Select Class' : 'Class ${filters.classId}');

    final sectionsAsync = ref.watch(sectionsProvider);
    final sections = sectionsAsync.valueOrNull ?? [];
    final matchSec = sections
        .where((s) => s.classSecId == filters.classSecId)
        .firstOrNull;
    final sectionLabel = filters.classSecId == null
        ? 'All Sections'
        : (matchSec?.secName ?? 'Section ${filters.classSecId}');

    final bankListAsync = ref.watch(voucherBankListProvider);
    final bankList = bankListAsync.valueOrNull ?? [];
    final matchBank = bankList
        .where((b) => b.bankInfoId == filters.bankId)
        .firstOrNull;
    final bankLabel = matchBank != null
        ? '${matchBank.bankName} - ${matchBank.branch}'
        : 'Bank: None';

    final title = '$classLabel · $sectionLabel · ${filters.billingMonth}';

    return InkWell(
      onTap: onEdit,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        height: 72,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: sem.surfaceCard,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: sem.borderSubtle),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    style: AppTypography.body.copyWith(
                      color: sem.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    bankLabel,
                    style: AppTypography.bodySmall.copyWith(
                      color: sem.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            TextButton(onPressed: onEdit, child: const Text('Edit')),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactPreviewPane(
    BuildContext context,
    VoucherGenFilters filters,
    AsyncValue<List<VoucherPreviewRow>> previewAsync,
    List<VoucherPreviewRow> previewList,
    int eligibleCount,
    int waiverCount,
    String displayLabel,
    int displayBilled,
    int readyCount,
    int generatedCount,
    VoucherGenState execState,
  ) {
    if (execState.completionSummary != null) {
      return _buildVoucherResultPanel(execState.completionSummary!);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: _cardDecoration(),
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Preview (${previewList.length})',
                    style: AppTypography.h3.copyWith(color: sem.textPrimary),
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 18),
                    onPressed: () => ref.invalidate(voucherGenPreviewProvider),
                    tooltip: 'Re-calculate',
                  ),
                ],
              ),
              if (generatedCount > 0) ...[
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('recalculate_arrears_mobile_btn'),
                      onPressed: execState.isGenerating
                          ? null
                          : _onRecalculateArrears,
                      icon: const Icon(Icons.calculate_outlined, size: 16),
                      label: const Text('Recalculate Arrears'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: sem.textPrimary,
                        side: BorderSide(color: sem.borderSubtle),
                        splashFactory: NoSplash.splashFactory,
                        animationDuration: AppDuration.micro,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: [
                  Expanded(
                    child: _buildCompactKpi(
                      label: 'Eligible',
                      value: '$eligibleCount',
                      color: sem.textPrimary,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: _buildCompactKpi(
                      label: 'Waivers',
                      value: '$waiverCount',
                      color: sem.brandPrimary,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: _buildCompactKpi(
                      label: 'Total',
                      value: 'Rs. ${currencyFormat.format(displayBilled)}',
                      color: sem.success.fg,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (previewAsync.isLoading) ...[
          Container(
            height: 100,
            alignment: Alignment.center,
            decoration: _cardDecoration(),
            child: const CircularProgressIndicator(),
          ),
        ] else if (previewList.isEmpty) ...[
          Container(
            height: 90,
            alignment: Alignment.center,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: _cardDecoration(),
            child: Text(
              filters.classId == null
                  ? 'Select a class to preview vouchers'
                  : 'No students found for selected criteria',
              style: AppTypography.bodySmall.copyWith(color: sem.textMuted),
            ),
          ),
        ] else ...[
          _buildCohortSummaryChips(previewList),
          const SizedBox(height: AppSpacing.sm),
          for (int i = 0; i < previewList.length; i++) ...[
            _buildCompactStudentRow(previewList[i]),
            if (i < previewList.length - 1)
              const SizedBox(height: AppSpacing.xs),
          ],
        ],
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  Widget _buildCompactKpi({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: sem.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: sem.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTypography.bodySmall.copyWith(
              color: sem.textMuted,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.monospace.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactStudentRow(VoucherPreviewRow row) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Tooltip(
        message: 'Voucher ${row.voucherId}',
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: 10,
          ),
          decoration: BoxDecoration(
            color: sem.surfaceCard,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: sem.borderSubtle),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      row.studentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.body.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      row.voucherId,
                      style: AppTypography.monospace.copyWith(
                        fontSize: 11,
                        color: sem.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Rs. ${currencyFormat.format(row.payableAfterAdvance)}',
                        style: AppTypography.monospace.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: sem.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _buildStatusBadge(row.status),
                    ],
                  ),
                  if (row.arrears > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      '+Rs. ${currencyFormat.format(row.arrears)} Fees Baqayajat',
                      style: AppTypography.bodySmall.copyWith(
                        fontSize: 10,
                        color: sem.warning.fg,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (row.advanceDeducted > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      '-Rs. ${currencyFormat.format(row.advanceDeducted)} Adv',
                      style: AppTypography.bodySmall.copyWith(
                        fontSize: 10,
                        color: sem.info.fg,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (row.discount > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      '-Rs. ${currencyFormat.format(row.discount)} Disc',
                      style: AppTypography.bodySmall.copyWith(
                        fontSize: 10,
                        color: sem.success.fg,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openParamSheet(
    BuildContext context,
    VoucherGenFilters filters,
    int readyCount,
    int generatedCount,
    bool isGenerating,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return Container(
          height: MediaQuery.sizeOf(context).height * 0.9,
          decoration: BoxDecoration(
            color: sheetContext.sem.surfaceCard,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppRadius.xl),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(top: 8, bottom: 8),
                  decoration: BoxDecoration(
                    color: sem.borderSubtle,
                    borderRadius: BorderRadius.circular(AppRadius.full),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      // Shot 6j: ellipsize on narrow phones — the sheet now
                      // auto-opens on the compact tier (All Classes default)
                      // and the unbounded H3 title overflowed a 360w screen.
                      child: Text(
                        'Batch Generation Parameters',
                        style: AppTypography.h3.copyWith(
                          color: sem.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(sheetContext).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: sem.borderSubtle),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Consumer(
                    builder: (c, ref, _) {
                      final currentFilters = ref.watch(
                        voucherGenFiltersProvider,
                      );
                      return _buildConfigurationCard(
                        c,
                        currentFilters,
                        readyCount,
                        generatedCount,
                        isGenerating,
                        columnCount: 1,
                      );
                    },
                  ),
                ),
              ),
              Container(
                height: 56,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: sem.surfaceCard,
                  border: Border(top: BorderSide(color: sem.borderSubtle)),
                ),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: sem.brandPrimary,
                    foregroundColor: sem.onBrand,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                  ),
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('Apply'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String? _getFromOrigin(BuildContext context) {
  try {
    return GoRouterState.of(context).uri.queryParameters['from'];
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// GENERATE SINGLE VOUCHER MODAL (VB6: single/selected student voucher)
// ---------------------------------------------------------------------------

/// Checkable student table modal: `Reg ID | Name | Father | Class | Check`,
/// with a Class filter (`All Classes` default), a Reg Code / Name search
/// field, a select-all header checkbox, and an 'Already Generated' badge for
/// students who already have a voucher for the target month. Pops with the
/// selected Stu_RegID set; the caller runs the generation.
class _SingleVoucherWorkspace extends ConsumerStatefulWidget {
  final String sessionYr;
  final String billingMonth;
  final List<({int id, String label})> classes;

  /// Shot 6c: invoked by the Back / Cancel controls to return to batch mode.
  final VoidCallback onBack;

  /// Shot 6c deep-link: students pre-checked when arriving from
  /// Student Profile's '+ Generate Single Voucher'.
  final Set<int> initialSelected;

  /// Shot 6d: the deep-linked student (from
  /// [VoucherGenFilters.selectedStuRegId]). Drives the synchronous
  /// search-filter + check seeding in [initState].
  final int? initialStuRegId;

  /// Shot 6d: opens the print preview for the given students' generated
  /// vouchers (per-row print icon, Print Selected, post-generation dialog).
  final void Function(Set<int> stuRegIds) onPrintVouchers;

  const _SingleVoucherWorkspace({
    required this.sessionYr,
    required this.billingMonth,
    required this.classes,
    required this.onBack,
    required this.onPrintVouchers,
    this.initialSelected = const <int>{},
    this.initialStuRegId,
  });

  @override
  ConsumerState<_SingleVoucherWorkspace> createState() =>
      _SingleVoucherWorkspaceState();
}

class _SingleVoucherWorkspaceState
    extends ConsumerState<_SingleVoucherWorkspace>
    with _VoucherPalette {
  @override
  AppSemanticColors get sem => context.sem;

  int? _classFilter;
  String _query = '';
  final Set<int> _selected = {};
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<SingleVoucherStudentRow> _rows = const [];
  bool _loading = true;

  /// Shot 6d: class tariffs for the whole session (`classId ->
  /// {feeParamId -> amount}`), used for the live Gross/Discount/Net preview.
  Map<int, Map<int, double>> _tariffs = const {};

  /// Shot 6e: last non-zero late fine amount, restored when the Late Fine
  /// checkbox is re-checked.
  int? _lastNonZeroLateFine;

  /// Shot 6e: inline Late Fine amount editor inside the workspace's fee
  /// checklist (kept in sync with the checkbox toggle).
  late final TextEditingController _wsLateFineCtrl;

  /// Phase L-10: manual Previous Arrears override (blank => auto).
  late final TextEditingController _manualArrearsCtrl;
  late final TextEditingController _discountOverrideCtrl;
  late final TextEditingController _issueDateCtrl;
  late final TextEditingController _dueDateCtrl;
  String? _issueDateError;
  String? _dueDateError;
  final DateFormat _storageDateFormat = DateFormat('yyyy-MM-dd');

  @override
  void initState() {
    super.initState();
    final initFilters = ref.read(voucherGenFiltersProvider);
    _wsLateFineCtrl = TextEditingController(
      text: initFilters.lateFineAmount.toString(),
    );
    _manualArrearsCtrl = TextEditingController(
      text: initFilters.manualArrearsOverride?.toString() ?? '',
    );
    _discountOverrideCtrl = TextEditingController(
      text: initFilters.discountInputMode == 'target'
          ? (initFilters.targetPayable?.toString() ?? '')
          : (initFilters.discountOverride?.toString() ?? ''),
    );
    _issueDateCtrl = TextEditingController(
      text: _storageDateFormat.format(initFilters.issueDate),
    );
    _dueDateCtrl = TextEditingController(
      text: _storageDateFormat.format(initFilters.dueDate),
    );
    _seedDeepLinkedStudent(widget.initialStuRegId);
    _load();
  }

  @override
  void didUpdateWidget(_SingleVoucherWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    var shouldReload =
        widget.billingMonth != oldWidget.billingMonth ||
        widget.sessionYr != oldWidget.sessionYr;
    final next = widget.initialStuRegId;
    if (next != null && next != oldWidget.initialStuRegId) {
      _seedDeepLinkedStudent(next);
      shouldReload = true;
    }
    if (shouldReload) {
      _load();
    }
  }

  /// Shot 6d: synchronously (BEFORE the first load) force All Classes,
  /// pre-fill the search filter with the Reg ID and pre-check the student.
  void _seedDeepLinkedStudent(int? stuRegId) {
    if (stuRegId == null) return;
    _classFilter = null;
    _query = stuRegId.toString();
    _searchCtrl.text = _query;
    _selected.add(stuRegId);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _wsLateFineCtrl.dispose();
    _manualArrearsCtrl.dispose();
    _discountOverrideCtrl.dispose();
    _issueDateCtrl.dispose();
    _dueDateCtrl.dispose();
    super.dispose();
  }

  void _onDateInputChanged({required bool isIssue, required String value}) {
    final parsed = parseFlexibleDate(value);
    if (parsed == null) {
      setState(() {
        if (isIssue) {
          _issueDateError = 'Use yyyy-MM-dd or MM/DD/YYYY';
        } else {
          _dueDateError = 'Use yyyy-MM-dd or MM/DD/YYYY';
        }
      });
      return;
    }
    final notifier = ref.read(voucherGenFiltersProvider.notifier);
    if (isIssue) {
      notifier.setIssueDate(parsed);
      setState(() => _issueDateError = null);
    } else {
      final currentIssue = ref.read(voucherGenFiltersProvider).issueDate;
      if (parsed.isBefore(currentIssue)) {
        setState(
          () => _dueDateError = 'End date must be on or after start date',
        );
        return;
      }
      notifier.setDueDate(parsed);
      setState(() => _dueDateError = null);
    }
  }

  Future<void> _pickWorkspaceDate({required bool isIssue}) async {
    final filters = ref.read(voucherGenFiltersProvider);
    final initial = isIssue ? filters.issueDate : filters.dueDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2010),
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    final notifier = ref.read(voucherGenFiltersProvider.notifier);
    if (isIssue) {
      notifier.setIssueDate(picked);
      _issueDateCtrl.text = _storageDateFormat.format(picked);
      setState(() => _issueDateError = null);
    } else {
      if (picked.isBefore(ref.read(voucherGenFiltersProvider).issueDate)) {
        setState(
          () => _dueDateError = 'End date must be on or after start date',
        );
        return;
      }
      notifier.setDueDate(picked);
      _dueDateCtrl.text = _storageDateFormat.format(picked);
      setState(() => _dueDateError = null);
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        searchStudentsForSingleVoucher(
          sessionYr: widget.sessionYr,
          billingMonth: widget.billingMonth,
          classId: _classFilter,
          query: _query,
        ),
        loadClassTariffMapForSession(sessionYr: widget.sessionYr),
      ]);
      final rows = results[0] as List<SingleVoucherStudentRow>;
      final tariffs = results[1] as Map<int, Map<int, double>>;
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _tariffs = tariffs;
        _loading = false;
        if (rows.isEmpty) {
          // No matches for the current search: drop stale selections so the
          // footer never shows a phantom
          // "1 Student(s) Selected · Total Net Payable: Rs. 0".
          _selected.clear();
        } else {
          _selected.removeWhere((id) => !rows.any((r) => r.stuRegId == id));
          // Shot 6d: keep the deep-linked student selected, but only while the
          // current search actually returned that student.
          final deepLinked = widget.initialStuRegId;
          if (deepLinked != null && rows.any((r) => r.stuRegId == deepLinked)) {
            _selected.add(deepLinked);
          }
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _rows = const [];
        _selected.clear();
        _loading = false;
      });
    }
  }

  void _onSearchChanged(String value) {
    _query = value;
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _load);
  }

  void _clearSearch() {
    _searchCtrl.clear();
    _query = '';
    _load();
  }

  Iterable<SingleVoucherStudentRow> get _unlockedRows =>
      _rows.where((r) => !r.isLocked);

  bool get _allSelectableSelected {
    final unlocked = _unlockedRows.toList();
    return unlocked.isNotEmpty &&
        unlocked.every((r) => _selected.contains(r.stuRegId));
  }

  /// Deletes the currently selected unlocked students' vouchers for the
  /// dialog's billing month/session, then refreshes the table. Paid/partial
  /// vouchers remain locked and untouched.
  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final actionable = _selected
        .where((id) => !_rows.any((r) => r.stuRegId == id && r.isLocked))
        .toSet();
    if (actionable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Selected voucher(s) are paid or partially paid and locked.',
          ),
          backgroundColor: sem.warning.fg,
        ),
      );
      return;
    }
    final deleted = await ref
        .read(voucherGenExecutionProvider.notifier)
        .deleteVouchersByStudentIds(
          stuRegIds: actionable,
          forMonth: widget.billingMonth,
          sessionYr: widget.sessionYr,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          deleted > 0
              ? '$deleted unpaid voucher(s) deleted.'
              : 'No unlocked vouchers found to delete.',
        ),
      ),
    );
    setState(_selected.clear);
    _load();
  }

  /// Deletes one unlocked student's voucher for the dialog's billing
  /// month/session.
  Future<void> _deleteRow(SingleVoucherStudentRow row) async {
    if (row.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Paid or partially paid vouchers are permanently locked.',
          ),
          backgroundColor: sem.warning.fg,
        ),
      );
      return;
    }
    await ref
        .read(voucherGenExecutionProvider.notifier)
        .deleteVouchersByStudentIds(
          stuRegIds: {row.stuRegId},
          forMonth: widget.billingMonth,
          sessionYr: widget.sessionYr,
        );
    if (!mounted) return;
    _load();
  }

  void _toggleAll(bool? value) {
    setState(() {
      if (value == true) {
        _selected.addAll(_unlockedRows.map((r) => r.stuRegId));
      } else {
        _selected.clear();
      }
    });
  }

  void _toggleRow(int stuRegId) {
    final row = _rows.where((r) => r.stuRegId == stuRegId).firstOrNull;
    if (row != null && row.isLocked) return;
    setState(() {
      if (_selected.contains(stuRegId)) {
        _selected.remove(stuRegId);
      } else {
        _selected.add(stuRegId);
      }
    });
  }

  /// Shot 6d: generates or atomically updates vouchers for the checked
  /// unlocked students, then shows the summary dialog with Print action.
  Future<void> _generateSelected() async {
    final actionable = _selected
        .where((id) => !_rows.any((r) => r.stuRegId == id && r.isLocked))
        .toSet();
    if (actionable.isEmpty) return;
    if (ref.read(voucherGenExecutionProvider).isGenerating) return;
    final generated = Set<int>.from(actionable);
    final summary = await ref
        .read(voucherGenExecutionProvider.notifier)
        .generateForSelectedStudents(generated);
    if (!mounted) return;
    if (summary == null) {
      final err =
          ref.read(voucherGenExecutionProvider).error ??
          'Voucher generation failed.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err), backgroundColor: sem.danger.fg),
      );
      return;
    }
    // Shot 2b fix: refresh the workspace rows from SQLite and bump the
    // data version BEFORE the completion dialog / print so every row's
    // voucherMasId and hasExistingVoucher are fresh in memory.
    await _load();
    if (!mounted) return;
    ref.read(dbDataVersionProvider.notifier).state++;
    ref.invalidate(voucherGenPreviewProvider);
    ref.invalidate(dashboardMetricsProvider);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Vouchers Generated'),
        content: Text(
          'Successfully generated ${summary.generatedCount} voucher(s) '
          'with the checked fee heads.',
        ),
        actions: [
          ElevatedButton.icon(
            key: const Key('print_generated_single_vouchers_btn'),
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.onPrintVouchers(generated);
            },
            icon: const Icon(Icons.print_outlined, size: 16),
            label: const Text('Print Generated Voucher(s)'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Shot 6d: live fee preview (Gross / Discount / Net Payable).
  // ---------------------------------------------------------------------

  final NumberFormat _currencyFormat = NumberFormat('#,##0');

  /// Sum of the CHECKED fee heads for this student's class tariff, applying
  /// the Rs. 1,200 Annually Charges (`FeeParamID = 16`) canonical default when
  /// checked without a class tariff row (`16` or legacy `7`).
  double _grossFeeFor(SingleVoucherStudentRow row, Set<int> checkedHeads) {
    final classTariffs = _tariffs[row.classId] ?? const <int, double>{};
    var sum = 0.0;
    for (final head in checkedHeads) {
      final tariff = classTariffs[head] ?? 0.0;
      if (head == 16 && tariff <= 0 && (classTariffs[7] ?? 0.0) <= 0) {
        sum += 1200.0;
      } else {
        sum += tariff;
      }
    }
    return sum;
  }

  /// Live breakdown including Gross, Arrears, Discount, Available/Deducted
  /// Advance, and final Net Payable after advance.
  ({
    double gross,
    double arrears,
    double discount,
    double availableAdvance,
    double advanceDeducted,
    double netPayable,
  })
  _feeBreakdownFor(
    SingleVoucherStudentRow row,
    Set<int> checkedHeads, {
    required bool includeArrears,
    int? discountOverride,
    VoucherGenFilters? filters,
  }) {
    final gross = _grossFeeFor(row, checkedHeads);
    // Phase L-10: the manual arrears override (when set with Previous
    // Arrears checked) REPLACES the auto-calculated row arrears in the live
    // preview — matching what generation persists (never summed).
    final manualOverride = filters?.manualArrearsOverride;
    final arrears = !includeArrears
        ? 0.0
        : manualOverride != null
        ? manualOverride.toDouble()
        : row.arrears;
    final classTariffs = _tariffs[row.classId] ?? const <int, double>{};
    final tuitionAmount = checkedHeads.contains(2)
        ? (classTariffs[2] ?? 0.0).round()
        : 0;
    // Phase L-8: Target Payable mode derives the concession from the agreed
    // total the parent will pay (gross + included arrears); otherwise the
    // explicit discount override applies unchanged.
    final grossWithArrears = (gross + arrears).round();
    final effectiveOverride = filters != null
        ? effectiveVoucherDiscountOverride(filters, grossWithArrears)
        : discountOverride;
    final maxDiscountable = effectiveOverride != null
        ? grossWithArrears
        : gross.round();
    final discount = resolveVoucherDiscount(
      discountOverride: effectiveOverride,
      fullDiscount: row.fullDiscount,
      tuitionAmount: tuitionAmount,
      stuDiscount: row.discount.round(),
      vmDiscount: row.vmDiscount.round(),
      maxDiscountable: maxDiscountable,
    ).toDouble();
    final netBeforeAdvance = math.max(0.0, gross + arrears - discount);
    final advanceDeducted = row.hasVoucherThisMonth && row.reservedAdvance > 0
        ? math.min(row.reservedAdvance, netBeforeAdvance)
        : math.min(math.max(0.0, row.availableAdvance), netBeforeAdvance);
    final netPayable = math.max(0.0, netBeforeAdvance - advanceDeducted);
    return (
      gross: gross,
      arrears: arrears,
      discount: discount,
      availableAdvance: row.availableAdvance,
      advanceDeducted: advanceDeducted,
      netPayable: netPayable,
    );
  }

  /// Phase L-8: compact 2-way mode chip for the Single Student payable
  /// input ('Discount (Rs.)' | 'Target Payable (Rs.)'). Windows 8.1 safe:
  /// NoSplash, AppDuration.micro, zero blurs.
  Widget _buildVgPayableModeChip({
    required Key modeKey,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final sem = context.sem;
    return InkWell(
      key: modeKey,
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? sem.brandSoft : sem.surfaceCard,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? sem.brandPrimary : sem.borderSubtle,
          ),
        ),
        child: Text(
          label,
          style: AppTypography.label.copyWith(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? sem.brandPrimary : sem.textSecondary,
          ),
        ),
      ),
    );
  }

  String _rs(num amount) => 'Rs. ${_currencyFormat.format(amount.round())}';

  /// Shot 1c — 38px institutional header band for the workspace options
  /// card (#EFF6FF tint, 2.5px solid #1D4ED8 bottom border).
  Widget _buildWorkspaceOptionsBand() {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _vgBlueTint,
        border: Border(bottom: BorderSide(color: _vgOxfordBlue, width: 2.5)),
      ),
      alignment: Alignment.centerLeft,
      child: Text(
        'Voucher Options',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w800,
          color: _vgDeepNavy,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _buildWorkspaceEditableDateField({
    required Key fieldKey,
    required Key pickerBtnKey,
    required String label,
    required TextEditingController controller,
    required String? errorText,
    required bool isIssue,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: AppTypography.label.copyWith(
            color: sem.textSecondary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          key: fieldKey,
          controller: controller,
          keyboardType: TextInputType.datetime,
          style: AppTypography.monospace.copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: sem.textPrimary,
          ),
          decoration: _vgInputDecoration(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
            suffixIcon: IconButton(
              key: pickerBtnKey,
              icon: const Icon(Icons.calendar_today_outlined, size: 15),
              color: sem.textSecondary,
              tooltip: 'Pick $label',
              style: IconButton.styleFrom(
                splashFactory: NoSplash.splashFactory,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => _pickWorkspaceDate(isIssue: isIssue),
            ),
          ).copyWith(errorText: errorText, errorMaxLines: 2),
          onChanged: (val) => _onDateInputChanged(isIssue: isIssue, value: val),
          onSubmitted: (val) =>
              _onDateInputChanged(isIssue: isIssue, value: val),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(dbDataVersionProvider, (prev, next) {
      if (prev != null && prev != next && mounted) {
        _load();
      }
    });
    ref.listen<VoucherGenFilters>(voucherGenFiltersProvider, (prev, next) {
      if (prev == null) return;
      if (prev.issueDate != next.issueDate) {
        final parsed = parseFlexibleDate(_issueDateCtrl.text);
        if (parsed == null ||
            parsed.year != next.issueDate.year ||
            parsed.month != next.issueDate.month ||
            parsed.day != next.issueDate.day) {
          _issueDateCtrl.text = _storageDateFormat.format(next.issueDate);
        }
        if (_issueDateError != null) {
          setState(() => _issueDateError = null);
        }
      }
      if (prev.dueDate != next.dueDate) {
        final parsed = parseFlexibleDate(_dueDateCtrl.text);
        if (parsed == null ||
            parsed.year != next.dueDate.year ||
            parsed.month != next.dueDate.month ||
            parsed.day != next.dueDate.day) {
          _dueDateCtrl.text = _storageDateFormat.format(next.dueDate);
        }
        if (_dueDateError != null) {
          setState(() => _dueDateError = null);
        }
      }
      if (prev.discountOverride != next.discountOverride ||
          prev.targetPayable != next.targetPayable ||
          prev.discountInputMode != next.discountInputMode) {
        // Phase L-8: the field carries the Discount OR the Target Payable
        // value depending on the active input mode.
        final targetText = next.discountInputMode == 'target'
            ? (next.targetPayable?.toString() ?? '')
            : (next.discountOverride?.toString() ?? '');
        if (_discountOverrideCtrl.text.trim() != targetText) {
          _discountOverrideCtrl.text = targetText;
        }
      }
    });
    final filters = ref.watch(voucherGenFiltersProvider);
    final checkedHeads = ref.watch(globalSelectedFeeParamIdsProvider);
    final selectableCount = _rows.length;
    final headStyle = AppTypography.label.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w800,
      color: _vgInkPrimary,
    );
    final monthOptions = _sortedBillingMonths(
      filters.billingMonth,
      filters.sessionYr,
    );

    final classDropdown = DropdownButtonFormField<int?>(
      initialValue: _classFilter,
      isDense: true,
      isExpanded: true,
      style: AppTypography.body.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: _vgInkPrimary,
      ),
      decoration: _vgInputDecoration(labelText: 'Class'),
      items: [
        const DropdownMenuItem<int?>(
          value: null,
          child: Text(
            'All Classes',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ...widget.classes.map(
          (c) => DropdownMenuItem<int?>(
            value: c.id,
            child: Text(c.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
      ],
      onChanged: (v) {
        setState(() => _classFilter = v);
        _load();
      },
    );

    final searchField = TextField(
      key: const Key('single_voucher_reg_search'),
      controller: _searchCtrl,
      style: AppTypography.body.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: _vgInkPrimary,
      ),
      decoration: _vgInputDecoration(
        labelText: 'Reg Code / Student Name',
        prefixIcon: const Icon(Icons.search, size: 18),
        suffixIcon: _searchCtrl.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear, size: 16),
                tooltip: 'Clear filter',
                onPressed: _clearSearch,
              ),
      ),
      onChanged: _onSearchChanged,
    );

    final refreshButton = IconButton(
      key: const ValueKey('single_voucher_refresh_btn'),
      tooltip: 'Refresh student list',
      onPressed: _loading ? null : _load,
      icon: Icon(
        Icons.refresh,
        size: 18,
        color: _loading ? sem.textMuted : _vgOxfordBlue,
      ),
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(splashFactory: NoSplash.splashFactory),
    );

    final backButton = TextButton.icon(
      key: const Key('back_to_batch_mode_btn'),
      onPressed: widget.onBack,
      icon: const Icon(Icons.arrow_back, size: 16),
      label: const Text('Back to Batch Mode'),
    );

    final cancelButton = TextButton(
      onPressed: widget.onBack,
      child: const Text('Cancel'),
    );

    final title = Text(
      'Generate Single / Selected Student Vouchers',
      style: AppTypography.h3.copyWith(color: sem.textPrimary),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    // Left column: editable billing month/dates + canonical fee heads.
    final effectiveMonthValue = monthOptions.contains(filters.billingMonth)
        ? filters.billingMonth
        : (monthOptions.isNotEmpty ? monthOptions.first : null);
    final leftPanel = SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Billing Month',
            style: AppTypography.label.copyWith(
              color: sem.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: sem.surfaceCard,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: sem.borderSubtle, width: 1.5),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const Key('single_voucher_month_dropdown'),
                value: effectiveMonthValue,
                isExpanded: true,
                isDense: true,
                menuMaxHeight: 360,
                dropdownColor: sem.surfaceCard,
                iconEnabledColor: sem.textPrimary,
                style: AppTypography.bodySmall.copyWith(
                  fontWeight: FontWeight.w600,
                  color: sem.textPrimary,
                ),
                items: [
                  for (final m in monthOptions)
                    DropdownMenuItem<String>(
                      value: m,
                      child: Text(
                        m,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (nextMonth) {
                  if (nextMonth == null || nextMonth == filters.billingMonth) {
                    return;
                  }
                  ref
                      .read(voucherGenFiltersProvider.notifier)
                      .setBillingMonth(nextMonth, explicit: true);
                },
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildWorkspaceEditableDateField(
            fieldKey: const Key('single_voucher_start_date_field'),
            pickerBtnKey: const Key('single_voucher_start_date_picker_btn'),
            label: 'Start Date (Issue)',
            controller: _issueDateCtrl,
            errorText: _issueDateError,
            isIssue: true,
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildWorkspaceEditableDateField(
            fieldKey: const Key('single_voucher_end_date_field'),
            pickerBtnKey: const Key('single_voucher_end_date_picker_btn'),
            label: 'End Date (Due)',
            controller: _dueDateCtrl,
            errorText: _dueDateError,
            isIssue: false,
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Fee Parameters',
            style: AppTypography.h3.copyWith(color: sem.textPrimary),
          ),
          const SizedBox(height: AppSpacing.xs),
          Consumer(
            key: const Key('single_voucher_fee_heads_list'),
            builder: (context, ref, _) {
              final options =
                  ref.watch(singleVoucherFeeParametersProvider).valueOrNull ??
                  const <FeeParamOption>[];
              final selectedGlobal = ref.watch(
                globalSelectedFeeParamIdsProvider,
              );
              return Theme(
                data: Theme.of(context)
                    .copyWith(splashFactory: NoSplash.splashFactory),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      if (options.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            'No fee heads configured for this session.',
                            style: AppTypography.bodySmall.copyWith(
                              color: sem.textSecondary,
                            ),
                          ),
                        ),
                      for (final option in options)
                        if (option.feeParamId != 4)
                          Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            decoration: BoxDecoration(
                              color: sem.surfaceCard,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: _vgRowBorder,
                                width: 1.5,
                              ),
                            ),
                            child: Material(
                              type: MaterialType.transparency,
                              child: CheckboxListTile(
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                contentPadding: const EdgeInsets.only(right: 8),
                                title: Text(
                                  option.description.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.bodySmall,
                                ),
                                subtitle:
                                    option.maxFee != null && option.maxFee! > 0
                                    ? Text(
                                        'Tariff up to ${_rs(option.maxFee!)}',
                                        style: AppTypography.label.copyWith(
                                          color: sem.textSecondary,
                                          fontSize: 10.5,
                                        ),
                                      )
                                    : option.defaultFee > 0
                                    ? Text(
                                        'Default ${_rs(option.defaultFee)}',
                                        style: AppTypography.label.copyWith(
                                          color: sem.brandPrimary,
                                          fontSize: 10.5,
                                        ),
                                      )
                                    : option.isAutoFill
                                    ? Text(
                                        'Auto Fill',
                                        style: AppTypography.label.copyWith(
                                          color: sem.textSecondary,
                                          fontSize: 10.5,
                                        ),
                                      )
                                    : null,
                                value: selectedGlobal.contains(
                                  option.feeParamId,
                                ),
                                onChanged: (_) => ref
                                    .read(
                                      globalSelectedFeeParamIdsProvider
                                          .notifier,
                                    )
                                    .toggle(option.feeParamId),
                              ),
                            ),
                          ),
                      // Bordered Previous Arrears row (represents FeeParamID 4).
                      Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        decoration: BoxDecoration(
                          color: sem.surfaceCard,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: _vgRowBorder, width: 1.5),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: CheckboxListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Previous Arrears',
                              style: AppTypography.bodySmall,
                            ),
                            subtitle: Text(
                              'Auto Fill (Unpaid)',
                              style: AppTypography.label.copyWith(
                                color: sem.textSecondary,
                                fontSize: 10.5,
                              ),
                            ),
                            value: filters.includeArrears,
                            onChanged: (v) => ref
                                .read(voucherGenFiltersProvider.notifier)
                                .setIncludeArrears(v ?? true),
                          ),
                        ),
                      ),
                      // Phase L-10: optional manual arrears override — a
                      // non-blank value REPLACES the auto-calculated arrears
                      // (never sums with it); blank keeps 'Auto (Unpaid)'.
                      Padding(
                        padding: const EdgeInsets.only(left: 40, bottom: 4),
                        child: SizedBox(
                          height: 30,
                          child: TextField(
                            key: const ValueKey('vg_manual_arrears_input'),
                            controller: _manualArrearsCtrl,
                            enabled: filters.includeArrears,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            textAlign: TextAlign.right,
                            style: AppTypography.monospace.copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _vgInkPrimary,
                            ),
                            decoration: _vgInputDecoration(
                              labelText: 'Manual Arrears (Rs.)',
                              hintText: 'Auto (Unpaid)',
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                            ),
                            onChanged: (text) {
                              final parsed = int.tryParse(text.trim());
                              ref
                                  .read(voucherGenFiltersProvider.notifier)
                                  .setManualArrearsOverride(parsed);
                            },
                          ),
                        ),
                      ),
                      // Bordered Late Fine row.
                      Container(
                        decoration: BoxDecoration(
                          color: sem.surfaceCard,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: _vgRowBorder, width: 1.5),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: CheckboxListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Late Fine (Rs.)',
                              style: AppTypography.bodySmall,
                            ),
                            value: filters.lateFineAmount > 0,
                            onChanged: (checked) {
                              final notifier = ref.read(
                                voucherGenFiltersProvider.notifier,
                              );
                              if (checked == true) {
                                final amount = _lastNonZeroLateFine ?? 100;
                                notifier.setLateFineAmount(amount);
                                _wsLateFineCtrl.text = amount.toString();
                              } else {
                                final current = filters.lateFineAmount;
                                if (current > 0) {
                                  _lastNonZeroLateFine = current;
                                }
                                notifier.setLateFineAmount(0);
                                _wsLateFineCtrl.text = '0';
                              }
                            },
                            secondary: SizedBox(
                              width: 72,
                              child: TextField(
                                controller: _wsLateFineCtrl,
                                keyboardType: TextInputType.number,
                                textAlign: TextAlign.right,
                                style: AppTypography.monospace.copyWith(
                                  fontSize: 12,
                                ),
                                decoration: _vgInputDecoration(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 6,
                                  ),
                                ),
                                onChanged: (text) {
                                  final parsed = int.tryParse(text.trim());
                                  if (parsed != null) {
                                    if (parsed > 0) {
                                      _lastNonZeroLateFine = parsed;
                                    }
                                    ref
                                        .read(
                                          voucherGenFiltersProvider.notifier,
                                        )
                                        .setLateFineAmount(parsed);
                                  }
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      // Editable Final Discount / Adjustment (Rs.) — single source
                      // replacing VMDiscount/concession when entered.
                      // Phase L-8: 2-way input mode — 'Discount (Rs.)' (default,
                      // existing behavior) or 'Target Payable (Rs.)' (staff enters
                      // the agreed total the parent will pay; the concession is
                      // derived live in the Disc. / Net Pay columns).
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: sem.surfaceCard,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color:
                                filters.discountOverride != null ||
                                    filters.targetPayable != null
                                ? sem.warning.border
                                : _vgRowBorder,
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Phase L-8: Wrap instead of Row — the two mode
                            // chips flow onto a second line on narrow (360dp)
                            // workspaces instead of overflowing.
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                _buildVgPayableModeChip(
                                  modeKey: const Key('vg_mode_discount'),
                                  label: 'Discount (Rs.)',
                                  selected:
                                      filters.discountInputMode != 'target',
                                  onTap: () => ref
                                      .read(voucherGenFiltersProvider.notifier)
                                      .setDiscountInputMode('discount'),
                                ),
                                _buildVgPayableModeChip(
                                  modeKey: const Key('vg_mode_target'),
                                  label: 'Target Payable (Rs.)',
                                  selected:
                                      filters.discountInputMode == 'target',
                                  onTap: () => ref
                                      .read(voucherGenFiltersProvider.notifier)
                                      .setDiscountInputMode('target'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    filters.discountInputMode == 'target'
                                        ? 'Target Payable (Rs.)'
                                        : 'Final Discount / Adjustment (Rs.)',
                                    style: AppTypography.bodySmall.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: sem.textPrimary,
                                    ),
                                  ),
                                ),
                                if (filters.discountOverride != null ||
                                    filters.targetPayable != null)
                                  IconButton(
                                    key: const Key(
                                      'clear_final_adjustment_discount_btn',
                                    ),
                                    tooltip:
                                        filters.discountInputMode == 'target'
                                        ? 'Clear target payable'
                                        : 'Use student concession',
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints.tightFor(
                                      width: 24,
                                      height: 24,
                                    ),
                                    style: IconButton.styleFrom(
                                      splashFactory: NoSplash.splashFactory,
                                      animationDuration: AppDuration.micro,
                                    ),
                                    icon: Icon(
                                      Icons.close,
                                      size: 14,
                                      color: sem.textSecondary,
                                    ),
                                    onPressed: () {
                                      _discountOverrideCtrl.clear();
                                      final notifier = ref.read(
                                        voucherGenFiltersProvider.notifier,
                                      );
                                      notifier.setDiscountOverride(null);
                                      notifier.setTargetPayable(null);
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            TextField(
                              key: const Key('final_adjustment_discount_field'),
                              controller: _discountOverrideCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              textAlign: TextAlign.right,
                              style: AppTypography.monospace.copyWith(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: sem.textPrimary,
                              ),
                              decoration: _vgInputDecoration(
                                labelText: filters.discountInputMode == 'target'
                                    ? 'Total parent pays'
                                    : 'Auto (Concession)',
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 6,
                                ),
                              ),
                              onChanged: (text) {
                                final trimmed = text.trim();
                                final notifier = ref.read(
                                  voucherGenFiltersProvider.notifier,
                                );
                                final isTargetMode =
                                    filters.discountInputMode == 'target';
                                if (trimmed.isEmpty) {
                                  if (isTargetMode) {
                                    notifier.setTargetPayable(null);
                                  } else {
                                    notifier.setDiscountOverride(null);
                                  }
                                  return;
                                }
                                final parsed = int.tryParse(trimmed);
                                if (parsed != null) {
                                  if (isTargetMode) {
                                    notifier.setTargetPayable(parsed);
                                  } else {
                                    notifier.setDiscountOverride(parsed);
                                  }
                                }
                              },
                            ),
                            const SizedBox(height: 3),
                            Text(
                              filters.discountInputMode == 'target'
                                  ? 'Concession = Gross + Arrears − Target (live in Disc. / Net Pay)'
                                  : filters.discountOverride != null
                                  ? 'Replaces concession/waiver for checked students'
                                  : 'Leave blank to use student concession',
                              style: AppTypography.label.copyWith(
                                fontSize: 10.5,
                                color:
                                    filters.discountOverride != null ||
                                        filters.targetPayable != null
                                    ? sem.warning.fg
                                    : sem.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );

    // Table header: select-all checkbox doubles as the Check column.
    // Shot 1c: slate sticky header with high-contrast column titles.
    final tableHeader = Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: _vgSlateHeader,
        border: Border(bottom: BorderSide(color: sem.borderSubtle)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Text(
              '#',
              style: AppTypography.label.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: _vgInkPrimary,
              ),
            ),
          ),
          SizedBox(
            width: 40,
            child: Checkbox(
              value: _allSelectableSelected,
              onChanged: selectableCount == 0 ? null : _toggleAll,
              visualDensity: VisualDensity.compact,
            ),
          ),
          const SizedBox(
            width: 56,
            child: Text('Reg ID', style: AppTypography.label),
          ),
          Expanded(child: Text('Student Name', style: headStyle)),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: Text('Father Name', style: headStyle)),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(width: 80, child: Text('Class', style: headStyle)),
          SizedBox(
            width: 66,
            child: Text('Gross', textAlign: TextAlign.right, style: headStyle),
          ),
          SizedBox(
            width: 64,
            child: Text(
              'Arrears',
              textAlign: TextAlign.right,
              style: headStyle,
            ),
          ),
          SizedBox(
            width: 60,
            child: Text('Disc.', textAlign: TextAlign.right, style: headStyle),
          ),
          SizedBox(
            width: 68,
            child: Text(
              'Advance',
              textAlign: TextAlign.right,
              style: headStyle,
            ),
          ),
          SizedBox(
            width: 78,
            child: Text(
              'Net Pay',
              textAlign: TextAlign.right,
              style: headStyle,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(width: 100, child: Text('Status', style: headStyle)),
          const SizedBox(width: 84),
        ],
      ),
    );

    final tableArea = _loading
        ? const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : _rows.isEmpty
        ? Center(
            child: Text(
              'No students found.',
              style: AppTypography.bodySmall.copyWith(color: sem.textSecondary),
            ),
          )
        : ListView.builder(
            itemCount: _rows.length,
            itemBuilder: (context, index) {
              final row = _rows[index];
              final hasVoucher = row.hasVoucherThisMonth;
              final checked = _selected.contains(row.stuRegId);
              final breakdown = _feeBreakdownFor(
                row,
                checkedHeads,
                includeArrears: filters.includeArrears,
                discountOverride: checked ? filters.discountOverride : null,
                filters: checked ? filters : null,
              );
              final gross = breakdown.gross;
              final arrears = breakdown.arrears;
              final discount = breakdown.discount;
              final advDeducted = breakdown.advanceDeducted;
              final net = breakdown.netPayable;
              return InkWell(
                splashFactory: NoSplash.splashFactory,
                onTap: () => _toggleRow(row.stuRegId),
                child: Container(
                  // Shot 1c: #EFF6FF highlight for selected rows.
                  color: checked ? _vgBlueTint : null,
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Text(
                          '${index + 1}',
                          style: AppTypography.monospace.copyWith(
                            fontSize: 11,
                            color: sem.textMuted,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 40,
                        child: Checkbox(
                          value: checked,
                          onChanged: row.isLocked
                              ? null
                              : (_) => _toggleRow(row.stuRegId),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      SizedBox(
                        width: 56,
                        child: Text(
                          '${row.stuRegId}',
                          style: AppTypography.monospace,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          row.fullName,
                          maxLines: 2,
                          style: AppTypography.bodySmall.copyWith(
                            color: hasVoucher
                                ? sem.textSecondary
                                : sem.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          row.fatherName ?? '\u2014',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall.copyWith(
                            color: sem.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      SizedBox(
                        width: 80,
                        child: Text(
                          row.className ?? 'Class ${row.classId}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall.copyWith(
                            color: sem.textPrimary,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 66,
                        child: Text(
                          _rs(gross),
                          textAlign: TextAlign.right,
                          style: AppTypography.monospace.copyWith(fontSize: 11),
                        ),
                      ),
                      SizedBox(
                        width: 64,
                        child: Text(
                          arrears > 0 ? _rs(arrears) : '\u2014',
                          textAlign: TextAlign.right,
                          style: AppTypography.monospace.copyWith(
                            fontSize: 11,
                            color: arrears > 0 ? sem.warning.fg : sem.textMuted,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 60,
                        child: Text(
                          discount > 0 ? _rs(discount) : '\u2014',
                          textAlign: TextAlign.right,
                          style: AppTypography.monospace.copyWith(
                            fontSize: 11,
                            color: discount > 0
                                ? sem.warning.fg
                                : sem.textMuted,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 68,
                        child: Text(
                          advDeducted > 0
                              ? '-${_rs(advDeducted)}'
                              : (row.availableAdvance > 0
                                    ? _rs(row.availableAdvance)
                                    : '\u2014'),
                          textAlign: TextAlign.right,
                          style: AppTypography.monospace.copyWith(
                            fontSize: 11,
                            color: advDeducted > 0 || row.availableAdvance > 0
                                ? sem.info.fg
                                : sem.textMuted,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 78,
                        child: Text(
                          _rs(net),
                          textAlign: TextAlign.right,
                          style: AppTypography.bodySmall.copyWith(
                            fontWeight: FontWeight.w700,
                            color: sem.success.fg,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      SizedBox(
                        width: 100,
                        child: row.isLocked
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.lock_outline,
                                    size: 13,
                                    color: sem.danger.fg,
                                  ),
                                  const SizedBox(width: 3),
                                  Flexible(
                                    child: Text(
                                      row.isPaid == 'Y'
                                          ? 'Locked (Paid)'
                                          : 'Locked (Partial)',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.label.copyWith(
                                        color: sem.danger.fg,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : Text(
                                hasVoucher ? 'Update' : 'New',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.label.copyWith(
                                  color: hasVoucher
                                      ? sem.warning.fg
                                      : sem.success.fg,
                                ),
                              ),
                      ),
                      SizedBox(
                        width: 84,
                        child: Row(
                          children: [
                            if (hasVoucher)
                              IconButton(
                                icon: const Icon(
                                  Icons.print_outlined,
                                  size: 15,
                                ),
                                color: sem.brandPrimary,
                                tooltip: 'Print Voucher',
                                padding: EdgeInsets.zero,
                                style: IconButton.styleFrom(
                                  splashFactory: NoSplash.splashFactory,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  minimumSize: const Size(32, 32),
                                  fixedSize: const Size(32, 32),
                                ),
                                onPressed: () =>
                                    widget.onPrintVouchers({row.stuRegId}),
                              ),
                            if (hasVoucher && !row.isLocked)
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 15,
                                ),
                                color: sem.danger.fg,
                                tooltip: 'Delete Voucher',
                                padding: EdgeInsets.zero,
                                style: IconButton.styleFrom(
                                  splashFactory: NoSplash.splashFactory,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  minimumSize: const Size(32, 32),
                                  fixedSize: const Size(32, 32),
                                ),
                                onPressed: () => _deleteRow(row),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );

    final printableSelected = _rows
        .where((r) => _selected.contains(r.stuRegId) && r.hasVoucherThisMonth)
        .map((r) => r.stuRegId)
        .toSet();
    var totalArrears = 0.0;
    var totalAvailableAdvance = 0.0;
    var totalAdvanceDeducted = 0.0;
    var totalNetPayable = 0.0;
    for (final row in _rows) {
      if (!_selected.contains(row.stuRegId)) continue;
      final b = _feeBreakdownFor(
        row,
        checkedHeads,
        includeArrears: filters.includeArrears,
        discountOverride: filters.discountOverride,
        filters: filters,
      );
      totalArrears += b.arrears;
      totalAvailableAdvance += b.availableAdvance;
      totalAdvanceDeducted += b.advanceDeducted;
      totalNetPayable += b.netPayable;
    }

    final selectionSummary = Consumer(
      builder: (context, ref, _) {
        final selectedGlobal = ref.watch(globalSelectedFeeParamIdsProvider);
        final options =
            ref.watch(singleVoucherFeeParametersProvider).valueOrNull ??
            const <FeeParamOption>[];
        final checkedNames = [
          for (final option in options)
            if (selectedGlobal.contains(option.feeParamId))
              option.description.trim(),
        ];
        final advSuffix = totalAdvanceDeducted > 0 || totalAvailableAdvance > 0
            ? ' \u00b7 Avail Adv: ${_rs(totalAvailableAdvance)}'
                  ' \u00b7 Adv Deducted: ${_rs(totalAdvanceDeducted)}'
            : '';
        final arrSuffix = totalArrears > 0
            ? ' \u00b7 Fees Baqayajat: ${_rs(totalArrears)}'
            : '';
        return Expanded(
          child: Text(
            '${_selected.length} Student(s) Selected \u00b7 Checked Heads: '
            '${checkedNames.isEmpty ? '\u2014' : checkedNames.join(', ')}'
            '$arrSuffix$advSuffix'
            ' \u00b7 Total Net Payable: ${_rs(totalNetPayable)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodySmall.copyWith(
              color: sem.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        );
      },
    );

    final selectedActionableRows = _rows
        .where((r) => _selected.contains(r.stuRegId) && !r.isLocked)
        .toList();
    final actionableCount = selectedActionableRows.length;
    final updateSelectedCount = selectedActionableRows
        .where((r) => r.hasVoucherThisMonth)
        .length;
    final newSelectedCount = actionableCount - updateSelectedCount;
    final generateLabel = actionableCount == 0
        ? 'Generate Selected (0)'
        : updateSelectedCount > 0 && newSelectedCount == 0
        ? 'Update Selected ($actionableCount)'
        : updateSelectedCount > 0
        ? 'Generate / Update ($actionableCount)'
        : 'Generate New ($actionableCount)';

    final deleteBtn = TextButton.icon(
      key: const Key('delete_selected_vouchers_btn'),
      onPressed: updateSelectedCount == 0 ? null : _deleteSelected,
      icon: const Icon(Icons.delete_outline, size: 16),
      label: const Text('Delete Selected Vouchers'),
      style: TextButton.styleFrom(
        foregroundColor: sem.danger.fg,
        splashFactory: NoSplash.splashFactory,
        animationDuration: AppDuration.micro,
        visualDensity: VisualDensity.compact,
      ),
    );

    final printSelectedBtn = TextButton.icon(
      key: const Key('print_selected_single_vouchers_btn'),
      onPressed: printableSelected.isEmpty
          ? null
          : () => widget.onPrintVouchers(printableSelected),
      icon: const Icon(Icons.print_outlined, size: 16),
      label: Text('Print Selected Vouchers (${printableSelected.length})'),
      style: TextButton.styleFrom(
        foregroundColor: sem.brandPrimary,
        splashFactory: NoSplash.splashFactory,
        animationDuration: AppDuration.micro,
        visualDensity: VisualDensity.compact,
      ),
    );

    final generateBtn = ElevatedButton.icon(
      key: const Key('confirm_single_voucher_generate_btn'),
      onPressed: actionableCount == 0 ? null : _generateSelected,
      icon: const Icon(Icons.receipt_long, size: 16),
      label: Text(generateLabel),
      style: ElevatedButton.styleFrom(
        backgroundColor: sem.brandPrimary,
        foregroundColor: sem.onBrand,
        splashFactory: NoSplash.splashFactory,
        animationDuration: AppDuration.micro,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
      ),
    );

    final tableSection = LayoutBuilder(
      builder: (context, tableBox) {
        const minTableWidth = 860.0;
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            tableHeader,
            Expanded(child: tableArea),
          ],
        );
        if (tableBox.maxWidth < minTableWidth) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: minTableWidth,
              height: tableBox.maxHeight,
              child: content,
            ),
          );
        }
        return content;
      },
    );

    return Container(
      key: const Key('single_voucher_dialog'),
      color: sem.surfaceCanvas,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 760;
          final compactChrome = constraints.maxWidth < 1180;

          final header = compactChrome
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [backButton, cancelButton, title],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    if (constraints.maxWidth < 460) ...[
                      classDropdown,
                      const SizedBox(height: AppSpacing.xs),
                      Row(
                        children: [
                          Expanded(child: searchField),
                          const SizedBox(width: 4),
                          refreshButton,
                        ],
                      ),
                    ] else
                      Row(
                        children: [
                          Expanded(child: classDropdown),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(child: searchField),
                          const SizedBox(width: 4),
                          refreshButton,
                        ],
                      ),
                  ],
                )
              : Row(
                  children: [
                    backButton,
                    const SizedBox(width: AppSpacing.xs),
                    cancelButton,
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(child: title),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(width: 220, child: classDropdown),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(width: 280, child: searchField),
                    const SizedBox(width: 4),
                    refreshButton,
                  ],
                );

          final body = narrow
              ? LayoutBuilder(
                  builder: (context, bodyBox) {
                    final maxPanelHeight = math.max(
                      64.0,
                      math.min(220.0, (bodyBox.maxHeight - 108.0) * 0.45),
                    );
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildWorkspaceOptionsBand(),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: maxPanelHeight,
                          ),
                          child: leftPanel,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Expanded(child: tableSection),
                      ],
                    );
                  },
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 300,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildWorkspaceOptionsBand(),
                          Expanded(child: leftPanel),
                        ],
                      ),
                    ),
                    Expanded(child: tableSection),
                  ],
                );

          final bottomBar = compactChrome
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [selectionSummary]),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      alignment: WrapAlignment.end,
                      children: [deleteBtn, printSelectedBtn, generateBtn],
                    ),
                  ],
                )
              : Row(
                  children: [
                    selectionSummary,
                    const SizedBox(width: AppSpacing.sm),
                    deleteBtn,
                    printSelectedBtn,
                    const SizedBox(width: AppSpacing.sm),
                    generateBtn,
                  ],
                );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.md,
                  AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: sem.surfaceCard,
                  border: Border(bottom: BorderSide(color: sem.borderSubtle)),
                ),
                child: header,
              ),
              Expanded(child: body),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: sem.surfaceCard,
                  border: Border(top: BorderSide(color: sem.borderSubtle)),
                ),
                child: bottomBar,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Computes billing months for the active year sorted chronologically DESC by
/// `yyMM`, preserving any custom/explicit [billingMonth].
List<String> _sortedBillingMonths(String billingMonth, String sessionYr) {
  final parts = billingMonth.trim().split(RegExp(r'[\s\-/]+'));
  final year =
      (parts.length >= 2 ? int.tryParse(parts[1]) : null) ??
      int.tryParse(sessionYr.split('-').first) ??
      2017;
  const months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  final byYyMm = <String, String>{};
  for (final m in months) {
    final raw = '$m $year';
    final label = year >= 2020 ? normalizeBillingMonthForStorage(raw) : raw;
    byYyMm[billingMonthToYyMm(label)] = label;
  }
  if (billingMonth.trim().isNotEmpty) {
    byYyMm[billingMonthToYyMm(billingMonth)] = billingMonth;
  }
  final sorted = byYyMm.entries.toList()
    ..sort((a, b) => b.key.compareTo(a.key));
  return sorted.map((e) => e.value).toList(growable: false);
}

/// Shot 1c — shared high-contrast input decoration (scoped to this file;
/// the global InputDecorationTheme is untouched).
InputDecoration _buildVgInputDecoration(
  AppSemanticColors sem, {
  String? labelText,
  String? hintText,
  Widget? prefixIcon,
  Widget? suffixIcon,
  bool dense = true,
  EdgeInsetsGeometry? contentPadding,
}) {
  final radius = BorderRadius.circular(8);
  final restBorder = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide(color: sem.borderSubtle, width: 1.5),
  );
  final focusBorder = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide(color: sem.borderStrong, width: 2),
  );
  return InputDecoration(
    labelText: labelText,
    labelStyle: TextStyle(color: sem.textSecondary),
    hintText: hintText,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    filled: true,
    fillColor: sem.surfaceCard,
    isDense: dense,
    contentPadding: contentPadding,
    border: restBorder,
    enabledBorder: restBorder,
    focusedBorder: focusBorder,
  );
}
