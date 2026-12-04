import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show ConflictAlgorithm, DatabaseExecutor, Transaction;

import '../../models/student.dart';
import '../../models/voucher_preview_row.dart';
import '../db/database.dart';
import '../sync/node_id_allocator.dart';
import '../sync/sync_provider.dart';
import '../utils/fee_head_display.dart';
import '../utils/student_status_resolver.dart';
import '../utils/voucher_consolidation_helper.dart';
import 'dashboard_metrics_provider.dart';
import 'enrollment_sync_helper.dart';
import 'fee_collection_provider.dart';
import 'fee_ledger_provider.dart';
import 'shell_metadata_provider.dart';
import 'student_profile_provider.dart';

/// Default offset between issue date and due date, in days./// Preserves the pre-G-7 behavior of issueDate=day 1 -> dueDate=day 10.
const int kDefaultDueOffsetDays = 9;

/// Filter state for cohort voucher generation.
class VoucherGenFilters {
  final String sessionYr;
  final String billingMonth;
  final int? classId;
  final int? classSecId;
  final DateTime issueDate;
  final DateTime dueDate;
  final int bankId;
  final bool includeArrears;
  final int lateFineAmount;
  final Set<int> excludedFeeParamIds;
  final String mode;
  final int? selectedStuRegId;

  /// Optional per-voucher Final Discount / Adjustment override (Rs.) in
  /// Single Student mode. When non-null, replaces `Stu_Reg.VMDiscount` /
  /// `Stu_Reg.Discount` / `FullDiscount` cleanly (single-source, never summed).
  final int? discountOverride;

  /// Phase L-8: input mode for the Final Discount field in Single Student
  /// mode — `'discount'` (default, existing behavior: staff enters the
  /// concession) or `'target'` (staff enters the agreed total the parent
  /// will pay; the concession is derived). The two inputs are mutually
  /// exclusive.
  final String discountInputMode;

  /// Phase L-8: agreed total the parent will pay in Target Payable mode
  /// (e.g. `4000` on a `5000` gross + arrears bill). When non-null, the
  /// effective Final Discount override is
  /// `(gross + arrears - targetPayable).clamp(0, gross + arrears)` — see
  /// [effectiveVoucherDiscountOverride]. Persisted through the exact same
  /// L-7 `VoucharMas.Discount` + greedy `VoucharDet.Discount` allocator.
  final int? targetPayable;

  /// Whether the billing month was explicitly selected by the user, a test,
  /// or a deep link rather than leaving the `'October 2017'` sentinel default.
  final bool isBillingMonthExplicit;

  /// Phase L-10: manual Previous Arrears override (Rs.) in Single Student
  /// Voucher mode. Null (blank) => arrears auto-calculate via
  /// [computeNonCompoundingArrears]. Non-null => REPLACES the auto value
  /// (never summed with it) as a single `feeParameterID = 4` line, clamped
  /// `>= 0`. Applies only while Previous Arrears is checked.
  final int? manualArrearsOverride;

  /// Whether the active academic session has been resolved from
  /// `app_config.default_session_yr` (or the shell metadata). Generation is
  /// refused while false so vouchers can never be written into the
  /// `'2017-2018'` constructor fallback.
  final bool isSessionResolved;

  VoucherGenFilters({
    this.sessionYr = '2017-2018',
    this.billingMonth = 'October 2017',
    this.classId = 13, // Default Class 10
    this.classSecId,
    DateTime? issueDate,
    DateTime? dueDate,
    this.bankId = 1,
    this.includeArrears = true,
    this.lateFineAmount = 100,
    this.excludedFeeParamIds = const {},
    this.mode = 'batch',
    this.selectedStuRegId,
    this.discountOverride,
    this.discountInputMode = 'discount',
    this.targetPayable,
    this.isBillingMonthExplicit = false,
    this.manualArrearsOverride,
    this.isSessionResolved = true,
  }) : issueDate = issueDate ?? DateTime(2017, 10, 1),
       dueDate = dueDate ?? DateTime(2017, 10, 10);

  VoucherGenFilters copyWith({
    String? sessionYr,
    String? billingMonth,
    int? classId,
    bool clearClassId = false,
    int? classSecId,
    bool clearClassSecId = false,
    DateTime? issueDate,
    DateTime? dueDate,
    int? bankId,
    bool? includeArrears,
    int? lateFineAmount,
    Set<int>? excludedFeeParamIds,
    String? mode,
    int? selectedStuRegId,
    bool clearSelectedStudent = false,
    int? discountOverride,
    bool clearDiscountOverride = false,
    String? discountInputMode,
    int? targetPayable,
    bool clearTargetPayable = false,
    bool? isBillingMonthExplicit,
    bool? isSessionResolved,
    int? manualArrearsOverride,
    bool clearManualArrearsOverride = false,
  }) {
    return VoucherGenFilters(
      sessionYr: sessionYr ?? this.sessionYr,
      billingMonth: billingMonth ?? this.billingMonth,
      classId: clearClassId ? null : (classId ?? this.classId),
      classSecId: clearClassSecId ? null : (classSecId ?? this.classSecId),
      issueDate: issueDate ?? this.issueDate,
      dueDate: dueDate ?? this.dueDate,
      bankId: bankId ?? this.bankId,
      includeArrears: includeArrears ?? this.includeArrears,
      lateFineAmount: lateFineAmount ?? this.lateFineAmount,
      excludedFeeParamIds: excludedFeeParamIds ?? this.excludedFeeParamIds,
      mode: mode ?? this.mode,
      selectedStuRegId: clearSelectedStudent
          ? null
          : (selectedStuRegId ?? this.selectedStuRegId),
      discountOverride: clearDiscountOverride
          ? null
          : (discountOverride ?? this.discountOverride),
      discountInputMode: discountInputMode ?? this.discountInputMode,
      targetPayable: clearTargetPayable
          ? null
          : (targetPayable ?? this.targetPayable),
      isBillingMonthExplicit:
          isBillingMonthExplicit ?? this.isBillingMonthExplicit,
      manualArrearsOverride: clearManualArrearsOverride
          ? null
          : (manualArrearsOverride ?? this.manualArrearsOverride),
      isSessionResolved: isSessionResolved ?? this.isSessionResolved,
    );
  }
}

/// Resolves single-source voucher discount clamped to `0 .. maxDiscountable`.
///
/// Precedence:
/// 1. Explicit [discountOverride] (from Single Student `Final Discount /
///    Adjustment (Rs.)`) replaces `Stu_Reg.VMDiscount` / `Stu_Reg.Discount` /
///    `FullDiscount` cleanly — never sums them.
/// 2. `fullDiscount` -> [tuitionAmount].
/// 3. Student concession -> `vmDiscount > 0 ? vmDiscount : stuDiscount`.
int resolveVoucherDiscount({
  int? discountOverride,
  required bool fullDiscount,
  required int tuitionAmount,
  required int stuDiscount,
  required int vmDiscount,
  required int maxDiscountable,
}) {
  final int raw;
  if (discountOverride != null) {
    raw = discountOverride;
  } else if (fullDiscount) {
    raw = tuitionAmount;
  } else {
    raw = vmDiscount > 0 ? vmDiscount : stuDiscount;
  }
  if (raw <= 0 || maxDiscountable <= 0) return 0;
  return raw > maxDiscountable ? maxDiscountable : raw;
}

/// Phase L-8: Target Payable mode — resolves the effective Final Discount
/// override from the agreed total the parent will pay.
///
/// When [VoucherGenFilters.targetPayable] is set, the concession is whatever
/// brings the gross (`subtotal + included arrears`) down to the target:
/// `(gross - targetPayable).clamp(0, gross)`. The result feeds the exact
/// same L-7 [resolveVoucherDiscount] allocator used for explicit discounts,
/// so persistence (`SUM(VoucharDet.Discount) == VoucharMas.Discount`) is
/// identical. Returns [VoucherGenFilters.discountOverride] unchanged when
/// Target Payable is not active.
int? effectiveVoucherDiscountOverride(VoucherGenFilters filters, int gross) {
  final target = filters.targetPayable;
  if (target == null || target <= 0) return filters.discountOverride;
  return (gross - target).clamp(0, gross);
}

/// Represents a tariff head configured in Cls_Param_Fee.
class FeeHeadSummary {
  final int feeParamId;
  final String description;
  final double fee;

  const FeeHeadSummary({
    required this.feeParamId,
    required this.description,
    required this.fee,
  });
}

/// Bank option retrieved from BankInfo table.
class BankOption {
  final int bankInfoId;
  final String bankName;
  final String branch;
  final String acctNo;
  final bool isDefault;

  const BankOption({
    required this.bankInfoId,
    required this.bankName,
    required this.branch,
    required this.acctNo,
    required this.isDefault,
  });

  String get displayName => '$bankName - $branch';
}

/// Helper method to compute a 4-char yyMM prefix for the selected billing month.
String _yyMmPrefix(String monthName) {
  return billingMonthToYyMm(monthName);
}

/// Single-mode canonical defaults: when generating in `single` mode and
/// Annually Charges (`FeeParamID = 16`) is enabled without a class tariff row
/// (`Fee > 0` for head `16` or legacy `7`), inject the Rs. 1,200 default once.
List<Map<String, dynamic>> applySingleModeDefaultTariffs(
  List<Map<String, dynamic>> activeTariffs, {
  required List<Map<String, dynamic>> allClassTariffs,
  required VoucherGenFilters filters,
}) {
  if (filters.mode != 'single') return activeTariffs;
  final hasAnnuallyHead = allClassTariffs.any((t) {
    final id = (t['FeeParamID'] as num?)?.toInt();
    final fee = (t['Fee'] as num?)?.toDouble() ?? 0.0;
    return (id == 16 || id == 7) && fee > 0;
  });
  if (filters.excludedFeeParamIds.contains(16) || hasAnnuallyHead) {
    return activeTariffs;
  }
  return dedupeTariffsByFeeParamId([
    ...activeTariffs,
    const {'FeeParamID': 16, 'Fee': 1200.0},
  ]);
}

/// Deduplicates `Cls_Param_Fee` rows by `FeeParamID`, keeping the first row.
///
/// Legacy/imported databases can carry more than one tariff row for the same
/// class + head (e.g. a stale `FeeYr` row that still matches the active
/// session filter). Summing or inserting every row would double-charge the
/// head and write duplicate `VoucharDet` rows, so every generation/UI path
/// funnels tariffs through this helper.
List<Map<String, dynamic>> dedupeTariffsByFeeParamId(
  Iterable<Map<String, dynamic>> rows,
) {
  final seen = <int>{};
  final out = <Map<String, dynamic>>[];
  for (final row in rows) {
    final id = (row['FeeParamID'] as num?)?.toInt();
    if (id == null || !seen.add(id)) continue;
    out.add(row);
  }
  return out;
}

/// Computes non-compounding prior unpaid arrears for [stuRegId] strictly before
/// [beforeYyMm] (`SUBSTR(VoucherMasID, 1, 4) < beforeYyMm`).
///
/// Embedded arrears lines (`feeParameterID IN (4, 6)`) are excluded from each
/// prior voucher's base charge so rolled-over balances are never counted twice.
/// Reconciled payments (`MAX(PaidAmt, cashPaid + advPaid)`) and settled rollover
/// credits from `IsPaid = 'Y'` vouchers are deducted accurately, and legacy VB6
/// `'Y'` rows with `PaidAmt = 0` resolve to their full net amount.
Future<int> computeNonCompoundingArrears(
  DatabaseExecutor db, {
  required int stuRegId,
  required String beforeYyMm,
}) async {
  final rows = await db.rawQuery(
    '''
    SELECT vm.VoucherMasID, vm.SubTotal, COALESCE(vm.Discount, 0) AS Discount,
           vm.IsPaid, COALESCE(vm.PaidAmt, 0) AS ReconciledPaidAmt,
           COALESCE((SELECT SUM(vd.Amount) FROM VoucharDet vd
                     WHERE vd.VoucharMasID = vm.VoucherMasID
                       AND vd.feeParameterID IN (4, 6)), 0) AS EmbeddedArrears,
           COALESCE((SELECT SUM(vd.Discount) FROM VoucharDet vd
                     WHERE vd.VoucharMasID = vm.VoucherMasID
                       AND vd.feeParameterID IN (4, 6)), 0) AS EmbeddedArrearsDiscount,
           COALESCE((SELECT SUM(ft.PaidAmount) FROM FeeTransaction ft
                     WHERE ft.VoucharNo = vm.VoucherMasID), 0) AS CashPaid,
           COALESCE((SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
                     WHERE sa.VoucherMasID = vm.VoucherMasID
                       AND sa.AdvAmount < 0), 0) AS AdvPaid
    FROM VoucharMas vm
    WHERE vm.Student_Class_StuRegID = ?
      AND SUBSTR(vm.VoucherMasID, 1, 4) < ?
    ORDER BY SUBSTR(vm.VoucherMasID, 1, 4) ASC, vm.VoucherMasID ASC
    ''',
    [stuRegId, beforeYyMm],
  );

  // Apply settled rollover credits chronologically against prior open
  // balances (`openBalance`), clamping at 0 so historical paid rollovers can
  // never wipe out future unpaid months (#4685).
  var openBalance = 0;

  for (final ov in rows) {
    final subTotal = (ov['SubTotal'] as num?)?.toInt() ?? 0;
    final discount = (ov['Discount'] as num?)?.toInt() ?? 0;
    final embeddedArrears = (ov['EmbeddedArrears'] as num?)?.toInt() ?? 0;
    final embeddedArrearsDiscount =
        (ov['EmbeddedArrearsDiscount'] as num?)?.toInt() ?? 0;
    final isPaid = (ov['IsPaid'] as String? ?? 'N').trim();
    final reconciledPaidAmt = (ov['ReconciledPaidAmt'] as num?)?.toInt() ?? 0;
    final cashPaid = (ov['CashPaid'] as num?)?.toInt() ?? 0;
    final advPaid = (ov['AdvPaid'] as num?)?.toInt() ?? 0;

    final rawPaid = cashPaid + advPaid;
    final paid = reconciledPaidAmt > rawPaid ? reconciledPaidAmt : rawPaid;
    final effectivePaid = (isPaid == 'Y' && paid == 0)
        ? math.max(0, subTotal - discount)
        : paid;
    final baseDiscount = math.max(0, discount - embeddedArrearsDiscount);
    final baseNet = math.max(0, (subTotal - embeddedArrears) - baseDiscount);
    final netEmbeddedArrears = math.max(
      0,
      embeddedArrears - embeddedArrearsDiscount,
    );

    if (isPaid == 'Y') {
      final excessPaid = math.max(0, effectivePaid - baseNet);
      final credit =
          math.min(netEmbeddedArrears, excessPaid) + embeddedArrearsDiscount;
      openBalance = math.max(0, openBalance - credit);
    } else if (isPaid == 'N' || isPaid == 'O') {
      openBalance = math.max(
        0,
        openBalance + baseNet - embeddedArrearsDiscount - effectivePaid,
      );
    }
  }

  return openBalance;
}

/// Bounded backward scan window for [createNonCashOpeningArrearsVoucher].
/// When all 24 prior months already carry a voucher for the student, the
/// helper fails visibly instead of overwriting one.
const int kOpeningArrearsMaxMonthsBack = 24;

