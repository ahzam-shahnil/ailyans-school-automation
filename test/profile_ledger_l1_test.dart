import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/models/student_voucher.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 4 — Student Profile balance + ledger order.
///
/// The profile used to LEFT JOIN `FeeTransaction`, so every installment
/// duplicated the voucher row and the ledger totals. Payments must instead be
/// aggregated per voucher exactly like `LedgerReconciler` (cash transactions +
/// negative `StuAdv` advances) and the ledger must be ordered by the `yyMM`
/// voucher prefix and a flexible-parsed issue date.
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

  Future<void> clearLedgerFor4411() async {
    await db.delete('FeeTransaction', where: "VoucharNo LIKE '%4411'");
    await db.delete('StuAdv', where: 'StuRegID = ?', whereArgs: [4411]);
    await db.delete(
      'VoucharMas',
      where: 'Student_Class_StuRegID = ?',
      whereArgs: [4411],
    );
  }

  Future<void> insertVoucher({
    required String id,
    required String vDate,
    required int subTotal,
    int discount = 0,
    String isPaid = 'N',
    String forMonth = 'October 2017',
    int paidAmt = 0,
  }) {
    return db.insert('VoucharMas', {
      'VoucherMasID': id,
      'VDate': vDate,
      'Student_Class_StuRegID': 4411,
      'SubTotal': subTotal,
      'ForMonth': forMonth,
      'ClassID': 13,
      'Remarks': null,
      'Discount': discount,
      'DueDate': '2017-10-10',
      'IsPaid': isPaid,
      'SessionYr': '2017-2018',
      'PaidAmt': paidAmt,
    });
  }

  Future<void> insertTransaction({
    required int id,
    required String voucherId,
    required int paid,
    required String submitted,
  }) {
    return db.insert('FeeTransaction', {
      'FeeTransID': id,
      'BankID': 1,
      'SubmissionDate': submitted,
      'VoucharNo': voucherId,
      'TotalAmount': paid,
      'PaidAmount': paid,
      'Detail': 'Cash',
    });
  }

  Future<void> insertAdvance({
    required int id,
    required int amount,
    String? voucherId,
    String date = '2017-10-15',
  }) {
    return db.insert('StuAdv', {
      'StuAdvID': id,
      'StuRegID': 4411,
      'AdvAmount': amount,
      'MOP': amount < 0 ? 'Advance Deduction' : 'Cash',
      'Date': date,
      'DepositedBy': 'System',
      'Detail': 'test',
      'VoucherMasID': voucherId,
    });
  }

  group('Student profile voucher aggregation', () {
    test('multiple installments yield one ledger row and one bill', () async {
      await clearLedgerFor4411();
      await insertVoucher(
        id: '1710-4411',
        vDate: '2017-10-01',
        subTotal: 2000,
        discount: 200,
      );
      await insertTransaction(
        id: 9001,
        voucherId: '1710-4411',
        paid: 700,
        submitted: '2017-10-10',
      );
      await insertTransaction(
        id: 9002,
        voucherId: '1710-4411',
        paid: 500,
        submitted: '2017-10-15',
      );
      await insertTransaction(
        id: 9003,
        voucherId: '1710-4411',
        paid: 300,
        submitted: '2017-10-20',
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final bundle = await container.read(studentProfileProvider(4411).future);

      expect(bundle.vouchers, hasLength(1));
      final voucher = bundle.vouchers.single;
      expect(voucher.voucherMasId, '1710-4411');
      expect(voucher.paidAmount, 1500);
      expect(voucher.formattedPaidDate, '20-Oct-2017');

      expect(bundle.totalBilled, 1800);
      expect(bundle.totalPaid, 1500);
      expect(bundle.outstandingArrears, 300);
      expect(bundle.feeBalanceSummary, 'Rs. 300 outstanding');
    });

    test('advance deductions count toward paid and reduce arrears', () async {
      await clearLedgerFor4411();
      await insertVoucher(id: '1710-4411', vDate: '2017-10-01', subTotal: 2000);
      await insertTransaction(
        id: 9001,
        voucherId: '1710-4411',
        paid: 800,
        submitted: '2017-10-10',
      );
      // Negative advance linked to the voucher is a payment contribution.
      await insertAdvance(id: 9101, amount: -700, voucherId: '1710-4411');
      // A positive deposit (or an unlinked deduction) must not reduce the bill.
      await insertAdvance(id: 9102, amount: 500);
      await insertAdvance(id: 9103, amount: -999, voucherId: null);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final bundle = await container.read(studentProfileProvider(4411).future);

      expect(bundle.vouchers, hasLength(1));
      expect(bundle.vouchers.single.paidAmount, 1500);
      expect(bundle.totalPaid, 1500);
      expect(bundle.outstandingArrears, 500);
    });

    test('a settled voucher never contributes arrears', () async {
      await clearLedgerFor4411();
      await insertVoucher(
        id: '1710-4411',
        vDate: '2017-10-01',
        subTotal: 2000,
        discount: 200,
        isPaid: 'Y',
        paidAmt: 1800,
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final bundle = await container.read(studentProfileProvider(4411).future);

      expect(bundle.totalBilled, 1800);
      expect(bundle.totalPaid, 1800);
      expect(bundle.outstandingArrears, 0);
      expect(bundle.feeBalanceSummary, 'Rs. 0.00 (All clear)');
    });
  });

  group('Student profile ledger ordering', () {
    test(
      'orders by yyMM prefix then parsed issue date, newest first',
      () async {
        await clearLedgerFor4411();
        // Legacy Access dates (MM/DD/YY) must parse instead of falling back to
        // DateTime.now(), otherwise the ledger order is random.
        await insertVoucher(
          id: '1709-4411',
          vDate: '09/01/2017',
          subTotal: 1500,
          forMonth: 'September 2017',
        );
        await insertVoucher(
          id: '1710-4411',
          vDate: '10/05/2017',
          subTotal: 1800,
        );
        await insertVoucher(
          id: '1801-4411',
          vDate: '01/15/2018',
          subTotal: 1900,
          forMonth: 'January 2018',
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final bundle = await container.read(
          studentProfileProvider(4411).future,
        );

        expect(bundle.vouchers.map((v) => v.voucherMasId).toList(), [
          '1801-4411',
          '1710-4411',
          '1709-4411',
        ]);
        final september = bundle.vouchers.last;
        expect(september.vDate, DateTime(2017, 9, 1));
        expect(september.formattedVDate, '01-Sep-2017');
      },
    );

    test('StudentVoucher parses legacy dates without using now()', () {
      final voucher = StudentVoucher.fromMap({
        'VoucherMasID': '1709-4411',
        'VDate': '09/01/2017',
        'ForMonth': 'September 2017',
        'SubTotal': 1500,
        'Discount': 0,
        'IsPaid': 'N',
        'DueDate': '09/10/2017',
      });

      expect(voucher.vDate, DateTime(2017, 9, 1));
      expect(voucher.dueDate, DateTime(2017, 9, 10));
      expect(voucher.formattedVDate, '01-Sep-2017');
    });
  });
}
