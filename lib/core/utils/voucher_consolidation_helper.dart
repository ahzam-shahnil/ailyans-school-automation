import 'package:sqflite_common_ffi/sqflite_ffi.dart' show DatabaseExecutor;

/// Restores prior `IsPaid = 'O'` vouchers back to `'N'` for the given students
/// whenever no newer voucher remains with an embedded arrears head
/// (`feeParameterID IN (4, 6)`).
///
/// Called atomically inside voucher deletion transactions so deleting an
/// unlocked consolidated voucher returns prior rolled-over debt cleanly to
/// unpaid (`'N'`) status instead of stranding it in hidden `'O'` state.
Future<int> restoreOrphanedRolledOverVouchers(
  DatabaseExecutor txn,
  Iterable<int> stuRegIds,
) async {
  final ids = stuRegIds.toSet().toList(growable: false);
  if (ids.isEmpty) return 0;
  final placeholders = List.filled(ids.length, '?').join(',');
  return txn.rawUpdate('''
    UPDATE VoucharMas
    SET IsPaid = 'N'
    WHERE IsPaid = 'O'
      AND Student_Class_StuRegID IN ($placeholders)
      AND NOT EXISTS (
        SELECT 1
        FROM VoucharMas vm2
        JOIN VoucharDet vd2 ON vd2.VoucharMasID = vm2.VoucherMasID
        WHERE vm2.Student_Class_StuRegID = VoucharMas.Student_Class_StuRegID
          AND SUBSTR(vm2.VoucherMasID, 1, 4) > SUBSTR(VoucharMas.VoucherMasID, 1, 4)
          AND vd2.feeParameterID IN (4, 6)
      )
    ''', ids);
}

/// Returns the set of `VoucherMasID`s for [stuRegId] that have `IsPaid = 'O'`
/// and are already rolled into at least one newer voucher holding embedded
/// arrears (`feeParameterID IN (4, 6)`).
///
/// Used by Student Profile financial summaries so consolidated `'O'` vouchers
/// are never double-counted alongside the newer consolidated voucher, while
/// standalone legacy `'O'` vouchers without a newer rollover still count.
Future<Set<String>> findConsolidatedOverdueVoucherIds(
  DatabaseExecutor db,
  int stuRegId,
) async {
  final rows = await db.rawQuery(
    '''
    SELECT DISTINCT vm.VoucherMasID
    FROM VoucharMas vm
    WHERE vm.Student_Class_StuRegID = ?
      AND vm.IsPaid = 'O'
      AND EXISTS (
        SELECT 1
        FROM VoucharMas vm2
        JOIN VoucharDet vd2 ON vd2.VoucharMasID = vm2.VoucherMasID
        WHERE vm2.Student_Class_StuRegID = vm.Student_Class_StuRegID
          AND SUBSTR(vm2.VoucherMasID, 1, 4) > SUBSTR(vm.VoucherMasID, 1, 4)
          AND vd2.feeParameterID IN (4, 6)
      )
    ''',
    [stuRegId],
  );
  return {
    for (final r in rows)
      if (r['VoucherMasID'] is String) r['VoucherMasID'] as String,
  };
}