/// Inserts a standalone non-cash Opening Arrears voucher (`FeeParamID = 9`,
/// `IsPaid = 'N'`) in a prior non-colliding `yyMM-<Stu_RegID>` month strictly
/// earlier than [currentBillingMonth].
///
/// Selection rule: starts at `currentBillingMonth - 1` month and steps backward
/// month-by-month over a bounded window of [kOpeningArrearsMaxMonthsBack]
/// months until finding the first `yyMM` prefix with no existing `VoucharMas`
/// row for [stuRegId] — ANY existing row for the student's occupied prefix
/// is skipped, regardless of `IsPaid` or `SessionYr`.
///
/// Phase L-8b collision guard (issue #4777): inserts use
/// `ConflictAlgorithm.abort` (never replace) on the unique
/// `VoucharMas.VoucherMasID` index and the `VoucharDet` composite PK, so a
/// race can never silently clobber an existing paid voucher. When every
/// month in the bounded window is already occupied the helper FAILS
/// VISIBLY with [StateError] (surfaced as a dialog error by the caller)
/// and writes nothing — overwriting is never an option.
/// Writes zero `FeeTransaction` and zero `StuAdv` rows so cash/collection
/// reports remain unaffected while `FeeParamID = 9` survives future
/// `computeNonCompoundingArrears` rollovers.
Future<String> createNonCashOpeningArrearsVoucher(
  DatabaseExecutor db, {
  required int stuRegId,
  required int amount,
  required String remarks,
  required String currentBillingMonth,
  int? classId,
  String? sessionYr,
}) async {
  if (amount <= 0) {
    throw ArgumentError.value(
      amount,
      'amount',
      'Amount must be greater than 0',
    );
  }
  final trimmedRemarks = remarks.trim();
  if (trimmedRemarks.isEmpty) {
    throw ArgumentError.value(
      remarks,
      'remarks',
      'Remarks are required for opening arrears',
    );
  }

  final currentYyMm = billingMonthToYyMm(currentBillingMonth);
  final currentYear = 2000 + int.parse(currentYyMm.substring(0, 2));
  final currentMonth = int.parse(currentYyMm.substring(2, 4));

  Future<String> runInTx(DatabaseExecutor txn) async {
    String? chosenId;
    DateTime? chosenDate;

    // One batched query for ALL yyMM prefixes this student already has a
    // voucher for — regardless of IsPaid/SessionYr — so any occupied month
    // is skipped and never overwritten.
    final occupiedRows = await txn.rawQuery(
      '''
      SELECT DISTINCT SUBSTR(VoucherMasID, 1, 4) AS yyMm
      FROM VoucharMas
      WHERE Student_Class_StuRegID = ?
      ''',
      [stuRegId],
    );
    final occupiedPrefixes = occupiedRows
        .map((r) => (r['yyMm'] as String?)?.trim() ?? '')
        .where((p) => p.isNotEmpty)
        .toSet();

    for (var offset = 1; offset <= kOpeningArrearsMaxMonthsBack; offset++) {
      final candidateDate = DateTime(currentYear, currentMonth - offset, 1);
      final candidateYy = (candidateDate.year % 100).toString().padLeft(2, '0');
      final candidateMm = candidateDate.month.toString().padLeft(2, '0');
      final candidateYyMm = '$candidateYy$candidateMm';
      final candidateId = '$candidateYyMm-$stuRegId';

      if (!occupiedPrefixes.contains(candidateYyMm)) {
        chosenId = candidateId;
        chosenDate = candidateDate;
        break;
      }
    }

    if (chosenId == null || chosenDate == null) {
      throw StateError(
        'No free billing month within the last $kOpeningArrearsMaxMonthsBack '
        'months for student #$stuRegId — opening arrears would overwrite an '
        'existing voucher and was not saved.',
      );
    }

    var resolvedClassId = classId;
    var resolvedSessionYr = sessionYr;
    if (resolvedClassId == null || resolvedSessionYr == null) {
      final scRows = await txn.rawQuery(
        '''
        SELECT ClassID, SessionYr FROM Student_Class
        WHERE Stu_RegID = ?
        ORDER BY Present DESC, SessionYr DESC
        LIMIT 1
        ''',
        [stuRegId],
      );
      if (scRows.isNotEmpty) {
        resolvedClassId ??= (scRows.first['ClassID'] as num?)?.toInt();
        resolvedSessionYr ??= (scRows.first['SessionYr'] as String?)?.trim();
      }
    }
    if (resolvedClassId == null) {
      final srRows = await txn.rawQuery(
        'SELECT AdmInClass FROM Stu_Reg WHERE Stu_RegID = ? LIMIT 1',
        [stuRegId],
      );
      if (srRows.isNotEmpty) {
        resolvedClassId = (srRows.first['AdmInClass'] as num?)?.toInt();
      }
    }
    resolvedClassId ??= 1;

    if (resolvedSessionYr == null || resolvedSessionYr.isEmpty) {
      final instRows = await txn.rawQuery(
        'SELECT SessionYr FROM InstInfo LIMIT 1',
      );
      resolvedSessionYr = instRows.isNotEmpty
          ? (instRows.first['SessionYr'] as String?)?.trim() ?? ''
          : '';
      if (resolvedSessionYr.isEmpty) {
        resolvedSessionYr = '${chosenDate.year}-${chosenDate.year + 1}';
      }
    }

    final forMonth = DateFormat('MMM-yyyy').format(chosenDate);
    final vDateStr = DateFormat('yyyy-MM-dd').format(chosenDate);
    final dueDateStr = DateFormat('yyyy-MM-dd')
        .format(DateTime(chosenDate.year, chosenDate.month, 10));

    // Phase L-8b: explicit abort (NEVER replace) — a conflicting VoucherMasID
    // (unique index) or VoucharDet PK raises instead of silently overwriting
    // an existing voucher row; the transaction then rolls back and the caller
    // surfaces the error visibly.
    await txn.insert('VoucharMas', {
      'VoucherMasID': chosenId,
      'VDate': vDateStr,
      'Student_Class_StuRegID': stuRegId,
      'SubTotal': amount,
      'ForMonth': forMonth,
      'ClassID': resolvedClassId,
      'Remarks': trimmedRemarks,
      'Discount': 0,
      'DueDate': dueDateStr,
      'IsPaid': 'N',
      'PaidAmt': 0,
      'PaidDate': null,
      'SessionYr': resolvedSessionYr,
    }, conflictAlgorithm: ConflictAlgorithm.abort);

    final maxDetRows = await txn.rawQuery(
      'SELECT COALESCE(MAX(VoucharDetID), 0) + 1 AS nextId FROM VoucharDet',
    );
    final nextDetId = ((maxDetRows.first['nextId'] as num?)?.toInt()) ?? 1;

    await txn.insert('VoucharDet', {
      'VoucharDetID': nextDetId,
      'VoucharMasID': chosenId,
      'feeParameterID': 9,
      'Amount': amount,
      'Discount': 0,
    }, conflictAlgorithm: ConflictAlgorithm.abort);

    return chosenId;
  }

  // Always wrap in a database transaction when a Database (not already an
  // active Transaction) is passed. When an active Transaction IS passed, its
  // owner owns rollback — errors must propagate to it (Phase L-8b: the old
  // `catch (_) {}` here swallowed every conflict/failure and then crashed on
  // a bogus second wrap, hiding data-integrity errors from the caller).
  if (db is Transaction) {
    return await runInTx(db);
  }

  final dynamic dynDb = db;
  return dynDb.transaction<String>((txn) => runInTx(txn as DatabaseExecutor));
}

/// Helper to normalize full month names (e.g., "October 2026") to 3-letter format ("Oct-2026").
String normalizeBillingMonthForStorage(String monthStr) {
  final parts = monthStr.trim().split(RegExp(r'[\s\-/]+'));
  if (parts.length >= 2) {
    int? year = int.tryParse(parts[1]);
    String monthPart = parts[0];
    if (year == null) {
      year = int.tryParse(parts[0]);
      monthPart = parts[1];
    }
    if (year != null && year >= 2020) {
      const monthMap = {
        'jan': 'Jan',
        'january': 'Jan',
        'feb': 'Feb',
        'february': 'Feb',
        'mar': 'Mar',
        'march': 'Mar',
        'apr': 'Apr',
        'april': 'Apr',
        'may': 'May',
        'jun': 'Jun',
        'june': 'Jun',
        'jul': 'Jul',
        'july': 'Jul',
        'aug': 'Aug',
        'august': 'Aug',
        'sep': 'Sep',
        'september': 'Sep',
        'oct': 'Oct',
        'october': 'Oct',
        'nov': 'Nov',
        'november': 'Nov',
        'dec': 'Dec',
        'december': 'Dec',
      };
      final m = monthMap[monthPart.toLowerCase()];
      if (m != null) {
        return '$m-$year';
      }
    }
  }
  return monthStr;
}

/// Execution summary displayed in the Batch Complete Dialog.
class BatchGenerationSummary {
  final int generatedCount;
  final int skippedCount;
  final int totalBilled;
  final int arrearsRolledOver;
  final int concessionsApplied;
  final List<String> skippedReasons;

  const BatchGenerationSummary({
    required this.generatedCount,
    required this.skippedCount,
    required this.totalBilled,
    required this.arrearsRolledOver,
    required this.concessionsApplied,
    required this.skippedReasons,
  });
}

/// Helper to convert "Month YYYY" (e.g. "October 2017") or "MMM-yyyy" (e.g. "Oct-2026") to "yyMM" (e.g. "1710", "2610").
String billingMonthToYyMm(String billingMonth) {
  final parts = billingMonth.trim().split(RegExp(r'[\s\-/]+'));
  if (parts.length >= 2) {
    int? year = int.tryParse(parts[1]);
    String monthName = parts[0].toLowerCase();
    if (year == null) {
      year = int.tryParse(parts[0]) ?? 2017;
      monthName = parts[1].toLowerCase();
    }
    final yy = (year % 100).toString().padLeft(2, '0');
    const monthMap = {
      'jan': '01',
      'january': '01',
      'feb': '02',
      'february': '02',
      'mar': '03',
      'march': '03',
      'apr': '04',
      'april': '04',
      'may': '05',
      'jun': '06',
      'june': '06',
      'jul': '07',
      'july': '07',
      'aug': '08',
      'august': '08',
      'sep': '09',
      'september': '09',
      'oct': '10',
      'october': '10',
      'nov': '11',
      'november': '11',
      'dec': '12',
      'december': '12',
    };
    final mm = monthMap[monthName] ?? '10';
    return '$yy$mm';
  }
  return '1710';
}

/// Finds the voucher already generated for a student in the billing month of
/// [billingMonth], keyed by the authoritative `(Student_Class_StuRegID,
/// SUBSTR(VoucherMasID, 1, 4), SessionYr)` tuple.
///
/// `VoucharMas.ForMonth` is a display label and can differ between the picker
/// (`'October 2026'`) and storage (`'Oct-2026'`), or between legacy imports.
/// The four-character voucher prefix is the stable month key, so detection
/// must not depend on the label text.
/// Returns `true` when an existing voucher is permanently locked against
/// overwrite, update, deletion, or regeneration (`IsPaid != 'N'`, any
/// cash payment in `FeeTransaction`, or any `PaidAmt` beyond tied `StuAdv`
/// reservations).
bool isVoucherModificationLocked({
  required String isPaid,
  required num paidAmt,
  required num cashPaid,
  num advPaid = 0,
}) {
  if (isPaid.trim() != 'N') return true;
  if (cashPaid > 0) return true;
  return paidAmt > advPaid;
}

Future<Map<String, dynamic>?> findExistingVoucherForMonth(
  dynamic db, {
  required int stuRegId,
  required String billingMonth,
  required String sessionYr,
}) async {
  final yyMm = billingMonthToYyMm(billingMonth);
  final rows = await db.rawQuery(
    '''
    SELECT vm.VoucherMasID,
           vm.SubTotal,
           COALESCE(vm.Discount, 0) AS Discount,
           COALESCE(vm.IsPaid, 'N') AS IsPaid,
           COALESCE(vm.PaidAmt, 0) AS PaidAmt,
           COALESCE((
             SELECT SUM(ft.PaidAmount) FROM FeeTransaction ft
             WHERE ft.VoucharNo = vm.VoucherMasID
           ), 0) AS CashPaid,
           COALESCE((
             SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
             WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
           ), 0) AS AdvPaid
    FROM VoucharMas vm
    WHERE vm.Student_Class_StuRegID = ?
      AND SUBSTR(vm.VoucherMasID, 1, 4) = ?
      AND vm.SessionYr = ?
    ORDER BY vm.VoucherMasID DESC
    LIMIT 1
    ''',
    [stuRegId, yyMm, sessionYr],
  ) as List<Map<String, Object?>>;
  return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
}

