import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/fee_collection_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 6 — atomic payment revocation.
///
/// Revocation must delete the cash trail and re-run `LedgerReconciler` inside
/// one transaction so `VoucharMas.PaidAmt` / `IsPaid` agree with the remaining
/// ledger (including advances), while the receipt state drops its installment
/// history and an open Student Profile refreshes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    await DatabaseSeeder.seedIfEmpty(db);
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  Future<void> seedTwoInstallmentsWithAdvance() async {
    await db.delete('FeeTransaction', where: "VoucharNo = '1710-4411'");
    await db.delete('StuAdv', where: 'StuRegID = ?', whereArgs: [4411]);
    await db.update('VoucharMas', {
      'SubTotal': 2000,
      'Discount': 0,
      'PaidAmt': 1400,
      'IsPaid': 'Y',
      'PaidDate': '2017-10-20',
      'BankID': 1,
    }, where: "VoucherMasID = '1710-4411'");
    await db.insert('FeeTransaction', {
      'FeeTransID': 8101,
      'BankID': 1,
      'SubmissionDate': '2017-10-10',
      'VoucharNo': '1710-4411',
      'TotalAmount': 1100,
      'PaidAmount': 600,
      'Detail': 'Cash',
    });
    await db.insert('FeeTransaction', {
      'FeeTransID': 8102,
      'BankID': 1,
      'SubmissionDate': '2017-10-15',
      'VoucharNo': '1710-4411',
      'TotalAmount': 1100,
      'PaidAmount': 500,
      'Detail': 'Cash',
    });
    await db.insert('StuAdv', {
      'StuAdvID': 8201,
      'StuRegID': 4411,
      'AdvAmount': -300,
      'MOP': 'Advance Deduction',
      'Date': '2017-10-15',
      'DepositedBy': 'System',
      'Detail': 'Fee offset',
      'VoucherMasID': '1710-4411',
    });
  }

  test(
    'revokes cash atomically, re-reconciles advances, clears history',
    () async {
      await seedTwoInstallmentsWithAdvance();

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final profileSub = container.listen(
        studentProfileProvider(4411),
        (_, __) {},
      );
      addTearDown(profileSub.close);

      final before = await container.read(studentProfileProvider(4411).future);
      expect(before.totalPaid, 1400);

      final notifier = container.read(feeCollectionProvider.notifier);
      await notifier.lookupVoucher('1710-4411');
      expect(notifier.state.currentReceipt!.paymentHistory, hasLength(2));
      expect(notifier.state.currentReceipt!.paidAmount, 1400);

      final result = await notifier.revokePayment('zaidi110');
      expect(result, RevokeResult.success);

      // Receipt state: history cleared, remaining advance still counted.
      final receipt = notifier.state.currentReceipt!;
      expect(receipt.paymentHistory, isEmpty);
      expect(receipt.paidAmount, 300);
      expect(receipt.isPaid, 'N');
      expect(receipt.remainingBalance, 1700);

      // Ledger reconciled from the remaining advance, not hard-coded to zero.
      final masRows = await db.query(
        'VoucharMas',
        where: 'VoucherMasID = ?',
        whereArgs: ['1710-4411'],
      );
      expect(masRows.single['PaidAmt'], 300);
      expect(masRows.single['IsPaid'], 'N');
      expect(masRows.single['PaidDate'], isNull);
      expect(masRows.single['BankID'], isNull);

      final transRows = await db.query(
        'FeeTransaction',
        where: 'VoucharNo = ?',
        whereArgs: ['1710-4411'],
      );
      expect(transRows, isEmpty);

      // The open profile was invalidated and now shows the revoked balance.
      final after = await container.read(studentProfileProvider(4411).future);
      expect(after.totalPaid, 300);
      final revoked = after.vouchers.firstWhere(
        (v) => v.voucherMasId == '1710-4411',
      );
      expect(revoked.paidAmount, 300);
    },
  );

  test('wrong supervisory password leaves payments untouched', () async {
    await seedTwoInstallmentsWithAdvance();

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(feeCollectionProvider.notifier);
    await notifier.lookupVoucher('1710-4411');

    final result = await notifier.revokePayment('wrong-password');
    expect(result, RevokeResult.wrongPassword);

    final transRows = await db.query(
      'FeeTransaction',
      where: 'VoucharNo = ?',
      whereArgs: ['1710-4411'],
    );
    expect(transRows, hasLength(2));
    final masRows = await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: ['1710-4411'],
    );
    expect(masRows.single['PaidAmt'], 1400);
    expect(masRows.single['IsPaid'], 'Y');
  });
}