/// True while running under `flutter test`, mirroring the guard used by the
/// student list / bulk enrollment session bootstraps.
bool get _isFlutterTest {
  try {
    return Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// Filter Notifier for voucher generation.
class VoucherGenFiltersNotifier extends StateNotifier<VoucherGenFilters> {
  VoucherGenFiltersNotifier({String? initialSessionYr, bool? sessionResolved})
    : _explicitSessionSelected = false,
      super(
        VoucherGenFilters(
          sessionYr: initialSessionYr ?? '2017-2018',
          isSessionResolved:
              sessionResolved ?? (initialSessionYr != null || _isFlutterTest),
        ),
      );

  /// A session chosen by the user must never be overwritten by a late
  /// shell-metadata/bootstrap sync.
  bool _explicitSessionSelected;

  void setMode(String mode) {
    if (mode != 'batch' && mode != 'single') return;
    state = state.copyWith(
      mode: mode,
      clearSelectedStudent: mode == 'batch',
      clearDiscountOverride: mode == 'batch',
      clearTargetPayable: mode == 'batch',
      // Phase L-10: the manual arrears override is a Single-Student-mode
      // input — it must never leak into a batch generation.
      clearManualArrearsOverride: mode == 'batch',
      discountInputMode: mode == 'batch' ? 'discount' : null,
    );
  }

  void setDiscountOverride(int? amount) {
    state = amount == null
        ? state.copyWith(clearDiscountOverride: true)
        : state.copyWith(discountOverride: math.max(0, amount));
  }

  /// Phase L-8: switches the Single Student Final Discount field between
  /// 'Discount (Rs.)' (default) and 'Target Payable (Rs.)'. The two inputs
  /// are mutually exclusive — switching clears the other value so a stale
  /// discount can never leak into the target computation (or vice versa).
  void setDiscountInputMode(String mode) {
    if (mode != 'discount' && mode != 'target') return;
    if (state.discountInputMode == mode) return;
    state = state.copyWith(
      discountInputMode: mode,
      clearDiscountOverride: mode == 'target',
      clearTargetPayable: mode == 'discount',
    );
  }

  /// Phase L-8: the agreed total the parent will pay in Target Payable
  /// mode. The concession is derived live in the preview
  /// ([effectiveVoucherDiscountOverride]) and persisted through the same
  /// L-7 allocator on Generate / Update.
  void setTargetPayable(int? amount) {
    state = amount == null
        ? state.copyWith(clearTargetPayable: true)
        : state.copyWith(targetPayable: math.max(0, amount));
  }

  void setSelectedStuRegId(int? stuRegId) {
    state = state.copyWith(
      selectedStuRegId: stuRegId,
      clearSelectedStudent: stuRegId == null,
    );
  }

  /// Applies `/fees/vouchers?mode=single&stuRegId=...` payload from Student
  /// Profile. Used by [VoucherGenerationScreen] on mount.
  void applyDeepLink({String? mode, int? stuRegId}) {
    if (mode == 'single' || mode == 'batch') {
      setMode(mode!);
    }
    if (stuRegId != null) {
      setSelectedStuRegId(stuRegId);
    }
  }

  /// User-initiated session change: clears the deep-linked student so the
  /// single-voucher workspace cannot carry a student from the old session.
  void setSessionYr(String sessionYr) {
    _explicitSessionSelected = true;
    state = state.copyWith(
      sessionYr: sessionYr,
      clearSelectedStudent: true,
      isSessionResolved: true,
    );
  }

  /// Initial session sync from shell metadata / `app_config`. Preserves a
  /// deep-linked [VoucherGenFilters.selectedStuRegId] (arriving from Student
  /// Profile `?mode=single&stuRegId=...`) and never overrides a user's own
  /// session choice.
  void syncSessionFromShell(String sessionYr) {
    if (_explicitSessionSelected) return;
    if (sessionYr.trim().isEmpty) {
      if (!state.isSessionResolved) {
        state = state.copyWith(isSessionResolved: true);
      }
      return;
    }
    state = state.copyWith(
      sessionYr: sessionYr,
      clearSelectedStudent: false,
      isSessionResolved: true,
    );
  }

  /// Authoritative session bootstrap straight from SQLite
  /// (`app_config.default_session_yr`). Skipped in `flutter test` unless
  /// [force] is set (same rationale as [StudentListFiltersNotifier]).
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

  void setClassId(int? classId) {
    state = state.copyWith(
      classId: classId,
      clearClassId: classId == null,
      clearClassSecId: true,
      excludedFeeParamIds: const {},
      clearSelectedStudent: true,
    );
  }

  void clearFilters() {
    state = state.copyWith(
      clearClassId: true,
      clearClassSecId: true,
      clearSelectedStudent: true,
      excludedFeeParamIds: const {},
    );
  }

  void toggleFeeHead(int feeParamId) {
    final next = Set<int>.from(state.excludedFeeParamIds);
    if (next.contains(feeParamId)) {
      next.remove(feeParamId);
    } else {
      next.add(feeParamId);
    }
    state = state.copyWith(excludedFeeParamIds: next);
  }

  /// Replaces the excluded-fee set wholesale (used by the unified fee
  /// structure table so the class-level preview and the global whole-school /
  /// single-voucher selection always agree after a user interaction).
  void setExcludedFeeParamIds(Set<int> ids) {
    state = state.copyWith(excludedFeeParamIds: Set<int>.from(ids));
  }

  void setIncludeArrears(bool value) {
    state = state.copyWith(includeArrears: value);
  }

  /// Phase L-10: sets (or clears with null) the manual Previous Arrears
  /// override. Negative input is clamped to 0 at the boundary.
  void setManualArrearsOverride(int? amount) {
    state = state.copyWith(
      clearManualArrearsOverride: amount == null,
      manualArrearsOverride: amount == null ? null : math.max(0, amount),
    );
  }

  void setClassSecId(int? secId) {
    state = state.copyWith(
      classSecId: secId,
      clearClassSecId: secId == null,
      clearSelectedStudent: true,
    );
  }

  void setBillingMonth(String billingMonth, {bool explicit = true}) {
    // Also sync issueDate and dueDate to the selected month
    final normalized = normalizeBillingMonthForStorage(billingMonth);
    final parts = normalized.trim().split(RegExp(r'[\s\-/]+'));
    if (parts.length >= 2) {
      int? year = int.tryParse(parts[1]);
      String monthName = parts[0].toLowerCase();
      if (year == null) {
        year = int.tryParse(parts[0]) ?? 2017;
        monthName = parts[1].toLowerCase();
      }
      const monthMap = {
        'jan': 1,
        'january': 1,
        'feb': 2,
        'february': 2,
        'mar': 3,
        'march': 3,
        'apr': 4,
        'april': 4,
        'may': 5,
        'jun': 6,
        'june': 6,
        'jul': 7,
        'july': 7,
        'aug': 8,
        'august': 8,
        'sep': 9,
        'september': 9,
        'oct': 10,
        'october': 10,
        'nov': 11,
        'november': 11,
        'dec': 12,
        'december': 12,
      };
      final m = monthMap[monthName] ?? 10;
      final newIssue = DateTime(year, m, 1);
      final newDue = newIssue.add(const Duration(days: kDefaultDueOffsetDays));
      state = state.copyWith(
        billingMonth: normalized,
        issueDate: newIssue,
        dueDate: newDue,
        isBillingMonthExplicit: explicit || state.isBillingMonthExplicit,
      );
      return;
    }
    state = state.copyWith(
      billingMonth: normalized,
      isBillingMonthExplicit: explicit || state.isBillingMonthExplicit,
    );
  }

  void setIssueDate(DateTime date) {
    final newDueDate = state.dueDate.isBefore(date)
        ? date.add(const Duration(days: kDefaultDueOffsetDays))
        : state.dueDate;
    state = state.copyWith(issueDate: date, dueDate: newDueDate);
  }

  void setDueDate(DateTime date) {
    // Validation error text is surfaced at the widget layer
    // (VoucherParameterCard, G-7.1). This provider method silently
    // rejects invalid dates and leaves state unchanged.
    if (date.isBefore(state.issueDate)) return;
    state = state.copyWith(dueDate: date);
  }

  void setBankId(int bankId) {
    state = state.copyWith(bankId: bankId);
  }

  void setLateFineAmount(int fine) {
    state = state.copyWith(lateFineAmount: fine);
  }
}

final voucherGenFiltersProvider =
    StateNotifierProvider<VoucherGenFiltersNotifier, VoucherGenFilters>((ref) {
      final initialMeta = ref.read(shellMetadataProvider).valueOrNull;
      final initialSession =
          (initialMeta != null && initialMeta.sessionYear.isNotEmpty)
          ? initialMeta.sessionYear
          : null;
      final notifier = VoucherGenFiltersNotifier(
        initialSessionYr: initialSession,
      );

      // Reactive updates when metadata resolves after mount are wired at the
      // screen layer (`ref.listen` in VoucherGenerationScreen.build) to avoid
      // holding a listener on the app-scoped filters notifier.
      unawaited(notifier.bootstrapSessionFromConfig());

      return notifier;
    });

/// Provider for bank account options from BankInfo table.
final voucherBankListProvider = FutureProvider<List<BankOption>>((ref) async {
  final db = await DatabaseService.instance.database;
  final rows = await db.query(
    'BankInfo',
    columns: ['BankInfoID', 'BankName', 'Branch', 'AcctNo', 'BankDefault'],
    orderBy: 'BankInfoID ASC',
  );

  return rows.map((r) {
    return BankOption(
      bankInfoId: r['BankInfoID'] as int,
      bankName: (r['BankName'] as String? ?? '').trim(),
      branch: (r['Branch'] as String? ?? '').trim(),
      acctNo: (r['AcctNo'] as String? ?? '').trim(),
      isDefault: (r['BankDefault'] as String? ?? 'N') == 'Y',
    );
  }).toList();
});

/// Provider for fee heads configured in Cls_Param_Fee for the selected class.
/// Watches [dbDataVersionProvider] so edits made in Fee Structure & Bank Setup
/// reflect here immediately.
final voucherClassTariffsProvider =
    FutureProvider.family<List<FeeHeadSummary>, int?>((ref, classId) async {
      ref.watch(dbDataVersionProvider);
      if (classId == null) return [];
      final filters = ref.watch(voucherGenFiltersProvider);
      final db = await DatabaseService.instance.database;

      final rows = await db.rawQuery(
        '''
    SELECT cpf.FeeParamID, cpf.Fee, fp.ParamDesciption
    FROM Cls_Param_Fee cpf
    LEFT JOIN FeeParameters fp ON cpf.FeeParamID = fp.FeeParamID
    WHERE cpf.ClassID = ? AND cpf.FeeYr = ?
    ORDER BY cpf.FeeParamID ASC
  ''',
        [classId, filters.sessionYr],
      );

      final deduped = dedupeTariffsByFeeParamId(
        rows.map((r) => Map<String, dynamic>.from(r)),
      );
      return deduped.map((r) {
        return FeeHeadSummary(
          feeParamId: r['FeeParamID'] as int,
          description: FeeHeadDisplay.of(r['ParamDesciption'] as String?),
          fee: (r['Fee'] as num?)?.toDouble() ?? 0.0,
        );
      }).toList();
    });

/// Queries how many active students (no authoritative `SchLeaving` row) lack
/// a `Present = 1` enrollment in [sessionYr].
Future<int> queryUnenrolledActiveStudentsCount(
  DatabaseExecutor db,
  String sessionYr,
) async {
  final trimmed = sessionYr.trim();
  if (trimmed.isEmpty) return 0;
  final leavingPred = StudentStatusResolver.sqlAuthoritativeLeavingPredicate(
    stuRegIdExpr: 'sr.Stu_RegID',
  );
  final rows = await db.rawQuery(
    '''
    SELECT COUNT(DISTINCT sr.Stu_RegID) AS cnt
    FROM Stu_Reg sr
    WHERE NOT ($leavingPred)
      AND NOT EXISTS (
        SELECT 1 FROM Student_Class sc
        WHERE sc.Stu_RegID = sr.Stu_RegID
          AND sc.SessionYr = ?
          AND COALESCE(sc.Present, 1) = 1
      )
    ''',
    [trimmed],
  );
  return (rows.first['cnt'] as num?)?.toInt() ?? 0;
}

/// Per-container cache populated when [voucherGenPreviewProvider] executes
/// against SQLite, avoiding extra parallel DB queries during mocked UI tests
/// that override [voucherGenPreviewProvider].
final cachedUnenrolledBySessionProvider = Provider<Map<String, int>>(
  (ref) => <String, int>{},
);

/// Counts active students who are NOT yet enrolled (`Present = 1`) in the
/// active voucher session year and have no authoritative `SchLeaving` record.
final unenrolledActiveStudentsCountProvider = FutureProvider<int>((ref) async {
  final filters = ref.watch(voucherGenFiltersProvider);
  ref.watch(dbDataVersionProvider);
  final sessionYr = filters.sessionYr.trim();
  if (sessionYr.isEmpty) return 0;
  if (Platform.environment.containsKey('FLUTTER_TEST') &&
      !DatabaseService.instance.isOpen) {
    return 0;
  }
  final db = await DatabaseService.instance.database;
  return queryUnenrolledActiveStudentsCount(db, sessionYr);
});

/// Provider that fetches active students enrolled in the currently filtered cohort.
final voucherCohortStudentsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
      final filters = ref.watch(voucherGenFiltersProvider);
      final db = await DatabaseService.instance.database;

      final whereClauses = <String>[
        'sc.Present = 1',
        'sc.SessionYr = ?',
        StudentStatusResolver.sqlActiveSessionEligibilityPredicate(
          stuRegIdExpr: 'sc.Stu_RegID',
          sessionYrExpr: 'sc.SessionYr',
        ),
      ];
      final whereArgs = <dynamic>[filters.sessionYr];

      if (filters.classId != null) {
        whereClauses.add('sc.ClassID = ?');
        whereArgs.add(filters.classId);
      }

      if (filters.classSecId != null) {
        whereClauses.add('sc.ClassSecID = ?');
        whereArgs.add(filters.classSecId);
      }

      return db.rawQuery('''
    SELECT sc.Stu_RegID, sc.ClassRollNo, sr.NameFirst, sr.NameMiddle, sr.NameLast, sr.F_Name
    FROM Student_Class sc
    JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
    WHERE ${whereClauses.join(' AND ')}
    ORDER BY sc.ClassID ASC, sc.ClassRollNo ASC, sc.Stu_RegID ASC
  ''', whereArgs);
    });

/// Provider that calculates in-memory preview rows for the cohort.
final voucherGenPreviewProvider = FutureProvider<List<VoucherPreviewRow>>((
  ref,
) async {
  final filters = ref.watch(voucherGenFiltersProvider);
  ref.watch(dbDataVersionProvider);
  final db = await DatabaseService.instance.database;

  final sessionKey = filters.sessionYr.trim();
  if (sessionKey.isNotEmpty) {
    ref.read(cachedUnenrolledBySessionProvider)[sessionKey] =
        await queryUnenrolledActiveStudentsCount(db, sessionKey);
  }

  // 1. Candidate selection: active students for the session — the shared
  // active-session eligibility predicate keeps re-admitted students in while
  // excluding genuinely departed alumni.
  // Shot 6d: VGen no longer gates voucher eligibility.
  final whereClauses = <String>[
    'COALESCE(sc.Present, 1) = 1',
    'sc.SessionYr = ?',
    StudentStatusResolver.sqlActiveSessionEligibilityPredicate(
      stuRegIdExpr: 'sc.Stu_RegID',
      sessionYrExpr: 'sc.SessionYr',
    ),
  ];
  final whereArgs = <dynamic>[filters.sessionYr];

  if (filters.classId != null) {
    whereClauses.add('sc.ClassID = ?');
    whereArgs.add(filters.classId);
  }

  if (filters.classSecId != null) {
    whereClauses.add('sc.ClassSecID = ?');
    whereArgs.add(filters.classSecId);
  }

  if (filters.mode == 'single') {
    if (filters.selectedStuRegId == null) {
      return const <VoucherPreviewRow>[];
    }
    whereClauses.add('sc.Stu_RegID = ?');
    whereArgs.add(filters.selectedStuRegId);
  }

  final candidates = await db.rawQuery('''
    SELECT sc.Stu_RegID, sr.NameFirst, sr.NameMiddle, sr.NameLast, sc.ClassID, sc.ClassSecID,
           sr.FullDiscount,
           COALESCE(sr.Discount, 0) AS BaseDiscount,
           COALESCE(sr.VMDiscount, 0) AS VMDiscount
    FROM Student_Class sc
    JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
    WHERE ${whereClauses.join(' AND ')}
    ORDER BY sc.Stu_RegID ASC
  ''', whereArgs);

  if (candidates.isEmpty) return [];

  final yyMm = billingMonthToYyMm(filters.billingMonth);
  final previewRows = <VoucherPreviewRow>[];

  // Cache tariffs by classId for performance
  final tariffCache = <int, List<Map<String, dynamic>>>{};

  for (final student in candidates) {
    final stuRegId = student['Stu_RegID'] as int;
    final classId = student['ClassID'] as int;
    final fullDiscount = (student['FullDiscount'] as int? ?? 0) == 1;
    final stuDiscount = ((student['BaseDiscount'] as num?)?.toDouble() ?? 0.0)
        .round();
    final vmDiscount = ((student['VMDiscount'] as num?)?.toDouble() ?? 0.0)
        .round();

    final studentName = formatStudentFullName(
      student['NameFirst'] as String?,
      student['NameMiddle'] as String?,
      student['NameLast'] as String?,
    );

    final voucherId = '$yyMm-$stuRegId';

    // 2. Load tariffs for class
    List<Map<String, dynamic>> tariffs;
    if (tariffCache.containsKey(classId)) {
      tariffs = tariffCache[classId]!;
    } else {
      tariffs = await db.rawQuery(
        '''
        SELECT FeeParamID, Fee FROM Cls_Param_Fee
        WHERE ClassID = ? AND FeeYr = ?
      ''',
        [classId, filters.sessionYr],
      );
      tariffCache[classId] = tariffs;
    }

    final rawActiveTariffs = dedupeTariffsByFeeParamId(
      tariffs.where(
        (t) => !filters.excludedFeeParamIds.contains(t['FeeParamID'] as int),
      ),
    );
    final activeTariffs = applySingleModeDefaultTariffs(
      rawActiveTariffs,
      allClassTariffs: tariffs,
      filters: filters,
    );

    final subtotal = activeTariffs.fold<int>(
      0,
      (sum, t) => sum + ((t['Fee'] as num?)?.toInt() ?? 0),
    );

    // 3. Compute non-compounding arrears if includeArrears is true
    int arrears = 0;
    if (filters.includeArrears) {
      arrears = await computeNonCompoundingArrears(
        db,
        stuRegId: stuRegId,
        beforeYyMm: _yyMmPrefix(filters.billingMonth),
      );
    }

    // 4. Single-source Discount Rule (override replaces VMDiscount/Discount/FullDiscount)
    final tuitionTariff = activeTariffs.firstWhere(
      (t) => (t['FeeParamID'] as int) == 2,
      orElse: () => {'Fee': 0},
    );
    final tuitionAmount = (tuitionTariff['Fee'] as num?)?.toInt() ?? 0;
    // Phase L-8: Target Payable mode derives the concession from the agreed
    // total the parent will pay (gross = subtotal + included arrears).
    final gross = subtotal + arrears;
    final effectiveOverride = effectiveVoucherDiscountOverride(filters, gross);
    final discount = resolveVoucherDiscount(
      discountOverride: effectiveOverride,
      fullDiscount: fullDiscount,
      tuitionAmount: tuitionAmount,
      stuDiscount: stuDiscount,
      vmDiscount: vmDiscount,
      maxDiscountable: effectiveOverride != null ? gross : subtotal,
    );
    VoucherPreviewStatus status;
    if (fullDiscount && effectiveOverride == null) {
      status = VoucherPreviewStatus.fullWaiver;
    } else if (arrears > 0) {
      status = VoucherPreviewStatus.arrearsRollover;
    } else {
      status = VoucherPreviewStatus.ready;
    }

    final netPayable = subtotal + arrears - discount;

    // 5. Duplicate Check & Persisted Values
    final existing = await findExistingVoucherForMonth(
      db,
      stuRegId: stuRegId,
      billingMonth: filters.billingMonth,
      sessionYr: filters.sessionYr,
    );

    int rowSubtotal = subtotal;
    int rowDiscount = discount;
    int rowNetPayable = netPayable;
    int advanceDeducted = 0;
    String? skipReason;
    var resolvedVoucherId = voucherId;

    if (existing != null) {
      status = VoucherPreviewStatus.alreadyGenerated;
      skipReason = 'Already generated';
      resolvedVoucherId = (existing['VoucherMasID'] as String?) ?? voucherId;
      final persistedSubTotal =
          (existing['SubTotal'] as num?)?.toInt() ?? subtotal;
      final persistedDiscount =
          (existing['Discount'] as num?)?.toInt() ?? discount;
      rowSubtotal = persistedSubTotal;
      rowDiscount = persistedDiscount;
      rowNetPayable = persistedSubTotal - persistedDiscount;
      final tiedAdvRows = await db.rawQuery(
        'SELECT COALESCE(SUM(-AdvAmount), 0) AS adv FROM StuAdv '
        'WHERE VoucherMasID = ? AND AdvAmount < 0',
        [resolvedVoucherId],
      );
      advanceDeducted = (tiedAdvRows.first['adv'] as num?)?.toInt() ?? 0;
    } else {
      final advRows = await db.rawQuery(
        'SELECT COALESCE(SUM(AdvAmount), 0) AS bal FROM StuAdv WHERE StuRegID = ?',
        [stuRegId],
      );
      final availableAdv = math.max(
        0,
        (advRows.first['bal'] as num?)?.toInt() ?? 0,
      );
      advanceDeducted = math.min(availableAdv, math.max(0, rowNetPayable));
    }

    previewRows.add(
      VoucherPreviewRow(
        stuRegId: stuRegId,
        studentName: studentName,
        subtotal: rowSubtotal,
        arrears: arrears,
        discount: rowDiscount,
        netPayable: rowNetPayable,
        advanceDeducted: advanceDeducted,
        status: status,
        skipReason: skipReason,
        voucherId: resolvedVoucherId,
      ),
    );
  }

  return previewRows;
});

/// Batch execution state.
class VoucherGenState {
  final bool isGenerating;
  final int generatedCount;
  final int skippedCount;
  final int totalToGenerate;
  final String? currentProgressText;
  final String? error;
  final BatchGenerationSummary? completionSummary;

  const VoucherGenState({
    this.isGenerating = false,
    this.generatedCount = 0,
    this.skippedCount = 0,
    this.totalToGenerate = 0,
    this.currentProgressText,
    this.error,
    this.completionSummary,
  });

  VoucherGenState copyWith({
    bool? isGenerating,
    int? generatedCount,
    int? skippedCount,
    int? totalToGenerate,
    String? currentProgressText,
    String? error,
    bool clearError = false,
    BatchGenerationSummary? completionSummary,
    bool clearSummary = false,
  }) {
    return VoucherGenState(
      isGenerating: isGenerating ?? this.isGenerating,
      generatedCount: generatedCount ?? this.generatedCount,
      skippedCount: skippedCount ?? this.skippedCount,
      totalToGenerate: totalToGenerate ?? this.totalToGenerate,
      currentProgressText: currentProgressText ?? this.currentProgressText,
      error: clearError ? null : (error ?? this.error),
      completionSummary: clearSummary
          ? null
          : (completionSummary ?? this.completionSummary),
    );
  }
}

/// Notifier executing batch generation and batch maintenance routines.
class VoucherGenExecutionNotifier extends StateNotifier<VoucherGenState> {
  final Ref ref;
  bool _cancelRequested = false;

  VoucherGenExecutionNotifier(this.ref) : super(const VoucherGenState());

  void clearSummary() {
    state = state.copyWith(clearSummary: true, clearError: true);
  }

  /// Refuses generation until the active session has been resolved, so the
  /// first tap after cold start can never write vouchers into the hardcoded
  /// '2017-2018' fallback.
  bool _ensureSessionResolved() {
    if (ref.read(voucherGenFiltersProvider).isSessionResolved) return true;
    state = state.copyWith(
      error: 'Academic session is still loading. Please try again.',
    );
    return false;
  }

  /// Signals cooperative cancellation of an in-progress batch generation.
  void cancelGeneration() {
    _cancelRequested = true;
  }

  /// Executes batch cohort voucher generation.
  ///
  /// G-10 Shot 11a-1: the pipeline is wrapped in try/catch/finally so that
  /// `isGenerating` is guaranteed to reset. Previously, any exception raised
  /// inside the per-row sqflite transaction (Android-specific failures that
  /// do not occur on desktop FFI, where the lock model differs) escaped this
  /// method and left the UI spinning on "Generating..." forever.
  Future<BatchGenerationSummary?> generateVouchers({
    bool overwriteExisting = false,
  }) async {
    if (!_ensureSessionResolved()) return null;
    final previewRows = ref.read(voucherGenPreviewProvider).valueOrNull;
    if (previewRows == null || previewRows.isEmpty) {
      state = state.copyWith(error: 'No eligible students for this cohort');
      return null;
    }

    try {
      return await _generateVouchersBatch(overwriteExisting: overwriteExisting);
    } catch (e, st) {
      debugPrint('generateVouchers error: $e\n$st');
      state = state.copyWith(error: 'Voucher generation failed: $e');
      return null;
    } finally {
      // Guarantee the "Generating..." state exits even on failure.
      if (state.isGenerating) {
        state = state.copyWith(isGenerating: false);
      }
    }
  }

  /// Generation pipeline proper. Every SQL call inside the per-row
  /// `db.transaction` block MUST go through `txn` — using the outer `db`
  /// handle while a transaction is open deadlocks sqflite on Android
  /// (the operation queues behind the transaction that is waiting on it).
  Future<BatchGenerationSummary?> _generateVouchersBatch({
    bool overwriteExisting = false,
  }) async {
    final filters = ref.read(voucherGenFiltersProvider);
    final previewRows = ref.read(voucherGenPreviewProvider).valueOrNull;
    if (previewRows == null || previewRows.isEmpty) {
      return null;
    }

    final db = await DatabaseService.instance.database;

    // Filter validation (in single mode, allow generation if Annually Charges
    // canonical default head 16 or another selected head provides billing).
    if (filters.classId != null && filters.mode != 'single') {
      final tariffs = await db.rawQuery(
        'SELECT FeeParamID FROM Cls_Param_Fee WHERE ClassID = ? AND FeeYr = ?',
        [filters.classId, filters.sessionYr],
      );
      if (tariffs.isEmpty) {
        state = state.copyWith(
          error: 'No Fee defined for Class ID Code ${filters.classId}',
        );
        return null;
      }
    }

    final totalCount = previewRows.length;
    state = state.copyWith(
      isGenerating: true,
      generatedCount: 0,
      skippedCount: 0,
      totalToGenerate: totalCount,
      clearError: true,
      clearSummary: true,
    );

    int generated = 0;
    int skipped = 0;
    int totalBilled = 0;
    int arrearsRolled = 0;
    int concessions = 0;
    final skippedReasons = <String>[];
    _cancelRequested = false;

    final vDateStr = DateFormat('yyyy-MM-dd').format(filters.issueDate);
    final dueDateStr = DateFormat('yyyy-MM-dd').format(filters.dueDate);

    for (int i = 0; i < previewRows.length; i++) {
      if (_cancelRequested) {
        _cancelRequested = false;
        skippedReasons.add(
          'Batch cancelled by user after $generated vouchers.',
        );
        break;
      }
      final row = previewRows[i];

      state = state.copyWith(
        currentProgressText:
            'Generating voucher ${i + 1} of $totalCount (${row.studentName})...',
      );

      // Check if already generated. With [overwriteExisting] the row is
      // regenerated as long as the existing voucher is still UNPAID — paid
      // vouchers are never touched.
      String? existingPaidFlag;
      if (row.status == VoucherPreviewStatus.alreadyGenerated &&
          !overwriteExisting) {
        skipped++;
        skippedReasons.add(
          'Duplicate voucher record skipped: ${row.studentName} (${row.voucherId}).',
        );
        state = state.copyWith(skippedCount: skipped);
        continue;
      }

      // Double check in DB to avoid race conditions. Detection uses the same
      // (student, yyMM prefix, session) tuple as the preview, so a voucher
      // written with a legacy/differing id is still treated as a duplicate.
      final existing = await findExistingVoucherForMonth(
        db,
        stuRegId: row.stuRegId,
        billingMonth: filters.billingMonth,
        sessionYr: filters.sessionYr,
      );
      final resolvedVoucherId =
          (existing?['VoucherMasID'] as String?) ?? row.voucherId;
      if (existing != null) {
        existingPaidFlag = (existing['IsPaid'] as String?) ?? 'N';
        final existingPaidAmt = (existing['PaidAmt'] as num?) ?? 0;
        final existingCashPaid = (existing['CashPaid'] as num?) ?? 0;
        final existingAdvPaid = (existing['AdvPaid'] as num?) ?? 0;
        final isLocked = isVoucherModificationLocked(
          isPaid: existingPaidFlag,
          paidAmt: existingPaidAmt,
          cashPaid: existingCashPaid,
          advPaid: existingAdvPaid,
        );
        if (!overwriteExisting || isLocked) {
          skipped++;
          skippedReasons.add(
            isLocked && overwriteExisting
                ? 'Locked paid/partial voucher skipped: ${row.studentName} ($resolvedVoucherId).'
                : 'Duplicate voucher record skipped: ${row.studentName} ($resolvedVoucherId).',
          );
          state = state.copyWith(skippedCount: skipped);
          continue;
        }
      }

      // Query student ClassID
      final classRows = await db.rawQuery(
        'SELECT ClassID FROM Student_Class WHERE Stu_RegID = ? AND SessionYr = ? LIMIT 1',
        [row.stuRegId, filters.sessionYr],
      );
      final studentClassId = classRows.isNotEmpty
          ? (classRows.first['ClassID'] as int)
          : (filters.classId ?? 13);

      // Load tariffs for this student's class
      final tariffs = await db.rawQuery(
        'SELECT FeeParamID, Fee FROM Cls_Param_Fee WHERE ClassID = ? AND FeeYr = ?',
        [studentClassId, filters.sessionYr],
      );

      final rawActiveTariffs = dedupeTariffsByFeeParamId(
        tariffs.where(
          (t) => !filters.excludedFeeParamIds.contains(t['FeeParamID'] as int),
        ),
      );
      final activeTariffs = applySingleModeDefaultTariffs(
        rawActiveTariffs,
        allClassTariffs: tariffs,
        filters: filters,
      );

      final isFullWaiver = (row.status == VoucherPreviewStatus.fullWaiver);

      var effectiveRowArrears = row.arrears;
      var effectiveRowNetBilled = row.netPayable;

      await db.transaction((txn) async {
        try {
          final billingMonthPrefix = _yyMmPrefix(filters.billingMonth);

          // Phase L-8: preserve existing remarks across Update mode — the
          // unpaid row is deleted and re-inserted below, so snapshot its
          // Remarks first and restore them on the fresh row.
          var priorRemarks = '';
          if (overwriteExisting && existingPaidFlag != null) {
            final oldRemarkRows = await txn.rawQuery(
              'SELECT Remarks FROM VoucharMas WHERE VoucherMasID = ? LIMIT 1',
              [resolvedVoucherId],
            );
            if (oldRemarkRows.isNotEmpty) {
              priorRemarks = (oldRemarkRows.first['Remarks'] as String?) ?? '';
            }
          }

          // 0. Overwrite/Update mode: reverse tied StuAdv and delete the
          //    existing UNPAID voucher (`IsPaid = 'N'`) before re-inserting.
          if (overwriteExisting && existingPaidFlag != null) {
            await txn.rawDelete(
              'DELETE FROM StuAdv WHERE VoucherMasID = ? AND AdvAmount < 0',
              [resolvedVoucherId],
            );
            await txn.rawDelete(
              'DELETE FROM VoucharDet WHERE VoucharMasID = ?',
              [resolvedVoucherId],
            );
            await txn.rawDelete(
              "DELETE FROM VoucharMas WHERE VoucherMasID = ? AND COALESCE(IsPaid, 'N') = 'N'",
              [resolvedVoucherId],
            );
          }

          // Recompute prior non-compounding arrears atomically inside txn.
          // Phase L-10: the manual override (Single Student mode only) REPLACES
          // the auto value — never sums with it — and is clamped >= 0.
          effectiveRowArrears = filters.includeArrears
              ? (filters.manualArrearsOverride ??
                    await computeNonCompoundingArrears(
                      txn,
                      stuRegId: row.stuRegId,
                      beforeYyMm: billingMonthPrefix,
                    ))
              : 0;

          // 1. Arrears rollover: mark prior unpaid as 'O' (strictly prior billing months)
          if (filters.includeArrears && effectiveRowArrears > 0) {
            await txn.rawUpdate(
              "UPDATE VoucharMas SET IsPaid = 'O' "
              "WHERE Student_Class_StuRegID = ? AND IsPaid = 'N' AND SUBSTR(VoucherMasID, 1, 4) < ?",
              [row.stuRegId, billingMonthPrefix],
            );
          }

          // 2. Insert VoucharMas with placeholder SubTotal: 0
          await txn.insert('VoucharMas', {
            'VoucherMasID': resolvedVoucherId,
            'VDate': vDateStr,
            'Student_Class_StuRegID': row.stuRegId,
            'SubTotal': 0,
            'ForMonth': normalizeBillingMonthForStorage(filters.billingMonth),
            'ClassID': studentClassId,
            'Remarks': priorRemarks.isEmpty ? null : priorRemarks,
            'Discount': 0,
            'DueDate': dueDateStr,
            'IsPaid': 'N',
            'SessionYr': filters.sessionYr,
          });

          // 3. Insert VoucharDet for active class tariffs — Phase L-10
          //    idempotency: the prior voucher's VoucharDet rows were deleted
          //    above in the same transaction (Update mode), and a first-wins
          //    dedupe per feeParameterID guards against duplicate tariff rows
          //    ever reaching the table again (Windows double-Tuition bug).
          final insertedDetParamIds = <int>{};
          for (final t in activeTariffs) {
            final feeParamId = t['FeeParamID'] as int;
            final fee = (t['Fee'] as num?)?.toDouble() ?? 0.0;
            final isTuition = (feeParamId == 2);
            final detDiscount = (isFullWaiver && isTuition) ? fee : 0.0;
            if (!insertedDetParamIds.add(feeParamId)) continue;

            final detIdRows = await txn.rawQuery(
              'SELECT COALESCE(MAX(VoucharDetID), 0) + 1 AS nextId FROM VoucharDet',
            );
            final nextDetId = (detIdRows.first['nextId'] as num).toInt();

            await txn.insert('VoucharDet', {
              'VoucharDetID': nextDetId,
              'VoucharMasID': resolvedVoucherId,
              'feeParameterID': feeParamId,
              'Amount': fee,
              'Discount': detDiscount,
            });
          }

          // 4. If includeArrears and arrears > 0: inject FeeParamID = 4 ("Arears")
          if (filters.includeArrears && effectiveRowArrears > 0) {
            final detIdRows = await txn.rawQuery(
              'SELECT COALESCE(MAX(VoucharDetID), 0) + 1 AS nextId FROM VoucharDet',
            );
            final nextDetId = (detIdRows.first['nextId'] as num).toInt();

            await txn.insert('VoucharDet', {
              'VoucharDetID': nextDetId,
              'VoucharMasID': resolvedVoucherId,
              'feeParameterID': 4, // Head 4: "Arears"
              'Amount': effectiveRowArrears.toDouble(),
              'Discount': 0.0,
            });
          }

          // 5. Final Discount / Adjustment persistence (single-source):
          //    Compute authoritative discount from override or student record,
          //    allocate greedily across VoucharDet (Tuition head 2 first, then
          //    remaining heads up to each row's Amount), and set
          //    VoucharMas.Discount = SUM(VoucharDet.Discount).
          final stuDiscountRows = await txn.rawQuery(
            'SELECT COALESCE(FullDiscount, 0) AS FullDiscount, '
            'COALESCE(Discount, 0) AS BaseDiscount, '
            'COALESCE(VMDiscount, 0) AS VMDiscount '
            'FROM Stu_Reg WHERE Stu_RegID = ? LIMIT 1',
            [row.stuRegId],
          );
          final freshFullDiscount = stuDiscountRows.isNotEmpty
              ? ((stuDiscountRows.first['FullDiscount'] as num?)?.toInt() ??
                        0) ==
                    1
              : isFullWaiver;
          final freshStuDiscount = stuDiscountRows.isNotEmpty
              ? ((stuDiscountRows.first['BaseDiscount'] as num?)?.toDouble() ??
                        0.0)
                    .round()
              : 0;
          final freshVmDiscount = stuDiscountRows.isNotEmpty
              ? ((stuDiscountRows.first['VMDiscount'] as num?)?.toDouble() ??
                        0.0)
                    .round()
              : 0;

          final insertedDetRows = await txn.rawQuery(
            'SELECT VoucharDetID, feeParameterID, Amount '
            'FROM VoucharDet WHERE VoucharMasID = ? '
            'ORDER BY CASE WHEN feeParameterID = 2 THEN 0 ELSE 1 END ASC, '
            'feeParameterID ASC, VoucharDetID ASC',
            [resolvedVoucherId],
          );
          var detGrossTotal = 0;
          var detTuitionTotal = 0;
          for (final d in insertedDetRows) {
            final amt = ((d['Amount'] as num?)?.toDouble() ?? 0.0).round();
            detGrossTotal += amt;
            if ((d['feeParameterID'] as num?)?.toInt() == 2) {
              detTuitionTotal += amt;
            }
          }
          final detNonArrearsTotal = math.max(
            0,
            detGrossTotal - (filters.includeArrears ? effectiveRowArrears : 0),
          );
          // Phase L-8: Target Payable mode — derive the concession from the
          // agreed total against the persisted gross (tariffs + arrears row).
          final effectiveOverride = effectiveVoucherDiscountOverride(
            filters,
            detGrossTotal,
          );
          final resolvedFinalDiscount = resolveVoucherDiscount(
            discountOverride: effectiveOverride,
            fullDiscount: freshFullDiscount,
            tuitionAmount: detTuitionTotal,
            stuDiscount: freshStuDiscount,
            vmDiscount: freshVmDiscount,
            maxDiscountable: effectiveOverride != null
                ? detGrossTotal
                : detNonArrearsTotal,
          );

          var remainingDisc = resolvedFinalDiscount.toDouble();
          for (final d in insertedDetRows) {
            final amt = (d['Amount'] as num?)?.toDouble() ?? 0.0;
            final alloc = remainingDisc <= 0.0
                ? 0.0
                : math.min(amt, remainingDisc);
            remainingDisc -= alloc;
            await txn.rawUpdate(
              'UPDATE VoucharDet SET Discount = ? '
              'WHERE VoucharDetID = ? AND VoucharMasID = ?',
              [alloc, d['VoucharDetID'], resolvedVoucherId],
            );
          }

          await txn.rawUpdate(
            'UPDATE VoucharMas SET Discount = (SELECT COALESCE(SUM(Discount), 0) FROM VoucharDet WHERE VoucharMasID = ?) '
            'WHERE VoucherMasID = ?',
            [resolvedVoucherId, resolvedVoucherId],
          );

          // Phase L-8: Target Payable audit trail — append a concise
          // concession note to VoucharMas.Remarks (preserving any existing
          // remarks) whenever Target Payable mode applies a concession.
          if (effectiveOverride != null && resolvedFinalDiscount > 0) {
            final note =
                'Target payable Rs. ${filters.targetPayable} '
                '(concession Rs. $resolvedFinalDiscount)';
            await txn.rawUpdate(
              "UPDATE VoucharMas SET Remarks = "
              "CASE WHEN COALESCE(Remarks, '') = '' THEN ? "
              "ELSE Remarks || ' | ' || ? END "
              'WHERE VoucherMasID = ?',
              [note, note, resolvedVoucherId],
            );
          }

          // 6. Final reconcile UPDATE (single source of truth):
          await txn.rawUpdate(
            'UPDATE VoucharMas SET SubTotal = (SELECT COALESCE(SUM(Amount), 0) FROM VoucharDet WHERE VoucharMasID = ?) '
            'WHERE VoucherMasID = ?',
            [resolvedVoucherId, resolvedVoucherId],
          );

          // 7. Reserve available student Advance (StuAdv) atomically up to net
          //    payable, linked to VoucherMasID (creates NO FeeTransaction cash
          //    row), then reconcile PaidAmt/IsPaid via LedgerReconciler.
          final vmTotals = await txn.rawQuery(
            'SELECT SubTotal, COALESCE(Discount, 0) AS Discount FROM VoucharMas '
            'WHERE VoucherMasID = ? LIMIT 1',
            [resolvedVoucherId],
          );
          final vmSubTotal = vmTotals.isEmpty
              ? 0
              : (vmTotals.first['SubTotal'] as num?)?.toInt() ?? 0;
          final vmDiscount = vmTotals.isEmpty
              ? 0
              : (vmTotals.first['Discount'] as num?)?.toInt() ?? 0;
          final voucherNetPayable = math.max(0, vmSubTotal - vmDiscount);

          if (voucherNetPayable > 0) {
            final advRows = await txn.rawQuery(
              'SELECT COALESCE(SUM(AdvAmount), 0) AS bal FROM StuAdv '
              'WHERE StuRegID = ?',
              [row.stuRegId],
            );
            final availableAdvance = math.max(
              0,
              (advRows.first['bal'] as num?)?.toInt() ?? 0,
            );
            final advanceApplied = math.min(
              availableAdvance,
              voucherNetPayable,
            );
            if (advanceApplied > 0) {
              final nextAdvId = await NodeIdAllocator.allocateInTransaction(
                txn,
                tableName: 'StuAdv',
                pkColumn: 'StuAdvID',
              );
              await txn.insert('StuAdv', {
                'StuAdvID': nextAdvId,
                'StuRegID': row.stuRegId,
                'AdvAmount': -advanceApplied,
                'MOP': 'Advance Deduction',
                'Date': vDateStr,
                'DepositedBy': 'System',
                'Detail': 'Advance reservation for voucher $resolvedVoucherId',
                'VoucherMasID': resolvedVoucherId,
              });
            }
          }

          effectiveRowNetBilled = voucherNetPayable;
          await LedgerReconciler.reconcileVoucher(txn, resolvedVoucherId);
        } catch (e) {
          // ignore: avoid_print
          print(
            'Voucher generation transaction failed for $resolvedVoucherId: $e',
          );
          rethrow;
        }
      });

      generated++;
      totalBilled += effectiveRowNetBilled;
      arrearsRolled += effectiveRowArrears;
      concessions += row.discount;

      state = state.copyWith(generatedCount: generated);

      // Yield briefly to ensure smooth UI updates
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }

    final summary = BatchGenerationSummary(
      generatedCount: generated,
      skippedCount: skipped,
      totalBilled: totalBilled,
      arrearsRolledOver: arrearsRolled,
      concessionsApplied: concessions,
      skippedReasons: skippedReasons,
    );

    state = state.copyWith(
      isGenerating: false,
      currentProgressText: null,
      completionSummary: summary,
    );

    // Invalidate preview + every screen/provider derived from voucher writes
    // so the new rows are visible immediately (profile ledger, dashboard,
    // fee ledger/collection KPIs, shell counts).
    _invalidateVoucherGenerationDependents();

    return summary;
  }

  /// Delete every voucher (master + details) for the given students in one
  /// billing month/session. Runs in one transaction, bumps
  /// [dbDataVersionProvider] and invalidates the preview providers.
  Future<int> deleteVouchersByStudentIds({
    required Set<int> stuRegIds,
    required String forMonth,
    required String sessionYr,
  }) async {
    if (stuRegIds.isEmpty) return 0;
    final db = await DatabaseService.instance.database;
    final yyMm = billingMonthToYyMm(forMonth);
    final ids = stuRegIds.toList();
    final idPlaceholders = List.filled(ids.length, '?').join(',');
    int deleted = 0;
    await db.transaction((txn) async {
      final masRows = await txn.rawQuery(
        'SELECT VoucherMasID FROM VoucharMas '
        'WHERE Student_Class_StuRegID IN ($idPlaceholders) '
        'AND SUBSTR(VoucherMasID, 1, 4) = ? AND SessionYr = ?',
        [...ids, yyMm, sessionYr],
      );
      final voucherIds = masRows
          .map((r) => r['VoucherMasID'] as String)
          .toList(growable: false);
      if (voucherIds.isEmpty) return;
      deleted = await _deleteVoucherRows(txn, voucherIds);
    });
    if (deleted > 0) {
      invalidateEnrollmentAndVoucherDependents(ref);
      _invalidateVoucherGenerationDependents();
    }
    return deleted;
  }

  /// Delete vouchers (master + details) by their VoucharMasIDs. Runs in one
  /// transaction, restores orphaned `'O'` rollovers, bumps [dbDataVersionProvider]
  /// and invalidates dependents.
  Future<int> deleteVouchersByIds(Set<String> voucherMasIds) async {
    if (voucherMasIds.isEmpty) return 0;
    final db = await DatabaseService.instance.database;
    final ids = voucherMasIds.toList(growable: false);
    int deleted = 0;
    await db.transaction((txn) async {
      deleted = await _deleteVoucherRows(txn, ids);
    });
    if (deleted > 0) {
      invalidateEnrollmentAndVoucherDependents(ref);
      _invalidateVoucherGenerationDependents();
    }
    return deleted;
  }

  /// Shared delete helper: removes ONLY unlocked unpaid vouchers (where
  /// [isVoucherModificationLocked] is `false`) along with their tied `StuAdv`
  /// and `VoucharDet` rows inside an open transaction, then restores any
  /// prior `IsPaid = 'O'` vouchers back to `'N'` whose rolled-over balance was
  /// held solely by the deleted voucher(s). Returns the deleted master row count.
  Future<int> _deleteVoucherRows(dynamic txn, List<String> voucherIds) async {
    if (voucherIds.isEmpty) return 0;
    final placeholders = List.filled(voucherIds.length, '?').join(',');
    final candidates = await txn.rawQuery('''
      SELECT vm.VoucherMasID,
             vm.Student_Class_StuRegID,
             COALESCE(vm.IsPaid, 'N') AS IsPaid,
             COALESCE(vm.PaidAmt, 0) AS PaidAmt,
             COALESCE((
               SELECT SUM(ft.PaidAmount) FROM FeeTransaction ft
               WHERE ft.VoucharNo = vm.VoucherMasID
             ), 0) AS CashPaid,
             COALESCE((
               SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
               WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
             ), 0) AS AdvPaid
      FROM VoucharMas vm
      WHERE vm.VoucherMasID IN ($placeholders)
      ''', voucherIds) as List<Map<String, Object?>>;

    final deletableIds = <String>[];
    final affectedStuRegIds = <int>{};
    for (final r in candidates) {
      if (!isVoucherModificationLocked(
        isPaid: (r['IsPaid'] as String?) ?? 'N',
        paidAmt: (r['PaidAmt'] as num?) ?? 0,
        cashPaid: (r['CashPaid'] as num?) ?? 0,
        advPaid: (r['AdvPaid'] as num?) ?? 0,
      )) {
        deletableIds.add(r['VoucherMasID'] as String);
        final stuId = (r['Student_Class_StuRegID'] as num?)?.toInt();
        if (stuId != null) affectedStuRegIds.add(stuId);
      }
    }
    if (deletableIds.isEmpty) return 0;

    final delPlaceholders = List.filled(deletableIds.length, '?').join(',');
    await txn.rawDelete(
      'DELETE FROM StuAdv WHERE VoucherMasID IN ($delPlaceholders) AND AdvAmount < 0',
      deletableIds,
    );
    await txn.rawDelete(
      'DELETE FROM VoucharDet WHERE VoucharMasID IN ($delPlaceholders)',
      deletableIds,
    );
    final deletedCount = await txn.rawDelete(
      'DELETE FROM VoucharMas WHERE VoucherMasID IN ($delPlaceholders)',
      deletableIds,
    ) as int;
    if (deletedCount > 0 && affectedStuRegIds.isNotEmpty) {
      await restoreOrphanedRolledOverVouchers(txn, affectedStuRegIds);
    }
    return deletedCount;
  }

  /// Apply late fine to cohort vouchers (cmdSetFine VA 0x005f2400).
  Future<int> applyLateFineToCohort({
    required String billingMonth,
    required int feeParamId,
    required int fineAmount,
  }) async {
    final db = await DatabaseService.instance.database;
    // Find unpaid vouchers for the billing month
    final vouchers = await db.rawQuery(
      "SELECT VoucherMasID FROM VoucharMas WHERE ForMonth = ? AND IsPaid = 'N'",
      [billingMonth],
    );
    if (vouchers.isEmpty) return 0;

    int count = 0;
    await db.transaction((txn) async {
      for (final v in vouchers) {
        final id = v['VoucherMasID'] as String;
        // Delete existing late-fine line item, then insert new one
        await txn.rawDelete(
          'DELETE FROM VoucharDet WHERE VoucharMasID = ? AND feeParameterID = ?',
          [id, feeParamId],
        );
        final maxDetRows = await txn.rawQuery(
          'SELECT COALESCE(MAX(VoucharDetID), 0) + 1 AS nextId FROM VoucharDet',
        );
        final nextDetId = ((maxDetRows.first['nextId'] as num?)?.toInt()) ?? 1;
        await txn.insert('VoucharDet', {
          'VoucharDetID': nextDetId,
          'VoucharMasID': id,
          'feeParameterID': feeParamId,
          'Amount': fineAmount,
          'Discount': 0,
        });
        // Recompute SubTotal from detail rows
        await txn.rawUpdate(
          'UPDATE VoucharMas SET SubTotal = (SELECT SUM(Amount) FROM VoucharDet WHERE VoucharMasID = ?) WHERE VoucherMasID = ?',
          [id, id],
        );
        count++;
      }
    });
    return count;
  }

  /// Sync due date for cohort vouchers (cmdSetDueDteForAll VA 0x005eec00).
  Future<int> syncDueDateForCohort({
    required String billingMonth,
    required DateTime newDueDate,
  }) async {
    final db = await DatabaseService.instance.database;
    final formatted = DateFormat('yyyy-MM-dd').format(newDueDate);
    final count = await db.rawUpdate(
      "UPDATE VoucharMas SET DueDate = ? WHERE ForMonth = ? AND IsPaid = 'N'",
      [formatted, billingMonth],
    );
    return count;
  }

  /// Batch update due dates for the month (Section S17 VA 0x005eec00).
  Future<int> batchUpdateDueDate(DateTime newDueDate) async {
    final filters = ref.read(voucherGenFiltersProvider);
    return syncDueDateForCohort(
      billingMonth: filters.billingMonth,
      newDueDate: newDueDate,
    );
  }

  /// Batch late fee injection (Section S17 VA 0x005f2400).
  Future<int> batchApplyLateFine(int fineAmount) async {
    final filters = ref.read(voucherGenFiltersProvider);
    return applyLateFineToCohort(
      billingMonth: filters.billingMonth,
      feeParamId: 8,
      fineAmount: fineAmount,
    );
  }

  /// Regenerate unpaid cohort vouchers.
  Future<BatchGenerationSummary?> regenerateUnpaidCohortVouchers() async {
    final filters = ref.read(voucherGenFiltersProvider);
    if (filters.classId == null) {
      state = state.copyWith(error: 'No eligible students for this cohort');
      return null;
    }

    final db = await DatabaseService.instance.database;
    final sectionFilter = filters.classSecId;
    final billingMonthPrefix = _yyMmPrefix(filters.billingMonth);
    final isSingle =
        filters.mode == 'single' && filters.selectedStuRegId != null;
    final singleStudentFilter = isSingle ? filters.selectedStuRegId : null;

    // 1. Block if any paid or partially-paid voucher exists in cohort
    final paidCheck = await db.rawQuery(
      '''
      SELECT vm.VoucherMasID,
             COALESCE(vm.IsPaid, 'N') AS IsPaid,
             COALESCE(vm.PaidAmt, 0) AS PaidAmt,
             COALESCE((
               SELECT SUM(ft.PaidAmount) FROM FeeTransaction ft
               WHERE ft.VoucharNo = vm.VoucherMasID
             ), 0) AS CashPaid,
             COALESCE((
               SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
               WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
             ), 0) AS AdvPaid
      FROM VoucharMas vm
      WHERE vm.ClassID = ?
        AND SUBSTR(vm.VoucherMasID, 1, 4) = ?
        AND vm.SessionYr = ?
        AND (? IS NULL OR vm.Student_Class_StuRegID = ?)
        AND (? IS NULL OR vm.Student_Class_StuRegID IN (
          SELECT Stu_RegID FROM Student_Class
          WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
        ))
      ''',
      [
        filters.classId,
        billingMonthPrefix,
        filters.sessionYr,
        singleStudentFilter,
        singleStudentFilter,
        sectionFilter,
        filters.classId,
        sectionFilter ?? 0,
        filters.sessionYr,
      ],
    );
    final lockedCount = paidCheck.where((r) {
      return isVoucherModificationLocked(
        isPaid: (r['IsPaid'] as String?) ?? 'N',
        paidAmt: (r['PaidAmt'] as num?) ?? 0,
        cashPaid: (r['CashPaid'] as num?) ?? 0,
        advPaid: (r['AdvPaid'] as num?) ?? 0,
      );
    }).length;
    if (lockedCount > 0) {
      state = state.copyWith(
        error:
            'Cannot regenerate: $lockedCount paid voucher(s) exist in this cohort. Revoke payments first.',
      );
      return null;
    }

    // 2. Delete unpaid vouchers, revert orphaned 'O' rollovers, all in one transaction
    await db.transaction((txn) async {
      // Revert orphaned prior-month 'O' vouchers back to 'N' for students in this cohort
      await txn.rawUpdate(
        '''
        UPDATE VoucharMas
        SET IsPaid = 'N'
        WHERE IsPaid = 'O'
          AND SUBSTR(VoucherMasID, 1, 4) < ?
          AND (? IS NULL OR Student_Class_StuRegID = ?)
          AND Student_Class_StuRegID IN (
            SELECT Student_Class_StuRegID FROM VoucharMas
            WHERE ClassID = ? AND SUBSTR(VoucherMasID, 1, 4) = ? AND SessionYr = ?
              AND IsPaid IN ('N', 'O')
              AND (? IS NULL OR Student_Class_StuRegID = ?)
              AND (? IS NULL OR Student_Class_StuRegID IN (
                SELECT Stu_RegID FROM Student_Class
                WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
              ))
          )
        ''',
        [
          billingMonthPrefix,
          singleStudentFilter,
          singleStudentFilter,
          filters.classId,
          billingMonthPrefix,
          filters.sessionYr,
          singleStudentFilter,
          singleStudentFilter,
          sectionFilter,
          filters.classId,
          sectionFilter ?? 0,
          filters.sessionYr,
        ],
      );

      // Release any tied StuAdv reservations before deleting details/masters
      await txn.rawDelete(
        '''
        DELETE FROM StuAdv
        WHERE AdvAmount < 0
          AND VoucherMasID IN (
            SELECT VoucherMasID FROM VoucharMas
            WHERE ClassID = ? AND SUBSTR(VoucherMasID, 1, 4) = ? AND SessionYr = ?
              AND IsPaid IN ('N', 'O')
              AND (? IS NULL OR Student_Class_StuRegID = ?)
              AND (? IS NULL OR Student_Class_StuRegID IN (
                SELECT Stu_RegID FROM Student_Class
                WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
              ))
          )
        ''',
        [
          filters.classId,
          billingMonthPrefix,
          filters.sessionYr,
          singleStudentFilter,
          singleStudentFilter,
          sectionFilter,
          filters.classId,
          sectionFilter ?? 0,
          filters.sessionYr,
        ],
      );

      // Delete VoucharDet first (FK-safe)
      await txn.rawDelete(
        '''
        DELETE FROM VoucharDet
        WHERE VoucharMasID IN (
          SELECT VoucherMasID FROM VoucharMas
          WHERE ClassID = ? AND SUBSTR(VoucherMasID, 1, 4) = ? AND SessionYr = ?
            AND IsPaid IN ('N', 'O')
            AND (? IS NULL OR Student_Class_StuRegID = ?)
            AND (? IS NULL OR Student_Class_StuRegID IN (
              SELECT Stu_RegID FROM Student_Class
              WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
            ))
        )
        ''',
        [
          filters.classId,
          billingMonthPrefix,
          filters.sessionYr,
          singleStudentFilter,
          singleStudentFilter,
          sectionFilter,
          filters.classId,
          sectionFilter ?? 0,
          filters.sessionYr,
        ],
      );

      // Delete VoucharMas
      await txn.rawDelete(
        '''
        DELETE FROM VoucharMas
        WHERE ClassID = ? AND SUBSTR(VoucherMasID, 1, 4) = ? AND SessionYr = ?
          AND IsPaid IN ('N', 'O')
          AND (? IS NULL OR Student_Class_StuRegID = ?)
          AND (? IS NULL OR Student_Class_StuRegID IN (
            SELECT Stu_RegID FROM Student_Class
            WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
          ))
        ''',
        [
          filters.classId,
          billingMonthPrefix,
          filters.sessionYr,
          singleStudentFilter,
          singleStudentFilter,
          sectionFilter,
          filters.classId,
          sectionFilter ?? 0,
          filters.sessionYr,
        ],
      );
    });

    // 3. Invalidate and deterministically await fresh preview (NO Future.delayed)
    ref.invalidate(voucherGenPreviewProvider);
    try {
      await ref.read(voucherGenPreviewProvider.future);
    } catch (_) {
      // Preview rebuild may throw if no students; treat as empty cohort
    }

    // 4. Regenerate with current config through the SAME generation method
    return generateVouchers();
  }

  /// Recalculates embedded Arrears (`feeParameterID = 4`) on **fully unpaid**
  /// vouchers (`IsPaid = 'N' AND COALESCE(PaidAmt, 0) = 0`) for the active
  /// billing month/session/cohort.
  ///
  /// Paid (`IsPaid = 'Y'`) and partially paid (`PaidAmt > 0` or any
  /// `FeeTransaction`/`StuAdv` payment) vouchers are permanently locked and
  /// never modified. Runs atomically in one `db.transaction` and reconciles
  /// each updated voucher via [LedgerReconciler.reconcileVoucher].
  Future<({int updatedCount, int lockedCount})?>
  recalculateUnpaidCohortArrears() async {
    if (!_ensureSessionResolved()) return null;
    final filters = ref.read(voucherGenFiltersProvider);
    final db = await DatabaseService.instance.database;
    final billingMonthPrefix = _yyMmPrefix(filters.billingMonth);
    final isSingle =
        filters.mode == 'single' && filters.selectedStuRegId != null;
    final singleStudentFilter = isSingle ? filters.selectedStuRegId : null;
    final classFilter = filters.classId;
    final sectionFilter = (classFilter != null) ? filters.classSecId : null;

    var updatedCount = 0;
    var lockedCount = 0;

    await db.transaction((txn) async {
      final cohortRows = await txn.rawQuery(
        '''
        SELECT vm.VoucherMasID, vm.Student_Class_StuRegID, vm.IsPaid,
               COALESCE(vm.PaidAmt, 0) AS PaidAmt,
               (SELECT COALESCE(SUM(ft.PaidAmount), 0)
                  FROM FeeTransaction ft
                 WHERE ft.VoucharNo = vm.VoucherMasID) AS CashPaid,
               (SELECT COALESCE(SUM(-sa.AdvAmount), 0)
                  FROM StuAdv sa
                 WHERE sa.VoucherMasID = vm.VoucherMasID
                   AND sa.AdvAmount < 0) AS AdvPaid
        FROM VoucharMas vm
        WHERE SUBSTR(vm.VoucherMasID, 1, 4) = ?
          AND vm.SessionYr = ?
          AND (? IS NULL OR vm.ClassID = ?)
          AND (? IS NULL OR vm.Student_Class_StuRegID = ?)
          AND (? IS NULL OR vm.Student_Class_StuRegID IN (
            SELECT Stu_RegID FROM Student_Class
            WHERE ClassID = ? AND ClassSecID = ? AND SessionYr = ?
          ))
        ORDER BY vm.VoucherMasID ASC
        ''',
        [
          billingMonthPrefix,
          filters.sessionYr,
          classFilter,
          classFilter,
          singleStudentFilter,
          singleStudentFilter,
          sectionFilter,
          classFilter ?? 0,
          sectionFilter ?? 0,
          filters.sessionYr,
        ],
      );

      for (final row in cohortRows) {
        final voucherMasId = row['VoucherMasID'] as String;
        final stuRegId = (row['Student_Class_StuRegID'] as num).toInt();
        final isPaid = (row['IsPaid'] as String? ?? 'N').trim();
        final paidAmt = (row['PaidAmt'] as num?)?.toInt() ?? 0;
        final cashPaid = (row['CashPaid'] as num?)?.toInt() ?? 0;
        final advPaid = (row['AdvPaid'] as num?)?.toInt() ?? 0;

        // Accounting Lock: only fully unpaid (`IsPaid = 'N'` with zero paid
        // amount) vouchers may ever be updated.
        if (isPaid != 'N' || paidAmt > 0 || cashPaid > 0 || advPaid > 0) {
          lockedCount++;
          continue;
        }

        final arrears = filters.includeArrears
            ? await computeNonCompoundingArrears(
                txn,
                stuRegId: stuRegId,
                beforeYyMm: billingMonthPrefix,
              )
            : 0;

        if (filters.includeArrears && arrears > 0) {
          await txn.rawUpdate(
            "UPDATE VoucharMas SET IsPaid = 'O' "
            "WHERE Student_Class_StuRegID = ? AND IsPaid = 'N' AND SUBSTR(VoucherMasID, 1, 4) < ?",
            [stuRegId, billingMonthPrefix],
          );
        }

        await txn.rawDelete(
          'DELETE FROM VoucharDet WHERE VoucharMasID = ? AND feeParameterID IN (4, 6)',
          [voucherMasId],
        );

        if (arrears > 0) {
          final maxDetRows = await txn.rawQuery(
            'SELECT COALESCE(MAX(VoucharDetID), 0) + 1 AS nextId FROM VoucharDet',
          );
          final nextDetId =
              ((maxDetRows.first['nextId'] as num?)?.toInt()) ?? 1;
          await txn.insert('VoucharDet', {
            'VoucharDetID': nextDetId,
            'VoucharMasID': voucherMasId,
            'feeParameterID': 4,
            'Amount': arrears.toDouble(),
            'Discount': 0.0,
          });
        }

        await txn.rawUpdate(
          'UPDATE VoucharMas SET SubTotal = (SELECT COALESCE(SUM(Amount), 0) FROM VoucharDet WHERE VoucharMasID = ?) '
          'WHERE VoucherMasID = ?',
          [voucherMasId, voucherMasId],
        );
        await LedgerReconciler.reconcileVoucher(txn, voucherMasId);
        updatedCount++;
      }
    });

    _bumpDataVersion();
    _invalidateVoucherGenerationDependents();
    return (updatedCount: updatedCount, lockedCount: lockedCount);
  }

  /// Loads every FeeParameters ID; degrades to an empty set when the provider
  /// cannot load (e.g. widget tests without a database), so the fast actions
  /// simply keep every class tariff head active.
  Future<Set<int>> _loadAllFeeParamIds({
    bool includeSingleCanonical = false,
  }) async {
    try {
      final all = includeSingleCanonical
          ? await ref.read(singleVoucherFeeParametersProvider.future)
          : await ref.read(allFeeParametersProvider.future);
      return all.map((f) => f.feeParamId).toSet();
    } catch (_) {
      return const <int>{};
    }
  }

  /// Invalidates and awaits a fresh preview; degrades to an empty list when
  /// the preview provider cannot load.
  Future<List<VoucherPreviewRow>> _refreshPreview() async {
    ref.invalidate(voucherGenPreviewProvider);
    try {
      return await ref.read(voucherGenPreviewProvider.future);
    } catch (_) {
      return const <VoucherPreviewRow>[];
    }
  }

  /// Post-generation refresh: bumps the shared DB data version so every
  /// listening screen re-queries SQLite immediately (this also triggers the
  /// silent preview reload wired in [voucherGenExecutionProvider]).
  void _bumpDataVersion() {
    try {
      ref.read(dbDataVersionProvider.notifier).state++;
    } catch (_) {
      // Bumping the data version must never fail the flow.
    }
  }

  /// Single refresh point after [_generateVouchersBatch] commits. Each
  /// invalidation is best-effort: a screen provider that is not mounted (or a
  /// test container without a database) must never fail generation.
  void _invalidateVoucherGenerationDependents() {
    void safeInvalidate(ProviderOrFamily provider) {
      try {
        if (provider is ProviderBase && !ref.container.exists(provider)) {
          return;
        }
        ref.invalidate(provider);
      } catch (_) {
        // Provider not in scope — ignore.
      }
    }

    safeInvalidate(voucherGenPreviewProvider);
    safeInvalidate(dashboardMetricsProvider);
    safeInvalidate(feeLedgerProvider);
    safeInvalidate(feeCollectionProvider);
    safeInvalidate(shellMetadataProvider);
    safeInvalidate(studentProfileProvider);
  }

  /// Exposes the post-generation refresh to tests.
  @visibleForTesting
  void debugRefreshGenerationDependents() {
    _invalidateVoucherGenerationDependents();
  }

  /// 1-click whole-school batch: iterates every class that still has eligible
  /// candidates and REUSES the existing [_generateVouchersBatch] pipeline via
  /// the preview provider (filter-mutation loop — no parallel insert path).
  /// The global fee-head checklist is applied per class as
  /// excludedFeeParamIds = allFeeParameters - selectedGlobalFeeParameters.
  Future<BatchGenerationSummary?> generateAllSchoolVouchers({
    bool overwriteExisting = true,
  }) async {
    if (!_ensureSessionResolved()) return null;
    if (state.isGenerating) return null;
    final filters = ref.read(voucherGenFiltersProvider);
    final selectedGlobal = ref.read(globalSelectedFeeParamIdsProvider);
    final originalFilters = filters;
    final filtersNotifier = ref.read(voucherGenFiltersProvider.notifier);
    // Shot 6c: remember which classes actually produced vouchers so the
    // preview can land on a populated class instead of the (possibly empty)
    // one selected before the batch ran.
    final generatedByClass = <int, int>{};
    var batchExclusions = const <int>{};

    try {
      final allFeeIds = await _loadAllFeeParamIds(includeSingleCanonical: true);
      final exclusions = allFeeIds.difference(selectedGlobal);
      batchExclusions = exclusions;
      final classIds = await listSchoolVoucherCandidateClasses(
        sessionYr: filters.sessionYr,
        billingMonth: filters.billingMonth,
      );
      if (classIds.isEmpty) {
        state = state.copyWith(
          error: 'No eligible students for whole-school generation',
        );
        return null;
      }

      state = state.copyWith(
        isGenerating: true,
        generatedCount: 0,
        skippedCount: 0,
        totalToGenerate: 0,
        clearError: true,
        clearSummary: true,
      );

      int generated = 0;
      int skipped = 0;
      int billed = 0;
      int arrears = 0;
      int concessions = 0;
      final reasons = <String>[];

      for (final classId in classIds) {
        if (_cancelRequested) {
          _cancelRequested = false;
          reasons.add('Batch cancelled by user.');
          break;
        }

        filtersNotifier.state = originalFilters.copyWith(
          classId: classId,
          clearClassSecId: true,
          excludedFeeParamIds: exclusions,
          mode: 'batch',
          clearSelectedStudent: true,
        );

        final rows = await _refreshPreview();
        final hasGeneratable = overwriteExisting
            ? rows.isNotEmpty
            : rows.any(
                (r) => r.status != VoucherPreviewStatus.alreadyGenerated,
              );
        if (!hasGeneratable) continue;

        final classSummary = await generateVouchers(
          overwriteExisting: overwriteExisting,
        );
        if (classSummary != null) {
          generatedByClass[classId] = classSummary.generatedCount;
          generated += classSummary.generatedCount;
          skipped += classSummary.skippedCount;
          billed += classSummary.totalBilled;
          arrears += classSummary.arrearsRolledOver;
          concessions += classSummary.concessionsApplied;
          reasons.addAll(classSummary.skippedReasons);
          state = state.copyWith(
            generatedCount: generated,
            skippedCount: skipped,
            totalToGenerate: generated + skipped,
          );
        }
      }

      final summary = BatchGenerationSummary(
        generatedCount: generated,
        skippedCount: skipped,
        totalBilled: billed,
        arrearsRolledOver: arrears,
        concessionsApplied: concessions,
        skippedReasons: reasons,
      );

      state = state.copyWith(isGenerating: false, completionSummary: summary);
      _bumpDataVersion();
      return summary;
    } catch (e, st) {
      debugPrint('generateAllSchoolVouchers error: $e\n$st');
      state = state.copyWith(error: 'Whole-school generation failed: $e');
      return null;
    } finally {
      // Shot 6c: if the class selected before the batch had no vouchers (or
      // nothing was selected), land the preview on the first class that
      // actually generated vouchers so the right-hand table is populated.
      final firstGeneratedClassId = generatedByClass.entries
          .where((e) => e.value > 0)
          .map((e) => e.key)
          .firstOrNull;
      final originalClassHasVouchers =
          originalFilters.classId != null &&
          (generatedByClass[originalFilters.classId] ?? 0) > 0;
      if (!originalClassHasVouchers && firstGeneratedClassId != null) {
        filtersNotifier.state = originalFilters.copyWith(
          classId: firstGeneratedClassId,
          clearClassSecId: true,
          excludedFeeParamIds: batchExclusions,
          mode: 'batch',
          clearSelectedStudent: true,
        );
      } else {
        filtersNotifier.state = originalFilters;
      }
      ref.invalidate(voucherGenPreviewProvider);
      if (state.isGenerating) {
        state = state.copyWith(isGenerating: false);
      }
    }
  }

  /// Generates vouchers for the 1..N students checked in the Generate Single
  /// Voucher modal, reusing the existing single-mode pipeline via the preview
  /// provider (filter-mutation loop — no parallel insert path). Applies the
  /// global fee-head checklist the same way as [generateAllSchoolVouchers].
  Future<BatchGenerationSummary?> generateForSelectedStudents(
    Set<int> stuRegIds, {
    bool overwriteExisting = true,
  }) async {
    if (stuRegIds.isEmpty) return null;
    if (!_ensureSessionResolved()) return null;
    if (state.isGenerating) return null;
    final filters = ref.read(voucherGenFiltersProvider);
    final selectedGlobal = ref.read(globalSelectedFeeParamIdsProvider);
    final originalFilters = filters;
    final filtersNotifier = ref.read(voucherGenFiltersProvider.notifier);
    final db = await DatabaseService.instance.database;

    try {
      final allFeeIds = await _loadAllFeeParamIds(includeSingleCanonical: true);
      final exclusions = allFeeIds.difference(selectedGlobal);

      state = state.copyWith(
        isGenerating: true,
        generatedCount: 0,
        skippedCount: 0,
        totalToGenerate: stuRegIds.length,
        clearError: true,
        clearSummary: true,
      );

      int generated = 0;
      int skipped = 0;
      int billed = 0;
      int arrears = 0;
      int concessions = 0;
      final reasons = <String>[];

      for (final regId in stuRegIds) {
        if (_cancelRequested) {
          _cancelRequested = false;
          reasons.add('Batch cancelled by user.');
          break;
        }

        // Resolve the student's class so tariff validation and preview
        // filtering match the actual cohort row.
        final classRows = await db.rawQuery(
          'SELECT ClassID FROM Student_Class WHERE Stu_RegID = ? AND SessionYr = ? LIMIT 1',
          [regId, filters.sessionYr],
        );
        if (classRows.isEmpty) {
          skipped++;
          reasons.add('No active enrollment found for Reg ID $regId.');
          state = state.copyWith(skippedCount: skipped);
          continue;
        }
        final classId = classRows.first['ClassID'] as int;

        filtersNotifier.state = originalFilters.copyWith(
          classId: classId,
          clearClassSecId: true,
          excludedFeeParamIds: exclusions,
          mode: 'single',
          selectedStuRegId: regId,
        );

        final rows = await _refreshPreview();
        final hasGeneratable = overwriteExisting
            ? rows.isNotEmpty
            : rows.any(
                (r) => r.status != VoucherPreviewStatus.alreadyGenerated,
              );
        if (!hasGeneratable) {
          skipped++;
          reasons.add('No active cohort found for Reg ID $regId.');
          state = state.copyWith(skippedCount: skipped);
          continue;
        }

        final studentSummary = await generateVouchers(
          overwriteExisting: overwriteExisting,
        );
        if (studentSummary != null) {
          generated += studentSummary.generatedCount;
          skipped += studentSummary.skippedCount;
          billed += studentSummary.totalBilled;
          arrears += studentSummary.arrearsRolledOver;
          concessions += studentSummary.concessionsApplied;
          reasons.addAll(studentSummary.skippedReasons);
          state = state.copyWith(
            generatedCount: generated,
            skippedCount: skipped,
            totalToGenerate: generated + skipped,
          );
        }
      }

      final summary = BatchGenerationSummary(
        generatedCount: generated,
        skippedCount: skipped,
        totalBilled: billed,
        arrearsRolledOver: arrears,
        concessionsApplied: concessions,
        skippedReasons: reasons,
      );

      state = state.copyWith(isGenerating: false, completionSummary: summary);
      _bumpDataVersion();
      return summary;
    } catch (e, st) {
      debugPrint('generateForSelectedStudents error: $e\n$st');
      state = state.copyWith(error: 'Voucher generation failed: $e');
      return null;
    } finally {
      filtersNotifier.state = originalFilters;
      ref.invalidate(voucherGenPreviewProvider);
      if (state.isGenerating) {
        state = state.copyWith(isGenerating: false);
      }
    }
  }

  /// G-10 Shot 12b: silent, non-destructive preview refresh, triggered from
  /// the provider factory on [dbDataVersionProvider] changes (a cloud pull
  /// completed). Invalidates the preview-side FutureProviders so they re-query
  /// SQLite: a watched FutureProvider keeps showing its previous data while
  /// rebuilding, so there is no spinner flicker. The filter state
  /// ([voucherGenFiltersProvider]) is untouched, so the preview rebuilds with
  /// exactly the currently selected cohort filters.
  Future<void> reloadPreviewPreservingFilters() async {
    if (state.isGenerating) return;
    try {
      ref.invalidate(voucherGenPreviewProvider);
      ref.invalidate(voucherCohortStudentsProvider);
      ref.invalidate(voucherClassTariffsProvider);
      ref.invalidate(voucherBankListProvider);
    } catch (_) {
      // Silent reload must never surface an error into the UI.
    }
  }
}

final voucherGenExecutionProvider =
    StateNotifierProvider<VoucherGenExecutionNotifier, VoucherGenState>((ref) {
      final notifier = VoucherGenExecutionNotifier(ref);
      // G-10 Shot 12b: silent non-destructive preview reload after every
      // cloud pull (dbDataVersionProvider is bumped in onPullComplete).
      ref.listen<int>(dbDataVersionProvider, (prev, next) {
        if (prev != next) notifier.reloadPreviewPreservingFilters();
      });
      return notifier;
    });

// ---------------------------------------------------------------------------
// H-Shot 3: VB6-style fast actions — global fee-head checklist, 1-click
// whole-school batch, and the Single / Selected Student voucher modal.
// ---------------------------------------------------------------------------

/// A school-wide fee head row from the FeeParameters table, shown in the
/// always-visible checklist (`ID | Fee | Check`).
class FeeParamOption {
  final int feeParamId;
  final String description;

  /// Shot 6f: highest `Cls_Param_Fee.Fee` for this head across ALL classes in
  /// the session — used as the representative tariff when no class is
  /// selected (All Classes), so the fee table and summary bar show a real
  /// amount instead of Rs. 0.
  final double? maxFee;

  /// Default fallback amount when no class tariff is configured (e.g. Rs. 1,200
  /// for Annually Charges `FeeParamID = 16`).
  final double defaultFee;

  /// Whether the head carries auto-fill semantics in Single Student mode
  /// (Arrears, Late Fee, SLC.Fee/).
  final bool isAutoFill;

  const FeeParamOption({
    required this.feeParamId,
    required this.description,
    this.maxFee,
    this.defaultFee = 0,
    this.isAutoFill = false,
  });
}

/// Fee heads that are actually CONFIGURED for billing in the CURRENT
/// SESSION: only FeeParameters rows that have a `Cls_Param_Fee` row with
/// `Fee > 0` and `FeeYr = <selected session>` (across all classes — the
/// per-class intersection happens in [voucherFeeStructureProvider]).
/// Powers the unified fee-head checklist, the whole-school/single-voucher
/// exclusion math, and the single-voucher dialog's checked-heads summary.
/// Watches [dbDataVersionProvider] so edits made in Fee Structure & Bank
/// Setup reflect here immediately.
final allFeeParametersProvider = FutureProvider<List<FeeParamOption>>((
  ref,
) async {
  ref.watch(dbDataVersionProvider);
  final sessionYr = ref.watch(
    voucherGenFiltersProvider.select((f) => f.sessionYr),
  );
  final db = await DatabaseService.instance.database;
  final rows = await db.rawQuery(
    '''
      SELECT fp.FeeParamID,
             COALESCE(fp.ParamDesciption, '') AS ParamDesciption,
             MAX(cpf.Fee) AS MaxFee
      FROM FeeParameters fp
      JOIN Cls_Param_Fee cpf
        ON cpf.FeeParamID = fp.FeeParamID AND cpf.Fee > 0 AND cpf.FeeYr = ?
      GROUP BY fp.FeeParamID
      ORDER BY fp.FeeParamID ASC
    ''',
    [sessionYr],
  );
  return rows
      .map(
        (r) => FeeParamOption(
          feeParamId: r['FeeParamID'] as int,
          description: FeeHeadDisplay.of(r['ParamDesciption'] as String?),
          maxFee: (r['MaxFee'] as num?)?.toDouble(),
        ),
      )
      .toList();
});

/// Canonical primary fee-parameter IDs covering the active single-student
/// billing heads (Admission, Tuition, Exam, Arrears, Paid Amount, Late Fee,
/// Balance, SLC.Fee/, Annually Charges). Dead `Adjustment (12)` checkbox is
/// excluded in favor of the editable `Final Discount / Adjustment (Rs.)` field.
const Set<int> _kCanonicalPrimaryFeeParamIds = {1, 2, 3, 4, 5, 8, 9, 14, 16};

/// Single-student fee heads: exposes ALL 10 canonical billing parameters from
/// `FeeParameters` (even when `Cls_Param_Fee` has no `Fee > 0` tariff yet),
/// plus any configured legacy/custom heads (`Fee > 0` or `FeeParamID > 16`).
/// Annually Charges (`16`) carries `defaultFee: 1200.0`, while Arrears (`4`),
/// Late Fee (`8`), and SLC.Fee/ (`14`) carry `isAutoFill: true`.
final singleVoucherFeeParametersProvider = FutureProvider<List<FeeParamOption>>(
  (ref) async {
    ref.watch(dbDataVersionProvider);
    final sessionYr = ref.watch(
      voucherGenFiltersProvider.select((f) => f.sessionYr),
    );
    final db = await DatabaseService.instance.database;
    final rows = await db.rawQuery(
      '''
      SELECT fp.FeeParamID,
             COALESCE(fp.ParamDesciption, '') AS ParamDesciption,
             MAX(CASE WHEN cpf.Fee > 0 THEN cpf.Fee ELSE NULL END) AS MaxFee
      FROM FeeParameters fp
      LEFT JOIN Cls_Param_Fee cpf
        ON cpf.FeeParamID = fp.FeeParamID AND cpf.FeeYr = ?
      GROUP BY fp.FeeParamID
      ORDER BY fp.FeeParamID ASC
    ''',
      [sessionYr],
    );
    final options = <FeeParamOption>[];
    for (final r in rows) {
      final id = (r['FeeParamID'] as num).toInt();
      final maxFee = (r['MaxFee'] as num?)?.toDouble();
      final isConfigured = maxFee != null && maxFee > 0;
      final include =
          _kCanonicalPrimaryFeeParamIds.contains(id) || isConfigured || id > 16;
      if (!include) continue;
      options.add(
        FeeParamOption(
          feeParamId: id,
          description: FeeHeadDisplay.of(r['ParamDesciption'] as String?),
          maxFee: maxFee,
          defaultFee: id == 16 && !isConfigured ? 1200.0 : 0.0,
          isAutoFill: id == 4 || id == 8 || id == 14,
        ),
      );
    }
    return options;
  },
);

/// Global (school-wide) fee-head selection used by the whole-school batch and
/// the single/multi-student modal. Defaults to Tuition Fee (head 2), matching
/// the VB6 reference. Kept separate from
/// [VoucherGenFilters.excludedFeeParamIds] so the existing per-class
/// batch/single flow is untouched.
class GlobalFeeParamSelectionNotifier extends StateNotifier<Set<int>> {
  GlobalFeeParamSelectionNotifier() : super(const <int>{2});

  void toggle(int feeParamId) {
    final next = Set<int>.from(state);
    if (next.contains(feeParamId)) {
      next.remove(feeParamId);
    } else {
      next.add(feeParamId);
    }
    state = next;
  }

  /// Replaces the whole selection (used by the unified fee structure table's
  /// toggle so the global whole-school / single-voucher selection mirrors the
  /// visible check state exactly).
  void replaceAll(Set<int> ids) {
    state = Set<int>.from(ids);
  }
}

final globalSelectedFeeParamIdsProvider =
    StateNotifierProvider<GlobalFeeParamSelectionNotifier, Set<int>>((ref) {
      return GlobalFeeParamSelectionNotifier();
    });

/// Distinct fee-parameter IDs that have a configured `Cls_Param_Fee` row with
/// `Fee > 0` for ANY class in the current session. Watches
/// [dbDataVersionProvider] so fee-setup edits reflect immediately.
final configuredFeeParamIdsProvider = FutureProvider<Set<int>>((ref) async {
  final options = await ref.watch(allFeeParametersProvider.future);
  return {for (final o in options) o.feeParamId};
});

/// One row of the unified VB6 fee structure table: every FeeParameters row
/// joined with the selected class's live `Cls_Param_Fee` tariff ([classTariff]
/// is null when the class has no tariff row for that head).
class Vb6FeeStructureRow {
  final int feeParamId;
  final String description;
  final double? classTariff;

  const Vb6FeeStructureRow({
    required this.feeParamId,
    required this.description,
    this.classTariff,
  });
}

/// The configured fee-head rows for the unified `ID | Fee Head | Class
/// Tariff | Check` table — ONLY heads that have a `Cls_Param_Fee` row with
/// `Fee > 0` (for the selected class/session, or across all classes when no
/// class is selected), so unconfigured FeeParameters rows never appear.
/// Reactive to the selected class ([voucherGenFiltersProvider.classId]), the
/// session year, and [dbDataVersionProvider] (fee-setup edits show up here
/// immediately).
final voucherFeeStructureProvider = Provider<List<Vb6FeeStructureRow>>((ref) {
  final options =
      ref.watch(allFeeParametersProvider).valueOrNull ??
      const <FeeParamOption>[];
  final filters = ref.watch(voucherGenFiltersProvider);
  final configured = ref.watch(configuredFeeParamIdsProvider).valueOrNull;
  if (configured == null) return const <Vb6FeeStructureRow>[];

  if (filters.classId != null) {
    final tariffs =
        ref.watch(voucherClassTariffsProvider(filters.classId)).valueOrNull ??
        const <FeeHeadSummary>[];
    final tariffById = <int, double>{
      for (final t in tariffs)
        if (t.fee > 0) t.feeParamId: t.fee,
    };
    return [
      for (final option in options)
        if (tariffById.containsKey(option.feeParamId))
          Vb6FeeStructureRow(
            feeParamId: option.feeParamId,
            description: option.description,
            classTariff: tariffById[option.feeParamId],
          ),
    ];
  }

  // No class selected: show every head configured for any class, with
  // the highest tariff across classes as the representative amount
  // (Shot 6f — the summary bar reads 'Rs 4,500 per student', not 'Rs 0').
  return [
    for (final option in options)
      if (configured.contains(option.feeParamId))
        Vb6FeeStructureRow(
          feeParamId: option.feeParamId,
          description: option.description,
          classTariff: option.maxFee,
        ),
  ];
});

/// A row in the full-screen Single/Selected Student Voucher workspace's
/// checkable student table.
class SingleVoucherStudentRow {
  final int stuRegId;
  final String fullName;
  final String? fatherName;
  final int classId;
  final String? className;
  final bool hasVoucherThisMonth;

  /// Shot 6d: live fee-preview inputs — student concession
  /// (Stu_Reg.Discount), monthly special discount (Stu_Reg.VMDiscount),
  /// full-waiver flag (Stu_Reg.FullDiscount) and the already-generated
  /// voucher master ID for the target month (null when none).
  final double discount;
  final double vmDiscount;
  final bool fullDiscount;
  final String? voucherMasId;
  final String isPaid;
  final double paidAmt;
  final double cashPaid;
  final double arrears;
  final double availableAdvance;
  final double reservedAdvance;

  const SingleVoucherStudentRow({
    required this.stuRegId,
    required this.fullName,
    this.fatherName,
    required this.classId,
    this.className,
    required this.hasVoucherThisMonth,
    this.discount = 0,
    this.vmDiscount = 0,
    this.fullDiscount = false,
    this.voucherMasId,
    this.isPaid = 'N',
    this.paidAmt = 0,
    this.cashPaid = 0,
    this.arrears = 0,
    this.availableAdvance = 0,
    this.reservedAdvance = 0,
  });

  bool get isLocked =>
      hasVoucherThisMonth &&
      isVoucherModificationLocked(
        isPaid: isPaid,
        paidAmt: paidAmt,
        cashPaid: cashPaid,
        advPaid: reservedAdvance,
      );
}

/// Counts whole-school candidates: ACTIVE students enrolled in [sessionYr]
/// (Present=1/NULL, no SchLeaving — the same set the Student Directory
/// shows). Shot 6d: the VGen flag no longer gates eligibility and students
/// with existing PAID vouchers stay in the count — the pipeline skips paid
/// vouchers untouched while regenerating unpaid ones.
Future<int> countSchoolVoucherCandidates({
  required String sessionYr,
  required String billingMonth,
}) async {
  final db = await DatabaseService.instance.database;
  final eligibility =
      StudentStatusResolver.sqlActiveSessionEligibilityPredicate(
        stuRegIdExpr: 'sc.Stu_RegID',
        sessionYrExpr: 'sc.SessionYr',
      );
  final rows = await db.rawQuery(
    '''
    SELECT COUNT(*) AS cnt
    FROM Student_Class sc
    JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
    WHERE COALESCE(sc.Present, 1) = 1
      AND sc.SessionYr = ?
      AND $eligibility
  ''',
    [sessionYr],
  );
  return (rows.first['cnt'] as num?)?.toInt() ?? 0;
}

/// Distinct classes that still have whole-school candidates (same active
/// filters as [countSchoolVoucherCandidates]). Drives the per-class reuse
/// loop so the existing [_generateVouchersBatch] pipeline can be reused
/// verbatim.
Future<List<int>> listSchoolVoucherCandidateClasses({
  required String sessionYr,
  required String billingMonth,
}) async {
  final db = await DatabaseService.instance.database;
  final eligibility =
      StudentStatusResolver.sqlActiveSessionEligibilityPredicate(
        stuRegIdExpr: 'sc.Stu_RegID',
        sessionYrExpr: 'sc.SessionYr',
      );
  final rows = await db.rawQuery(
    '''
    SELECT DISTINCT sc.ClassID
    FROM Student_Class sc
    JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
    WHERE COALESCE(sc.Present, 1) = 1
      AND sc.SessionYr = ?
      AND $eligibility
    ORDER BY sc.ClassID ASC
  ''',
    [sessionYr],
  );
  return rows.map((r) => r['ClassID'] as int).toList();
}

/// Student search for the full-screen Single/Selected Student workspace:
/// ACTIVE students in [sessionYr] (Present=1/NULL, no SchLeaving — VGen no
/// longer gates eligibility), optionally filtered by class, with the
/// already-generated voucher master ID for the target month plus the
/// student's concession inputs for the live fee preview. Name filtering
/// happens Dart-side via [formatStudentFullName] so a missing NameMiddle
/// never produces double spaces in the match string.
Future<List<SingleVoucherStudentRow>> searchStudentsForSingleVoucher({
  required String sessionYr,
  required String billingMonth,
  int? classId,
  String query = '',
}) async {
  final db = await DatabaseService.instance.database;
  final yyMm = billingMonthToYyMm(billingMonth);
  final eligibility =
      StudentStatusResolver.sqlActiveSessionEligibilityPredicate(
        stuRegIdExpr: 'sc.Stu_RegID',
        sessionYrExpr: 'sc.SessionYr',
      );
  final rows = await db.rawQuery(
    '''
    SELECT sc.Stu_RegID, sc.ClassID, c.CName AS ClassName,
           sr.NameFirst, sr.NameMiddle, sr.NameLast, sr.F_Name,
           COALESCE(sr.Discount, 0) AS Discount,
           COALESCE(sr.VMDiscount, 0) AS VMDiscount,
           COALESCE(sr.FullDiscount, 0) AS FullDiscount,
           (SELECT vm.VoucherMasID FROM VoucharMas vm
            WHERE vm.Student_Class_StuRegID = sc.Stu_RegID
              AND SUBSTR(vm.VoucherMasID, 1, 4) = ?
              AND vm.SessionYr = ?
            ORDER BY vm.VoucherMasID DESC
            LIMIT 1) AS VoucherMasId,
           COALESCE((
             SELECT SUM(sa.AdvAmount) FROM StuAdv sa
             WHERE sa.StuRegID = sc.Stu_RegID
           ), 0) AS AvailableAdvance
    FROM Student_Class sc
    JOIN Stu_Reg sr ON sc.Stu_RegID = sr.Stu_RegID
    LEFT JOIN Class c ON c.ClassID = sc.ClassID
    WHERE COALESCE(sc.Present, 1) = 1
      AND sc.SessionYr = ?
      AND $eligibility
      AND (? IS NULL OR sc.ClassID = ?)
    ORDER BY sc.ClassID ASC, sc.ClassRollNo ASC, sc.Stu_RegID ASC
    LIMIT 200
  ''',
    [yyMm, sessionYr, sessionYr, classId, classId],
  );

  final q = query.trim().toLowerCase();
  final matchedRows = <Map<String, dynamic>>[];
  for (final r in rows) {
    final fullName = formatStudentFullName(
      r['NameFirst'] as String?,
      r['NameMiddle'] as String?,
      r['NameLast'] as String?,
    );
    final fatherName = (r['F_Name'] as String?)?.trim();
    final stuRegId = r['Stu_RegID'] as int;
    if (q.isEmpty ||
        stuRegId.toString().contains(q) ||
        fullName.toLowerCase().contains(q) ||
        (fatherName?.toLowerCase().contains(q) ?? false)) {
      matchedRows.add({...r, '_fullName': fullName, '_fatherName': fatherName});
    }
  }

  final out = <SingleVoucherStudentRow>[];
  for (final r in matchedRows) {
    final stuRegId = r['Stu_RegID'] as int;
    final voucherMasId = r['VoucherMasId'] as String?;
    final arrears = await computeNonCompoundingArrears(
      db,
      stuRegId: stuRegId,
      beforeYyMm: yyMm,
    );
    var reservedAdvance = 0.0;
    var isPaid = 'N';
    var paidAmt = 0.0;
    var cashPaid = 0.0;
    if (voucherMasId != null) {
      final vmMeta = await db.rawQuery(
        '''
        SELECT COALESCE(vm.IsPaid, 'N') AS IsPaid,
               COALESCE(vm.PaidAmt, 0) AS PaidAmt,
               COALESCE((
                 SELECT SUM(ft.PaidAmount) FROM FeeTransaction ft
                 WHERE ft.VoucharNo = vm.VoucherMasID
               ), 0) AS CashPaid,
               COALESCE((
                 SELECT SUM(-sa.AdvAmount) FROM StuAdv sa
                 WHERE sa.VoucherMasID = vm.VoucherMasID AND sa.AdvAmount < 0
               ), 0) AS ReservedAdvance
        FROM VoucharMas vm
        WHERE vm.VoucherMasID = ?
        LIMIT 1
        ''',
        [voucherMasId],
      );
      if (vmMeta.isNotEmpty) {
        isPaid = (vmMeta.first['IsPaid'] as String?) ?? 'N';
        paidAmt = (vmMeta.first['PaidAmt'] as num?)?.toDouble() ?? 0.0;
        cashPaid = (vmMeta.first['CashPaid'] as num?)?.toDouble() ?? 0.0;
        reservedAdvance =
            (vmMeta.first['ReservedAdvance'] as num?)?.toDouble() ?? 0.0;
      }
    }
    final availableAdvance = math.max(
      0.0,
      (r['AvailableAdvance'] as num?)?.toDouble() ?? 0.0,
    );
    out.add(
      SingleVoucherStudentRow(
        stuRegId: stuRegId,
        fullName: r['_fullName'] as String,
        fatherName: r['_fatherName'] as String?,
        classId: r['ClassID'] as int,
        className: (r['ClassName'] as String?)?.trim(),
        hasVoucherThisMonth: voucherMasId != null,
        discount: (r['Discount'] as num?)?.toDouble() ?? 0,
        vmDiscount: (r['VMDiscount'] as num?)?.toDouble() ?? 0,
        fullDiscount: (r['FullDiscount'] as int? ?? 0) == 1,
        voucherMasId: voucherMasId,
        isPaid: isPaid,
        paidAmt: paidAmt,
        cashPaid: cashPaid,
        arrears: arrears.toDouble(),
        availableAdvance: availableAdvance,
        reservedAdvance: reservedAdvance,
      ),
    );
  }
  return out;
}

/// Shot 6d: class tariffs for EVERY class in [sessionYr], keyed
/// `classId -> {feeParamId -> amount}` (only `Fee > 0` rows, deduplicated
/// first-wins via [dedupeTariffsByFeeParamId]). Lets the Single/Selected
/// Student workspace compute a live Gross/Discount/Net preview for students
/// across all classes from the checked fee heads.
Future<Map<int, Map<int, double>>> loadClassTariffMapForSession({
  required String sessionYr,
}) async {
  final db = await DatabaseService.instance.database;
  final rows = await db.rawQuery(
    'SELECT ClassID, FeeParamID, Fee FROM Cls_Param_Fee '
    'WHERE FeeYr = ? AND Fee > 0 '
    'ORDER BY ClassID ASC, Cls_Param_Fee_ID ASC',
    [sessionYr],
  );
  final rawByClass = <int, List<Map<String, dynamic>>>{};
  for (final r in rows) {
    final classId = r['ClassID'] as int;
    (rawByClass[classId] ??= []).add(r);
  }
  final map = <int, Map<int, double>>{};
  for (final entry in rawByClass.entries) {
    final deduped = dedupeTariffsByFeeParamId(entry.value);
    map[entry.key] = {
      for (final row in deduped)
        row['FeeParamID'] as int: (row['Fee'] as num?)?.toDouble() ?? 0.0,
    };
  }
  return map;
}
